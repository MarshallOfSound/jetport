import AppKit
import SwiftUI
import WebRTC

/// JetKVM Cloud (api.jetkvm.com): Google sign-in, the account's device list, and relay credentials.
/// The cloud identifies you with a session cookie, which lives in the shared cookie store.
final class CloudAccount: ObservableObject {
    static let api = URL(string: "https://api.jetkvm.com")!
    static let app = URL(string: "https://app.jetkvm.com")!

    enum State: Equatable {
        case unknown
        case signedOut
        case signedIn(email: String?)
    }

    @Published private(set) var state: State = .unknown
    @Published private(set) var devices: [Device] = []
    @Published private(set) var refreshing = false
    @Published var showingSignIn = false {
        didSet { if showingSignIn, !oldValue { beginSignIn() } else if !showingSignIn { signInAttempt += 1 } }
    }

    enum SignInStage: Equatable {
        case starting
        case waiting(browser: String, automated: Bool)
        case finishing
        case failed(String)
    }
    @Published private(set) var signInStage: SignInStage = .starting
    private var signInAttempt = 0

    private let http: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.httpCookieStorage = Vault.cookies
        return URLSession(configuration: cfg)
    }()
    private var timer: Timer?

    var isSignedIn: Bool { if case .signedIn = state { return true } else { return false } }

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            if self?.isSignedIn == true { self?.refresh() }
        }
    }

    func refresh() {
        guard !refreshing else { return }
        // Without a session cookie there is nothing to ask the cloud about.
        guard Vault.cookies.cookies(for: Self.api)?.contains(where: { $0.name == "session" }) == true else {
            state = .signedOut
            devices = []
            return
        }
        refreshing = true
        Task { @MainActor in
            defer { refreshing = false }
            do {
                let (meData, meResp) = try await http.data(from: Self.api.appendingPathComponent("me"))
                guard (meResp as? HTTPURLResponse)?.statusCode == 200 else {
                    Vault.save()
        withAnimation { state = .signedOut; devices = [] }
                    return
                }
                let email = (try? JSONSerialization.jsonObject(with: meData) as? [String: Any])?["email"] as? String
                let (data, resp) = try await http.data(from: Self.api.appendingPathComponent("devices"))
                var list: [Device] = []
                if (resp as? HTTPURLResponse)?.statusCode == 200,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let items = obj["devices"] as? [[String: Any]] {
                    list = items.compactMap { item in
                        guard let id = item["id"] as? String else { return nil }
                        let name = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "JetKVM \(id.prefix(6))"
                        return Device(id: "cloud:" + id, name: name, host: "JetKVM Cloud", version: item["version"] as? String,
                                      cloudID: id, cloudOnline: item["online"] as? Bool ?? false)
                    }
                }
                withAnimation(.spring(duration: 0.4)) {
                    state = .signedIn(email: email)
                    devices = list.sorted { ($0.cloudOnline == true ? 0 : 1, $0.name) < ($1.cloudOnline == true ? 0 : 1, $1.name) }
                }
            } catch {
                // Offline or the cloud is unreachable: keep whatever we knew.
                if state == .unknown { state = .signedOut }
            }
        }
    }

    // MARK: Sign-in through the user's browser
    //
    // The cloud's OIDC flow keeps its CSRF token and PKCE verifier in the session cookie of whoever
    // starts it, and Google always redirects to https://api.jetkvm.com/oidc/callback. So Jetport starts
    // the flow (it owns the session), the browser only does the Google part, and Jetport finishes the
    // exchange with the code from the callback address. The browser's own attempt to finish fails
    // harmlessly before the code is used, because it has no matching session.

    private static let callbackPrefix = "https://api.jetkvm.com/oidc/callback"

    func beginSignIn() {
        signInAttempt += 1
        let attempt = signInAttempt
        signInStage = .starting
        Task { @MainActor in
            do {
                var req = URLRequest(url: Self.api.appendingPathComponent("oidc/google"))
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: ["returnTo": Self.app.appendingPathComponent("devices").absoluteString])
                let (_, resp) = try await http.data(for: req, delegate: NoRedirect())
                guard attempt == signInAttempt else { return }
                guard let http = resp as? HTTPURLResponse, (300..<400).contains(http.statusCode),
                      let location = http.value(forHTTPHeaderField: "Location"), let url = URL(string: location),
                      url.host == "accounts.google.com" else {
                    signInStage = .failed("JetKVM Cloud didn't start the sign-in.")
                    return
                }
                let browser = BrowserTabs.defaultBrowser(for: url)
                NSWorkspace.shared.open(url)
                signInStage = .waiting(browser: browser.name, automated: browser.script != nil)
                guard let script = browser.script else { return }
                // Watch the browser for the callback tab (asks for Automation permission the first time).
                for _ in 0..<180 {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    guard attempt == signInAttempt else { return }
                    switch await BrowserTabs.findCallback(script: script) {
                    case .found(let callback): completeSignIn(callbackURL: callback); return
                    case .denied: signInStage = .waiting(browser: browser.name, automated: false); return
                    case .notYet: continue
                    }
                }
                signInStage = .failed("Timed out waiting for the sign-in to finish.")
            } catch {
                guard attempt == signInAttempt else { return }
                signInStage = .failed(error.localizedDescription)
            }
        }
    }

    /// Finishes the sign-in with the address the browser ended up on (…/oidc/callback?code=…&state=…).
    func completeSignIn(callbackURL text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(Self.callbackPrefix), let source = URLComponents(string: trimmed),
              source.queryItems?.contains(where: { $0.name == "code" }) == true else {
            signInStage = .failed("That isn't the sign-in address. It starts with \(Self.callbackPrefix)")
            return
        }
        signInAttempt += 1
        let attempt = signInAttempt
        signInStage = .finishing
        Task { @MainActor in
            var target = URLComponents(url: Self.api.appendingPathComponent("oidc/callback_o"), resolvingAgainstBaseURL: false)!
            target.percentEncodedQuery = source.percentEncodedQuery
            let result = try? await http.data(for: URLRequest(url: target.url!), delegate: NoRedirect())
            guard attempt == signInAttempt else { return }
            let code = (result?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if (300..<400).contains(code) {
                Vault.save()
                NSApp.activate(ignoringOtherApps: true)
                showingSignIn = false
                refresh()
            } else if let data = result?.0, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let message = obj["message"] as? String {
                signInStage = .failed("JetKVM Cloud said: \(message)")
            } else {
                signInStage = .failed("JetKVM Cloud didn't accept the sign-in. Try again.")
            }
        }
    }

    func signOut() {
        var req = URLRequest(url: Self.api.appendingPathComponent("logout"))
        req.httpMethod = "POST"
        http.dataTask(with: req).resume()
        for cookie in Vault.cookies.cookies(for: Self.api) ?? [] { Vault.cookies.deleteCookie(cookie) }
        Vault.save()
        withAnimation { state = .signedOut; devices = [] }
    }

    // MARK: Used by sessions

    static func isSignedIn(using session: URLSession) async -> Bool {
        guard let (_, resp) = try? await session.data(from: api.appendingPathComponent("me")) else { return true }
        return (resp as? HTTPURLResponse)?.statusCode != 401
    }

    /// STUN/TURN servers for a cloud session. Returns nil when the cloud says we are signed out.
    static func iceServers(using session: URLSession) async -> [RTCIceServer]? {
        let fallback = [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478", "stun:stun.l.google.com:19302"])]
        var req = URLRequest(url: api.appendingPathComponent("webrtc/ice_config"))
        req.httpMethod = "POST"
        guard let (data, resp) = try? await session.data(for: req) else { return fallback }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { return nil }
        guard code == 200, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ice = obj["iceServers"] as? [String: Any] else { return fallback }
        let urls = (ice["urls"] as? [String]) ?? (ice["urls"] as? String).map { [$0] } ?? []
        guard !urls.isEmpty else { return fallback }
        return [RTCIceServer(urlStrings: urls, username: ice["username"] as? String, credential: ice["credential"] as? String)]
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Finds the sign-in callback tab in the default browser and closes it. It looks only for a tab on
/// api.jetkvm.com/oidc/callback and reads nothing else.
enum BrowserTabs {
    enum Result { case found(String), notYet, denied }

    private static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
        "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "company.thebrowser.Browser",
    ]

    static func defaultBrowser(for url: URL) -> (name: String, script: String?) {
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url), let bundle = Bundle(url: appURL),
              let id = bundle.bundleIdentifier else { return ("your browser", nil) }
        let name = FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: "")
        guard chromium.contains(id) || id == "com.apple.Safari" else { return (name, nil) }
        let script = """
        tell application id "\(id)"
            repeat with w in windows
                repeat with t in tabs of w
                    set u to URL of t
                    if u starts with "https://api.jetkvm.com/oidc/callback" then
                        close t
                        return u
                    end if
                end repeat
            end repeat
        end tell
        return ""
        """
        return (name, script)
    }

    static func findCallback(script: String) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                let output = NSAppleScript(source: script)?.executeAndReturnError(&error)
                if let error {
                    let code = error[NSAppleScript.errorNumber] as? Int ?? 0
                    // -1743: the user declined Automation access. Anything else (e.g. a tab without a URL) is transient.
                    continuation.resume(returning: code == -1743 ? .denied : .notYet)
                } else if let url = output?.stringValue, !url.isEmpty {
                    continuation.resume(returning: .found(url))
                } else {
                    continuation.resume(returning: .notYet)
                }
            }
        }
    }
}

// MARK: - Sign-in sheet

struct CloudSignInSheet: View {
    @EnvironmentObject private var cloud: CloudAccount
    @Environment(\.dismiss) private var dismiss
    @State private var pasted = ""

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "cloud.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(Theme.gradient, in: Circle())
                .shadow(color: Theme.accent.opacity(0.5), radius: 16, y: 6)
            Text("Sign in to JetKVM Cloud").font(.system(size: 19, weight: .bold, design: .rounded))

            switch cloud.signInStage {
            case .starting:
                status("Contacting JetKVM Cloud…", spinning: true)
            case .finishing:
                status("Finishing sign-in…", spinning: true)
            case .waiting(let browser, let automated):
                status("Continue with Google in \(browser).", spinning: true)
                if automated {
                    Text("Jetport picks up from the sign-in tab automatically. macOS may ask once whether Jetport can control \(browser) — it only looks for that one tab, then closes it.")
                        .caption()
                } else {
                    Text("When \(browser) lands on a page at api.jetkvm.com (it may show an error — that's expected), copy its address and paste it here.")
                        .caption()
                    pasteField
                }
            case .failed(let message):
                Text(message).font(.system(size: 13)).foregroundStyle(Theme.bad).multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                if case .failed = cloud.signInStage {
                    Button("Try again") { cloud.beginSignIn() }.buttonStyle(PrimaryButtonStyle())
                }
            }
            .padding(.top, 4)
        }
        .padding(30)
        .frame(width: 400)
        .preferredColorScheme(.dark)
    }

    private func status(_ text: String, spinning: Bool) -> some View {
        HStack(spacing: 10) {
            if spinning { ProgressView().controlSize(.small) }
            Text(text).font(.system(size: 14, weight: .medium))
        }
    }

    private var pasteField: some View {
        HStack(spacing: 8) {
            TextField("https://api.jetkvm.com/oidc/callback?…", text: $pasted)
                .textFieldStyle(.roundedBorder)
                .onSubmit { cloud.completeSignIn(callbackURL: pasted) }
            Button("Finish") { cloud.completeSignIn(callbackURL: pasted) }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(pasted.isEmpty)
        }
    }
}

private extension Text {
    func caption() -> some View {
        self.font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}
