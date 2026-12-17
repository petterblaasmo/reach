import CoreMedia
import Foundation
import VideoToolbox

/// What a decoder needs before the first picture.
public struct VideoFormat: Equatable {
    public enum Codec: UInt8 {
        case hevc = 1
        case h264 = 2

        var type: CMVideoCodecType { self == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264 }
    }

    public var codec: Codec
    public var parameterSets: [Data]

    public init(codec: Codec, parameterSets: [Data]) {
        self.codec = codec
        self.parameterSets = parameterSets
    }

    init?(_ description: CMFormatDescription) {
        switch CMFormatDescriptionGetMediaSubType(description) {
        case kCMVideoCodecType_HEVC: codec = .hevc
        case kCMVideoCodecType_H264: codec = .h264
        default: return nil
        }
        let read = codec == .hevc
            ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex
            : CMVideoFormatDescriptionGetH264ParameterSetAtIndex
        var count = 0
        guard read(description, 0, nil, nil, &count, nil) == noErr else { return nil }
        parameterSets = []
        for i in 0..<count {
            var bytes: UnsafePointer<UInt8>?
            var size = 0
            guard read(description, i, &bytes, &size, nil, nil) == noErr, let bytes else { return nil }
            parameterSets.append(Data(bytes: bytes, count: size))
        }
    }

    func description() -> CMFormatDescription? {
        let sizes = parameterSets.map(\.count)
        guard !sizes.isEmpty, !sizes.contains(0) else { return nil }
        // The sets have to stay put in memory while CoreMedia reads them.
        let all = [UInt8](parameterSets.reduce(Data(), +))
        return all.withUnsafeBufferPointer { buffer in
            var start = buffer.baseAddress!
            let sets = sizes.map { size -> UnsafePointer<UInt8> in
                defer { start += size }
                return start
            }
            var description: CMFormatDescription?
            if codec == .hevc {
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: nil, parameterSetCount: sets.count, parameterSetPointers: sets, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &description)
            } else {
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: sets.count, parameterSetPointers: sets, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }
            return description
        }
    }
}

/// Compresses pictures on the Mac's media engine, tuned so each one comes out as soon
/// as it goes in. Needs a new one when the picture's size changes.
final class VideoEncoder {
    /// Enough for scrolling text at 1440p. A still screen sends nothing at all.
    static let bitsPerSecond = 20_000_000

    let width: Int
    let height: Int
    private let session: VTCompressionSession

    /// HEVC is sharper at the same size. Macs that can't do it in hardware get H.264.
    init?(width: Int, height: Int, codecs: [VideoFormat.Codec] = [.hevc, .h264]) {
        self.width = width
        self.height = height
        guard let session = codecs.lazy.compactMap({ Self.session($0, width, height) }).first else { return nil }
        self.session = session
    }

    deinit {
        VTCompressionSessionInvalidate(session)
    }

    /// `done` runs on a VideoToolbox thread, with nil when the picture was dropped or
    /// couldn't be compressed.
    func encode(_ picture: CVPixelBuffer, at time: TimeInterval, done: @escaping (CMSampleBuffer?) -> Void) {
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: picture,
            presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 1_000_000), duration: .invalid,
            frameProperties: nil, infoFlagsOut: nil
        ) { status, _, sample in
            done(status == noErr ? sample : nil)
        }
        // The handler isn't called when the picture wasn't even accepted.
        if status != noErr { done(nil) }
    }

    private static func session(_ codec: VideoFormat.Codec, _ width: Int, _ height: Int) -> VTCompressionSession? {
        let hardware = codec == .hevc
            ? kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder
            : kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder
        var created: VTCompressionSession?
        VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: codec.type,
            encoderSpecification: [hardware: true] as CFDictionary, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard let session = created else { return nil }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            // Reordering would hold each picture back until a later one is done.
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: true,
            // Nothing gets lost on the way, so only the first picture has to stand alone.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 1_000_000,
            kVTCompressionPropertyKey_ExpectedFrameRate: 60,
            kVTCompressionPropertyKey_AverageBitRate: bitsPerSecond,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            // sRGB is what screens are drawn in. Video's usual 709 curve is read back
            // differently from how capture writes it, and mid-tones end up too light.
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_sRGB,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        // One at a time: an encoder that lacks one of them still takes the others.
        for (key, value) in properties {
            VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
        }
        return session
    }
}

/// The shared Mac's end of a picture stream: compresses the newest picture whenever the
/// line has room and hands over the messages to send. Everything runs on `queue`.
public final class PictureSender {
    /// A picture sent while things moved is a bit soft, and a screen that then stands
    /// still brings no new one to replace it. So the last one is sent again a few times,
    /// and each adds the detail that's missing.
    private static let touchUps = 4
    private static let touchUpInterval: TimeInterval = 0.1

    private let queue: DispatchQueue
    private let send: (Message) -> Void
    private var encoder: VideoEncoder?
    private var format: VideoFormat?
    private var pacer = FramePacer()
    private var waiting: CVPixelBuffer?
    private var current: CVPixelBuffer?
    private var encoding = false
    private var touchUpsLeft = 0
    private var stopped = false

    public init(queue: DispatchQueue, send: @escaping (Message) -> Void) {
        self.queue = queue
        self.send = send
    }

    /// Replaces a picture still waiting for its turn: only the newest is worth sending.
    public func show(_ picture: CVPixelBuffer) {
        waiting = picture
        touchUpsLeft = Self.touchUps
        sendNext()
    }

    /// The viewer has the oldest picture that was underway.
    public func arrived() {
        pacer.arrived(Self.now)
        sendNext()
    }

    public func stop() {
        stopped = true
        waiting = nil
        current = nil
        encoder = nil
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func sendNext() {
        guard !stopped, !encoding, let picture = waiting, pacer.allows(Self.now) else { return }
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture)
        if encoder?.width != width || encoder?.height != height {
            encoder = VideoEncoder(width: width, height: height)
        }
        guard let encoder else { return }
        waiting = nil
        current = picture
        encoding = true
        encoder.encode(picture, at: Self.now) { [weak self] sample in
            guard let self else { return }
            self.queue.async { self.encoded(sample) }
        }
    }

    private func encoded(_ sample: CMSampleBuffer?) {
        encoding = false
        guard !stopped else { return }
        if let sample {
            transmit(sample)
        } else {
            // Sleep or a display change can take the encoder down. A new one starts over
            // with a picture that stands alone, and the touch-up below sends it.
            encoder = nil
        }
        if waiting == nil, touchUpsLeft > 0 {
            queue.asyncAfter(deadline: .now() + Self.touchUpInterval) { [weak self, current] in
                guard let self, let current, self.waiting == nil, self.current === current, !self.encoding else { return }
                self.touchUpsLeft -= 1
                self.waiting = current
                self.sendNext()
            }
        }
        sendNext()
    }

    private func transmit(_ sample: CMSampleBuffer) {
        guard let description = CMSampleBufferGetFormatDescription(sample), let format = VideoFormat(description),
              let block = CMSampleBufferGetDataBuffer(sample) else { return }
        if format != self.format {
            self.format = format
            send(.videoFormat(format))
        }
        var data = Data(count: CMBlockBufferGetDataLength(block))
        let status = data.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
        }
        guard status == noErr else { return }
        pacer.sent(data.count, at: Self.now)
        var start = 0
        while start < data.count {
            let end = min(start + Message.maxVideoBytes, data.count)
            send(.videoPart(data[start..<end], last: end == data.count))
            start = end
        }
    }
}

/// The viewer's end: puts the parts back together as something a decoder or an
/// `AVSampleBufferDisplayLayer` takes.
public final class PictureReceiver {
    /// Far above any real picture, so a broken peer can't fill the memory.
    private static let maxPicture = 16_000_000

    private var description: CMFormatDescription?
    private var parts = Data()

    public init() {}

    /// Returns false when the format makes no sense.
    public func use(_ format: VideoFormat) -> Bool {
        description = format.description()
        parts = Data()
        return description != nil
    }

    public enum Result {
        case incomplete
        case picture(CMSampleBuffer)
        case broken
    }

    public func add(_ part: Data, last: Bool) -> Result {
        guard let description, parts.count + part.count <= Self.maxPicture else { return .broken }
        parts.append(part)
        guard last else { return .incomplete }
        defer { parts = Data() }
        return Self.sample(parts, description).map(Result.picture) ?? .broken
    }

    private static func sample(_ data: Data, _ description: CMFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard !data.isEmpty,
              CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
                offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block,
              data.withUnsafeBytes({
                  CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
              }) == noErr else { return nil }
        var sample: CMSampleBuffer?
        var size = data.count
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: 1, sampleTimingEntryCount: 0,
            sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        // Show it the moment it's decoded; there's no clock to play along with.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}
