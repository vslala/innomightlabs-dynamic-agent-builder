import AVFoundation

/// Original background music made from a short description, so a video has a score that is the
/// person's to use. The notes are generated: a chord walk, a bass figure and drum patterns chosen
/// by the seed, thicker or thinner by each section's intensity. Pure apart from writing the file.
struct Score: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        var bars: Int
        /// 0 is a quiet bed; 3 is everything at once.
        var intensity: Int
    }

    static let longest: TimeInterval = 240
    static let rate = 44_100.0

    var bpm: Double
    var sections: [Section]
    var seed: UInt64
    /// The home note, as a MIDI number; 45 is the A below middle C's octave.
    var root: Int

    init(bpm: Double = 120, sections: [Section], seed: UInt64 = 1, root: Int = 45) {
        self.bpm = min(180, max(60, bpm))
        self.sections = sections.map { Section(bars: min(64, max(1, $0.bars)), intensity: min(3, max(0, $0.intensity))) }
        self.seed = seed
        self.root = min(57, max(36, root))
    }

    var bar: TimeInterval { 240 / bpm }
    var duration: TimeInterval { min(Self.longest, sections.reduce(0) { $0 + Double($1.bars) * bar } + 1.5) }

    func samples() -> [Float] {
        var out = [Float](repeating: 0, count: Int(duration * Self.rate))
        var random = Noise(seed: seed &* 2_654_435_761 | 1)
        // Degrees of the natural minor scale the chords walk over, starting and returning home.
        let walks = [[0, 5, 3, 4], [0, 3, 5, 6], [0, 6, 5, 4], [0, 2, 6, 3]]
        let walk = walks[Int(seed % UInt64(walks.count))]
        let scale = [0, 2, 3, 5, 7, 8, 10]
        func pitch(_ degree: Int, octave: Int = 0) -> Double {
            let note = root + scale[((degree % 7) + 7) % 7] + 12 * (octave + Int((Double(degree) / 7).rounded(.down)))
            return 440 * pow(2, Double(note - 69) / 12)
        }
        // Sixteen steps to a bar; which of them the bass and the lead play.
        let bassSteps = [0, 3, 6, 8, 10, 14].filter { $0 == 0 || random.unit() > 0.2 }
        let lead = (0..<16).map { _ in random.unit() > 0.45 ? Int(random.unit() * 7) : nil }

        var start = 0.0
        var number = 0
        for (index, section) in sections.enumerated() {
            let loud = section.intensity
            for bar in 0..<section.bars {
                guard start < duration - 1 else { break }
                let step = self.bar / 16
                let degree = walk[(number / 2) % walk.count]
                let isLast = bar == section.bars - 1 && index < sections.count - 1
                // A held chord underneath everything.
                for interval in [0, 2, 4] {
                    Self.tone(&out, at: start, for: self.bar * 1.05, frequency: pitch(degree + interval, octave: 1),
                              gain: 0.035, attack: 0.25, release: 0.3, shape: .soft)
                }
                if loud >= 1 {
                    for s in bassSteps {
                        Self.tone(&out, at: start + Double(s) * step, for: step * 1.8, frequency: pitch(degree, octave: -1),
                                  gain: 0.17, attack: 0.005, release: 0.08, shape: .rich)
                    }
                }
                if loud >= 2 {
                    for beat in 0..<4 {
                        Self.kick(&out, at: start + Double(beat * 4) * step, gain: 0.5)
                        if beat % 2 == 1 { Self.hiss(&out, at: start + Double(beat * 4) * step, for: 0.18, gain: 0.2, decay: 24, random: &random) }
                    }
                    for s in stride(from: 2, to: 16, by: loud >= 3 ? 2 : 4) {
                        Self.hiss(&out, at: start + Double(s) * step, for: 0.05, gain: 0.07, decay: 90, random: &random)
                    }
                } else if loud == 1 {
                    Self.drum(&out, at: start, gain: 0.3)
                    Self.drum(&out, at: start + 10 * step, gain: 0.2)
                }
                if loud >= 3 {
                    for (s, note) in lead.enumerated() {
                        guard let note else { continue }
                        Self.tone(&out, at: start + Double(s) * step, for: step * 1.4, frequency: pitch(degree + note, octave: 2),
                                  gain: 0.05, attack: 0.004, release: 0.1, shape: .bright)
                    }
                    Self.drum(&out, at: start + 14 * step, gain: 0.35)
                }
                // A roll into the next section.
                if isLast {
                    for s in 8..<16 { Self.drum(&out, at: start + Double(s) * step, gain: 0.12 + Double(s - 8) * 0.035) }
                }
                start += self.bar
                number += 1
            }
        }
        // Soft clipping keeps the loud sections together without distortion at the peaks.
        return out.map { tanh($0 * 1.15) * 0.85 }
    }

    func write(to url: URL) throws {
        let samples = samples()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    // MARK: - Instruments

    private enum Shape { case soft, rich, bright }

    private static func add(_ out: inout [Float], at start: Double, for seconds: Double, _ sample: (Double) -> Double) {
        let first = Int(start * rate)
        for i in 0..<Int(seconds * rate) where first + i >= 0 && first + i < out.count {
            out[first + i] += Float(sample(Double(i) / rate))
        }
    }

    private static func tone(
        _ out: inout [Float], at start: Double, for seconds: Double, frequency: Double, gain: Double,
        attack: Double, release: Double, shape: Shape
    ) {
        let turn = 2 * Double.pi * frequency
        add(&out, at: start, for: seconds) { t in
            let envelope = min(1, t / attack) * min(1, (seconds - t) / release) * gain
            let wave: Double = switch shape {
            case .soft: sin(turn * t) + 0.3 * sin(turn * 1.006 * t * 2)
            case .rich: sin(turn * t) + 0.45 * sin(turn * 2 * t) + 0.22 * sin(turn * 3 * t)
            case .bright: (sin(turn * t) + 0.5 * sin(turn * 3 * t) + 0.3 * sin(turn * 5 * t)) * exp(-t * 7)
            }
            return wave * envelope
        }
    }

    private static func kick(_ out: inout [Float], at start: Double, gain: Double) {
        add(&out, at: start, for: 0.22) { t in sin(2 * .pi * (48 * t + 3.2 * (1 - exp(-t * 32)))) * exp(-t * 16) * gain }
    }

    /// A deep hand drum.
    private static func drum(_ out: inout [Float], at start: Double, gain: Double) {
        add(&out, at: start, for: 0.6) { t in
            (sin(2 * .pi * (72 * t + 1.6 * (1 - exp(-t * 18)))) + 0.3 * sin(2 * .pi * 151 * t) * exp(-t * 20)) * exp(-t * 7) * gain
        }
    }

    private static func hiss(_ out: inout [Float], at start: Double, for seconds: Double, gain: Double, decay: Double, random: inout Noise) {
        var last = 0.0
        var noise = random
        add(&out, at: start, for: seconds) { t in
            let raw = noise.unit() * 2 - 1
            let high = raw - last
            last = raw
            return high * exp(-t * decay) * gain
        }
        random = noise
    }

    private struct Noise {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func unit() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state % 1_000_000) / 1_000_000
        }
    }
}
