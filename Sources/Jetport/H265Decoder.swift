import CoreMedia
import Foundation
import VideoToolbox
import WebRTC

/// The stock WebRTC build can receive H.265 over RTP but ships no decoder for it.
/// This factory adds one backed by VideoToolbox (hardware HEVC on every Apple-silicon Mac).
final class JetportDecoderFactory: NSObject, RTCVideoDecoderFactory {
    static let preferH265Key = "preferH265"
    static var h265Enabled: Bool {
        UserDefaults.standard.object(forKey: preferH265Key) as? Bool ?? true
    }

    private let fallback = RTCDefaultVideoDecoderFactory()

    func createDecoder(_ info: RTCVideoCodecInfo) -> RTCVideoDecoder? {
        info.name.caseInsensitiveCompare("H265") == .orderedSame ? H265Decoder() : fallback.createDecoder(info)
    }

    func supportedCodecs() -> [RTCVideoCodecInfo] {
        var codecs = fallback.supportedCodecs()
        if Self.h265Enabled, VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) {
            // Listed first so the offer prefers it; the JetKVM picks H.265 whenever it is offered.
            let h265 = RTCVideoCodecInfo(name: "H265", parameters: [
                "level-id": "180", "profile-id": "1", "tier-flag": "0", "tx-mode": "SRST",
            ])
            codecs.insert(h265, at: 0)
        }
        return codecs
    }
}

final class H265Decoder: NSObject, RTCVideoDecoder {
    private var callback: RTCVideoDecoderCallback?
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameterSets: [UInt8: Data] = [:]   // 32 VPS, 33 SPS, 34 PPS

    func setCallback(_ callback: @escaping RTCVideoDecoderCallback) { self.callback = callback }
    func startDecode(withNumberOfCores numberOfCores: Int32) -> Int { 0 }
    func implementationName() -> String { "VideoToolbox HEVC" }

    func release() -> Int {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        return 0
    }

    func decode(_ encodedImage: RTCEncodedImage, missingFrames: Bool,
                codecSpecificInfo info: RTCCodecSpecificInfo?, renderTimeMs: Int64) -> Int {
        // Split the Annex B stream; collect parameter sets and repack slices as length-prefixed NALs.
        var sets = parameterSets
        var payload = Data(capacity: encodedImage.buffer.count + 16)
        for nal in Self.nalUnits(in: encodedImage.buffer) {
            guard let first = nal.first else { continue }
            let type = (first >> 1) & 0x3F
            switch type {
            case 32, 33, 34: sets[type] = Data(nal)
            case 35, 39, 40: continue   // access unit delimiter, SEI
            default:
                var length = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &length) { payload.append(contentsOf: $0) }
                payload.append(nal)
            }
        }
        if sets != parameterSets {
            parameterSets = sets
            guard rebuildSession() else { return -1 }
        }
        guard let session, let format, !payload.isEmpty else { return session == nil ? -1 : 0 }

        var block: CMBlockBuffer?
        let size = payload.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return -1 }
        payload.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }
        var sample: CMSampleBuffer?
        var sampleSize = size
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &sampleSize, sampleBufferOut: &sample) == noErr, let sample else { return -1 }

        let rtpTimestamp = encodedImage.timeStamp
        let timeNs = renderTimeMs * 1_000_000
        var failed = false
        // No async flag: the handler runs before this call returns, keeping frames in order.
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._1xRealTimePlayback],
                                                       infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard status == noErr, let image else { failed = true; return }
            let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: image), rotation: ._0, timeStampNs: timeNs)
            frame.timeStamp = Int32(bitPattern: rtpTimestamp)
            self?.callback?(frame)
        }
        if status == kVTInvalidSessionErr { _ = rebuildSession() }
        return (status == noErr && !failed) ? 0 : -1   // a negative result makes WebRTC request a keyframe
    }

    private func rebuildSession() -> Bool {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        guard let vps = parameterSets[32], let sps = parameterSets[33], let pps = parameterSets[34] else { return false }

        var newFormat: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBytes { v in
            sps.withUnsafeBytes { s in
                pps.withUnsafeBytes { p in
                    let pointers = [v.bindMemory(to: UInt8.self).baseAddress!, s.bindMemory(to: UInt8.self).baseAddress!,
                                    p.bindMemory(to: UInt8.self).baseAddress!]
                    let sizes = [vps.count, sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: nil, parameterSetCount: 3, parameterSetPointers: pointers, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &newFormat)
                }
            }
        }
        guard status == noErr, let newFormat else { return false }

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var newSession: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: newFormat, decoderSpecification: nil,
                                           imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
                                           decompressionSessionOut: &newSession) == noErr, let newSession else { return false }
        VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = newSession
        format = newFormat
        return true
    }

    /// Yields each NAL unit of an Annex B buffer (3- or 4-byte start codes), without the start code.
    private static func nalUnits(in data: Data) -> [Data] {
        var units: [Data] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var start = -1
            var i = 0
            while i + 2 < count {
                if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                    if start >= 0 {
                        var end = i
                        while end > start, bytes[end - 1] == 0 { end -= 1 }   // trailing zero of a 4-byte start code
                        if end > start { units.append(Data(bytes[start..<end])) }
                    }
                    start = i + 3
                    i += 3
                } else {
                    i += 1
                }
            }
            if start >= 0, start < count { units.append(Data(bytes[start..<count])) }
        }
        return units
    }
}
