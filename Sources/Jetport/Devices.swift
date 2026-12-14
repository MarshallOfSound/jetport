import Foundation
import Network
import SwiftUI

struct Device: Identifiable, Codable, Hashable {
    var id: String            // device ID when known, otherwise the address
    var name: String
    var host: String
    var port: Int?
    var useTLS: Bool = false
    var allowSelfSigned: Bool = false
    var version: String?
    var lastConnected: Date?
    /// Set for devices reached through JetKVM Cloud rather than directly.
    var cloudID: String?
    var cloudOnline: Bool?

    var isCloud: Bool { cloudID != nil }

    var baseURL: URL {
        if isCloud { return CloudAccount.api }
        var c = URLComponents()
        c.scheme = useTLS ? "https" : "http"
        c.host = host
        if let port, port != (useTLS ? 443 : 80) { c.port = port }
        return c.url ?? URL(string: "http://\(host)")!
    }

    var signalingURL: URL {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.scheme = (useTLS || isCloud) ? "wss" : "ws"
        c.path = "/webrtc/signaling/client"
        if let cloudID { c.queryItems = [URLQueryItem(name: "id", value: cloudID)] }
        return c.url!
    }

    var displayAddress: String {
        if let port, port != (useTLS ? 443 : 80) { return "\(host):\(port)" }
        return host
    }

    /// Parses things like `jetkvm.local`, `192.168.1.40:8080`, `https://kvm.example.ts.net`.
    static func parse(address raw: String, name: String? = nil) -> Device? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        guard let c = URLComponents(string: text), let host = c.host, !host.isEmpty else { return nil }
        let tls = c.scheme?.lowercased() == "https"
        let display = name?.trimmingCharacters(in: .whitespaces)
        return Device(id: host + (c.port.map { ":\($0)" } ?? ""),
                      name: (display?.isEmpty == false ? display! : host),
                      host: host, port: c.port, useTLS: tls, allowSelfSigned: tls)
    }
}

/// Saved devices plus live Bonjour discovery of `_jetkvm._tcp`.
final class DeviceStore: ObservableObject {
    @Published private(set) var saved: [Device] = []
    @Published private(set) var discovered: [Device] = []

    private var browser: NWBrowser?
    private let key = "savedDevices.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([Device].self, from: data) {
            saved = list
        }
        startBrowsing()
    }

    /// Devices on the network that are not already saved.
    var nearby: [Device] {
        discovered.filter { d in !saved.contains { $0.id == d.id || $0.host.lowercased() == d.host.lowercased() } }
    }

    func isOnline(_ device: Device) -> Bool {
        discovered.contains { $0.id == device.id || $0.host.lowercased() == device.host.lowercased() }
    }

    func save(_ device: Device) {
        if let i = saved.firstIndex(where: { $0.id == device.id }) { saved[i] = device } else { saved.append(device) }
        persist()
    }

    func remove(_ device: Device) {
        saved.removeAll { $0.id == device.id }
        persist()
    }

    func touch(_ device: Device, version: String?) {
        guard !device.isCloud else { return }
        var d = saved.first { $0.id == device.id } ?? device
        d.lastConnected = Date()
        if let version { d.version = version }
        save(d)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func startBrowsing() {
        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_jetkvm._tcp", domain: "local."), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found: [Device] = results.compactMap { result in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                var txt: [String: String] = [:]
                if case let .bonjour(record) = result.metadata { txt = record.dictionary }
                // JetKVM advertises its hostname as the instance name; TLS devices advertise on 443.
                return Device(id: txt["id"] ?? name, name: name, host: "\(name).local",
                              port: nil, useTLS: false, version: txt["version"])
            }
            DispatchQueue.main.async {
                withAnimation(.spring(duration: 0.4)) {
                    self?.discovered = found.sorted { $0.name < $1.name }
                }
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                browser.cancel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.startBrowsing() }
            }
        }
        browser.start(queue: .global(qos: .utility))
        self.browser = browser
    }
}
