import AVFoundation
import Foundation

/// The sound effects that can be put on a video: Aura's own, made from scratch so they can be
/// shared freely, and the person's files, which every project sees.
struct SoundLibrary: Equatable, Sendable {
    struct Sound: Equatable, Identifiable, Sendable {
        let name: String
        /// The person's file. Nil for one of Aura's.
        let file: URL?
        var id: String { name }
    }

    enum LibraryError: LocalizedError {
        case unknown(String, known: [String])
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unknown(let name, let known): "There is no sound called \(name). Sounds: \(known.joined(separator: ", "))."
            case .unreadable(let file): "\(file) could not be read as a sound."
            }
        }
    }

    static let extensions: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "caf", "aac"]

    /// Where the person's own sounds are kept, where they can also add them in Finder.
    let folder: URL

    init(folder: URL = SessionFolder.defaultBaseDirectory.appendingPathComponent("Sounds", isDirectory: true)) {
        self.folder = folder
    }

    var sounds: [Sound] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { Self.extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let own = files.map { Sound(name: $0.deletingPathExtension().lastPathComponent, file: $0) }
        let taken = Set(own.map(\.name))
        return own + SoundSynth.allCases.filter { !taken.contains($0.rawValue) }.map { Sound(name: $0.rawValue, file: nil) }
    }

    /// Copies a file into the library. The same file added again is not copied twice.
    @discardableResult
    func add(_ file: URL) throws -> Sound {
        guard (try? AVAudioFile(forReading: file)) != nil else { throw LibraryError.unreadable(file.lastPathComponent) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = file.deletingPathExtension().lastPathComponent
        var copy = folder.appendingPathComponent(file.lastPathComponent)
        var number = 2
        while FileManager.default.fileExists(atPath: copy.path) && !FileManager.default.contentsEqual(atPath: copy.path, andPath: file.path) {
            copy = folder.appendingPathComponent("\(name) \(number).\(file.pathExtension)")
            number += 1
        }
        if !FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.copyItem(at: file, to: copy) }
        return Sound(name: copy.deletingPathExtension().lastPathComponent, file: copy)
    }

    /// Makes an effect's own copy of a sound in `folder`.
    /// - Returns: the effect, ready to go into an edit.
    func make(_ effect: SoundEffect, in folder: URL) throws -> SoundEffect {
        guard let sound = sounds.first(where: { $0.name.caseInsensitiveCompare(effect.name) == .orderedSame }) else {
            throw LibraryError.unknown(effect.name, known: sounds.map(\.name))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var made = effect
        made.name = sound.name
        made.file = "\(effect.id.uuidString).\(sound.file?.pathExtension ?? "wav")"
        let copy = folder.appendingPathComponent(made.file)
        try? FileManager.default.removeItem(at: copy)
        if let file = sound.file {
            try FileManager.default.copyItem(at: file, to: copy)
        } else if let synth = SoundSynth(rawValue: sound.name) {
            try synth.write(to: copy)
        }
        let audio = try AVAudioFile(forReading: copy)
        made.duration = Double(audio.length) / audio.processingFormat.sampleRate
        return made
    }
}

/// Aura's sounds, computed rather than recorded, so there is no licence to carry.
enum SoundSynth: String, CaseIterable, Sendable {
    case click, pop, whoosh, pen, typing, chime, success, hit, boom

    private static let rate = 44_100.0

    func write(to url: URL) throws {
        let samples = samples()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    func samples() -> [Float] {
        var noise = Noise()
        switch self {
        case .click:
            return render(0.05) { t in sin(2 * .pi * 2_200 * t) * exp(-t * 160) * 0.5 }
        case .pop:
            return render(0.12) { t in sin(2 * .pi * (420 + 900 * t / 0.12) * t) * exp(-t * 38) * 0.6 }
        case .whoosh:
            var smooth = 0.0
            return render(0.6) { t in
                // Noise through a filter that opens and closes again.
                let shape = sin(.pi * t / 0.6)
                smooth += (noise.next() - smooth) * (0.03 + 0.25 * shape)
                return smooth * shape * shape * 1.2
            }
        case .pen:
            var smooth = 0.0
            return render(0.9) { t in
                let raw = noise.next()
                smooth += (raw - smooth) * 0.35
                // Short strokes with a breath between them.
                let stroke = max(0, sin(2 * .pi * 5.5 * t)) * min(1, t * 20) * min(1, (0.9 - t) * 8)
                return (raw - smooth) * stroke * 0.28
            }
        case .typing:
            let keys = [0.0, 0.13, 0.22, 0.37, 0.45, 0.6, 0.71]
            return render(0.8) { t in
                guard let key = keys.last(where: { $0 <= t }) else { return 0 }
                return noise.next() * exp(-(t - key) * 220) * 0.35
            }
        case .chime:
            return render(1.1) { t in (sin(2 * .pi * 880 * t) + 0.5 * sin(2 * .pi * 1_318.5 * t)) * exp(-t * 4) * 0.3 }
        case .hit:
            // A blow landing: a slap of noise over a low thud that drops in pitch.
            return render(0.22) { t in
                noise.next() * exp(-t * 90) * 0.36 + sin(2 * .pi * (150 - 260 * t) * t) * exp(-t * 22) * 0.58
            }
        case .boom:
            var smooth = 0.0
            return render(1.2) { t in
                smooth += (noise.next() - smooth) * 0.02
                return (sin(2 * .pi * (62 - 18 * t) * t) * 0.7 + smooth * 2.2) * exp(-t * 3.6) * min(1, t * 300)
            }
        case .success:
            return render(0.9) { t in
                let note = t < 0.14 ? (659.3, t) : (987.8, t - 0.14)
                return sin(2 * .pi * note.0 * note.1) * exp(-note.1 * 6) * min(1, note.1 * 200) * 0.4
            }
        }
    }

    private func render(_ seconds: Double, _ sample: (Double) -> Double) -> [Float] {
        let count = Int(seconds * Self.rate)
        return (0..<count).map { index in
            // The last few milliseconds fade, so nothing ends on a click.
            let tail = min(1, Double(count - index) / (0.005 * Self.rate))
            return Float(sample(Double(index) / Self.rate) * tail)
        }
    }

    /// Repeatable noise, so a sound is the same every time it is made.
    private struct Noise {
        private var state: UInt64 = 0x2545_F491_4F6C_DD1D
        mutating func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state % 2_000_001) / 1_000_000 - 1
        }
    }
}
