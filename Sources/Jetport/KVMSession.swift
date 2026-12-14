import Foundation
import SwiftUI
import WebRTC

/// One live connection to a JetKVM: local auth → WebSocket signaling → WebRTC
/// (H.264 video in, HID + JSON-RPC data channels out).
final class KVMSession: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case needsPassword(String?)
        case connected
        case failed(String)
        case superseded
        case needsCloudSignIn
    }

    struct Stats: Equatable {
        var width = 0
        var height = 0
        var fps = 0.0
        var kbps = 0.0
        var rttMs: Double?
        var codec = ""
        var relayed = false
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var stats = Stats()
    @Published private(set) var videoSize: CGSize = .zero
    @Published private(set) var hasSignal = true
    @Published private(set) var signalError: String?
    @Published private(set) var firmware: String?
    @Published private(set) var hidReady = false
    @Published private(set) var isTyping = false
    @Published var loggingIn = false

    private(set) var device: Device
    let renderer = FrameRenderer()

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: JetportDecoderFactory())
    }()

    private lazy var http: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.httpCookieStorage = Vault.cookies
        cfg.httpShouldSetCookies = true
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    private var socket: URLSessionWebSocketTask?
    private var pc: RTCPeerConnection?
    private var rpc: RTCDataChannel?
    private var hid: RTCDataChannel?
    private var hidFast: RTCDataChannel?
    private var videoTrack: RTCVideoTrack?
    private var remoteSet = false
    private var heldCandidates: [RTCIceCandidate] = []
    private var generation = 0
    private var statsTimer: Timer?
    private var lastBytes: Double = 0
    private var lastBytesAt = Date()
    private var rpcID = 0
    private var triedTLSFallback = false
    private let typingQueue = DispatchQueue(label: "jetport.typing")
    private var typingCancelled = false
    private var iceServers: [RTCIceServer] = []
    private var answerTimeout: DispatchWorkItem?
    private var relayBytes: (received: Double, sent: Double) = (0, 0)
    private var relayReported: (received: Double, sent: Double) = (0, 0)
    private var lastRelayReport = Date()

    init(device: Device) {
        self.device = device
        super.init()
        renderer.onSize = { [weak self] size in
            DispatchQueue.main.async { if self?.videoSize != size { self?.videoSize = size } }
        }
    }

    // MARK: - Lifecycle

    func connect() {
        teardown()
        generation += 1
        let gen = generation
        phase = .connecting("Reaching \(device.name)…")
        if device.isCloud {
            Task { @MainActor in
                let servers = await CloudAccount.iceServers(using: http)
                guard gen == generation else { return }
                switch servers {
                case .some(let list): iceServers = list; openSignaling()
                case .none: phase = .needsCloudSignIn
                }
            }
            return
        }
        iceServers = []
        Task { @MainActor in
            do {
                var req = URLRequest(url: device.baseURL.appendingPathComponent("device"))
                req.cachePolicy = .reloadIgnoringLocalCacheData
                let (_, resp) = try await http.data(for: req)
                guard gen == generation else { return }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 {
                    phase = .needsPassword(nil)
                } else if (200..<300).contains(code) {
                    openSignaling()
                } else {
                    phase = .failed("The device answered with HTTP \(code).")
                }
            } catch {
                guard gen == generation else { return }
                if !device.useTLS, !triedTLSFallback {
                    // Devices with TLS-only mode refuse plain HTTP; retry once over HTTPS.
                    triedTLSFallback = true
                    device.useTLS = true
                    device.allowSelfSigned = true
                    connect()
                    return
                }
                if triedTLSFallback { device.useTLS = false; device.allowSelfSigned = false; triedTLSFallback = false }
                phase = .failed(Self.describe(error))
            }
        }
    }

    func login(password: String) {
        guard !loggingIn else { return }
        loggingIn = true
        let gen = generation
        Task { @MainActor in
            defer { loggingIn = false }
            do {
                var req = URLRequest(url: device.baseURL.appendingPathComponent("auth/login-local"))
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: ["password": password])
                let (data, resp) = try await http.data(for: req)
                guard gen == generation else { return }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(code) {
                    Vault.save()
                    openSignaling()
                } else {
                    let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                    phase = .needsPassword(message ?? (code == 401 ? "Invalid password" : "Sign-in failed (HTTP \(code))"))
                }
            } catch {
                guard gen == generation else { return }
                phase = .needsPassword(Self.describe(error))
            }
        }
    }

    func disconnect() {
        generation += 1
        teardown()
        phase = .idle
    }

    private func teardown() {
        typingCancelled = true
        statsTimer?.invalidate()
        statsTimer = nil
        answerTimeout?.cancel()
        answerTimeout = nil
        if hid?.readyState == .open { hid?.sendData(RTCDataBuffer(data: HIDMessage.keyboard(modifier: 0, keys: []), isBinary: true)) }
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        if let videoTrack { videoTrack.remove(renderer) }
        videoTrack = nil
        rpc?.delegate = nil; hid?.delegate = nil
        rpc = nil; hid = nil; hidFast = nil
        pc?.delegate = nil
        pc?.close()
        pc = nil
        remoteSet = false
        heldCandidates = []
        hidReady = false
        isTyping = false
        renderer.flush()
    }

    // MARK: - Signaling

    private func openSignaling() {
        phase = .connecting("Negotiating stream…")
        var req = URLRequest(url: device.signalingURL)
        req.timeoutInterval = 10
        if let cookies = Vault.cookies.cookies(for: device.baseURL) {
            for (k, v) in HTTPCookie.requestHeaderFields(with: cookies) { req.setValue(v, forHTTPHeaderField: k) }
        }
        let task = http.webSocketTask(with: req)
        socket = task
        task.resume()
        receive(on: task, gen: generation)
    }

    private func receive(on task: URLSessionWebSocketTask, gen: Int) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, gen == self.generation, task === self.socket else { return }
                switch result {
                case .success(let message):
                    if case let .string(text) = message { self.handleSignal(text) }
                    self.receive(on: task, gen: gen)
                case .failure(let error):
                    self.socket = nil
                    if task.closeCode.rawValue == 4003 {
                        self.teardown()
                        self.phase = .needsPassword("Your session expired. Sign in again.")
                    } else if self.phase != .connected {
                        // Once WebRTC is up, the signaling socket is no longer essential.
                        let code = (task.response as? HTTPURLResponse)?.statusCode
                        if self.device.isCloud {
                            guard case .connecting = self.phase else { return }
                            self.cloudSignalingFailed(code: code, gen: gen)
                        } else if code == 401 {
                            self.phase = .needsPassword(nil)
                        } else if case .connecting = self.phase {
                            self.phase = .failed(Self.describe(error))
                        }
                    }
                }
            }
        }
    }

    /// The cloud drops the socket without a reason; ask it whether we are still signed in.
    private func cloudSignalingFailed(code: Int?, gen: Int) {
        if code == 404 {
            phase = .failed("This JetKVM is offline — it isn't connected to JetKVM Cloud right now.")
            return
        }
        Task { @MainActor in
            let signedIn = await CloudAccount.isSignedIn(using: http)
            guard gen == generation else { return }
            phase = signedIn ? .failed("JetKVM Cloud refused the session. The device may be offline or busy with another connection.")
                             : .needsCloudSignIn
        }
    }

    private func sendSignal(_ type: String, _ data: Any) {
        guard let socket,
              let json = try? JSONSerialization.data(withJSONObject: ["type": type, "data": data]),
              let text = String(data: json, encoding: .utf8) else { return }
        socket.send(.string(text)) { _ in }
    }

    private func handleSignal(_ text: String) {
        if text == "pong" { return }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "device-metadata":
            if let v = (obj["data"] as? [String: Any])?["deviceVersion"] as? String, !v.isEmpty { firmware = v }
            if pc == nil {
                startPeerConnection()
                let gen = generation
                let work = DispatchWorkItem { [weak self] in
                    guard let self, gen == self.generation, !self.remoteSet else { return }
                    self.generation += 1
                    self.teardown()
                    self.phase = .failed(self.device.isCloud
                        ? "The JetKVM didn't answer. It may not accept this cloud account — check it's adopted by the account you signed in with."
                        : "The JetKVM didn't answer the session request.")
                }
                answerTimeout = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
            }
        case "answer":
            guard let b64 = obj["data"] as? String, let raw = Data(base64Encoded: b64),
                  let sd = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let sdp = sd["sdp"] as? String, let pc else { return }
            let gen = generation
            pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, gen == self.generation else { return }
                    if let error { self.phase = .failed("Stream negotiation failed: \(error.localizedDescription)"); return }
                    self.remoteSet = true
                    self.heldCandidates.forEach { self.pc?.add($0) { _ in } }
                    self.heldCandidates = []
                }
            }
        case "new-ice-candidate":
            guard let c = obj["data"] as? [String: Any], let sdp = c["candidate"] as? String, !sdp.isEmpty else { return }
            let index = (c["sdpMLineIndex"] as? NSNumber)?.int32Value ?? 0
            let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: index, sdpMid: c["sdpMid"] as? String)
            if remoteSet { pc?.add(candidate) { _ in } } else { heldCandidates.append(candidate) }
        default:
            break
        }
    }

    // MARK: - WebRTC

    private func startPeerConnection() {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = iceServers
        config.continualGatheringPolicy = .gatherContinually
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            phase = .failed("Could not create a WebRTC connection.")
            return
        }
        self.pc = pc

        let recvOnly = RTCRtpTransceiverInit()
        recvOnly.direction = .recvOnly
        if let video = pc.addTransceiver(of: .video, init: recvOnly),
           let track = video.receiver.track as? RTCVideoTrack {
            videoTrack = track
            track.add(renderer)
        }
        _ = pc.addTransceiver(of: .audio, init: recvOnly)

        rpc = pc.dataChannel(forLabel: "rpc", configuration: RTCDataChannelConfiguration())
        rpc?.delegate = self
        hid = pc.dataChannel(forLabel: "hidrpc", configuration: RTCDataChannelConfiguration())
        hid?.delegate = self
        let lossy = RTCDataChannelConfiguration()
        lossy.isOrdered = true
        lossy.maxRetransmits = 0
        hidFast = pc.dataChannel(forLabel: "hidrpc-unreliable-ordered", configuration: lossy)

        let gen = generation
        pc.offer(for: constraints) { [weak self] offer, error in
            guard let offer else {
                DispatchQueue.main.async {
                    guard let self, gen == self.generation else { return }
                    self.phase = .failed("Could not create an offer: \(error?.localizedDescription ?? "unknown error")")
                }
                return
            }
            pc.setLocalDescription(offer) { error in
                DispatchQueue.main.async {
                    guard let self, gen == self.generation else { return }
                    if let error { self.phase = .failed(error.localizedDescription); return }
                    let payload: [String: Any] = ["type": "offer", "sdp": offer.sdp]
                    guard let json = try? JSONSerialization.data(withJSONObject: payload) else { return }
                    self.sendSignal("offer", ["sd": json.base64EncodedString()])
                }
            }
        }
    }

    private func startStats() {
        statsTimer?.invalidate()
        lastBytes = 0
        relayReported = (0, 0)
        lastRelayReport = Date()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let pc = self.pc else { return }
            pc.statistics { report in
                var s = Stats()
                var bytes: Double = 0
                var codecID: String?
                var pair: [String: NSObject]?
                let all = report.statistics
                for stat in all.values {
                    let v = stat.values
                    if stat.type == "inbound-rtp", (v["kind"] as? String) == "video" {
                        s.width = (v["frameWidth"] as? NSNumber)?.intValue ?? 0
                        s.height = (v["frameHeight"] as? NSNumber)?.intValue ?? 0
                        s.fps = (v["framesPerSecond"] as? NSNumber)?.doubleValue ?? 0
                        bytes = (v["bytesReceived"] as? NSNumber)?.doubleValue ?? 0
                        codecID = v["codecId"] as? String
                    } else if stat.type == "candidate-pair", (v["nominated"] as? NSNumber)?.boolValue == true,
                              (v["state"] as? String) == "succeeded" {
                        pair = v
                        if let rtt = (v["currentRoundTripTime"] as? NSNumber)?.doubleValue { s.rttMs = rtt * 1000 }
                    }
                }
                if let codecID, let mime = all[codecID]?.values["mimeType"] as? String {
                    s.codec = mime.replacingOccurrences(of: "video/", with: "").replacingOccurrences(of: "H26", with: "H.26")
                }
                var relay: (Double, Double) = (0, 0)
                if let pair, let localID = pair["localCandidateId"] as? String,
                   (all[localID]?.values["candidateType"] as? String) == "relay" {
                    s.relayed = true
                    relay = ((pair["bytesReceived"] as? NSNumber)?.doubleValue ?? 0, (pair["bytesSent"] as? NSNumber)?.doubleValue ?? 0)
                }
                DispatchQueue.main.async {
                    let now = Date()
                    let dt = now.timeIntervalSince(self.lastBytesAt)
                    if self.lastBytes > 0, dt > 0 { s.kbps = max(0, (bytes - self.lastBytes) * 8 / dt / 1000) }
                    self.lastBytes = bytes
                    self.lastBytesAt = now
                    if self.stats != s { self.stats = s }
                    if s.relayed { self.relayBytes = relay; self.reportRelayUsage() }
                }
            }
        }
    }

    /// JetKVM Cloud meters traffic that goes through its TURN relay; report it like the web client does.
    private func reportRelayUsage() {
        guard device.isCloud, Date().timeIntervalSince(lastRelayReport) >= 10 else { return }
        lastRelayReport = Date()
        let received = max(0, relayBytes.received - relayReported.received), sent = max(0, relayBytes.sent - relayReported.sent)
        relayReported = relayBytes
        guard received > 0 || sent > 0 else { return }
        var req = URLRequest(url: CloudAccount.api.appendingPathComponent("webrtc/turn_activity"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["bytesReceived": Int(received), "bytesSent": Int(sent)])
        http.dataTask(with: req).resume()
    }

    // MARK: - JSON-RPC

    private func call(_ method: String, _ params: [String: Any] = [:]) {
        guard let rpc, rpc.readyState == .open else { return }
        rpcID += 1
        let body: [String: Any] = ["jsonrpc": "2.0", "id": rpcID, "method": method, "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        rpc.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    private func handleRPC(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let method = obj["method"] as? String
        if method == "otherSessionConnected" {
            generation += 1
            teardown()
            phase = .superseded
            return
        }
        // `videoInputState` events and the `getVideoState` reply share one shape.
        let state = (method == "videoInputState" ? obj["params"] : obj["result"]) as? [String: Any]
        if let state, let ready = state["ready"] as? Bool {
            hasSignal = ready
            signalError = (state["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    // MARK: - Input

    private func sendHID(_ data: Data, lossy: Bool = false) {
        guard hidReady else { return }
        let buffer = RTCDataBuffer(data: data, isBinary: true)
        if lossy, let hidFast, hidFast.readyState == .open { hidFast.sendData(buffer); return }
        hid?.sendData(buffer)
    }

    func sendKeyboard(modifier: UInt8, keys: [UInt8]) {
        guard !isTyping else { return }
        sendHID(HIDMessage.keyboard(modifier: modifier, keys: keys))
    }

    /// x/y are normalised 0...1 within the remote screen.
    func sendPointer(x: Double, y: Double, buttons: UInt8, isMove: Bool) {
        let px = Int32((min(max(x, 0), 1) * 32767).rounded())
        let py = Int32((min(max(y, 0), 1) * 32767).rounded())
        sendHID(HIDMessage.pointer(x: px, y: py, buttons: buttons), lossy: isMove)
    }

    func sendWheel(y: Int, x: Int) {
        let cy = Int8(clamping: min(max(y, -127), 127)), cx = Int8(clamping: min(max(x, -127), 127))
        guard cy != 0 || cx != 0 else { return }
        sendHID(HIDMessage.wheel(y: cy, x: cx))
    }

    /// Press and release a chord, e.g. Ctrl+Alt+Delete.
    func sendChord(modifier: UInt8, keys: [UInt8]) {
        sendHID(HIDMessage.keyboard(modifier: modifier, keys: keys))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.sendHID(HIDMessage.keyboard(modifier: 0, keys: []))
        }
    }

    /// Types text as individual keystrokes (US layout). Returns the number of characters that can't be typed.
    @discardableResult
    func type(text: String) -> Int {
        guard hidReady, !isTyping else { return 0 }
        let strokes = text.replacingOccurrences(of: "\r\n", with: "\n").compactMap { HIDKey.fromCharacter[$0] }
        let skipped = text.replacingOccurrences(of: "\r\n", with: "\n").count - strokes.count
        guard !strokes.isEmpty else { return skipped }
        isTyping = true
        typingCancelled = false
        let gen = generation
        typingQueue.async { [weak self] in
            for (key, shift) in strokes {
                guard let self, !self.typingCancelled, gen == self.generation else { break }
                let down = HIDMessage.keyboard(modifier: shift ? HIDModifier.leftShift : 0, keys: [key])
                DispatchQueue.main.sync { self.sendHID(down) }
                usleep(12_000)
                DispatchQueue.main.sync { self.sendHID(HIDMessage.keyboard(modifier: 0, keys: [])) }
                usleep(12_000)
            }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.sendHID(HIDMessage.keyboard(modifier: 0, keys: []))
                self.isTyping = false
            }
        }
        return skipped
    }

    func cancelTyping() { typingCancelled = true }

    private static func describe(_ error: Error) -> String {
        let e = error as NSError
        guard e.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch e.code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "Couldn't find that address on the network."
        case NSURLErrorTimedOut: return "The device didn't respond in time."
        case NSURLErrorCannotConnectToHost: return "The device refused the connection."
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost: return "The network connection was lost."
        case NSURLErrorServerCertificateUntrusted, NSURLErrorSecureConnectionFailed: return "The device's TLS certificate isn't trusted."
        default: return error.localizedDescription
        }
    }
}

// MARK: - URLSession (self-signed device certificates)

extension KVMSession: URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // JetKVMs generate their own certificate; trust it only for the host the user chose.
        if device.allowSelfSigned,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           challenge.protectionSpace.host.caseInsensitiveCompare(device.host) == .orderedSame,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

// MARK: - RTCPeerConnectionDelegate

extension KVMSession: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        DispatchQueue.main.async { [weak self] in
            guard let self, peerConnection === self.pc, !candidate.sdp.isEmpty else { return }
            var data: [String: Any] = ["candidate": candidate.sdp, "sdpMLineIndex": Int(candidate.sdpMLineIndex)]
            if let mid = candidate.sdpMid { data["sdpMid"] = mid }
            self.sendSignal("new-ice-candidate", data)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, peerConnection === self.pc else { return }
            switch newState {
            case .connected, .completed:
                if self.phase != .connected {
                    self.phase = .connected
                    self.startStats()
                }
            case .failed:
                self.generation += 1
                self.teardown()
                self.phase = .failed("The connection to the device was lost.")
            case .disconnected:
                if self.phase == .connected { self.phase = .connecting("Reconnecting…") }
            case .closed:
                if self.phase == .connected {
                    self.generation += 1
                    self.teardown()
                    self.phase = .failed("The device closed the session.")
                }
            default: break
            }
        }
    }
}

// MARK: - RTCDataChannelDelegate

extension KVMSession: RTCDataChannelDelegate {
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        DispatchQueue.main.async { [weak self] in
            guard let self, state == .open else { return }
            if dataChannel === self.hid {
                dataChannel.sendData(RTCDataBuffer(data: HIDMessage.handshake, isBinary: true))
            } else if dataChannel === self.rpc {
                self.call("getVideoState")
            }
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let data = buffer.data
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if dataChannel === self.hid {
                if data.first == 0x01 { self.hidReady = true }
            } else if dataChannel === self.rpc {
                self.handleRPC(data)
            }
        }
    }
}
