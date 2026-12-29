import XCTest
import Darwin
@testable import Aura

final class BrowserHostAdapterTests: XCTestCase {
    private struct Fixture: Sendable {
        let directory: URL
        let host: PlaywrightBrowserHost
        var configuration: BrowserLaunch {
            BrowserLaunch(profileDirectory: directory.appendingPathComponent("profile"),
                          startURL: URL(string: "https://example.com")!, window: .init(width: 1440, height: 900),
                          allowedOrigins: ["https://example.com"])
        }
    }

    private func fixture(mode: String = "normal") throws -> Fixture {
        guard let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw XCTSkip("Node is not installed") }
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let directory = temporary.appendingPathComponent("browser-host-tests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("fake.mjs")
        let source = """
        import { createInterface } from 'node:readline';
        import { spawn } from 'node:child_process';
        import { writeFileSync } from 'node:fs';
        const mode = '\(mode)';
        const send = value => process.stdout.write(JSON.stringify(value) + '\\n');
        createInterface({input: process.stdin}).on('line', line => {
          const c = JSON.parse(line);
          if (c.cmd === 'launch') { send({id:c.id, ok:true, chromePid:process.pid}); return; }
          if (mode === 'wedge') {
            const child = spawn('/bin/sleep', ['60'], {stdio:'ignore'});
            writeFileSync('child.pid', String(child.pid));
            process.on('SIGTERM', () => {});
            while (true) {}
          }
          if (mode === 'hang') return;
          if (mode === 'crash') { process.exit(1); return; }
          if (mode === 'invalid') { send({id:c.id+1, ok:true}); return; }
          if (c.cmd === 'perform') {
            send({event:'mouseMoved', x:40, y:50});
            send({id:c.id, ok:true, rect:{x:10,y:20,width:60,height:60}, matched:'role'});
          } else if (c.cmd === 'check') send({id:c.id, ok:true, satisfied:true});
          else if (c.cmd === 'startFrames') { writeFileSync('frames-dir.txt', c.dir); send({id:c.id, ok:true}); }
          else send({id:c.id, ok:true});
        }).on('close', () => process.exit(0));
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        return Fixture(directory: directory, host: PlaywrightBrowserHost(nodeURL: URL(fileURLWithPath: node), scriptURL: script, workingDirectory: directory, browserURL: URL(fileURLWithPath: "/bin/true")))
    }

    private func run(_ body: @escaping @Sendable () async throws -> Void) {
        let done = expectation(description: "stdio command completed")
        Task {
            do { try await body() } catch { XCTFail("Unexpected adapter error: \(error)") }
            done.fulfill()
        }
        wait(for: [done], timeout: 25)
    }

    func testCorrelatedResponsesAndEvents() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        run {
            _ = try await f.host.launch(f.configuration)
            let outcome = try await f.host.perform(.click(.init(candidates: [.init(role: "button", name: "Create")])), pacing: .rehearsal)
            XCTAssertEqual(outcome.rect?.x, 10)
            var iterator = f.host.events.makeAsyncIterator()
            if case .mouseMoved(let point) = await iterator.next() { XCTAssertEqual(point.x, 40) }
            else { XCTFail("Expected pointer event") }
            let satisfied = try await f.host.check(.init(url: "/dashboard"), timeout: 0)
            XCTAssertTrue(satisfied)
            let frames = f.directory.appendingPathComponent("frames")
            try await f.host.startFrames(into: frames)
            XCTAssertEqual(try String(contentsOf: f.directory.appendingPathComponent("frames-dir.txt"), encoding: .utf8), frames.path)
            await f.host.close()
        }
    }

    func testCancellationClosesStalledProcessAndReleasesPendingCommand() throws {
        let f = try fixture(mode: "hang")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        run {
            let session = try await f.host.launch(f.configuration)
            let command = Task { try await f.host.perform(.wait(seconds: 120), pacing: .rehearsal) }
            try await Task.sleep(for: .milliseconds(100))
            command.cancel()
            do { _ = try await command.value; XCTFail("Cancelled command succeeded") }
            catch { XCTAssertTrue(error is CancellationError) }
            await f.host.close()
            try await Task.sleep(for: .seconds(1))
            XCTAssertEqual(kill(session.chromeProcessID, 0), -1)
            do { _ = try await f.host.check(.init(url: "/ready"), timeout: 0); XCTFail("Host remained live") }
            catch { XCTAssertEqual(error as? BrowserHostError, .notRunning) }
        }
    }

    func testCloseKillsWedgedHostAndItsDescendants() throws {
        let f = try fixture(mode: "wedge")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        run {
            let session = try await f.host.launch(f.configuration)
            let command = Task { try await f.host.perform(.wait(seconds: 120), pacing: .rehearsal) }
            let pidFile = f.directory.appendingPathComponent("child.pid")
            for _ in 0..<100 {
                if FileManager.default.fileExists(atPath: pidFile.path) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let childPID = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
            defer { kill(childPID, SIGKILL) }
            await f.host.close()
            do { _ = try await command.value; XCTFail("Closed command succeeded") }
            catch { XCTAssertEqual(error as? BrowserHostError, .terminated) }
            try await Task.sleep(for: .seconds(4))
            XCTAssertEqual(kill(session.chromeProcessID, 0), -1)
            XCTAssertEqual(kill(childPID, 0), -1)
        }
    }

    func testTransportTimeoutClosesStalledProcess() throws {
        let f = try fixture(mode: "hang")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        run {
            let session = try await f.host.launch(f.configuration)
            do { _ = try await f.host.check(.init(url: "/ready"), timeout: 0); XCTFail("Stalled check succeeded") }
            catch { XCTAssertEqual(error as? BrowserHostError, .timedOut) }
            await f.host.close()
            try await Task.sleep(for: .seconds(1))
            XCTAssertEqual(kill(session.chromeProcessID, 0), -1)
        }
    }

    func testMalformedResponseAndProcessExitFailPendingRequest() throws {
        for mode in ["invalid", "crash"] {
            let f = try fixture(mode: mode)
            defer { try? FileManager.default.removeItem(at: f.directory) }
            run {
                _ = try await f.host.launch(f.configuration)
                do { _ = try await f.host.check(.init(url: "/ready"), timeout: 0); XCTFail("Broken transport succeeded") }
                catch { XCTAssertEqual(error as? BrowserHostError, mode == "invalid" ? .invalidResponse : .terminated) }
                await f.host.close()
            }
        }
    }
}
