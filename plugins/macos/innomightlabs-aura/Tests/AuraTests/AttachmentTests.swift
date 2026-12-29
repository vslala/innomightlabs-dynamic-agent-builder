import AgentKit
import AppKit
import XCTest
@testable import Aura

final class AttachmentTests: XCTestCase {
    private var folder: URL!
    private var store: ProjectStore!
    private var project: UUID!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("aura-attach-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = ProjectStore(root: folder.appendingPathComponent("projects"))
        project = try store.create(title: "Docs").id
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    static func pdf(_ pages: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for text in pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 16)])
                .draw(in: CGRect(x: 50, y: 50, width: 500, height: 690))
            NSGraphicsContext.current = nil
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    func testAPDFIsHandedOverAsItIsAndAPageCanBeShown() throws {
        let name = try store.attach(try file("Spec Sheet.pdf", Self.pdf(["First page facts.", "Second page facts."])), to: project)

        XCTAssertEqual(store.attachmentPath(name, in: project), "attachments/Spec Sheet.pdf")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: store.workspace(project).appendingPathComponent("attachments/Spec Sheet.pdf").path),
            "inside the folder the agent may read")
        let url = try store.showAttachment(name, page: 2, in: project)
        XCTAssertEqual(url, "\(Pages.origin)/spec-sheet-2.png")
        XCTAssertEqual(store.pages(project).map(\.lastPathComponent), ["spec-sheet-2.png"])
        XCTAssertThrowsError(try store.showAttachment(name, page: 3, in: project))
    }

    func testWordAndPowerPointAreGivenAsText() throws {
        let word = NSAttributedString(string: "Records are private.")
        let docx = try word.data(from: NSRange(location: 0, length: word.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        let slides = folder.appendingPathComponent("deck/ppt/slides")
        try FileManager.default.createDirectory(at: slides, withIntermediateDirectories: true)
        for (number, text) in [(1, "Title slide"), (2, "Pricing"), (10, "Last")] {
            try Data("<p:sld xmlns:p=\"p\" xmlns:a=\"a\"><a:p><a:r><a:t>\(text)</a:t></a:r></a:p></p:sld>".utf8)
                .write(to: slides.appendingPathComponent("slide\(number).xml"))
        }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-qr", folder.appendingPathComponent("deck.pptx").path, "ppt"]
        zip.currentDirectoryURL = folder.appendingPathComponent("deck")
        try zip.run()
        zip.waitUntilExit()

        for (url, expected) in [
            (try file("notes.docx", docx), "Records are private."),
            (folder.appendingPathComponent("deck.pptx"), "Slide 1\nTitle slide\n\nSlide 2\nPricing\n\nSlide 3\nLast"),
        ] {
            let name = try store.attach(url, to: project)
            let path = store.attachmentPath(name, in: project)
            XCTAssertEqual(path, "attachments/.text/\(name).txt")
            let text = try String(contentsOf: store.workspace(project).appendingPathComponent(path), encoding: .utf8)
            XCTAssertEqual(text.trimmingCharacters(in: .whitespacesAndNewlines), expected)
        }
        XCTAssertEqual(store.attachments(project).map(\.lastPathComponent), ["deck.pptx", "notes.docx"])
        store.removeAttachment("notes.docx", from: project)
        XCTAssertEqual(store.attachmentPath("notes.docx", in: project), "attachments/notes.docx", "its text went too")
    }

    func testRefusesWhatCannotBeReadAndNeverFollowsAPath() throws {
        XCTAssertThrowsError(try store.attach(try file("book.xlsx", Data([0x50, 0x4B, 0, 0])), to: project))
        XCTAssertTrue(store.attachments(project).isEmpty)
        XCTAssertThrowsError(try store.showAttachment("../../project.json", page: 1, in: project))
    }

    func testTwoFilesOfOneNameAreBothKept() throws {
        let notes = try file("notes.txt", Data("x".utf8))

        XCTAssertEqual(try store.attach(notes, to: project), "notes.txt")
        XCTAssertEqual(try store.attach(notes, to: project), "notes 2.txt")
        store.removeAttachment("notes.txt", from: project)
        XCTAssertEqual(store.attachments(project).map(\.lastPathComponent), ["notes 2.txt"])
    }
}
