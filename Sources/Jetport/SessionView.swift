import SwiftUI

struct SessionView: View {
    @ObservedObject var session: KVMSession
    @EnvironmentObject private var store: DeviceStore
    @EnvironmentObject private var cloud: CloudAccount
    var close: () -> Void

    @State private var notice: String?

    private var connected: Bool { session.phase == .connected }

    var body: some View {
        ZStack {
            Color.black
            VideoSurface(session: session, captureInput: connected)
                .opacity(connected ? 1 : 0.25)
                .blur(radius: connected ? 0 : 14)
                .animation(.smooth(duration: 0.4), value: connected)

            overlay.frame(maxWidth: .infinity, maxHeight: .infinity)

            if let notice {
                Text(notice)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassPanel(radius: 16)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 26)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .navigationTitle(session.device.name)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: close) { Label("Devices", systemImage: "chevron.left") }
                    .help("Disconnect and go back to your devices")
            }
            ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Ctrl + Alt + Delete") { session.sendChord(modifier: HIDModifier.leftControl | HIDModifier.leftAlt, keys: [HIDKey.delete]) }
                Button("Ctrl + Shift + Esc") { session.sendChord(modifier: HIDModifier.leftControl | HIDModifier.leftShift, keys: [HIDKey.escape]) }
                Divider()
                Button("Alt + Tab") { session.sendChord(modifier: HIDModifier.leftAlt, keys: [HIDKey.tab]) }
                Button("Alt + F4") { session.sendChord(modifier: HIDModifier.leftAlt, keys: [HIDKey.f4]) }
                Divider()
                Button("Windows / Super key") { session.sendChord(modifier: HIDModifier.leftMeta, keys: []) }
                Button("Win + L  (lock)") { session.sendChord(modifier: HIDModifier.leftMeta, keys: [HIDKey.l]) }
                Button("Win + R  (run)") { session.sendChord(modifier: HIDModifier.leftMeta, keys: [HIDKey.r]) }
                Divider()
                Button("⌘ + Space") { session.sendChord(modifier: HIDModifier.leftMeta, keys: [HIDKey.space]) }
                Button("⌘ + Tab") { session.sendChord(modifier: HIDModifier.leftMeta, keys: [HIDKey.tab]) }
                Button("Print Screen") { session.sendChord(modifier: 0, keys: [HIDKey.printScreen]) }
                } label: {
                    Label("Send Keys", systemImage: "command")
                }
                .disabled(!connected)
                .help("Send key combinations macOS keeps for itself")

                Button(action: pasteClipboard) {
                    Label(session.isTyping ? "Stop Typing" : "Type Clipboard",
                          systemImage: session.isTyping ? "stop.fill" : "doc.on.clipboard")
                }
                .disabled(!connected)
                .help(session.isTyping ? "Stop typing" : "Type the clipboard's text on the remote machine")
            }
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .connected { store.touch(session.device, version: session.firmware) }
        }
        .onChange(of: cloud.state) { _, state in
            if case .signedIn = state, session.phase == .needsCloudSignIn { session.connect() }
        }
    }

    /// Shown under the window title, like a document's status line.
    private var subtitle: String {
        switch session.phase {
        case .connected:
            guard session.hasSignal else { return "No signal" }
            return session.stats.width > 0 ? "Live  ·  " + statsLine : "Live"
        case .connecting: return "Connecting…"
        case .needsPassword, .needsCloudSignIn: return "Locked"
        case .failed, .superseded: return "Disconnected"
        case .idle: return ""
        }
    }

    private var statsLine: String {
        var parts = ["\(session.stats.width)×\(session.stats.height)", "\(Int(session.stats.fps.rounded())) fps"]
        if !session.stats.codec.isEmpty { parts.insert(session.stats.codec, at: 0) }
        if session.stats.kbps > 0 {
            parts.append(session.stats.kbps >= 1000 ? String(format: "%.1f Mbps", session.stats.kbps / 1000)
                                                     : "\(Int(session.stats.kbps)) kbps")
        }
        if let rtt = session.stats.rttMs { parts.append(String(format: "%.0f ms", rtt)) }
        if session.device.isCloud { parts.append(session.stats.relayed ? "relayed" : "direct") }
        return parts.joined(separator: "  ·  ")
    }

    private func pasteClipboard() {
        if session.isTyping { session.cancelTyping(); return }
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            flash("The clipboard has no text.")
            return
        }
        let skipped = session.type(text: text)
        flash(skipped > 0 ? "Typing \(text.count - skipped) characters (\(skipped) not on a US keyboard were skipped)"
                          : "Typing \(text.count) characters…")
    }

    private func flash(_ message: String) {
        withAnimation(.spring(duration: 0.3)) { notice = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            if notice == message { withAnimation(.easeOut(duration: 0.3)) { notice = nil } }
        }
    }

    // MARK: State overlays

    @ViewBuilder private var overlay: some View {
        switch session.phase {
        case .connecting(let message):
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text(message).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            }
            .padding(34)
            .glassPanel()
        case .needsPassword(let error):
            PasswordCard(session: session, error: error)
        case .failed(let message):
            MessageCard(icon: "wifi.exclamationmark", tint: Theme.bad, title: "Couldn't connect", message: message,
                        primary: ("Try again", { session.connect() }), secondary: ("Back", close))
        case .needsCloudSignIn:
            MessageCard(icon: "cloud", tint: Theme.accent, title: "Sign in to JetKVM Cloud",
                        message: "Cloud sign-ins last about an hour. Sign in again to reach this device.",
                        primary: ("Sign in", { cloud.showingSignIn = true }), secondary: ("Back", close))
        case .superseded:
            MessageCard(icon: "rectangle.on.rectangle.slash", tint: Theme.warn, title: "Session moved",
                        message: "Another browser or app took over this JetKVM. Only one session can be active at a time.",
                        primary: ("Take it back", { session.connect() }), secondary: ("Back", close))
        case .connected:
            if !session.hasSignal {
                MessageCard(icon: "display.trianglebadge.exclamationmark", tint: Theme.warn, title: "No video signal",
                            message: signalMessage, primary: nil, secondary: nil)
                    .allowsHitTesting(false)
            }
        case .idle:
            EmptyView()
        }
    }

    private var signalMessage: String {
        switch session.signalError {
        case "no_signal": return "The JetKVM isn't receiving HDMI. The computer may be off or asleep — press a key to wake it."
        case "no_lock": return "The JetKVM can't lock onto the HDMI signal."
        case "out_of_range": return "The computer's video mode is outside the supported range."
        case let other?: return "The JetKVM reports: \(other)."
        default: return "The computer may be off or asleep — press a key to wake it."
        }
    }
}

private struct MessageCard: View {
    var icon: String
    var tint: Color
    var title: String
    var message: String
    var primary: (String, () -> Void)?
    var secondary: (String, () -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(tint)
                .symbolRenderingMode(.hierarchical)
            Text(title).font(.system(size: 18, weight: .bold, design: .rounded))
            Text(message)
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
            if primary != nil || secondary != nil {
                HStack(spacing: 10) {
                    if let secondary { Button(secondary.0, action: secondary.1).buttonStyle(QuietButtonStyle()) }
                    if let primary { Button(primary.0, action: primary.1).buttonStyle(PrimaryButtonStyle()) }
                }
                .padding(.top, 6)
            }
        }
        .padding(30)
        .frame(width: 360)
        .glassPanel()
    }
}

private struct PasswordCard: View {
    @ObservedObject var session: KVMSession
    var error: String?
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(Theme.gradient, in: Circle())
                .shadow(color: Theme.accent.opacity(0.5), radius: 16, y: 6)
            Text(session.device.name).font(.system(size: 18, weight: .bold, design: .rounded))
            Text("Enter this JetKVM's password")
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
            SecureField("Password", text: $password)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(error == nil ? Theme.hairline : Theme.bad.opacity(0.7)))
                .textContentType(.password)   // lets macOS AutoFill and password managers recognise the field
                .focused($focused)
                .onSubmit(submit)
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.bad)
            }
            Button(action: submit) {
                HStack(spacing: 8) {
                    if session.loggingIn { ProgressView().controlSize(.small) }
                    Text("Unlock")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(password.isEmpty || session.loggingIn)
        }
        .padding(30)
        .frame(width: 320)
        .glassPanel()
        .onAppear { focused = true }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        session.login(password: password)
        password = ""
    }
}
