import Combine
import Sparkle
import SwiftUI

@MainActor
@Observable
final class AppUpdates {
    let controller: SPUStandardUpdaterController?
    private(set) var canCheck = false
    @ObservationIgnored private var observation: AnyCancellable?

    init() {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        observation = controller.updater.publisher(for: \.canCheckForUpdates).sink { [weak self] canCheck in
            self?.canCheck = canCheck
        }
    }
}

struct UpdateSettings: View {
    let updater: SPUUpdater
    @ViewState private var checksAutomatically = false
    @ViewState private var installsAutomatically = false

    var body: some View {
        Form {
            Toggle("Check for updates automatically", isOn: Binding(
                get: { checksAutomatically }, set: { updater.automaticallyChecksForUpdates = $0 }
            ))
            Toggle("Install updates automatically", isOn: Binding(
                get: { installsAutomatically }, set: { updater.automaticallyDownloadsUpdates = $0 }
            ))
            .disabled(!checksAutomatically)
        }
        .padding(20)
        .frame(minWidth: 320)
        .onReceive(updater.publisher(for: \.automaticallyChecksForUpdates)) { checksAutomatically = $0 }
        .onReceive(updater.publisher(for: \.automaticallyDownloadsUpdates)) { installsAutomatically = $0 }
    }
}
