import Foundation

/// Only one browser can have a profile open. Whoever wants one asks here, and the holder lets go
/// if it can: an idle explorer does, a recording or a sign-in window does not.
@MainActor
final class ProfileLeases {
    static let shared = ProfileLeases()

    struct Busy: LocalizedError {
        var errorDescription: String? {
            "Aura's browser is busy with a recording, another project or a sign-in window. Try again when that is done."
        }
    }

    typealias LetGo = @MainActor () async -> Bool

    private var holders: [String: (id: UUID, letGo: LetGo)] = [:]

    /// - Parameter letGo: closes what the holder has open and says whether it did.
    func claim(_ profile: URL, letGo: @escaping LetGo = { false }) async throws -> UUID {
        let key = profile.standardizedFileURL.path
        if let holder = holders[key] {
            guard await holder.letGo() else { throw Busy() }
            if holders[key]?.id == holder.id { holders[key] = nil }
        }
        // Someone else may have taken it while the holder was closing.
        guard holders[key] == nil else { throw Busy() }
        let id = UUID()
        holders[key] = (id, letGo)
        return id
    }

    func release(_ profile: URL, _ id: UUID) {
        let key = profile.standardizedFileURL.path
        if holders[key]?.id == id { holders[key] = nil }
    }
}
