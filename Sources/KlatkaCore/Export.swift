import AVFoundation
import Foundation
import Metal
import VideoToolbox

public enum Exporter {
    /// Offered in the app: the shorter side of the picture, and frames per second.
    public static let heights = [480, 720, 1080, 1440, 2160], rates = [24.0, 25, 30, 50, 60]
    private static func megabits(_ p: Project) -> Double { Double(p.width * p.height) / 8_294_400 * (p.fps > 40 ? 85 : 58) }
    /// How big the file will be, more or less.
    public static func bytes(_ p: Project) -> Int { Int((megabits(p) + 0.32) * 1_000_000 / 8 * p.duration) }

    /// Renders a project to a 10-bit HEVC file.
    public static func run(_ p: Project, to url: URL, from: Double = 0, to end: Double? = nil, progress: @escaping (Double) -> Void, cancelled: @escaping () -> Bool = { false }) throws {
        let r = try Renderer(project: p, final: true)
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mov" ? .mov : .mp4)
        let W = p.width, H = p.height
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: W, AVVideoHeightKey: H,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(megabits(p) * 1_000_000), AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoExpectedSourceFrameRateKey: Int(p.fps.rounded()), AVVideoMaxKeyFrameIntervalDurationKey: 2],
        ])
        v.expectsMediaDataInRealTime = false
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_ARGB2101010LEPacked, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
        w.add(v)
        let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Mixer.rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 320_000])
        a.expectsMediaDataInRealTime = false
        w.add(a)
        guard w.startWriting() else { throw w.error ?? KlatkaError("Cannot write \(url.lastPathComponent)") }
        w.startSession(atSourceTime: .zero)

        let t1 = min(end ?? p.duration, p.duration)
        // sound on its own thread; the writer interleaves
        let sound = Thread { [a] in
            defer { a.markAsFinished() }
            guard let m = try? Mixer.mix(p, final: true) else { return }
            var fmt: CMAudioFormatDescription?
            var d = AudioStreamBasicDescription(mSampleRate: Mixer.rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fmt)
            let s0 = Int(from * Mixer.rate), s1 = min(m[0].count, Int(t1 * Mixer.rate)), step = 8192
            var i = s0
            while i < s1, !cancelled() {
                while !a.isReadyForMoreMediaData { if cancelled() || w.status != .writing { return }; usleep(2000) }
                let n = min(step, s1 - i)
                var bb: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 8, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n * 8, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb)
                var il = [Float](repeating: 0, count: n * 2)
                for k in 0..<n { il[2 * k] = m[0][i + k]; il[2 * k + 1] = m[1][i + k] }
                il.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb!, offsetIntoDestination: 0, dataLength: n * 8) }
                var sb: CMSampleBuffer?
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bb!, formatDescription: fmt!, sampleCount: n, presentationTimeStamp: CMTime(value: Int64(i - s0), timescale: Int32(Mixer.rate)), packetDescriptions: nil, sampleBufferOut: &sb)
                if let sb { a.append(sb) }
                i += n
            }
        }
        sound.stackSize = 4 << 20; sound.start()

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, r.device, nil, &cache)
        let first = Int((from * p.fps).rounded()), count = Int(((t1 - from) * p.fps).rounded())
        let flight = DispatchSemaphore(value: 3), order = DispatchQueue(label: "klatka.append")
        let ts = Int32((p.fps * 1000).rounded())
        for f in 0..<count {
            if cancelled() { break }
            if w.status == .failed { break }
            flight.wait()
            autoreleasepool {
                let t = Double(first + f) / p.fps
                if f % 6 == 0 { r.prepare(from: t, ahead: 5) }
                var pb: CVPixelBuffer?
                while ad.pixelBufferPool == nil { usleep(1000) }
                CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
                guard let pb else { flight.signal(); return }
                var ct: CVMetalTexture?
                CVMetalTextureCacheCreateTextureFromImage(nil, cache!, pb, nil, .bgr10a2Unorm, W, H, 0, &ct)
                guard let ct, let tx = CVMetalTextureGetTexture(ct) else { flight.signal(); return }
                let cb = r.render(at: t, into: tx)
                order.async {
                    cb?.waitUntilCompleted(); _ = ct
                    while !v.isReadyForMoreMediaData { if w.status != .writing { flight.signal(); return }; usleep(500) }
                    ad.append(pb, withPresentationTime: CMTime(value: Int64(f) * 1000, timescale: ts))
                    flight.signal()
                }
            }
            if f % 10 == 0 { progress(Double(f) / Double(max(1, count))) }
        }
        order.sync {}
        v.markAsFinished()
        if cancelled() { w.cancelWriting(); try? FileManager.default.removeItem(at: url); return }
        let sem = DispatchSemaphore(value: 0)
        w.finishWriting { sem.signal() }
        sem.wait()
        if w.status != .completed { throw w.error ?? KlatkaError("The export failed") }
        progress(1)
    }
}
