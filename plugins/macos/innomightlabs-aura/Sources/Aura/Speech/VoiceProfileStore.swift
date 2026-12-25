import Foundation

/// The person's voice, as kept between launches.
struct VoiceProfile: Codable, Equatable, Sendable {
    var createdAt: Date
    /// Nil until they have picked one by ear.
    var style: VoiceStyle?
    /// Learn from the longer sample, when there is one. Optional, so a voice saved before there
    /// were longer samples still loads.
    var prefersLongSample: Bool?

    var usesLongSample: Bool { prefersLongSample ?? false }
}

/// One folder holding the voice: the reference audio the model learns from (and sometimes a
/// longer one), the profile, and a sample spoken in each style. It never leaves the Mac, and
/// deleting the folder forgets it.
struct VoiceProfileStore: Sendable {
    let directory: URL

    init(directory: URL = VoiceProfileStore.defaultDirectory) {
        self.directory = directory
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aura/Voice", isDirectory: true)
    }

    var referenceURL: URL { directory.appendingPathComponent("reference.wav") }

    var longReferenceURL: URL { directory.appendingPathComponent("reference-long.wav") }

    var hasLongSample: Bool { FileManager.default.fileExists(atPath: longReferenceURL.path) }

    /// The audio this profile's voice is to be learnt from.
    func reference(for profile: VoiceProfile) -> URL {
        profile.usesLongSample && hasLongSample ? longReferenceURL : referenceURL
    }

    func sampleURL(_ style: VoiceStyle) -> URL {
        directory.appendingPathComponent("style-\(style.rawValue).m4a")
    }

    private var profileURL: URL { directory.appendingPathComponent("profile.json") }

    /// Nil when there is no voice, or what is there cannot be used.
    func load() -> VoiceProfile? {
        guard FileManager.default.fileExists(atPath: referenceURL.path),
              let data = try? Data(contentsOf: profileURL)
        else { return nil }
        return try? JSONDecoder().decode(VoiceProfile.self, from: data)
    }

    /// Replaces any voice already there, along with everything spoken from it.
    func create(reference: [Float], longReference: [Float]? = nil) throws -> VoiceProfile {
        try delete()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try SpeechAudioFile.writeWAV(reference, to: referenceURL)
        if let longReference { try SpeechAudioFile.writeWAV(longReference, to: longReferenceURL) }
        let profile = VoiceProfile(createdAt: Date(), style: nil)
        try save(profile)
        return profile
    }

    func save(_ profile: VoiceProfile) throws {
        try JSONEncoder().encode(profile).write(to: profileURL, options: .atomic)
    }

    func delete() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}
