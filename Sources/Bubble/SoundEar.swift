import Accelerate
import AVFoundation
import SoundAnalysis

/// Hears sounds that aren't words: the 300 or so this Mac knows by itself (finger snap, clap, whistle, knock) and the
/// ones the user taught by making them a few times (a tongue click). All of it happens on this Mac, and no sound is kept.
/// Everything runs on the queue the sound is given on.
final class SoundEar: NSObject, SNResultsObserving, @unchecked Sendable {
    static let rate = 16_000.0
    /// Mono, 16 kHz.
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

    /// What a taught sound looks like: a few examples of it.
    struct Taught: Codable, Equatable {
        var name: String
        var prints: [SoundPrint]
        /// How different a sound may be and still count.
        var limit: Float
    }

    /// Built-in sounds by the Mac's own name, and taught ones by theirs. How sure it was, 0 to 1.
    var onSound: ((String, Double) -> Void)?
    /// Every single short sound, for teaching.
    var onPrint: ((SoundPrint) -> Void)?

    private let known: Set<String>, taught: [Taught]
    private var analyzer: SNAudioStreamAnalyzer?
    private var at: AVAudioFramePosition = 0
    /// When each built-in sound was last heard, in seconds of sound. It has to stop before it counts again.
    private var last: [String: Double] = [:]
    private var cutter = Cutter()

    /// These are heard well enough on their own; for the rest the Mac has to be surer.
    static let sure = 0.8

    /// `known`: which built-in sounds to listen for.
    init(known: Set<String>, taught: [Taught], printing: Bool = false) throws {
        self.known = known
        self.taught = taught
        super.init()
        guard !known.isEmpty else { return }
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        // Half a second is the shortest it can take: a snap is told within a third of a second or so.
        request.windowDuration = CMTime(seconds: 0.5, preferredTimescale: 16_000)
        request.overlapFactor = 0.8
        let analyzer = SNAudioStreamAnalyzer(format: Self.format)
        try analyzer.add(request, withObserver: self)
        self.analyzer = analyzer
    }

    static let builtIn: [String] = ((try? SNClassifySoundRequest(classifierIdentifier: .version1))?.knownClassifications ?? []).sorted()

    func hear(_ sound: AVAudioPCMBuffer) {
        analyzer?.analyze(sound, atAudioFramePosition: at)
        at += AVAudioFramePosition(sound.frameLength)
        guard let data = sound.floatChannelData?[0], onPrint != nil || !taught.isEmpty else { return }
        cutter.take(UnsafeBufferPointer(start: data, count: Int(sound.frameLength))) { print in
            self.onPrint?(print)
            // The nearest one wins, so two taught sounds don't both answer.
            let best = self.taught.map { ($0, $0.prints.map { $0.distance(to: print) }.min() ?? 1) }.min { $0.1 / $0.0.limit < $1.1 / $1.0.limit }
            if let best, best.1 <= best.0.limit { self.onSound?(best.0.name, Double(1 - best.1)) }
        }
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let now = result.timeRange.start.seconds
        let speech = result.classification(forIdentifier: "speech")?.confidence ?? 0
        for name in known {
            let sure = result.classification(forIdentifier: name)?.confidence ?? 0
            // While somebody talks, a "t" or a "k" can look like a snap, so it has to be all but certain.
            guard sure >= (name != "speech" && speech > 0.5 ? 0.95 : Self.sure) else { continue }
            // One sound is in several looks in a row.
            let again = now - (last[name] ?? -9) > 0.55
            last[name] = now
            if again { onSound?(name, sure) }
        }
    }
}

/// The shape of one short sound: how loud it is at each height over a third of a second, whatever its volume.
struct SoundPrint: Codable, Equatable {
    static let bands = 24, steps = 26
    var cells: [Float]

    /// 0 for the same, about 0.3 for something quite different. One may start a moment later than the other.
    func distance(to other: SoundPrint) -> Float {
        guard cells.count == Self.bands * Self.steps, other.cells.count == cells.count else { return 1 }
        var best = Float.infinity
        for shift in -2...2 {
            var sum: Float = 0, count: Float = 0
            for step in max(0, shift)..<min(Self.steps, Self.steps + shift) {
                for band in 0..<Self.bands {
                    let a = cells[step * Self.bands + band], b = other.cells[(step - shift) * Self.bands + band]
                    // Where both are silent says nothing.
                    let weight = max(a, b)
                    sum += abs(a - b) * weight
                    count += weight
                }
            }
            if count > 0 { best = min(best, sum / count) }
        }
        return best
    }

    /// How far apart the examples may be, and what follows from it for later. Nil when they are not the same sound.
    static func limit(_ prints: [SoundPrint]) -> Float? {
        var worst: Float = 0
        for i in prints.indices {
            let near = prints.indices.filter { $0 != i }.map { prints[i].distance(to: prints[$0]) }.min() ?? 0
            worst = max(worst, near)
        }
        return worst > 0.34 ? nil : min(max(worst * 1.25, 0.2), 0.34)
    }
}

/// Cuts single sounds out of the stream: something clearly louder than just before.
private struct Cutter {
    private static let hop = 160, size = 400
    private var samples: [Float] = []
    private var floor: Float = 1e-3
    private var levels: [Float] = []
    /// Frames of the sound being taken in, from a little before it began.
    private var taking: [[Float]]?
    private var recent: [[Float]] = []
    private var rest = 0
    private let spectrum = Spectrum()

    mutating func take(_ new: UnsafeBufferPointer<Float>, found: (SoundPrint) -> Void) {
        samples.append(contentsOf: new)
        var start = 0
        while start + Self.size <= samples.count {
            let frame = Array(samples[start..<start + Self.size])
            start += Self.hop
            // The newest part alone, so the beginning is found to a hundredth of a second.
            let level = vDSP.rootMeanSquare(frame.suffix(Self.hop))
            let bands = spectrum.bands(frame)
            if var all = taking {
                all.append(bands)
                if all.count >= SoundPrint.steps {
                    found(Self.shape(all))
                    taking = nil
                    rest = 6
                } else { taking = all }
            } else {
                let before = levels.suffix(8).reduce(0, +) / Float(max(1, min(8, levels.count)))
                if rest > 0 { rest -= 1 }
                else if levels.count >= 8, level > 0.006, level > floor * 5, level > before * 3 { taking = recent.suffix(2) + [bands] }
            }
            // The room's own noise: falls at once, rises slowly.
            floor = level < floor ? max(level, 1e-4) : floor * 1.004
            levels.append(level)
            if levels.count > 8 { levels.removeFirst() }
            recent.append(bands)
            if recent.count > 2 { recent.removeFirst() }
        }
        samples.removeFirst(start)
    }

    /// Against its own loudest spot; 45 dB below that is silence.
    private static func shape(_ frames: [[Float]]) -> SoundPrint {
        let all = frames.prefix(SoundPrint.steps).flatMap { $0 }
        let top = all.max() ?? 0
        return SoundPrint(cells: all.map { max(0, 1 + ($0 - top) / 45) })
    }
}

/// Loudness in decibels at 24 heights from 150 to 7600 Hz, spaced the way ears hear.
private final class Spectrum {
    private let fft = vDSP.FFT(log2n: 9, radix: .radix2, ofType: DSPSplitComplex.self)!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 400, isHalfWindow: false)
    private let edges: [Int] = {
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        let low = mel(150), high = mel(7600)
        return (0...SoundPrint.bands).map { i in
            let f = 700 * (pow(10, (low + (high - low) * Double(i) / Double(SoundPrint.bands)) / 2595) - 1)
            return Int((f / SoundEar.rate * 512).rounded())
        }
    }()

    func bands(_ frame: [Float]) -> [Float] {
        var data = vDSP.multiply(frame, window) + [Float](repeating: 0, count: 112)
        var real = [Float](repeating: 0, count: 256), imaginary = real, power = real
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                data.withUnsafeMutableBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, 256) }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }
        return (0..<SoundPrint.bands).map { b in
            let from = edges[b], to = max(from + 1, edges[b + 1])
            return 10 * log10(power[from..<to].reduce(0, +) / Float(to - from) + 1e-7)
        }
    }
}
