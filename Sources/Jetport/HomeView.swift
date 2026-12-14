import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: DeviceStore
    @EnvironmentObject private var cloud: CloudAccount
    var open: (Device) -> Void

    @State private var adding = false
    private let columns = [GridItem(.adaptive(minimum: 280, maximum: 360), spacing: 18)]

    var body: some View {
        Group {
            if isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 84, height: 84)
                        .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .shadow(color: Theme.accent.opacity(0.45), radius: 24, y: 10)
                        .padding(.bottom, 8)
                    Text("Looking for JetKVMs…").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("Devices on this network appear here automatically.\nYou can also add one by address, or sign in to reach yours from anywhere.")
                        .font(.system(size: 14))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        if !cloud.isSignedIn || previewEmpty {
                            Button { cloud.showingSignIn = true } label: { Label("Sign In to JetKVM Cloud", systemImage: "cloud") }
                                .buttonStyle(QuietButtonStyle())
                        }
                        Button { adding = true } label: { Label("Add Device", systemImage: "plus") }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                    .padding(.top, 10)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Devices").font(.system(size: 32, weight: .bold, design: .rounded))
                            Text(summary).font(.system(size: 14)).foregroundStyle(.secondary)
                        }
                        if !nearby.isEmpty {
                            section("On This Network") { ForEach(nearby) { device in card(device) } }
                        }
                        if !saved.isEmpty {
                            section("My Devices") {
                                ForEach(saved) { device in
                                    card(device)
                                        .contextMenu {
                                            Button("Forget Saved Login") { forgetLogin(device) }
                                            Button("Remove", role: .destructive) { withAnimation { store.remove(device) } }
                                        }
                                }
                                if nearby.isEmpty && cloudOnly.isEmpty { AddCard { adding = true } }
                            }
                        }
                        if !cloudOnly.isEmpty {
                            section("JetKVM Cloud") {
                                ForEach(cloudOnly) { device in
                                    let online = device.cloudOnline == true
                                    DeviceCard(device: device, active: online,
                                               status: online ? ("Via cloud", Theme.accent) : ("Offline", .white.opacity(0.4))) { open(device) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 36)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Content fades out as it reaches the toolbar instead of sliding under the window buttons.
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03)],
                                     startPoint: .top, endPoint: .bottom))
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .navigationTitle("Jetport")
        .navigationSubtitle("")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                cloudMenu
                Button { adding = true } label: { Label("Add Device", systemImage: "plus") }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.borderedProminent)
                    .help("Add a JetKVM by address")
            }
        }
        .sheet(isPresented: $adding) {
            AddDeviceSheet { device in
                store.save(device)
                open(device)
            }
        }
    }

    // `-previewEmpty YES` on the command line shows the first-run state without touching saved devices.
    private var previewEmpty: Bool { UserDefaults.standard.bool(forKey: "previewEmpty") }
    private var saved: [Device] { previewEmpty ? [] : store.saved }
    private var nearby: [Device] { previewEmpty ? [] : store.nearby }
    private var isEmpty: Bool { saved.isEmpty && nearby.isEmpty && cloudOnly.isEmpty }

    /// Drops the device's local session cookie so the next connection asks for the password again.
    private func forgetLogin(_ device: Device) {
        guard !device.isCloud else { return }
        let storage = Vault.cookies
        for cookie in storage.cookies ?? [] where cookie.domain == device.host && cookie.name == "authToken" {
            storage.deleteCookie(cookie)
        }
        Vault.save()
    }

    private var summary: String {
        let local = (saved + nearby).filter { store.isOnline($0) }.count
        let total = saved.count + nearby.count + cloudOnly.count
        let devices = total == 1 ? "1 JetKVM" : "\(total) JetKVMs"
        return local > 0 ? "\(devices) · \(local) on this network" : devices
    }

    @ViewBuilder private var cloudMenu: some View {
        if case .signedIn(let email) = cloud.state, !previewEmpty {
            Menu {
                Section(email ?? "JetKVM Cloud") {
                    Button("Refresh Devices") { cloud.refresh() }
                    Button("Sign Out") { cloud.signOut() }
                }
            } label: {
                Label("Cloud", systemImage: "cloud.fill")
            }
            .labelStyle(.titleAndIcon)
            .help("Signed in to JetKVM Cloud" + (email.map { " as \($0)" } ?? ""))
        } else {
            Button { cloud.showingSignIn = true } label: { Label("Sign In", systemImage: "cloud") }
                .labelStyle(.titleAndIcon)
                .help("Sign in to JetKVM Cloud")
        }
    }

    /// Cloud devices that have no card of their own from the local network or the saved list.
    private var cloudOnly: [Device] {
        if previewEmpty { return [] }
        let local = Set((store.saved + store.nearby).map(\.id))
        return cloud.devices.filter { !local.contains($0.cloudID ?? "") }
    }

    /// One card per physical device: it takes its name from the cloud when the account knows it,
    /// connects directly when the device is on this network, and goes through the cloud otherwise.
    private func card(_ device: Device) -> some View {
        let twin = cloud.devices.first { $0.cloudID == device.id }
        let local = store.isOnline(device)
        let viaCloud = !local && twin?.cloudOnline == true
        var shown = device
        if let twin { shown.name = twin.name }
        let target = viaCloud ? (twin ?? shown) : shown
        let status: (String, Color) = local ? ("On this network", Theme.good)
            : viaCloud ? ("Via cloud", Theme.accent)
            : (twin != nil ? "Offline" : "Not seen", .white.opacity(0.4))
        return DeviceCard(device: shown, active: local || viaCloud, status: status) { open(target) }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).foregroundStyle(.secondary)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18, content: content)
        }
    }
}

struct DeviceCard: View {
    var device: Device
    var active: Bool
    var status: (String, Color)
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.02)],
                                   startPoint: .top, endPoint: .bottom)
                    ScreenGlyph(active: active)
                    VStack {
                        HStack {
                            Spacer()
                            StatusPill(text: status.0, color: status.1)
                        }
                        Spacer()
                    }
                    .padding(10)
                    if hovering {
                        Color.black.opacity(0.35)
                        Label("Connect", systemImage: "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Theme.gradient, in: Capsule())
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                }
                .frame(height: 132)
                .clipped()

                VStack(alignment: .leading, spacing: 4) {
                    Text(device.name)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(device.displayAddress).lineLimit(1).truncationMode(.middle)
                        if let version = device.version {
                            Text("·")
                            Text("v\(version)")
                        }
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(hovering ? Theme.accent.opacity(0.7) : Theme.hairline, lineWidth: 1)
            )
            .shadow(color: hovering ? Theme.accent.opacity(0.3) : .clear, radius: 22, y: 8)
            .scaleEffect(hovering ? 1.015 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.spring(duration: 0.28)) { hovering = h } }
    }
}

/// A little stylised monitor shown on each device card.
/// A quiet dashed tile at the end of the grid for adding another device.
struct AddCard: View {
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: "plus").font(.system(size: 22, weight: .medium))
                Text("Add a device").font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.white.opacity(hovering ? 0.9 : 0.45))
            .frame(maxWidth: .infinity)
            .frame(height: 198)
            .background(Color.white.opacity(hovering ? 0.05 : 0.02), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(hovering ? 0.35 : 0.16), style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

struct ScreenGlyph: View {
    var active: Bool
    var body: some View {
        VStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? AnyShapeStyle(Theme.gradient.opacity(0.85)) : AnyShapeStyle(Color.white.opacity(0.10)))
                .frame(width: 96, height: 60)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.25)))
                .overlay(
                    Image(systemName: active ? "cursorarrow.rays" : "moon.zzz")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(active ? 0.95 : 0.4))
                )
            RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.2)).frame(width: 34, height: 4)
        }
    }
}

struct StatusPill: View {
    var text: String
    var color: Color
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6).shadow(color: color, radius: 4)
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(.black.opacity(0.35), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline))
    }
}

struct AddDeviceSheet: View {
    var onAdd: (Device) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @FocusState private var focused: Bool

    private var device: Device? { Device.parse(address: address, name: name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Add a JetKVM").font(.system(size: 19, weight: .bold, design: .rounded))
            VStack(alignment: .leading, spacing: 6) {
                Text("Address").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                TextField("jetkvm.local, 192.168.1.40 or https://…", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(submit)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Name (optional)").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                TextField("Homelab server", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Connect", action: submit).buttonStyle(PrimaryButtonStyle()).disabled(device == nil)
            }
        }
        .padding(26)
        .frame(width: 420)
        .preferredColorScheme(.dark)
        .onAppear { focused = true }
    }

    private func submit() {
        guard let device else { return }
        dismiss()
        onAdd(device)
    }
}
