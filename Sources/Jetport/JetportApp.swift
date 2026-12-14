import SwiftUI

@main
struct JetportApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = DeviceStore()
    @StateObject private var cloud = CloudAccount()
    @AppStorage(JetportDecoderFactory.preferH265Key) private var preferH265 = true

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(cloud)
                .frame(minWidth: 860, minHeight: 560)
                .preferredColorScheme(.dark)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) { CheckForUpdatesCommand() }
            CommandMenu("Devices") {
                Button("Forget Saved Device Logins") {
                    // Local devices keep a session token in an `authToken` cookie; the cloud's cookies are left alone.
                    let storage = Vault.cookies
                    for cookie in storage.cookies ?? [] where cookie.name == "authToken" { storage.deleteCookie(cookie) }
                    Vault.save()
                }
            }
            CommandMenu("Video") {
                Toggle("Use H.265 When Available", isOn: $preferH265)
                Text("Applies to the next connection")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = Updater.shared
        _ = Vault.cookies   // loads saved sign-ins from the Keychain and clears the old cookie file
        Vault.save()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) { Vault.save() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct RootView: View {
    @EnvironmentObject private var store: DeviceStore
    @State private var session: KVMSession?
    @EnvironmentObject private var cloud: CloudAccount

    var body: some View {
        ZStack {
            if let session {
                SessionView(session: session) {
                    session.disconnect()
                    withAnimation(.smooth(duration: 0.35)) { self.session = nil }
                }
                .transition(.opacity.combined(with: .scale(scale: 1.02)))
            } else {
                HomeView { device in
                    let s = KVMSession(device: device)
                    withAnimation(.smooth(duration: 0.35)) { session = s }
                    s.connect()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .toolbarBackground(.hidden, for: .windowToolbar)
        .tint(Theme.accent)
        .sheet(isPresented: $cloud.showingSignIn) { CloudSignInSheet().environmentObject(cloud) }
    }
}

enum Theme {
    static let background = Color(red: 0.035, green: 0.043, blue: 0.066)
    static let accent = Color(red: 0.30, green: 0.62, blue: 1.0)
    static let accent2 = Color(red: 0.42, green: 0.90, blue: 0.95)
    static let good = Color(red: 0.30, green: 0.88, blue: 0.56)
    static let warn = Color(red: 1.0, green: 0.72, blue: 0.30)
    static let bad = Color(red: 1.0, green: 0.42, blue: 0.42)
    static let gradient = LinearGradient(colors: [accent, accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let hairline = Color.white.opacity(0.09)
}

/// Static colour wash behind the device browser. Plain gradients: nothing to re-blur while scrolling.
struct Backdrop: View {
    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(colors: [Theme.accent.opacity(0.26), .clear], center: UnitPoint(x: 0.12, y: 0.0), startRadius: 0, endRadius: 620)
            RadialGradient(colors: [Color(red: 0.52, green: 0.36, blue: 1.0).opacity(0.20), .clear],
                           center: UnitPoint(x: 0.9, y: 1.0), startRadius: 0, endRadius: 560)
        }
    }
}

struct GlassPanel: ViewModifier {
    var radius: CGFloat = 20
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.hairline))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 14)
    }
}

extension View {
    func glassPanel(radius: CGFloat = 20) -> some View { modifier(GlassPanel(radius: radius)) }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Theme.gradient.opacity(enabled ? 1 : 0.35), in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.white.opacity(configuration.isPressed ? 0.16 : 0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline))
            .contentShape(Capsule())
    }
}

