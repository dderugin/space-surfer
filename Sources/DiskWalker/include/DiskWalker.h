#ifndef DiskWalker_h
#define DiskWalker_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/stat.h>

typedef struct SSScan SSScan;
typedef struct SSControl SSControl;

typedef enum : uint8_t {
    SSFile,
    SSDirectory,
    SSSymbolicLink,
    SSOther,
} SSKind;

typedef enum : uint8_t {
    SSContents,
    SSFolders,
    SSBiggestFiles,
} SSRanking;

typedef struct {
    uint64_t allocated;
    uint32_t parent;
    uint32_t first_child;
    uint32_t next_sibling;
    uint32_t name_offset;
    uint32_t descendants;
    uint16_t name_length;
    SSKind kind;
    uint8_t flags;
} SSItem;

typedef enum : uint8_t {
    SSNoFileCategory,
    SSImageFile,
    SSVideoFile,
    SSAudioFile,
    SSDocumentFile,
    SSArchiveFile,
    SSCodeFile,
    SSOtherFile,
    SSFileCategoryCount,
} SSFileCategory;

typedef struct {
    uint64_t allocated;
    uint32_t count;
} SSFileTypeTotal;

static const uint32_t SSNoItem = UINT32_MAX;

typedef struct {
    uint64_t visited;
    uint64_t skipped;
} SSProgress;

typedef enum : uint8_t {
    SSPermissionDenied,
    SSRequiresDownload,
    SSOtherVolume,
    SSAlreadyIncluded,
    SSItemUnavailable,
    SSReadError,
} SSSkipReason;

typedef struct {
    uint32_t folder;
    SSSkipReason reason;
    bool partial;
} SSSkip;

enum { SSSkipDetailLimit = 16384 };
typedef struct {
    size_t count;
    uint64_t omitted;
    bool permission_denied;
} SSSkipReport;

SSControl *ss_control_create(void);
void ss_control_destroy(SSControl *control);
void ss_cancel(SSControl *control);
bool ss_is_cancelled(const SSControl *control);
SSProgress ss_progress(const SSControl *control);

// A scan supports concurrent reads during a single traversal. Item IDs remain
// valid for the scan's lifetime, including IDs held by a view during removal.
SSScan *ss_scan_create(int *error);
enum { SSDefaultWorkerCount = 4, SSMaxWorkerCount = 4 };
int ss_scan_walk(SSScan *scan, const char *path, SSControl *control, bool use_bulk);
// One worker runs the serial traversal. Larger counts are capped at SSMaxWorkerCount.
int ss_scan_walk_with_workers(SSScan *scan, const char *path, SSControl *control,
                              bool use_bulk, unsigned int worker_count);
// Scan an already verified directory using the original scan's volume boundaries.
int ss_scan_walk_folder(SSScan *scan, SSScan *original, int fd, SSControl *control);
int ss_replace_folder(SSScan *scan, uint32_t folder, SSScan *replacement, const SSControl *control);
void ss_scan_destroy(SSScan *scan);
SSItem ss_item(SSScan *scan, uint32_t id);
bool ss_item_modified(SSScan *scan, uint32_t id, int64_t *seconds);
SSSkipReport ss_copy_skips(SSScan *scan, SSSkip *output, size_t capacity);
// Visits a folder and its descendant folders, parent before child. The
// callback must copy names it keeps and must not call back into the scan.
typedef void (*SSFolderVisitor)(void *context, uint32_t id, uint32_t parent, const char *name,
                                size_t name_length, uint64_t allocated);
bool ss_visit_folders(SSScan *scan, uint32_t folder, SSFolderVisitor visitor, void *context, const SSControl *control);
// Visits regular files under an indexed folder after the walk ends, including stopped walks.
// The callback must not call back into the scan.
typedef void (*SSFileVisitor)(void *context, uint32_t id, uint64_t logical_size);
bool ss_visit_files(SSScan *scan, uint32_t folder, SSFileVisitor visitor, void *context, const SSControl *control);
SSFileCategory ss_file_category(SSItem item);
// Writes one total per category for regular files under the folder.
void ss_file_type_totals(SSScan *scan, uint32_t folder, SSFileTypeTotal output[SSFileCategoryCount],
                         const SSControl *control);
size_t ss_copy_name(SSScan *scan, uint32_t id, char *output, size_t capacity);
// Returns the required number of IDs and writes the root-to-item path if it fits.
size_t ss_copy_trail(SSScan *scan, uint32_t id, uint32_t *output, size_t capacity);
bool ss_item_is_attached(SSScan *scan, uint32_t id);
uint32_t ss_directory_child(SSScan *scan, uint32_t parent, const char *name);
bool ss_item_matches(SSScan *scan, uint32_t id, const struct stat *attributes);
bool ss_scan_root_matches(SSScan *scan, int fd);
bool ss_forget_removed_item(SSScan *scan, uint32_t id);

// Returns the full match count and writes up to capacity IDs, largest first.
size_t ss_rank(SSScan *scan, uint32_t folder, SSRanking mode,
               uint32_t *output, size_t capacity, const SSControl *control);

typedef struct {
    size_t count;
    uint32_t next;
    bool complete;
} SSSearchResult;

typedef enum : uint8_t {
    SSAnySearchKind,
    SSSearchFiles,
    SSSearchFolders,
} SSSearchKind;

typedef struct {
    uint32_t folder; // SSNoItem searches the entire scan.
    SSSearchKind kind;
    SSFileCategory category; // SSNoFileCategory matches all categories.
    uint64_t minimum_file_size; // Allocated bytes. A positive minimum matches only files.
    bool filter_by_modification;
    int64_t modified_before; // Unix seconds. Only regular files older than this cutoff match.
} SSSearchFilters;

// Find case-insensitive filename substrings in discovery order. An empty query
// matches any name. Resume at next
// to search later discoveries, or to continue after filling the output page.
SSSearchResult ss_search(SSScan *scan, const char *query, SSSearchFilters filters, uint32_t start,
                         uint32_t *output, size_t capacity, const SSControl *control);

typedef enum : uint8_t {
    SSAscendingSize,
    SSDescendingSize,
    SSAscendingModified,
    SSDescendingModified,
} SSSearchOrder;

typedef struct {
    uint64_t priority;
    uint32_t id;
} SSSortedMatch;

typedef struct {
    size_t count;
    bool complete;
} SSSortedSearchResult;

// Searches all items indexed at the start of the request. The output buffer
// holds only the requested prefix of matches, in the selected order.
SSSortedSearchResult ss_search_sorted(SSScan *scan, const char *query, SSSearchFilters filters, SSSearchOrder order,
                                      SSSortedMatch *output, size_t capacity, const SSControl *control);

#endif
