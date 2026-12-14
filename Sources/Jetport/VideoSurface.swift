import AppKit
import AVFoundation
import SwiftUI
import WebRTC

/// Receives decoded frames from WebRTC and feeds them straight to an
/// AVSampleBufferDisplayLayer (hardware-decoded CVPixelBuffers, zero copies).
final class FrameRenderer: NSObject, RTCVideoRenderer {
    let layer: AVSampleBufferDisplayLayer = {
        let l = AVSampleBufferDisplayLayer()
        l.videoGravity = .resizeAspect
        l.backgroundColor = NSColor.black.cgColor
        return l
    }()
    var onSize: ((CGSize) -> Void)?
    private var lastSize: CGSize = .zero

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        var pixelBuffer: CVPixelBuffer?
        if let cv = frame.buffer as? RTCCVPixelBuffer {
            pixelBuffer = cv.pixelBuffer
        } else {
            pixelBuffer = Self.convert(frame.buffer.toI420())
        }
        guard let pixelBuffer else { return }

        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        if size != lastSize { lastSize = size; onSize?(size) }

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        DispatchQueue.main.async { [layer] in
            if layer.status == .failed { layer.flush() }
            layer.enqueue(sample)
        }
    }

    func flush() {
        lastSize = .zero
        DispatchQueue.main.async { [layer] in layer.flushAndRemoveImage() }
    }

    /// Software-decoded frames arrive as I420; repack to NV12 for the display layer.
    private static func convert(_ i420: RTCI420BufferProtocol) -> CVPixelBuffer? {
        let w = Int(i420.width), h = Int(i420.height)
        var out: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &out)
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let yDst = CVPixelBufferGetBaseAddressOfPlane(out, 0)?.assumingMemoryBound(to: UInt8.self),
              let uvDst = CVPixelBufferGetBaseAddressOfPlane(out, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(out, 0), uvStride = CVPixelBufferGetBytesPerRowOfPlane(out, 1)
        for row in 0..<h {
            memcpy(yDst + row * yStride, i420.dataY + row * Int(i420.strideY), w)
        }
        let cw = (w + 1) / 2, ch = (h + 1) / 2
        for row in 0..<ch {
            let u = i420.dataU + row * Int(i420.strideU), v = i420.dataV + row * Int(i420.strideV)
            let dst = uvDst + row * uvStride
            for col in 0..<cw { dst[col * 2] = u[col]; dst[col * 2 + 1] = v[col] }
        }
        return out
    }
}

/// SwiftUI wrapper: shows the stream and captures keyboard + mouse for the remote machine.
struct VideoSurface: NSViewRepresentable {
    @ObservedObject var session: KVMSession
    var captureInput: Bool
    var onPointerNearTop: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> CaptureView {
        let view = CaptureView()
        view.session = session
        view.attach(session.renderer.layer)
        return view
    }

    func updateNSView(_ view: CaptureView, context: Context) {
        view.session = session
        view.videoSize = session.videoSize
        view.onPointerNearTop = onPointerNearTop
        if view.captureInput != captureInput {
            view.captureInput = captureInput
            if captureInput {
                DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
            } else {
                view.releaseAll()
            }
            view.window?.invalidateCursorRects(for: view)
        }
    }
}

final class CaptureView: NSView {
    weak var session: KVMSession?
    var videoSize: CGSize = .zero { didSet { if oldValue != videoSize { window?.invalidateCursorRects(for: self) } } }
    var captureInput = false
    var onPointerNearTop: (Bool) -> Void = { _ in }

    private var displayLayer: CALayer?
    private var modifier: UInt8 = 0
    private var keys: [UInt8] = []
    private var buttons: UInt8 = 0
    private var scrollY: CGFloat = 0
    private var scrollX: CGFloat = 0
    private var tracking: NSTrackingArea?
    private var nearTop = false

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func attach(_ layer: CALayer) {
        wantsLayer = true
        self.layer?.backgroundColor = NSColor.black.cgColor
        layer.frame = bounds
        self.layer?.addSublayer(layer)
        displayLayer = layer
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer?.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(lostFocus), name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(lostFocus), name: NSApplication.didResignActiveNotification, object: nil)
        if captureInput { window.makeFirstResponder(self) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    // MARK: Geometry

    /// The aspect-fit rectangle the remote screen occupies inside this view.
    private var videoRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
    }

    override func resetCursorRects() {
        if captureInput { addCursorRect(videoRect, cursor: Self.dotCursor) }
    }

    private static let dotCursor: NSCursor = {
        let size = NSSize(width: 14, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 3.5, dy: 3.5))
            NSColor.black.withAlphaComponent(0.55).setStroke()
            ring.lineWidth = 2.5
            ring.stroke()
            NSColor.white.setStroke()
            ring.lineWidth = 1.2
            ring.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 7, y: 7))
    }()

    // MARK: Keyboard

    private func pushKeyboard() { session?.sendKeyboard(modifier: modifier, keys: keys) }

    @objc private func lostFocus() { releaseAll() }

    func releaseAll() {
        guard modifier != 0 || !keys.isEmpty || buttons != 0 else { return }
        modifier = 0
        keys = []
        buttons = 0
        pushKeyboard()
    }

    override func resignFirstResponder() -> Bool {
        releaseAll()
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard captureInput else { super.keyDown(with: event); return }
        guard let key = HIDKey.fromMac[event.keyCode] else { return }
        if !keys.contains(key) {
            if keys.count >= 6 { keys.removeFirst() }
            keys.append(key)
        }
        if !event.isARepeat { pushKeyboard() }
    }

    override func keyUp(with event: NSEvent) {
        guard captureInput else { super.keyUp(with: event); return }
        guard let key = HIDKey.fromMac[event.keyCode] else { return }
        keys.removeAll { $0 == key }
        pushKeyboard()
    }

    override func flagsChanged(with event: NSEvent) {
        guard captureInput else { super.flagsChanged(with: event); return }
        if event.keyCode == 0x39 {   // Caps Lock toggles; send it as a tap.
            session?.sendKeyboard(modifier: modifier, keys: keys + [HIDKey.capsLock])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.pushKeyboard() }
            return
        }
        guard let bit = HIDKey.modifierFromMac[event.keyCode] else { return }
        let flags = event.modifierFlags
        let (family, pair): (Bool, UInt8)
        switch event.keyCode {
        case 0x3B, 0x3E: (family, pair) = (flags.contains(.control), HIDModifier.leftControl | HIDModifier.rightControl)
        case 0x38, 0x3C: (family, pair) = (flags.contains(.shift), HIDModifier.leftShift | HIDModifier.rightShift)
        case 0x3A, 0x3D: (family, pair) = (flags.contains(.option), HIDModifier.leftAlt | HIDModifier.rightAlt)
        default: (family, pair) = (flags.contains(.command), HIDModifier.leftMeta | HIDModifier.rightMeta)
        }
        if !family {
            modifier &= ~pair
        } else if modifier & bit != 0 {
            modifier &= ~bit      // the other side of the pair is still held
        } else {
            modifier |= bit
        }
        pushKeyboard()
    }

    /// While capturing, ⌘-shortcuts (⌘C, ⌘Q, ⌘W…) belong to the remote machine, not to this app.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard captureInput, window?.firstResponder === self, event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        keyDown(with: event)
        // AppKit never delivers keyUp for key equivalents while ⌘ is held; release the key ourselves.
        if let key = HIDKey.fromMac[event.keyCode] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self else { return }
                self.keys.removeAll { $0 == key }
                self.pushKeyboard()
            }
        }
        return true
    }

    // MARK: Pointer

    private func pointer(_ event: NSEvent, isMove: Bool) {
        let p = convert(event.locationInWindow, from: nil)
        let near = p.y < 6
        if near != nearTop { nearTop = near; onPointerNearTop(near) }
        guard captureInput else { return }
        let rect = videoRect
        guard rect.width > 0, rect.height > 0 else { return }
        if isMove, buttons == 0, !rect.insetBy(dx: -1, dy: -1).contains(p) { return }
        session?.sendPointer(x: (p.x - rect.minX) / rect.width, y: (p.y - rect.minY) / rect.height,
                             buttons: buttons, isMove: isMove)
    }

    private func button(_ mask: UInt8, down: Bool, _ event: NSEvent) {
        if down { window?.makeFirstResponder(self) }
        buttons = down ? (buttons | mask) : (buttons & ~mask)
        pointer(event, isMove: false)
    }

    override func mouseMoved(with event: NSEvent) { pointer(event, isMove: true) }
    override func mouseDragged(with event: NSEvent) { pointer(event, isMove: true) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event, isMove: true) }
    override func otherMouseDragged(with event: NSEvent) { pointer(event, isMove: true) }
    override func mouseDown(with event: NSEvent) { button(1, down: true, event) }
    override func mouseUp(with event: NSEvent) { button(1, down: false, event) }
    override func rightMouseDown(with event: NSEvent) { button(2, down: true, event) }
    override func rightMouseUp(with event: NSEvent) { button(2, down: false, event) }
    override func otherMouseDown(with event: NSEvent) { button(4, down: true, event) }
    override func otherMouseUp(with event: NSEvent) { button(4, down: false, event) }
    override func mouseExited(with event: NSEvent) { if nearTop { nearTop = false; onPointerNearTop(false) } }

    override func scrollWheel(with event: NSEvent) {
        guard captureInput else { return }
        if event.hasPreciseScrollingDeltas {
            // Trackpads report pixels; turn every ~12 px into one wheel notch.
            scrollY += event.scrollingDeltaY
            scrollX += event.scrollingDeltaX
            let ny = Int(scrollY / 12), nx = Int(scrollX / 12)
            scrollY -= CGFloat(ny) * 12
            scrollX -= CGFloat(nx) * 12
            session?.sendWheel(y: ny, x: -nx)
        } else {
            let y = event.scrollingDeltaY, x = event.scrollingDeltaX
            session?.sendWheel(y: y == 0 ? 0 : Int(y.rounded(y > 0 ? .up : .down)),
                               x: x == 0 ? 0 : -Int(x.rounded(x > 0 ? .up : .down)))
        }
    }
}
