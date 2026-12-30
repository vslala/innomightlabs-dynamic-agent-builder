import AgentKit
import Foundation

/// One animated scene as an agent writes it. Swift reads only what it must: which assets it
/// names and what is said. Everything else is for the renderer, which reports what is wrong with
/// it, so a new camera move or effect needs no change here.
struct StageScript: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        var text: String
        /// The cast member whose mouth moves. Nil for a narrator.
        var who: String?
    }

    private(set) var value: [String: JSONValue]
    let scene: String
    let name: String

    init(_ value: JSONValue) throws {
        guard case .object(let object) = value else { throw StoryboardError.invalid("The scene must be an object.") }
        guard let scene = object["scene"]?.string, scene.wholeMatch(of: /[a-z0-9_]{1,40}/) != nil else {
            throw StoryboardError.invalid("scene must be a short lowercase id like depot_duel (letters, digits, _).")
        }
        self.value = object
        self.scene = scene
        name = object["name"]?.string ?? scene
        guard lines.count == (object["lines"]?.array?.count ?? 0) else {
            throw StoryboardError.invalid("Every line needs \"say\" and \"at\".")
        }
    }

    var json: JSONValue { .object(value) }

    var lines: [Line] {
        (value["lines"]?.array ?? []).compactMap { line in
            guard let text = line["say"]?.string, !text.trimmingCharacters(in: .whitespaces).isEmpty, line["at"] != nil
            else { return nil }
            return Line(text: text, who: line["who"]?.string)
        }
    }

    var sounds: [String] { (value["sounds"]?.array ?? []).compactMap { $0["sound"]?.string } }

    /// The same scene naming exact versions of its assets, with those assets, so that recording it
    /// again later draws the same thing.
    ///
    /// - Returns: assets keyed by the name they are asked for by.
    func pinned(to library: AssetLibrary) throws -> (script: StageScript, assets: [AssetKind: [String: LibraryAsset]]) {
        var assets: [AssetKind: [String: LibraryAsset]] = [:]
        var pinned = self
        pinned.value = try map(value) { kind, reference in
            guard case .string(let name) = reference else { return reference }
            let asset = try library.load(kind, name)
            assets[kind, default: [:]][asset.reference] = asset
            return .string(asset.reference)
        }
        // Props and sprites are also named inside other assets.
        var unread = assets.values.flatMap(\.values)
        while let asset = unread.popLast() {
            for (kind, name) in Self.references(in: asset.content) where assets[kind]?[name] == nil {
                let found = try library.load(kind, name)
                assets[kind, default: [:]][name] = found
                unread.append(found)
            }
        }
        return (pinned, assets)
    }

    /// Saves what the scene wrote out in place, so that every video adds to the library.
    /// - Returns: what was added, and which of it lacks a description it could later be chosen by.
    func harvested(into library: AssetLibrary, project: String) throws
        -> (script: StageScript, added: [LibraryAsset], vague: [String]) {
        var added: [LibraryAsset] = []
        var vague: [String] = []
        var harvested = self
        var move = 0
        harvested.value = try map(value) { kind, content in
            guard case .object = content else { return content }
            move += kind == .motion ? 1 : 0
            let suggested = content["name"]?.string ?? (kind == .motion ? "\(scene)-move-\(move)" : "\(scene)-\(kind.rawValue)")
            var kept = content
            if case .object(var object) = content {
                object["name"] = nil
                object["description"] = nil
                kept = .object(object)
            }
            let description = content["description"]?.string ?? ""
            let (asset, isNew) = try library.keep(
                kind, name: suggested, description: description.isEmpty ? "Made for \(name)." : description,
                content: kept, project: project)
            if isNew {
                added.append(asset)
                if !AssetLibrary.isDescriptive(description) { vague.append("\(kind.rawValue) \(asset.name)") }
            }
            return .string(asset.reference)
        }
        return (harvested, added, vague)
    }

    /// Every place a scene names or writes out an asset, replaced by what `change` answers.
    private func map(
        _ scene: [String: JSONValue], _ change: (AssetKind, JSONValue) throws -> JSONValue
    ) throws -> [String: JSONValue] {
        var scene = scene
        func set(_ object: inout [String: JSONValue], _ key: String, _ kind: AssetKind) throws {
            if let value = object[key] { object[key] = try change(kind, value) }
        }
        func each(_ value: JSONValue?, _ edit: (inout [String: JSONValue]) throws -> Void) rethrows -> JSONValue? {
            switch value {
            case .array(let items):
                return .array(try items.map { item in
                    guard case .object(var object) = item else { return item }
                    try edit(&object)
                    return .object(object)
                })
            case .object(var named):
                for (name, item) in named {
                    guard case .object(var object) = item else { continue }
                    try edit(&object)
                    named[name] = .object(object)
                }
                return .object(named)
            default:
                return value
            }
        }
        try set(&scene, "set", .set)
        for group in ["cast", "crowd"] {
            scene[group] = try each(scene[group]) { member in
                try set(&member, "character", .character)
                try set(&member, "stance", .motion)
                member["holds"] = try each(member["holds"]) { try set(&$0, "prop", .prop) }
            }
        }
        scene["actions"] = try each(scene["actions"]) { action in
            try set(&action, "do", .motion)
            try set(&action, "combo", .combo)
        }
        scene["effects"] = try each(scene["effects"]) { try set(&$0, "sprite", .sprite) }
        return scene
    }

    /// The props, sprites and characters an asset's content names.
    static func references(in value: JSONValue) -> [(AssetKind, String)] {
        switch value {
        case .array(let items):
            items.flatMap(references)
        case .object(let object):
            object.flatMap { key, value -> [(AssetKind, String)] in
                if let kind = [AssetKind.prop, .sprite].first(where: { $0.rawValue == key }), let name = value.string {
                    return [(kind, name)]
                }
                return references(in: value)
            }
        default:
            []
        }
    }

    /// The scene as a person reads it.
    func markdown(number: Int) -> String {
        var out = ["# Scene \(number): \(name)", "", "Animated, \(describe(value["duration"])) seconds of action.", ""]
        if case .object(let cast) = value["cast"] {
            out.append("## Cast")
            out += cast.keys.sorted().map { "- \($0): \(cast[$0]?["character"]?.string ?? "written in the scene")" }
            out.append("")
        }
        let actions = value["actions"]?.array ?? []
        if !actions.isEmpty {
            out.append("## Action")
            out += actions.map { "- \(describe($0["at"])): \($0["who"]?.string ?? "?") \($0["do"]?.string ?? "moves")" }
            out.append("")
        }
        if !lines.isEmpty {
            out.append("## Lines")
            out += lines.map { "> \($0.who.map { "\($0): " } ?? "")\($0.text)" }
        }
        return out.joined(separator: "\n") + "\n"
    }

    private func describe(_ value: JSONValue?) -> String {
        switch value {
        case .string(let text): text
        case .int(let number): "\(number)"
        case .double(let number): String(format: "%.2f", number)
        default: "?"
        }
    }
}

extension JSONValue {
    var number: Double? {
        switch self {
        case .int(let number): Double(number)
        case .double(let number): number
        default: nil
        }
    }
}
