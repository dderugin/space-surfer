import AppKit
import Sparkle
import SwiftUI

// Use the property wrapper on toolchains that also declare a State macro.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct SpaceSurfApp: App {
    private let updates = AppUpdates()

    var body: some Scene {
        Window("Space Surfer", id: "main") {
            ScanWindow()
                .frame(minWidth: 680, minHeight: 480)
        }
        .commands {
            AboutCommands()
            if let controller = updates.controller {
                CommandGroup(after: .appInfo) {
                    Button("Check for Updates…") { controller.checkForUpdates(nil) }
                        .disabled(!updates.canCheck)
                }
            }
            ScanFolderCommands()
            FilenameSearchCommands()
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(width: 1000, height: 640)

        Settings {
            if let controller = updates.controller {
                UpdateSettings(updater: controller.updater)
            } else {
                Text("Update settings are available in the Space Surfer app bundle.").padding(20)
            }
        }
    }
}

private struct ScanFolderCommands: Commands {
    @FocusedValue(\.chooseScanFolder) private var chooseFolder

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Scan Folder…") { chooseFolder?() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(chooseFolder == nil)
        }
    }
}

private struct AboutCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Space Surfer", action: showAbout)
        }
    }

    private func showAbout() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSMutableAttributedString(
            string: "A disk space analyzer for macOS.\nLicensed under the MIT License.\n\n",
            attributes: [.paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor]
        )
        credits.append(NSAttributedString(string: "View Space Surfer on GitHub", attributes: [
            .paragraphStyle: paragraph,
            .link: "https://github.com/dderugin/space-surfer",
        ]))
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}

private struct FilenameSearchCommands: Commands {
    @FocusedValue(\.focusFilenameSearch) private var focusSearch

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("Find Files…") { focusSearch?() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(focusSearch == nil)
        }
    }
}

extension FocusedValues {
    var chooseScanFolder: (() -> Void)? {
        get { self[ChooseScanFolderKey.self] }
        set { self[ChooseScanFolderKey.self] = newValue }
    }

    var focusFilenameSearch: (() -> Void)? {
        get { self[FocusFilenameSearchKey.self] }
        set { self[FocusFilenameSearchKey.self] = newValue }
    }
}

private struct ChooseScanFolderKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct FocusFilenameSearchKey: FocusedValueKey {
    typealias Value = () -> Void
}
