import AVFoundation
import Foundation
#if canImport(MusicUnderstanding)
import MusicUnderstanding
#endif

@objc(SGMusicUnderstanding)
final class SGMusicUnderstanding: NSObject {
    @objc static var available: Bool {
        #if canImport(MusicUnderstanding)
        if #available(iOS 27.0, *) { return true }
        #endif
        return false
    }

    @objc(analyzeURL:sourceOffset:duration:completion:)
    static func analyze(url: URL, offset: Double, duration: Double,
                        completion: @escaping (NSDictionary?) -> Void) {
        #if canImport(MusicUnderstanding)
        if #available(iOS 27.0, *) {
            Task.detached(priority: .utility) {
                let map = try? await read(url, offset: offset, duration: duration)
                completion(map)
            }
            return
        }
        #endif
        completion(nil)
    }

    #if canImport(MusicUnderstanding)
    @available(iOS 27.0, *)
    private static func read(_ url: URL, offset: Double, duration: Double) async throws -> NSDictionary? {
        guard url.isFileURL, offset.isFinite, abs(offset) <= 0.5,
              duration.isFinite, (4...900).contains(duration) else { return nil }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let sourceEnd = try await asset.load(.duration).seconds + offset
        guard sourceEnd.isFinite, abs(sourceEnd - duration) <= 0.5 else { return nil }
        let session = try await MusicUnderstandingSession(asset: asset)
        let deadline = Task {
            try await Task.sleep(for: .seconds(120))
            await session.cancel()
        }
        defer { deadline.cancel() }
        let result = try await session.analyze()
        func starts(_ times: [CMTime]) -> [Double] {
            var sorted: [Double] = []
            for time in times {
                let t = time.seconds + offset
                guard t.isFinite, t >= -0.5, t < duration else { continue }
                let bounded = max(0, t)
                if let last = sorted.last, bounded <= last { continue }
                sorted.append(bounded)
            }
            return sorted
        }
        func bounds(_ range: CMTimeRange) -> (Double, Double)? {
            let a = range.start.seconds + offset, b = range.end.seconds + offset
            guard a.isFinite, b.isFinite, min(duration, b) > max(0, a) else { return nil }
            return (max(0, a), min(duration, b))
        }
        var map: [String: Any] = ["sourceEnd": sourceEnd]
        if let keys = result.key {
            // Enharmonic spellings share one pitch class, starting at C.
            let pitchClasses: [KeyResult.Tonic: Int] = [.c: 0, .cSharp: 1, .dFlat: 1, .d: 2,
                .dSharp: 3, .eFlat: 3, .e: 4, .f: 5, .fSharp: 6, .gFlat: 6, .g: 7,
                .gSharp: 8, .aFlat: 8, .a: 9, .aSharp: 10, .bFlat: 10, .b: 11]
            map["keyRanges"] = keys.ranges.compactMap { key -> [String: Any]? in
                guard let (start, end) = bounds(key.range), let pitch = pitchClasses[key.value.tonic] else { return nil }
                let minor: Bool
                switch key.value.mode {
                case .major: minor = false
                case .minor: minor = true
                @unknown default: return nil
                }
                return ["start": start, "end": end, "tonic": pitch, "minor": minor]
            }
        }
        if let pace = result.pace {
            map["paceRanges"] = pace.ranges.compactMap { item -> [String: Double]? in
                guard let (start, end) = bounds(item.range), item.value.isFinite, item.value > 0 else { return nil }
                return ["start": start, "end": end, "value": item.value]
            }
        }
        if let loudness = result.loudness {
            var sampled: [[String: Double]] = []
            var previousSecond = -1
            for item in loudness.shortTerm {
                let t = item.time.seconds + offset
                guard t.isFinite, t >= 0, t < duration, item.value.isFinite, Int(t) > previousSecond else { continue }
                previousSecond = Int(t)
                sampled.append(["time": t, "value": Double(item.value)])
            }
            map["shortTermLoudness"] = sampled
        }
        if let structure = result.structure {
            map["phraseStarts"] = starts(structure.phrases.map(\.start))
            map["sectionStarts"] = starts(structure.sections.map(\.start))
        }
        if let rhythm = result.rhythm {
            map["barStarts"] = starts(rhythm.bars)
            if let bpm = rhythm.beatsPerMinute, bpm.isFinite, (25...320).contains(bpm) { map["bpm"] = bpm }
        }
        if let instruments = result.instrumentActivity {
            if let ranges = instruments.ranges[.vocal] {
                map["vocals"] = ranges.compactMap { range -> [String: Double]? in
                    guard let (start, end) = bounds(range) else { return nil }
                    return ["start": start, "end": end, "weight": 0.85]
                }
            }
            // Preserve measured quiet and leave gaps in evidence where the model returned no samples.
            let channels: [(InstrumentActivityResult.Instrument, String)] = [(.drum, "drumActivity"), (.bass, "bassActivity"), (.vocal, "vocalActivity")]
            for (instrument, name) in channels {
                guard let samples = instruments.activity[instrument], !samples.isEmpty else { continue }
                var bins = Array(repeating: (time: 0.0, total: 0.0, count: 0), count: Int(ceil(duration)))
                for sample in samples {
                    let time = sample.time.seconds + offset
                    guard time.isFinite, time >= 0, time < duration,
                          sample.value.isFinite, (0...1).contains(sample.value) else { continue }
                    let i = Int(time)
                    bins[i].time += time
                    bins[i].total += Double(sample.value)
                    bins[i].count += 1
                }
                let envelope = bins.compactMap { bin -> [String: Double]? in
                    guard bin.count > 0 else { return nil }
                    let n = Double(bin.count)
                    return ["time": bin.time / n, "value": bin.total / n]
                }
                if !envelope.isEmpty { map[name] = envelope }
            }
        }
        return map.count > 1 ? map as NSDictionary : nil
    }
    #endif
}
