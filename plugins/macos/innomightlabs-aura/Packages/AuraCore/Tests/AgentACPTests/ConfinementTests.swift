import XCTest
@testable import AgentACP

/// Runs real commands inside the sandbox an agent gets.
final class ConfinementTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        // Under the home folder, which is what is refused.
        base = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".aura-confine-\(UUID().uuidString)")
        for folder in ["workspace", "outside", "home", "app"] {
            try FileManager.default.createDirectory(at: base.appending(path: folder), withIntermediateDirectories: true)
            try Data(folder.utf8).write(to: base.appending(path: "\(folder)/file.txt"))
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: base)
    }

    private func run(_ command: String) throws -> (status: Int32, output: String) {
        let confinement = Confinement(home: base.appending(path: "home"), readable: [base.appending(path: "app")])
        let profile = confinement.profile(
            workspace: base.appending(path: "workspace"), installation: [],
            userHome: FileManager.default.homeDirectoryForCurrentUser)
        let process = Process(), output = Pipe()
        process.executableURL = Confinement.tool
        process.arguments = ["-p", profile, "/bin/sh", "-c", command]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func path(_ relative: String) -> String { base.appending(path: relative).path(percentEncoded: false) }

    func testOpensItsOwnFoldersAndTheAppThatServesIt() throws {
        for folder in ["workspace", "home", "app"] {
            XCTAssertEqual(try run("cat '\(path("\(folder)/file.txt"))'").output, folder)
        }
        XCTAssertEqual(try run("echo x > '\(path("workspace/new.txt"))'").status, 0)
    }

    func testOpensNothingElseOfThePersons() throws {
        let outside = try run("cat '\(path("outside/file.txt"))'")
        XCTAssertNotEqual(outside.status, 0)
        XCTAssertEqual(outside.output, "")
        XCTAssertNotEqual(try run("ls '\(base.path(percentEncoded: false))'").status, 0, "nor list what is there")
        XCTAssertNotEqual(try run("echo x > '\(path("outside/new.txt"))'").status, 0)
        XCTAssertNotEqual(try run("echo x > '\(path("app/new.txt"))'").status, 0, "readable, not writable")
        // A link inside the workspace leads no further than the path it names.
        XCTAssertNotEqual(try run("ln -s '\(path("outside/file.txt"))' '\(path("workspace/link"))' && cat '\(path("workspace/link"))'").status, 0)
    }

    func testCursorGetsItsOwnSettingsThatRefuseCommandsAndWrites() throws {
        let folder = base.appending(path: "home")

        let variables = try CursorProvider().confine(in: folder)

        XCTAssertEqual(variables.keys.sorted(), ["CURSOR_CONFIG_DIR", "CURSOR_DATA_DIR"])
        let data = try Data(contentsOf: folder.appending(path: "config/cli-config.json"))
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(settings["approvalMode"] as? String, "allowlist")
        let permissions = try XCTUnwrap(settings["permissions"] as? [String: [String]])
        XCTAssertEqual(permissions["deny"], ["Shell(*)", "Write(**)", "WebFetch(*)"])
        XCTAssertNil(settings["sandbox"], "nothing else of the person's settings is carried over")
    }
}
