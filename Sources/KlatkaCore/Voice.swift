import Accelerate
import AudioToolbox
import AVFoundation
import SoundAnalysis

/// Keeps the people in a clip and takes away what plays around them: music from a radio, wind, traffic.
/// Two songs at once is the ugliest thing a film can do. Apple's sound isolation, on this Mac.
public enum Voice {
    static func alone(_ x: [Float], rate: Double) -> [Float]? {
        guard x.count > 2400, let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1), let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(x.count)) else { return nil }
        b.frameLength = b.frameCapacity; x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        let d = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard AudioComponentFindNext(nil, [d]) != nil else { return nil }
        let e = AVAudioEngine(), n = AVAudioPlayerNode(), u = AVAudioUnitEffect(audioComponentDescription: d)
        e.attach(n); e.attach(u); e.connect(n, to: u, format: fmt); e.connect(u, to: e.mainMixerNode, format: fmt)
        do { try e.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096); try e.start() } catch { return nil }
        n.scheduleBuffer(b); n.play(); defer { n.stop(); e.stop() }
        var o: [Float] = []; o.reserveCapacity(x.count + 4096)
        guard let r = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4096) else { return nil }
        while o.count < x.count { guard (try? e.renderOffline(4096, to: r)) == .success, r.frameLength > 0 else { return nil }; o += UnsafeBufferPointer(start: r.floatChannelData![0], count: Int(r.frameLength)) }
        return Array(o.prefix(x.count))
    }

    /// What can be heard: the highest confidence for each kind of sound.
    public static func hear(_ x: [Float], rate: Double) -> [String: Double] {
        guard x.count > Int(rate / 2), let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1), let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(x.count)), let q = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return [:] }
        b.frameLength = b.frameCapacity; x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        final class Ear: NSObject, SNResultsObserving {
            var m: [String: Double] = [:]
            func request(_ r: SNRequest, didProduce x: SNResult) { for c in (x as? SNClassificationResult)?.classifications ?? [] where c.confidence > 0.05 { let k = Analyzer.soundGroups[c.identifier] ?? c.identifier; m[k] = max(m[k] ?? 0, c.confidence) } }
        }
        // short windows, or a laugh of a second is missed
        q.windowDuration = CMTime(seconds: min(1.5, Double(x.count) / rate), preferredTimescale: 48000); q.overlapFactor = 0.5
        let a = SNAudioStreamAnalyzer(format: fmt), e = Ear()
        guard (try? a.add(q, withObserver: e)) != nil else { return [:] }
        a.analyze(b, atAudioFramePosition: 0); a.completeAnalysis(); return e.m
    }

    /// Both channels cleaned; a little of the room stays, so nobody sounds cut out.
    /// The isolation only knows speech. It takes laughter and cheering away with the noise, so it is used only where another song plays or the wind blows.
    public static func clean(_ v: [[Float]], rate: Double) -> [[Float]] {
        guard v.count == 2 else { return v }
        let h = hear(v[0], rate: rate), song = h["music"] ?? 0, sung = h["singing"] ?? 0, wind = h["wind"] ?? 0
        // someone who sings without a band is no second song
        let other = song > 0.35 && song > sung * 1.2
        guard other || wind > 0.5 else { return v }
        guard let a = alone(v[0], rate: rate), let b = v[0] == v[1] ? a : alone(v[1], rate: rate) else { return v }
        let raw = max(vDSP.rootMeanSquare(v[0]), 1e-6), voice = vDSP.rootMeanSquare(a)
        // nobody in it (water, birds, a crowd far away): this is atmosphere, leave it
        if voice < raw * 0.018 { return v.map { vDSP.multiply(other ? 0.12 : 0.5, $0) } }
        return [vDSP.add(a, vDSP.multiply(0.10, v[0])), vDSP.add(b, vDSP.multiply(0.10, v[1]))]
    }
}
