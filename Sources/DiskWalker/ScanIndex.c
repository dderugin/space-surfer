#include "DiskWalkerInternal.h"

#include <CoreFoundation/CoreFoundation.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>

enum {
    has_hard_links = 1 << 0,
    detached = 1 << 1,
    category_shift = 2,
};

_Static_assert(sizeof(SSItem) == 32, "Keep scan records compact");
_Static_assert((SSFileCategoryCount - 1) << category_shift <= UINT8_MAX, "File categories must fit in the item flags");

typedef struct {
    const char *extension;
    SSFileCategory category;
} FileExtension;

static int compare_extension(const void *key, const void *entry) {
    return strcasecmp(key, ((const FileExtension *)entry)->extension);
}

static SSFileCategory categorize_filename(const char *name) {
    // Kept in case-insensitive alphabetical order for binary search.
    static const FileExtension extensions[] = {
        {"7z", SSArchiveFile}, {"aac", SSAudioFile}, {"aif", SSAudioFile}, {"aiff", SSAudioFile},
        {"avif", SSImageFile}, {"bmp", SSImageFile}, {"c", SSCodeFile}, {"cpp", SSCodeFile},
        {"css", SSCodeFile}, {"csv", SSDocumentFile}, {"dmg", SSArchiveFile},
        {"doc", SSDocumentFile}, {"docx", SSDocumentFile}, {"flac", SSAudioFile},
        {"gif", SSImageFile}, {"go", SSCodeFile}, {"gz", SSArchiveFile}, {"h", SSCodeFile},
        {"heic", SSImageFile}, {"html", SSCodeFile}, {"ipsw", SSArchiveFile},
        {"iso", SSArchiveFile}, {"jpeg", SSImageFile}, {"jpg", SSImageFile},
        {"js", SSCodeFile}, {"json", SSCodeFile}, {"m4a", SSAudioFile}, {"m4v", SSVideoFile},
        {"md", SSDocumentFile}, {"mkv", SSVideoFile}, {"mov", SSVideoFile}, {"mp3", SSAudioFile},
        {"mp4", SSVideoFile}, {"mpeg", SSVideoFile}, {"numbers", SSDocumentFile},
        {"pages", SSDocumentFile}, {"pdf", SSDocumentFile}, {"pkg", SSArchiveFile},
        {"png", SSImageFile}, {"pptx", SSDocumentFile}, {"psd", SSImageFile}, {"py", SSCodeFile},
        {"rar", SSArchiveFile}, {"rs", SSCodeFile}, {"rtf", SSDocumentFile}, {"sh", SSCodeFile},
        {"svg", SSImageFile}, {"swift", SSCodeFile}, {"tar", SSArchiveFile}, {"tgz", SSArchiveFile},
        {"tif", SSImageFile}, {"tiff", SSImageFile}, {"ts", SSCodeFile}, {"txt", SSDocumentFile},
        {"wav", SSAudioFile}, {"webm", SSVideoFile}, {"webp", SSImageFile}, {"xlsx", SSDocumentFile},
        {"xz", SSArchiveFile}, {"yaml", SSCodeFile}, {"yml", SSCodeFile}, {"zip", SSArchiveFile},
    };
    const char *dot = strrchr(name, '.');
    if (!dot || dot == name) return SSOtherFile;
    const FileExtension *match = bsearch(dot + 1, extensions, sizeof(extensions) / sizeof(*extensions),
                                         sizeof(*extensions), compare_extension);
    return match ? match->category : SSOtherFile;
}

SSFileCategory ss_file_category(SSItem item) {
    return item.flags >> category_shift;
}

static void read_lock(SSScan *scan) {
    pthread_rwlock_rdlock(&scan->lock);
}

static void write_lock(SSScan *scan) {
    pthread_rwlock_wrlock(&scan->lock);
}

static void unlock(SSScan *scan) {
    pthread_rwlock_unlock(&scan->lock);
}

bool ss_item_modified(SSScan *scan, uint32_t id, int64_t *seconds) {
    read_lock(scan);
    bool available = id != 0 && id < scan->item_count;
    if (available) *seconds = scan->identities[id].modified_seconds;
    unlock(scan);
    return available;
}

static void *grow(void *storage, size_t *capacity, size_t needed, size_t element_size) {
    size_t new_capacity = *capacity ? *capacity : 4096;
    while (new_capacity < needed && new_capacity <= SIZE_MAX / 2) new_capacity *= 2;
    if (new_capacity < needed || new_capacity > SIZE_MAX / element_size) return NULL;
    void *resized = realloc(storage, new_capacity * element_size);
    if (resized) *capacity = new_capacity;
    return resized;
}

static int reserve_entry_storage(SSScan *scan, size_t items_needed, size_t names_needed) {
    if (items_needed > scan->item_capacity) {
        SSItem *items = grow(scan->items, &scan->item_capacity, items_needed, sizeof(*items));
        if (!items) return ENOMEM;
        scan->items = items;
    }
    if (items_needed > scan->identity_capacity) {
        SSFileIdentity *identities = grow(scan->identities, &scan->identity_capacity, items_needed,
                                          sizeof(*identities));
        if (!identities) return ENOMEM;
        scan->identities = identities;
    }
    if (names_needed > scan->name_capacity) {
        char *names = grow(scan->names, &scan->name_capacity, names_needed, 1);
        if (!names) return ENOMEM;
        scan->names = names;
    }
    return 0;
}

static void append_skip(SSScan *scan, SSSkip skip) {
    if (skip.reason == SSPermissionDenied) scan->permission_denied = true;
    if (scan->skip_count == scan->skip_capacity && scan->skip_count < SSSkipDetailLimit) {
        SSSkip *skips = grow(scan->skips, &scan->skip_capacity, scan->skip_count + 1, sizeof(*skips));
        if (skips) scan->skips = skips;
    }
    if (scan->skip_count < scan->skip_capacity) {
        scan->skips[scan->skip_count++] = skip;
    } else {
        scan->omitted_skips++;
        scan->omitted_permission_denied |= skip.reason == SSPermissionDenied;
    }
}

void ss_index_record_skip(SSScan *scan, SSSkip skip) {
    write_lock(scan);
    append_skip(scan, skip);
    unlock(scan);
}

SSSkipReport ss_copy_skips(SSScan *scan, SSSkip *output, size_t capacity) {
    read_lock(scan);
    size_t count = scan->skip_count < capacity ? scan->skip_count : capacity;
    if (count) memcpy(output, scan->skips, count * sizeof(*output));
    SSSkipReport result = {count, scan->omitted_skips + scan->skip_count - count, scan->permission_denied};
    unlock(scan);
    return result;
}

static int append_entry(SSScan *scan, uint32_t parent, SSEntry entry) {
    const size_t names_needed = scan->name_count + entry.name_length + 1;
    if (scan->item_count >= SSNoItem || names_needed > UINT32_MAX || entry.name_length > UINT16_MAX) {
        return EOVERFLOW;
    }
    int error = reserve_entry_storage(scan, scan->item_count + 1, names_needed);
    if (error) return error;

    const uint32_t id = (uint32_t)scan->item_count++;
    scan->identities[id] = entry.identity;
    scan->items[id] = (SSItem){
        .allocated = entry.allocated,
        .parent = parent,
        .first_child = SSNoItem,
        .next_sibling = parent == SSNoItem ? SSNoItem : scan->items[parent].first_child,
        .name_offset = (uint32_t)scan->name_count,
        .name_length = (uint16_t)entry.name_length,
        .kind = entry.kind,
        .flags = entry.kind == SSFile && entry.link_count > 1 ? has_hard_links : 0,
    };
    if (parent != SSNoItem) scan->items[parent].first_child = id;
    memcpy(scan->names + scan->name_count, entry.name, entry.name_length);
    scan->names[names_needed - 1] = '\0';
    if (entry.kind == SSFile) {
        scan->items[id].flags |= categorize_filename(scan->names + scan->name_count) << category_shift;
    }
    scan->name_count = names_needed;
    return 0;
}

int ss_index_append_batch(SSScan *scan, uint32_t folder, const SSEntry *entries, uint32_t count) {
    if (count == 0) return 0;
    uint64_t allocated = 0;
    uint32_t appended = 0;
    uint8_t flags = 0;
    int error = 0;
    write_lock(scan);
    for (; appended < count; appended++) {
        error = append_entry(scan, folder, entries[appended]);
        if (error) break;
        allocated += scan->items[scan->item_count - 1].allocated;
        flags |= scan->items[scan->item_count - 1].flags & has_hard_links;
    }
    // Publish names, child links and all ancestor totals in the same write.
    for (uint32_t ancestor = folder; ancestor != SSNoItem; ancestor = scan->items[ancestor].parent) {
        scan->items[ancestor].allocated += allocated;
        scan->items[ancestor].descendants += appended;
        scan->items[ancestor].flags |= flags;
    }
    unlock(scan);
    return error;
}

SSScan *ss_scan_create(int *error) {
    *error = 0;
    SSScan *scan = calloc(1, sizeof(*scan));
    if (!scan) {
        *error = ENOMEM;
        return NULL;
    }
    *error = pthread_rwlock_init(&scan->lock, NULL);
    if (*error) {
        free(scan);
        return NULL;
    }
    atomic_init(&scan->started, false);
    atomic_init(&scan->finished, false);
    *error = append_entry(scan, SSNoItem, (SSEntry){.name = "", .kind = SSDirectory});
    if (*error) {
        ss_scan_destroy(scan);
        return NULL;
    }
    return scan;
}

void ss_scan_destroy(SSScan *scan) {
    if (!scan) return;
    free(scan->items);
    free(scan->identities);
    free(scan->names);
    free(scan->skips);
    pthread_rwlock_destroy(&scan->lock);
    free(scan);
}

SSItem ss_item(SSScan *scan, uint32_t id) {
    read_lock(scan);
    SSItem item = scan->items[id];
    unlock(scan);
    return item;
}

size_t ss_copy_name(SSScan *scan, uint32_t id, char *output, size_t capacity) {
    read_lock(scan);
    SSItem item = scan->items[id];
    if (capacity > item.name_length) memcpy(output, scan->names + item.name_offset, item.name_length + 1);
    unlock(scan);
    return item.name_length;
}

uint32_t ss_index_next_directory(SSScan *scan, uint32_t *cursor, char *name, size_t capacity) {
    read_lock(scan);
    uint32_t id = *cursor;
    while (id != SSNoItem && scan->items[id].kind != SSDirectory) id = scan->items[id].next_sibling;
    if (id != SSNoItem) {
        const SSItem *item = &scan->items[id];
        *cursor = item->next_sibling;
        if (item->name_length < capacity) {
            memcpy(name, scan->names + item->name_offset, item->name_length + 1);
        } else {
            name[0] = '\0';
        }
    } else {
        *cursor = SSNoItem;
    }
    unlock(scan);
    return id;
}

size_t ss_copy_trail(SSScan *scan, uint32_t id, uint32_t *output, size_t capacity) {
    size_t count = 0;
    read_lock(scan);
    for (uint32_t current = id; current != SSNoItem; current = scan->items[current].parent) {
        if (count < capacity) output[count] = current;
        count++;
    }
    unlock(scan);
    if (count <= capacity) {
        for (size_t index = 0; index < count / 2; index++) {
            uint32_t item = output[index];
            output[index] = output[count - 1 - index];
            output[count - 1 - index] = item;
        }
    }
    return count;
}

void ss_index_set_root(SSScan *scan, const struct stat *attributes) {
    write_lock(scan);
    scan->root_attributes = *attributes;
    scan->has_root = true;
    unlock(scan);
}

bool ss_scan_root_matches(SSScan *scan, int fd) {
    struct stat current;
    if (fstat(fd, &current) != 0) return false;
    read_lock(scan);
    const struct stat original = scan->root_attributes;
    const bool has_root = scan->has_root;
    unlock(scan);
    return has_root && current.st_dev == original.st_dev && current.st_ino == original.st_ino &&
           current.st_birthtimespec.tv_sec == original.st_birthtimespec.tv_sec &&
           current.st_birthtimespec.tv_nsec == original.st_birthtimespec.tv_nsec;
}

static bool is_attached(const SSScan *scan, uint32_t id) {
    if (id >= scan->item_count) return false;
    for (uint32_t item = id; item != SSNoItem; item = scan->items[item].parent) {
        if (scan->items[item].flags & detached) return false;
    }
    return true;
}

bool ss_item_is_attached(SSScan *scan, uint32_t id) {
    read_lock(scan);
    bool attached = is_attached(scan, id);
    unlock(scan);
    return attached;
}

uint32_t ss_directory_child(SSScan *scan, uint32_t parent, const char *name) {
    read_lock(scan);
    uint32_t result = SSNoItem;
    if (is_attached(scan, parent)) {
        for (uint32_t id = scan->items[parent].first_child; id != SSNoItem; id = scan->items[id].next_sibling) {
            SSItem item = scan->items[id];
            if (item.kind == SSDirectory && strcmp(scan->names + item.name_offset, name) == 0) {
                result = id;
                break;
            }
        }
    }
    unlock(scan);
    return result;
}

bool ss_item_matches(SSScan *scan, uint32_t id, const struct stat *attributes) {
    read_lock(scan);
    bool matches = false;
    if (is_attached(scan, id)) {
        SSFileIdentity identity = scan->identities[id];
        mode_t type = attributes->st_mode & S_IFMT;
        SSKind kind = scan->items[id].kind;
        matches = identity.inode && identity.inode == attributes->st_ino &&
                  identity.device == attributes->st_dev &&
                  identity.birth_seconds == attributes->st_birthtimespec.tv_sec &&
                  identity.birth_nanoseconds == attributes->st_birthtimespec.tv_nsec &&
                  ((kind == SSFile && type == S_IFREG) || (kind == SSDirectory && type == S_IFDIR) ||
                   (kind == SSSymbolicLink && type == S_IFLNK));
    }
    unlock(scan);
    return matches;
}

static bool in_folder(const SSItem *items, uint32_t id, uint32_t folder) {
    if (folder == SSNoItem) return true;
    for (; id != SSNoItem; id = items[id].parent) {
        if (id == folder) return true;
    }
    return false;
}

static void prune_coverage(SSScan *scan, uint32_t folder) {
    if (folder == 0) {
        scan->skip_count = 0;
        scan->omitted_skips = 0;
        scan->omitted_permission_denied = false;
        scan->permission_denied = false;
        return;
    }
    size_t kept = 0;
    scan->permission_denied = scan->omitted_permission_denied;
    for (size_t i = 0; i < scan->skip_count; i++) {
        SSSkip skip = scan->skips[i];
        if (in_folder(scan->items, skip.folder, folder)) continue;
        scan->skips[kept++] = skip;
        scan->permission_denied |= skip.reason == SSPermissionDenied;
    }
    scan->skip_count = kept;
}

static void detach_branch(SSItem *items, uint32_t id) {
    SSItem *removed = &items[id];
    uint32_t *link = &items[removed->parent].first_child;
    while (*link != id) link = &items[*link].next_sibling;
    *link = removed->next_sibling;
    for (uint32_t ancestor = removed->parent; ancestor != SSNoItem; ancestor = items[ancestor].parent) {
        items[ancestor].allocated -= removed->allocated;
        items[ancestor].descendants -= 1 + removed->descendants;
    }
    // Keep ancestry for existing view references, but exclude the whole branch
    // from queries and subsequent file operations.
    removed->flags |= detached;
    removed->next_sibling = SSNoItem;
}

static bool lower_priority(const SSItem *items, uint32_t left, uint32_t right) {
    if (items[left].allocated != items[right].allocated) return items[left].allocated < items[right].allocated;
    return left > right;
}

static void sift_down(const SSItem *items, uint32_t *heap, size_t length, size_t index) {
    uint32_t value = heap[index];
    for (size_t child = 2 * index + 1; child < length; child = 2 * index + 1) {
        if (child + 1 < length && lower_priority(items, heap[child + 1], heap[child])) child++;
        if (!lower_priority(items, heap[child], value)) break;
        heap[index] = heap[child];
        index = child;
    }
    heap[index] = value;
}

// A min-heap keeps only the requested page, even for a full scan.
static size_t offer_ranked_item(const SSItem *items, uint32_t *heap, size_t capacity, size_t count, uint32_t id) {
    if (count == capacity) {
        if (count > 0 && lower_priority(items, heap[0], id)) {
            heap[0] = id;
            sift_down(items, heap, count, 0);
        }
        return count;
    }

    size_t index = count;
    while (index > 0 && lower_priority(items, id, heap[(index - 1) / 2])) {
        heap[index] = heap[(index - 1) / 2];
        index = (index - 1) / 2;
    }
    heap[index] = id;
    return count + 1;
}

static void sort_ranked_items(const SSItem *items, uint32_t *heap, size_t count) {
    for (size_t end = count; end > 1; ) {
        uint32_t lowest = heap[0];
        heap[0] = heap[--end];
        heap[end] = lowest;
        sift_down(items, heap, end, 0);
    }
}

static uint32_t next_ranked_item(const SSItem *items, uint32_t folder, uint32_t id, bool recursive) {
    if (recursive && items[id].first_child != SSNoItem) return items[id].first_child;
    // Stop at the requested folder when backtracking through a subtree.
    while (items[id].next_sibling == SSNoItem && items[id].parent != folder) id = items[id].parent;
    return items[id].next_sibling;
}

bool ss_visit_folders(SSScan *scan, uint32_t folder, SSFolderVisitor visitor, void *context, const SSControl *control) {
    if (!atomic_load_explicit(&scan->finished, memory_order_acquire)) return false;
    read_lock(scan);
    bool available = scan->walk_succeeded && is_attached(scan, folder) && scan->items[folder].kind == SSDirectory;
    if (available) {
        size_t visited = 0;
        for (uint32_t id = folder; id != SSNoItem;
             id = id == folder ? scan->items[folder].first_child : next_ranked_item(scan->items, folder, id, true)) {
            if ((visited++ & 1023) == 0 && ss_is_cancelled(control)) {
                available = false;
                break;
            }
            SSItem item = scan->items[id];
            if (item.kind == SSDirectory) visitor(context, id, item.parent, scan->names + item.name_offset,
                                                 item.name_length, item.allocated);
        }
    }
    unlock(scan);
    return available;
}

bool ss_visit_files(SSScan *scan, uint32_t folder, SSFileVisitor visitor, void *context, const SSControl *control) {
    if (!atomic_load_explicit(&scan->finished, memory_order_acquire)) return false;
    read_lock(scan);
    bool available = scan->has_root && is_attached(scan, folder) && scan->items[folder].kind == SSDirectory;
    if (available) {
        size_t visited = 0;
        for (uint32_t id = scan->items[folder].first_child; id != SSNoItem;
             id = next_ranked_item(scan->items, folder, id, true)) {
            if ((visited++ & 1023) == 0 && ss_is_cancelled(control)) {
                available = false;
                break;
            }
            if (scan->items[id].kind == SSFile) visitor(context, id, scan->identities[id].logical_size);
        }
    }
    unlock(scan);
    return available;
}

void ss_file_type_totals(SSScan *scan, uint32_t folder, SSFileTypeTotal output[SSFileCategoryCount],
                         const SSControl *control) {
    memset(output, 0, sizeof(*output) * SSFileCategoryCount);
    read_lock(scan);
    const SSItem *items = scan->items;
    if (is_attached(scan, folder)) {
        size_t visited = 0;
        for (uint32_t id = items[folder].first_child; id != SSNoItem; id = next_ranked_item(items, folder, id, true)) {
            if ((visited++ & 1023) == 0 && ss_is_cancelled(control)) break;
            if (items[id].kind != SSFile) continue;
            SSFileTypeTotal *total = &output[ss_file_category(items[id])];
            total->allocated += items[id].allocated;
            total->count++;
        }
    }
    unlock(scan);
}

static size_t collect_ranked_items(const SSItem *items, uint32_t folder, SSRanking mode,
                                  uint32_t *output, size_t capacity, const SSControl *control) {
    const bool recursive = mode == SSBiggestFiles;
    size_t matches = 0, heap_count = 0, visited = 0;
    for (uint32_t id = items[folder].first_child; id != SSNoItem;
         id = next_ranked_item(items, folder, id, recursive)) {
        if ((visited++ & 1023) == 0 && ss_is_cancelled(control)) break;
        if (mode == SSContents || (mode == SSFolders && items[id].kind == SSDirectory) ||
            (recursive && items[id].kind == SSFile)) {
            matches++;
            heap_count = offer_ranked_item(items, output, capacity, heap_count, id);
        }
    }
    sort_ranked_items(items, output, heap_count);
    return matches;
}

size_t ss_rank(SSScan *scan, uint32_t folder, SSRanking mode,
               uint32_t *output, size_t capacity, const SSControl *control) {
    read_lock(scan);
    size_t matches = is_attached(scan, folder)
        ? collect_ranked_items(scan->items, folder, mode, output, capacity, control)
        : 0;
    unlock(scan);
    return matches;
}

static bool matches_filename(const char *name, const char *query, CFStringRef unicode_query) {
    if (strcasestr(name, query)) return true;
    for (const unsigned char *byte = (const unsigned char *)name; *byte; byte++) {
        if (*byte < 128) continue;
        CFStringRef unicode_name = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
        if (!unicode_name) return false;
        bool matches = CFStringFind(unicode_name, unicode_query,
                                    kCFCompareCaseInsensitive | kCFCompareNonliteral).location != kCFNotFound;
        CFRelease(unicode_name);
        return matches;
    }
    return false;
}

static bool matches_search(SSScan *scan, uint32_t id, const char *query, CFStringRef unicode_query,
                           SSSearchFilters filters) {
    SSItem item = scan->items[id];
    if (filters.kind == SSSearchFiles && item.kind != SSFile) return false;
    if (filters.kind == SSSearchFolders && item.kind != SSDirectory) return false;
    if (filters.category != SSNoFileCategory && ss_file_category(item) != filters.category) return false;
    if (filters.minimum_file_size && (item.kind != SSFile || item.allocated < filters.minimum_file_size)) return false;
    if (filters.filter_by_modification &&
        (item.kind != SSFile || scan->identities[id].modified_seconds >= filters.modified_before)) return false;
    return (!unicode_query || matches_filename(scan->names + item.name_offset, query, unicode_query)) &&
           in_folder(scan->items, item.parent, filters.folder) && is_attached(scan, id);
}

static bool search_batch(SSScan *scan, const char *query, CFStringRef unicode_query, SSSearchFilters filters,
                         SSSearchResult *result, uint32_t *output, size_t capacity) {
    read_lock(scan);
    // Load completion before inspecting the index so a final batch cannot be missed.
    bool finished = atomic_load_explicit(&scan->finished, memory_order_acquire);
    size_t end = (size_t)result->next + 1024;
    if (end > scan->item_count) end = scan->item_count;
    while (result->next < end && result->count < capacity) {
        uint32_t id = result->next++;
        if (matches_search(scan, id, query, unicode_query, filters)) {
            output[result->count++] = id;
        }
    }
    bool caught_up = result->next >= scan->item_count;
    result->complete = finished && caught_up;
    unlock(scan);
    return caught_up;
}

SSSearchResult ss_search(SSScan *scan, const char *query, SSSearchFilters filters, uint32_t start,
                         uint32_t *output, size_t capacity, const SSControl *control) {
    SSSearchResult result = {.next = start > 0 ? start : 1};
    if (!capacity) return result;
    CFStringRef unicode_query = *query ? CFStringCreateWithCString(NULL, query, kCFStringEncodingUTF8) : NULL;
    if (*query && !unicode_query) return result;
    while (result.count < capacity && !ss_is_cancelled(control)) {
        if (search_batch(scan, query, unicode_query, filters, &result, output, capacity)) break;
    }
    if (unicode_query) CFRelease(unicode_query);
    return result;
}

static bool match_precedes(SSSortedMatch a, SSSortedMatch b) {
    if (a.priority != b.priority) return a.priority > b.priority;
    return a.id < b.id;
}

// Keep the least useful match at the root so every later match can compete for
// the same prefix. Sort keys are copied while holding a short index read lock.
static void sift_matches(SSSortedMatch *heap, size_t count) {
    SSSortedMatch value = heap[0];
    size_t index = 0;
    for (size_t child = 1; child < count; child = 2 * index + 1) {
        if (child + 1 < count && match_precedes(heap[child], heap[child + 1])) child++;
        if (!match_precedes(value, heap[child])) break;
        heap[index] = heap[child];
        index = child;
    }
    heap[index] = value;
}

static void offer_match(SSSortedMatch *heap, size_t capacity, size_t *count, SSSortedMatch match) {
    if (*count == capacity) {
        if (match_precedes(match, heap[0])) {
            heap[0] = match;
            sift_matches(heap, *count);
        }
        return;
    }
    size_t index = (*count)++;
    while (index > 0 && match_precedes(heap[(index - 1) / 2], match)) {
        heap[index] = heap[(index - 1) / 2];
        index = (index - 1) / 2;
    }
    heap[index] = match;
}

SSSortedSearchResult ss_search_sorted(SSScan *scan, const char *query, SSSearchFilters filters, SSSearchOrder order,
                                      SSSortedMatch *output, size_t capacity, const SSControl *control) {
    SSSortedSearchResult result = {0};
    if (!capacity || ss_is_cancelled(control)) return result;
    CFStringRef unicode_query = *query ? CFStringCreateWithCString(NULL, query, kCFStringEncodingUTF8) : NULL;
    if (*query && !unicode_query) return result;
    read_lock(scan);
    result.complete = atomic_load_explicit(&scan->finished, memory_order_acquire);
    size_t item_count = scan->item_count;
    unlock(scan);

    const bool modification = order == SSAscendingModified || order == SSDescendingModified;
    const bool ascending = order == SSAscendingModified || order == SSAscendingSize;
    for (size_t start = 1; start < item_count && !ss_is_cancelled(control); start += 1024) {
        size_t end = start + 1024 < item_count ? start + 1024 : item_count;
        read_lock(scan);
        for (uint32_t id = (uint32_t)start; id < end; id++) {
            if (!matches_search(scan, id, query, unicode_query, filters)) continue;
            // Flip the sign bit so pre-1970 dates sort before later dates.
            uint64_t key = modification
                ? (uint64_t)scan->identities[id].modified_seconds ^ (UINT64_C(1) << 63)
                : scan->items[id].allocated;
            offer_match(output, capacity, &result.count, (SSSortedMatch){ascending ? ~key : key, id});
        }
        unlock(scan);
    }
    if (unicode_query) CFRelease(unicode_query);
    if (ss_is_cancelled(control)) return (SSSortedSearchResult){0};
    for (size_t end = result.count; end > 1; ) {
        SSSortedMatch lowest = output[0];
        output[0] = output[--end];
        output[end] = lowest;
        sift_matches(output, end);
    }
    return result;
}

static bool same_file(SSFileIdentity a, SSFileIdentity b) {
    return a.device == b.device && a.inode == b.inode && a.birth_seconds == b.birth_seconds &&
           a.birth_nanoseconds == b.birth_nanoseconds;
}

static size_t name_slot(SSScan *scan, const uint32_t *table, size_t capacity, uint32_t parent,
                        const char *name, SSItem item) {
    uint64_t hash = parent;
    for (size_t i = 0; i < item.name_length; i++) hash = (hash ^ (unsigned char)name[i]) * UINT64_C(1099511628211);
    size_t slot = hash & (capacity - 1);
    while (table[slot]) {
        SSItem old = scan->items[table[slot]];
        if (old.parent == parent && old.name_length == item.name_length &&
            memcmp(scan->names + old.name_offset, name, item.name_length) == 0) break;
        slot = (slot + 1) & (capacity - 1);
    }
    return slot;
}

typedef struct {
    SSFileIdentity identity;
    uint64_t before, refreshed;
    uint32_t owner;
    bool has_refreshed;
} LinkUpdate;

static int compare_links(const void *left, const void *right) {
    SSFileIdentity a = ((const LinkUpdate *)left)->identity, b = ((const LinkUpdate *)right)->identity;
#define COMPARE(field) if (a.field != b.field) return a.field < b.field ? -1 : 1
    COMPARE(device);
    COMPARE(inode);
    COMPARE(birth_seconds);
    COMPARE(birth_nanoseconds);
#undef COMPARE
    return 0;
}

static LinkUpdate *find_link(LinkUpdate *links, size_t count, SSFileIdentity identity) {
    if (!count) return NULL;
    LinkUpdate key = {.identity = identity};
    return bsearch(&key, links, count, sizeof(*links), compare_links);
}

static bool is_linked(SSItem item) {
    return item.kind == SSFile && (item.flags & has_hard_links);
}

static int prepare_link_updates(SSScan *scan, uint32_t folder, const SSScan *source,
                                LinkUpdate **updates, size_t *count) {
    const uint8_t source_flags = source ? source->items[0].flags : 0;
    if (!((scan->items[folder].flags | source_flags) & has_hard_links)) return 0;
    size_t source_count = source ? source->item_count : 0;
    size_t capacity = 0;
    for (uint32_t id = folder; id != SSNoItem;
         id = id == folder ? scan->items[folder].first_child : next_ranked_item(scan->items, folder, id, true)) {
        capacity += is_linked(scan->items[id]);
    }
    for (size_t id = 1; id < source_count; id++) capacity += is_linked(source->items[id]);
    if (!capacity) return 0;
    LinkUpdate *links = calloc(capacity, sizeof(*links));
    if (!links) return ENOMEM;
    size_t length = 0;
    for (uint32_t id = folder; id != SSNoItem;
         id = id == folder ? scan->items[folder].first_child : next_ranked_item(scan->items, folder, id, true)) {
        if (is_linked(scan->items[id])) links[length++].identity = scan->identities[id];
    }
    for (size_t id = 1; id < source_count; id++) {
        if (is_linked(source->items[id])) links[length++].identity = source->identities[id];
    }
    qsort(links, length, sizeof(*links), compare_links);
    size_t unique = 0;
    for (size_t i = 0; i < length; i++) {
        if (!unique || compare_links(&links[i], &links[unique - 1])) links[unique++] = links[i];
    }
    // A previously indexed alias might carry the allocation outside the refreshed
    // subtree, or might have been a single-link file at the time of the old scan.
    for (size_t id = 1; id < scan->item_count; id++) {
        if (scan->items[id].kind != SSFile || (!source && !is_linked(scan->items[id]))) continue;
        LinkUpdate *update = find_link(links, unique, scan->identities[id]);
        if (update && is_attached(scan, (uint32_t)id) && scan->items[id].allocated > update->before) {
            update->before = scan->items[id].allocated;
        }
    }
    for (size_t id = 1; id < source_count; id++) {
        if (source->items[id].kind != SSFile) continue;
        LinkUpdate *update = find_link(links, unique, source->identities[id]);
        if (update) {
            update->has_refreshed = true;
            if (source->items[id].allocated > update->refreshed) update->refreshed = source->items[id].allocated;
        }
    }
    *updates = links;
    *count = unique;
    return 0;
}

static size_t path_depth(const SSItem *items, uint32_t id) {
    size_t depth = 0;
    for (; id != 0; id = items[id].parent) depth++;
    return depth;
}

// Compare the raw names at the first differing component. File paths cannot
// be ancestors of one another, so both IDs reach siblings before the root.
static bool path_precedes(const SSScan *scan, uint32_t left, uint32_t right) {
    const SSItem *items = scan->items;
    size_t left_depth = path_depth(items, left), right_depth = path_depth(items, right);
    for (; left_depth > right_depth; left_depth--) left = items[left].parent;
    for (; right_depth > left_depth; right_depth--) right = items[right].parent;
    while (items[left].parent != items[right].parent) {
        left = items[left].parent;
        right = items[right].parent;
    }
    return strcmp(scan->names + items[left].name_offset, scan->names + items[right].name_offset) < 0;
}

static void apply_link_updates(SSScan *scan, LinkUpdate *links, size_t count, bool include_new_aliases) {
    if (!count) return;
    for (uint32_t id = 1; id < scan->item_count; id++) {
        SSItem item = scan->items[id];
        if (item.kind != SSFile || (!include_new_aliases && !is_linked(item))) continue;
        LinkUpdate *update = find_link(links, count, scan->identities[id]);
        if (!update || !is_attached(scan, id)) continue;
        if (!update->owner || path_precedes(scan, id, update->owner)) update->owner = id;
    }
    for (uint32_t id = 1; id < scan->item_count; id++) {
        SSItem *item = &scan->items[id];
        if (item->kind != SSFile || (!include_new_aliases && !is_linked(*item))) continue;
        LinkUpdate *update = find_link(links, count, scan->identities[id]);
        if (!update || !is_attached(scan, id)) continue;
        uint64_t allocated = id == update->owner ? (update->has_refreshed ? update->refreshed : update->before) : 0;
        if (allocated == item->allocated && is_linked(*item)) continue;
        for (uint32_t ancestor = item->parent; ancestor != SSNoItem; ancestor = scan->items[ancestor].parent) {
            scan->items[ancestor].allocated -= item->allocated;
            scan->items[ancestor].allocated += allocated;
            scan->items[ancestor].flags |= has_hard_links;
        }
        item->flags |= has_hard_links;
        item->allocated = allocated;
    }
}

bool ss_forget_removed_item(SSScan *scan, uint32_t id) {
    if (id == 0 || !atomic_load_explicit(&scan->finished, memory_order_acquire)) return false;
    LinkUpdate *links = NULL;
    size_t count = 0;
    bool complete = false;
    write_lock(scan);
    if (is_attached(scan, id)) {
        bool has_links = scan->items[id].flags & has_hard_links;
        int error = prepare_link_updates(scan, id, NULL, &links, &count);
        detach_branch(scan->items, id);
        if (!error) apply_link_updates(scan, links, count, false);
        complete = !has_links;
        if (scan->items[id].kind == SSDirectory) {
            prune_coverage(scan, id);
            // Any omitted detail might have belonged to the removed subtree.
            complete = complete && scan->omitted_skips == 0;
        }
    }
    unlock(scan);
    free(links);
    return complete;
}

int ss_index_finalize_hard_links(SSScan *scan, const SSControl *control) {
    LinkUpdate *links = NULL;
    size_t count = 0;
    write_lock(scan);
    int error = ss_is_cancelled(control) ? ECANCELED : prepare_link_updates(scan, 0, NULL, &links, &count);
    if (!error && ss_is_cancelled(control)) error = ECANCELED;
    if (!error) apply_link_updates(scan, links, count, false);
    unlock(scan);
    free(links);
    return error;
}

static void replace_coverage(SSScan *scan, uint32_t folder, SSScan *source, const uint32_t *mapping) {
    prune_coverage(scan, folder);
    scan->omitted_skips += source->omitted_skips;
    scan->omitted_permission_denied |= source->omitted_permission_denied;
    scan->permission_denied |= source->omitted_permission_denied;
    for (size_t i = 0; i < source->skip_count; i++) {
        SSSkip skip = source->skips[i];
        skip.folder = mapping[skip.folder];
        append_skip(scan, skip);
    }
}

int ss_replace_folder(SSScan *scan, uint32_t folder, SSScan *source, const SSControl *control) {
    if (scan == source || !atomic_load_explicit(&source->finished, memory_order_acquire) ||
        !atomic_load_explicit(&scan->finished, memory_order_acquire)) return EINVAL;
    int error = 0;
    uint32_t *old_names = NULL, *mapping = NULL;
    LinkUpdate *link_updates = NULL;
    size_t link_count = 0;
    write_lock(scan);
    if (!is_attached(scan, folder) || scan->items[folder].kind != SSDirectory) {
        error = ENOENT;
        goto done;
    }
    if (!source->has_root || !source->walk_succeeded) { error = EINVAL; goto done; }
    if (folder != 0) {
        const struct stat *root = &source->root_attributes;
        SSFileIdentity identity = {.device = root->st_dev, .inode = root->st_ino,
                                   .birth_seconds = root->st_birthtimespec.tv_sec,
                                   .birth_nanoseconds = (int32_t)root->st_birthtimespec.tv_nsec};
        if (!same_file(scan->identities[folder], identity)) { error = ESTALE; goto done; }
    }
    const SSItem previous = scan->items[folder];
    size_t capacity = 1;
    while (capacity <= (size_t)previous.descendants * 2) capacity *= 2;
    old_names = calloc(capacity, sizeof(*old_names));
    mapping = malloc(source->item_count * sizeof(*mapping));
    if (!old_names || !mapping) { error = ENOMEM; goto done; }
    for (uint32_t id = previous.first_child; id != SSNoItem;
         id = next_ranked_item(scan->items, folder, id, true)) {
        SSItem item = scan->items[id];
        old_names[name_slot(scan, old_names, capacity, item.parent, scan->names + item.name_offset, item)] = id;
    }

    mapping[0] = folder;
    size_t items_needed = scan->item_count, names_needed = scan->name_count;
    for (size_t id = 1; id < source->item_count; id++) {
        SSItem item = source->items[id];
        uint32_t parent = mapping[item.parent];
        uint32_t old = old_names[name_slot(scan, old_names, capacity, parent, source->names + item.name_offset, item)];
        if (old && scan->items[old].kind == item.kind && same_file(scan->identities[old], source->identities[id])) {
            mapping[id] = old;
        } else {
            names_needed += item.name_length + 1;
            if (items_needed >= SSNoItem || names_needed > UINT32_MAX) { error = EOVERFLOW; goto done; }
            mapping[id] = (uint32_t)items_needed++;
        }
    }

    error = prepare_link_updates(scan, folder, source, &link_updates, &link_count);
    if (!error) error = reserve_entry_storage(scan, items_needed, names_needed);
    if (!error && ss_is_cancelled(control)) error = ECANCELED;
    if (error) goto done;

    // All fallible index allocations are complete. Publish the updated subtree,
    // ancestor counters and hard-link allocations together under the write lock.
    replace_coverage(scan, folder, source, mapping);
    for (uint32_t id = previous.first_child; id != SSNoItem;
         id = next_ranked_item(scan->items, folder, id, true)) scan->items[id].flags |= detached;
    for (size_t id = 0; id < source->item_count; id++) {
        uint32_t destination = mapping[id];
        SSItem item = source->items[id];
        if (destination >= scan->item_count) {
            memcpy(scan->names + scan->name_count, source->names + item.name_offset, item.name_length + 1);
            item.name_offset = (uint32_t)scan->name_count;
            scan->name_count += item.name_length + 1;
        } else {
            item.name_offset = scan->items[destination].name_offset;
        }
        item.parent = id ? mapping[item.parent] : previous.parent;
        item.next_sibling = id ? (item.next_sibling == SSNoItem ? SSNoItem : mapping[item.next_sibling]) : previous.next_sibling;
        if (item.first_child != SSNoItem) item.first_child = mapping[item.first_child];
        item.name_length = id ? item.name_length : previous.name_length;
        scan->items[destination] = item;
        if (id) scan->identities[destination] = source->identities[id];
    }
    scan->item_count = items_needed;
    scan->identities[folder].modified_seconds = source->root_attributes.st_mtimespec.tv_sec;
    const SSItem current = scan->items[folder];
    for (uint32_t id = previous.parent; id != SSNoItem; id = scan->items[id].parent) {
        scan->items[id].allocated -= previous.allocated;
        scan->items[id].allocated += current.allocated;
        scan->items[id].descendants -= previous.descendants;
        scan->items[id].descendants += current.descendants;
        scan->items[id].flags |= current.flags & has_hard_links;
    }
    apply_link_updates(scan, link_updates, link_count, true);
    if (folder == 0) scan->walk_succeeded = true;
done:
    free(old_names);
    free(mapping);
    free(link_updates);
    unlock(scan);
    return error;
}
