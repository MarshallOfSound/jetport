import Sparkle
import SwiftUI

/// App updates, through Sparkle.
///
/// An update is accepted only if it is signed with the key whose public half is `SUPublicEDKey` in
/// Info.plist, and macOS additionally requires it to carry the same Developer ID as this copy.
/// A build without that key (a local development build) has updates switched off entirely.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    @Published private(set) var canCheck = false
    private let controller: SPUStandardUpdaterController?

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let configured = !((info["SUPublicEDKey"] as? String) ?? "").isEmpty && info["SUFeedURL"] != nil
        guard configured else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    }

    var isAvailable: Bool { controller != nil }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

/// The "Check for Updates…" item in the app menu.
struct CheckForUpdatesCommand: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if updater.isAvailable {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheck)
        }
    }
}
