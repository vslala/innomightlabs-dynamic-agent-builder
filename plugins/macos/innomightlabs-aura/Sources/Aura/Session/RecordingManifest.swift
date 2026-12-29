import Foundation

struct BrowserTakeMetadata: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case recording, finished, stopped, failed }
    var specID: UUID
    var revision: Int
    var status: Status = .recording
    /// A fixed diagnostic code, never a page value or a host error containing private content.
    var failureReason: String? = nil
}

/// What the user asked to record when the session *started*, as distinct from what came back.
///
/// **Behaviour is never derived from this.** The editor decides what it can do from the files
/// that actually exist (`SourceTrackProbe.probeAll`), which is the only honest source: a
/// requested camera track can still come back empty if the device was unplugged mid-recording,
/// and a manifest-driven editor would then offer camera controls for a track with no frames.
/// The manifest is for *explanation* — "Camera was recording but produced no frames" instead of
/// silently promoting the camera-less composition — and for making a session folder
/// self-describing.
///
/// `profile` is not rewritten when `RecordingController.switchProfile` changes what is being
/// recorded mid-session — it stays the profile the session *started* with. Every in-session
/// change is a `profile_changed` event in `events.jsonl`, and the files themselves are what the
/// editor actually reads.
struct RecordingManifest: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var profile: RecordingProfile
    var startedAt: Date
    /// Display names, for labels and diagnostics. Not identifiers: devices come and go, and
    /// nothing is ever resolved from these.
    var screenTargetName: String?
    var cameraName: String?
    var microphoneName: String?
    var browserTake: BrowserTakeMetadata? = nil
    /// How late a filmed browser's picture ran behind the clock.
    var pictureDelay: TimeInterval? = nil

    init(
        schemaVersion: Int = currentSchemaVersion,
        profile: RecordingProfile,
        startedAt: Date,
        screenTargetName: String? = nil,
        cameraName: String? = nil,
        microphoneName: String? = nil,
        browserTake: BrowserTakeMetadata? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.profile = profile
        self.startedAt = startedAt
        self.screenTargetName = screenTargetName
        self.cameraName = cameraName
        self.microphoneName = microphoneName
        self.browserTake = browserTake
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func write(to url: URL) throws {
        let data = try Self.makeEncoder().encode(self)
        try data.write(to: url, options: .atomic)
    }

    /// `nil` for a missing or malformed file — every pre-Phase-6 session has no
    /// `recording.json`, and that must not be a load failure.
    static func load(from url: URL) -> RecordingManifest? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.makeDecoder().decode(RecordingManifest.self, from: data)
    }
}
