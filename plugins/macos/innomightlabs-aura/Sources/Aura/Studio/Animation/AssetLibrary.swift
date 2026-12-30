import AgentKit
import Foundation

enum AssetKind: String, Codable, CaseIterable, Sendable {
    case character, motion, set, prop, sprite, combo
}

struct LibraryAsset: Equatable, Sendable {
    var kind: AssetKind
    var name: String
    var version: Int
    var description: String
    /// What the renderer reads. Its shape is the renderer's business, not Swift's.
    var content: JSONValue
    /// Files the content names, such as a character's model.
    var files: [URL] = []
    /// The video it was made for, if any.
    var project: String? = nil
    var thumbnail: URL? = nil

    /// Names exactly this version.
    var reference: String { "\(name)@\(version)" }
}

/// What animated scenes are made from: characters, motions, sets, props, sprites and combos of
/// choreography. Those Aura ships and those saved since, shared by every project.
///
/// Saving never overwrites. It adds a version, so a scene that named `vesper@2` still looks the
/// same after `vesper` has been improved.
struct AssetLibrary: Sendable {
    enum LibraryError: LocalizedError {
        case missing(AssetKind, String, known: [String])
        case badName

        var errorDescription: String? {
            switch self {
            case .missing(let kind, let reference, let known):
                "There is no \(kind.rawValue) \(reference). The library has: \(known.isEmpty ? "none" : known.joined(separator: ", "))."
            case .badName: "A library name is lowercase letters, digits, - and _, such as vesper."
            }
        }
    }

    private struct Record: Codable {
        var description: String
        var content: JSONValue
        var files: [String]?
        var project: String?
    }

    let folder: URL
    /// One JSON file per kind, holding Aura's own assets by name. These are version 1.
    let builtIn: URL?

    init(
        folder: URL = SessionFolder.defaultBaseDirectory.appendingPathComponent("Library", isDirectory: true),
        builtIn: URL? = Bundle.main.resourceURL?.appendingPathComponent("stage/library", isDirectory: true)
    ) {
        self.folder = folder
        self.builtIn = builtIn
    }

    /// What makes a description worth reading in place of a picture.
    static let goodDescription = "what it is, how it looks or moves (colours, shape, clothes) and what it suits"

    /// Agents choose assets from their descriptions, so a word or two is not enough.
    static func isDescriptive(_ text: String) -> Bool { text.split(whereSeparator: \.isWhitespace).count >= 5 }

    /// Told to an agent after saving, so that it can put them right. Nothing waits on it.
    static func descriptionWarning(_ saved: [String]) -> String {
        "Warning: \(saved.joined(separator: ", ")) has no useful description and will be hard to choose later. "
            + "When you can, save it again with save_asset and a description of \(goodDescription)."
    }

    static func isName(_ name: String) -> Bool { name.wholeMatch(of: /[a-z0-9][a-z0-9_-]{0,39}/) != nil }

    /// The newest version of everything, by kind then name.
    func latest(_ kind: AssetKind? = nil) -> [LibraryAsset] {
        (kind.map { [$0] } ?? AssetKind.allCases).flatMap { kind in
            names(kind).compactMap { try? load(kind, $0) }
        }
    }

    /// - Parameter reference: a name, for its newest version, or `name@version`.
    func load(_ kind: AssetKind, _ reference: String) throws -> LibraryAsset {
        let parts = reference.split(separator: "@", maxSplits: 1).map(String.init)
        let name = parts.first ?? ""
        let version = parts.count > 1 ? Int(parts[1]) : versions(kind, name).max() ?? (shipped(kind)[name] == nil ? nil : 1)
        guard Self.isName(name), let version else {
            throw LibraryError.missing(kind, reference, known: names(kind))
        }
        let saved = directory(kind, name, version)
        if let data = try? Data(contentsOf: saved.appendingPathComponent("asset.json")),
           let record = try? JSONDecoder().decode(Record.self, from: data) {
            let picture = saved.appendingPathComponent("thumbnail.jpg")
            return LibraryAsset(
                kind: kind, name: name, version: version, description: record.description, content: record.content,
                files: (record.files ?? []).map(saved.appendingPathComponent), project: record.project,
                thumbnail: FileManager.default.fileExists(atPath: picture.path) ? picture : nil)
        }
        if version == 1, let record = shipped(kind)[name] {
            return LibraryAsset(kind: kind, name: name, version: 1, description: record.description, content: record.content)
        }
        throw LibraryError.missing(kind, reference, known: names(kind))
    }

    /// Makes a character of a VRM model the person added, keeping who made it and on what terms.
    @discardableResult
    func addModel(_ file: URL) throws -> LibraryAsset {
        let name = Self.name(from: file.deletingPathExtension().lastPathComponent, otherwise: "model")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-model-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // One fixed name: theirs may have spaces, which the renderer's browser will not serve.
        let model = folder.appendingPathComponent("model.vrm")
        try FileManager.default.copyItem(at: file, to: model)
        let terms = Self.terms(of: try Data(contentsOf: model, options: .mappedIfSafe))
        return try save(
            .character, name: name,
            description: (["Added by you from \(file.lastPathComponent)."] + terms).joined(separator: " "),
            content: ["body": ["type": "vrm", "file": "model.vrm"]], files: [model])
    }

    /// The author and licence a VRM file states, from the JSON at its start.
    static func terms(of model: Data) -> [String] {
        let header = 20
        guard model.count > header, model.prefix(4).elementsEqual("glTF".utf8) else { return [] }
        let start = model.startIndex + 12
        let length = model[start..<start + 4].reversed().reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= model.count - header,
              let root = try? JSONDecoder().decode(
                JSONValue.self, from: model[(model.startIndex + header)..<(model.startIndex + header + length)])
        else { return [] }
        let meta = root["extensions"]?["VRMC_vrm"]?["meta"] ?? root["extensions"]?["VRM"]?["meta"]
        let author = meta?["authors"]?.array?.compactMap(\.string).joined(separator: ", ") ?? meta?["author"]?.string
        let licence = meta?["licenseUrl"]?.string ?? meta?["licenseName"]?.string
        return [author.map { "Author: \($0)." }, licence.map { "Licence: \($0)." }].compactMap { $0 }
    }

    /// Adds the next version. Files of the version before come along unless new ones are given.
    @discardableResult
    func save(
        _ kind: AssetKind, name: String, description: String, content: JSONValue, files: [URL] = [],
        project: String? = nil, thumbnail: Data? = nil
    ) throws -> LibraryAsset {
        guard Self.isName(name) else { throw LibraryError.badName }
        let previous = try? load(kind, name)
        let version = (previous?.version ?? 0) + 1
        let target = directory(kind, name, version)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let carried = files.isEmpty ? previous?.files ?? [] : files
        for file in carried {
            try FileManager.default.copyItem(at: file, to: target.appendingPathComponent(file.lastPathComponent))
        }
        let record = Record(
            description: description, content: content, files: carried.map(\.lastPathComponent), project: project)
        try thumbnail?.write(to: target.appendingPathComponent("thumbnail.jpg"), options: .atomic)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(record).write(to: target.appendingPathComponent("asset.json"), options: .atomic)
        return try load(kind, "\(name)@\(version)")
    }

    func setThumbnail(_ picture: Data, of asset: LibraryAsset) throws {
        let folder = directory(asset.kind, asset.name, asset.version)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try picture.write(to: folder.appendingPathComponent("thumbnail.jpg"), options: .atomic)
    }

    /// Removes every version the person or an agent saved. Aura's own remain.
    func delete(_ kind: AssetKind, name: String) throws {
        guard Self.isName(name) else { throw LibraryError.badName }
        try FileManager.default.removeItem(
            at: folder.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent(name, isDirectory: true))
    }

    /// Saves content under `name` unless that is what the newest version already holds.
    func keep(_ kind: AssetKind, name suggested: String, description: String, content: JSONValue, project: String?) throws -> (asset: LibraryAsset, isNew: Bool) {
        let name = Self.name(from: suggested, otherwise: kind.rawValue)
        if let found = try? load(kind, name), found.content == content { return (found, false) }
        return (try save(kind, name: name, description: description, content: content, project: project), true)
    }

    static func name(from text: String, otherwise fallback: String) -> String {
        let slug = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "-" }
        let name = String(String(slug).drop { $0 == "-" || $0 == "_" }.prefix(40))
        return isName(name) ? name : fallback
    }

    private func names(_ kind: AssetKind) -> [String] {
        let saved = (try? FileManager.default.contentsOfDirectory(
            atPath: folder.appendingPathComponent(kind.rawValue, isDirectory: true).path)) ?? []
        return Set(saved.filter(Self.isName)).union(shipped(kind).keys).sorted()
    }

    private func versions(_ kind: AssetKind, _ name: String) -> [Int] {
        let path = folder.appendingPathComponent(kind.rawValue).appendingPathComponent(name).path
        return ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).compactMap(Int.init)
    }

    private func directory(_ kind: AssetKind, _ name: String, _ version: Int) -> URL {
        folder.appendingPathComponent(kind.rawValue, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent(String(version), isDirectory: true)
    }

    private func shipped(_ kind: AssetKind) -> [String: Record] {
        guard let url = builtIn?.appendingPathComponent("\(kind.rawValue).json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Record].self, from: data)) ?? [:]
    }
}
