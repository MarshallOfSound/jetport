import SwiftUI

#if canImport(Squirrel)
import ReactiveObjC
import Squirrel
#endif

/// App updates, through Squirrel.Mac.
///
/// Squirrel accepts an update only if it carries the same code-signing identity as the running
/// copy, so the Developer ID signature is the single thing that makes an update trustworthy.
///
/// Updates are on only in release builds: those are built with Squirrel and have a feed URL in
/// Info.plist (`JetportUpdateFeedURL`). A local development build has neither and never updates.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum Status: Equatable {
        case idle
        case checking
        case downloading
        case ready(version: String)
    }

    @Published private(set) var status: Status = .idle

    #if canImport(Squirrel)
    private let squirrel: SQRLUpdater?

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let feed = (info["JetportUpdateFeedURL"] as? String).flatMap(URL.init(string:)),
              let version = info["CFBundleShortVersionString"] as? String,
              // Passing a version selects the static-feed mode: the feed names the current release and
              // Squirrel compares it to `version` itself, so no update server is needed.
              let squirrel = SQRLUpdater(update: URLRequest(url: feed), forVersion: version)
        else {
            squirrel = nil
            return
        }
        self.squirrel = squirrel

        // Fires once an update has been downloaded and verified. It is installed when the app quits.
        squirrel.updates.subscribeNext { [weak self] value in
            let name = (value as? SQRLDownloadedUpdate)?.update.releaseName
            Task { @MainActor in self?.status = .ready(version: name ?? "") }
        }
        check(userInitiated: false)
        _ = squirrel.startAutomaticChecks(withInterval: 4 * 60 * 60)
    }

    var isAvailable: Bool { squirrel != nil }

    func check(userInitiated: Bool) {
        guard let squirrel else { return }
        if case .ready = status {
            if userInitiated { offerRestart() }
            return
        }
        guard status == .idle else { return }
        status = .checking
        squirrel.checkForUpdatesCommand.execute(nil).subscribeError({ [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.status = .idle
                if userInitiated { self.show("Couldn’t check for updates", error?.localizedDescription ?? "Try again later.") }
            }
        }, completed: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if case .ready = self.status {
                    if userInitiated { self.offerRestart() }
                } else if squirrel.state == SQRLUpdaterStateAwaitingRelaunch {
                    self.status = .ready(version: "")
                    if userInitiated { self.offerRestart() }
                } else {
                    self.status = .idle
                    if userInitiated { self.show("Jetport is up to date", "You have the latest version.") }
                }
            }
        })
    }

    func restartToUpdate() {
        squirrel?.relaunchToInstallUpdate().subscribeError { [weak self] error in
            Task { @MainActor in self?.show("Couldn’t install the update", error?.localizedDescription ?? "Try again later.") }
        }
    }

    private func offerRestart() {
        let alert = NSAlert()
        alert.messageText = "An update is ready"
        alert.informativeText = "Restart Jetport to finish installing it. Otherwise it will be installed the next time you quit."
        alert.addButton(withTitle: "Restart Now")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { restartToUpdate() }
    }
    #else
    private init() {}
    var isAvailable: Bool { false }
    func check(userInitiated: Bool) {}
    func restartToUpdate() {}
    #endif

    private func show(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}

/// The update item in the app menu. Absent from builds that cannot update.
struct UpdateCommand: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if updater.isAvailable {
            switch updater.status {
            case .ready:
                Button("Restart to Update") { updater.restartToUpdate() }
            case .checking, .downloading:
                Button("Checking for Updates…") {}.disabled(true)
            case .idle:
                Button("Check for Updates…") { updater.check(userInitiated: true) }
            }
        }
    }
}
