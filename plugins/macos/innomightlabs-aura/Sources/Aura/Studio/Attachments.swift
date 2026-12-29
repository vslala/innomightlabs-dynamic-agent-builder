import AppKit
import Foundation
import PDFKit

/// What an agent can open of a file the person attached. It reads PDFs, pictures and plain text with
/// its own tools; Word and PowerPoint it cannot, so those are turned into text when attached.
enum AttachedDocument {
    enum Unreadable: Error, LocalizedError {
        case locked(String)
        case kind(String)

        var errorDescription: String? {
            switch self {
            case .locked(let name): "\(name) is password protected. Attach an unlocked copy."
            case .kind(let name): "\(name) can't be read. Export it as a PDF, or CSV for a spreadsheet, and attach that."
            }
        }
    }

    private static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]
    private static let wordProcessed: Set<String> = ["docx", "doc", "rtf", "odt"]

    /// Checks the file can be read, and returns the text to give the agent in its place, if it needs one.
    static func converted(_ url: URL) throws -> String? {
        let name = url.lastPathComponent, kind = url.pathExtension.lowercased()
        if kind == "pdf" {
            guard let pdf = PDFDocument(url: url), pdf.pageCount > 0 else { throw Unreadable.kind(name) }
            guard !pdf.isLocked else { throw Unreadable.locked(name) }
            return nil
        }
        if pictures.contains(kind) {
            guard NSImage(contentsOf: url) != nil else { throw Unreadable.kind(name) }
            return nil
        }
        if wordProcessed.contains(kind) {
            guard let text = try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string else {
                throw Unreadable.kind(name)
            }
            return text
        }
        if kind == "pptx" {
            return try slides(url).enumerated().map { "Slide \($0.offset + 1)\n\($0.element)" }.joined(separator: "\n\n")
        }
        // Anything that is plain text: notes, markdown, CSV, JSON, HTML, source code.
        guard let data = try? Data(contentsOf: url), !data.prefix(8_000).contains(0),
              String(data: data, encoding: .utf8) != nil else { throw Unreadable.kind(name) }
        return nil
    }

    /// A picture, or a PDF page, as a PNG no larger than `longestSide` pixels.
    /// - Parameter page: from 1.
    static func image(_ url: URL, page: Int, longestSide: CGFloat) -> Data? {
        let image: NSImage?
        if url.pathExtension.lowercased() == "pdf" {
            image = PDFDocument(url: url)?.page(at: page - 1).map { found in
                let bounds = found.bounds(for: .mediaBox).size
                let scale = longestSide / max(bounds.width, bounds.height, 1)
                return found.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
            }
        } else {
            image = page == 1 && pictures.contains(url.pathExtension.lowercased()) ? NSImage(contentsOf: url) : nil
        }
        guard let source = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, longestSide / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale)), height = max(1, Int(CGFloat(source.height) * scale))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // Pages with no background of their own are read on white.
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
    }

    /// The words on each slide of a PowerPoint file, which is a zip of XML.
    private static func slides(_ url: URL) throws -> [String] {
        func unzip(_ arguments: [String]) throws -> Data {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return data
        }
        let entries = String(decoding: try unzip(["-Z1", url.path]), as: UTF8.self)
            .split(separator: "\n").map(String.init)
            .filter { $0.wholeMatch(of: /ppt\/slides\/slide[0-9]+\.xml/) != nil }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !entries.isEmpty else { throw Unreadable.kind(url.lastPathComponent) }
        return try entries.map { entry in
            let document = try XMLDocument(data: try unzip(["-p", url.path, entry]))
            return try document.nodes(forXPath: "//*[local-name()='p']").compactMap { paragraph in
                let words = try paragraph.nodes(forXPath: ".//*[local-name()='t']").compactMap(\.stringValue).joined()
                return words.isEmpty ? nil : words
            }.joined(separator: "\n")
        }
    }
}

/// `project/workspace/attachments/`: the person's own copies, inside the folder the agent may read.
extension ProjectStore {
    static let largestAttachment = 100_000_000

    func attachmentsFolder(_ project: UUID) -> URL { workspace(project).appendingPathComponent("attachments", isDirectory: true) }

    /// Text made from files the agent cannot open itself.
    private func convertedText(_ name: String, _ project: UUID) -> URL {
        attachmentsFolder(project).appendingPathComponent(".text/\(name).txt")
    }

    /// Where the agent finds an attachment, from its workspace.
    func attachmentPath(_ name: String, in project: UUID) -> String {
        FileManager.default.fileExists(atPath: convertedText(name, project).path)
            ? "attachments/.text/\(name).txt" : "attachments/\(name)"
    }

    func attachments(_ project: UUID) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: attachmentsFolder(project), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Copies a file into the project, if it can be read. Returns the name it is kept under.
    func attach(_ file: URL, to project: UUID) throws -> String {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= Self.largestAttachment else {
            throw StoryboardError.invalid("\(file.lastPathComponent) is over 100 MB.")
        }
        let text = try AttachedDocument.converted(file)
        let folder = attachmentsFolder(project)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = file.deletingPathExtension().lastPathComponent, kind = file.pathExtension
        var name = file.lastPathComponent, count = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = kind.isEmpty ? "\(base) \(count)" : "\(base) \(count).\(kind)"
            count += 1
        }
        try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(name))
        if let text {
            let converted = convertedText(name, project)
            try FileManager.default.createDirectory(at: converted.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: converted, options: .atomic)
        }
        return name
    }

    /// Looked up in the folder's own listing, so a name can never lead elsewhere.
    private func attachment(_ name: String, in project: UUID) throws -> URL {
        guard let file = attachments(project).first(where: { $0.lastPathComponent == name }) else {
            let names = attachments(project).map(\.lastPathComponent).joined(separator: ", ")
            throw StoryboardError.invalid("There is no attachment \(name). Attached: \(names.isEmpty ? "nothing" : names).")
        }
        return file
    }

    func removeAttachment(_ name: String, from project: UUID) {
        guard let file = try? attachment(name, in: project) else { return }
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: convertedText(name, project))
    }

    /// Puts an attached picture, or a page of a PDF, among the pages so a slide can show it.
    func showAttachment(_ name: String, page: Int, in project: UUID) throws -> String {
        guard let image = AttachedDocument.image(try attachment(name, in: project), page: page, longestSide: 2_200) else {
            throw StoryboardError.invalid("Only pictures and PDF pages can be shown; \(name) page \(page) is neither.")
        }
        let base = (name as NSString).deletingPathExtension.lowercased()
            .replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let file = "\(base.isEmpty ? "attachment" : String(base.prefix(60)))-\(page).png"
        try FileManager.default.createDirectory(at: pagesFolder(project), withIntermediateDirectories: true)
        try image.write(to: pagesFolder(project).appendingPathComponent(file), options: .atomic)
        return Pages.url(file)
    }
}
