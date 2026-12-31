import AgentKit
import Foundation
import Darwin

/// One in-flight command. Cancellation or transport timeout tears down the whole session: a
/// partially executed click/type must never continue invisibly after ReplayEngine has stopped.
actor PlaywrightBrowserHost: BrowserExploring, StageBrowsing {
    nonisolated let events: AsyncStream<BrowserEvent>
    private let eventContinuation: AsyncStream<BrowserEvent>.Continuation
    private let nodeURL: URL
    private let scriptURL: URL
    private let workingDirectory: URL
    private let browserURL: URL
    /// The person's browser with Aura's shared profile, rather than the test browser.
    private let personal: Bool
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var reader: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var buffer = Data()
    private var nextID = 0
    private var pending: (id: Int, continuation: CheckedContinuation<Data, Error>)?
    private var generation = UUID()
    /// Set while the person uses the page through Aura.
    private var frames: AsyncStream<BrowserFrame>.Continuation?
    /// Commands and the person's input share one pipe, so they are written one at a time.
    private let writer = DispatchQueue(label: "com.innomightlabs.aura.browser-host")

    init(nodeURL: URL, scriptURL: URL, workingDirectory: URL, browserURL: URL, personal: Bool = false) {
        self.personal = personal
        self.nodeURL = nodeURL; self.scriptURL = scriptURL; self.workingDirectory = workingDirectory
        self.browserURL = browserURL
        let stream = AsyncStream<BrowserEvent>.makeStream(bufferingPolicy: .bufferingNewest(16384))
        events = stream.stream; eventContinuation = stream.continuation
    }

    deinit {
        reader?.cancel(); timeoutTask?.cancel()
        output?.readabilityHandler = nil
        try? input?.close(); try? output?.close()
        if let process, process.isRunning { Self.terminate(process) }
        eventContinuation.finish()
    }

    func launch(_ configuration: BrowserLaunch) async throws -> BrowserSession {
        guard process == nil else { throw BrowserHostError.busy }
        guard configuration.profileDirectory.isFileURL else { throw DemoSpecError.invalid("Profile must be a local directory") }
        // Reuse spec validation at the transport boundary, including callers that do not load a file.
        try DemoSpec(title: "Browser", startURL: configuration.startURL, allowedOrigins: configuration.allowedOrigins,
                     window: configuration.window, steps: [.init(id: "launch", action: .wait(seconds: 0), intent: "Launch")]).validate()
        try start()
        var request = Request(cmd: "launch")
        request.executablePath = browserURL.path
        request.profileDir = configuration.profileDirectory.path
        request.startURL = configuration.startURL; request.window = configuration.window
        request.allowedOrigins = configuration.allowedOrigins; request.openWeb = configuration.openWeb
        request.scale = configuration.scale
        request.pagesDir = configuration.pagesDirectory?.path
        request.preview = configuration.preview?.path
        request.sound = configuration.sound
        if personal {
            request.personal = true
            request.keep = SignInPolicy.keptSignedIn
        }
        do {
            let response: LaunchResponse = try await send(request, timeout: 40)
            guard response.chromePid > 0 else { throw BrowserHostError.invalidResponse }
            return BrowserSession(chromeProcessID: response.chromePid, restored: response.restored.flatMap(URL.init(string:)))
        } catch { stop(error: error); throw error }
    }

    func perform(_ action: DemoAction, pacing: ActionPacing) async throws -> ActionOutcome {
        var request = Request(cmd: "perform"); request.action = action; request.pacing = pacing
        return try await send(request, timeout: 140)
    }

    func check(_ expectation: Expectation, timeout: TimeInterval) async throws -> Bool {
        guard timeout.isFinite && (0...120).contains(timeout) else { throw DemoSpecError.invalid("Invalid expectation timeout") }
        var request = Request(cmd: "check"); request.expectation = expectation; request.timeout = timeout
        let response: CheckResponse = try await send(request, timeout: timeout + 10)
        return response.satisfied
    }

    func startFrames(into directory: URL) async throws {
        var request = Request(cmd: "startFrames")
        request.dir = directory.path
        let _: EmptyResponse = try await send(request, timeout: 20)
    }

    func play() async throws {
        let _: EmptyResponse = try await send(Request(cmd: "play"), timeout: 15)
    }

    func stage(shown: [String], drawn: [String]) async throws {
        var request = Request(cmd: "stage")
        request.shown = shown
        request.drawn = drawn
        let _: EmptyResponse = try await send(request, timeout: 30)
    }

    func drawing() async throws -> PageDrawing {
        try await send(Request(cmd: "drawing"), timeout: 30)
    }

    func signInHost() async throws -> String { try await signInForm().host }

    func signInForm() async throws -> SignInForm {
        try await send(Request(cmd: "signInForm"), timeout: 25)
    }

    func signIn(_ credential: Credential, host: String) async throws {
        var request = Request(cmd: "signIn")
        request.username = credential.username
        request.password = credential.password
        request.host = host
        request.others = credential.others.merging(credential.oneTime) { _, code in code }
        let _: EmptyResponse = try await send(request, timeout: 30)
    }

    func clearSession() async throws {
        let _: EmptyResponse = try await send(Request(cmd: "clearSession"), timeout: 20)
    }

    func inspect() async throws -> PageInspection {
        try await send(Request(cmd: "inspect"), timeout: 30)
    }

    func address() async throws -> URL {
        let response: AddressResponse = try await send(Request(cmd: "address"), timeout: 15)
        guard let url = URL(string: response.url) else { throw BrowserHostError.invalidResponse }
        return url
    }

    func screenshot() async throws -> Data {
        let response: ScreenshotResponse = try await send(Request(cmd: "screenshot"), timeout: 30)
        guard let data = Data(base64Encoded: response.jpeg) else { throw BrowserHostError.invalidResponse }
        return data
    }

    func startSteering() async throws -> AsyncStream<BrowserFrame> {
        let stream = AsyncStream<BrowserFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
        frames?.finish()
        frames = stream.continuation
        var request = Request(cmd: "steer")
        request.on = true
        let _: EmptyResponse = try await send(request, timeout: 20)
        return stream.stream
    }

    /// Unanswered, and never logged: it can be a password.
    func steer(_ action: BrowserInput) async {
        var request = Request(cmd: "input")
        request.input = action
        guard frames != nil, let input, var bytes = try? JSONEncoder().encode(request) else { return }
        bytes.append(10)
        let payload = bytes
        writer.async { try? input.write(contentsOf: payload) }
    }

    func stopSteering() async throws {
        frames?.finish()
        frames = nil
        var request = Request(cmd: "steer")
        request.on = false
        let _: EmptyResponse = try await send(request, timeout: 20)
    }

    func scene(_ call: String, options: JSONValue, output: URL?) async throws -> StageAnswer {
        var request = Request(cmd: "scene")
        request.call = call
        request.options = options
        request.output = output?.path
        return try await send(request, timeout: 140)
    }

    func close() async { stop(error: BrowserHostError.terminated) }

    private func start() throws {
        let child = Process(), stdinPipe = Pipe(), stdoutPipe = Pipe()
        child.executableURL = nodeURL; child.arguments = [scriptURL.path]
        child.currentDirectoryURL = workingDirectory
        child.standardInput = stdinPipe; child.standardOutput = stdoutPipe
        // Browser stderr can contain URLs or page values. It is intentionally never retained/logged.
        child.standardError = FileHandle.nullDevice
        let chunks = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(512))
        let token = UUID(); generation = token
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { chunks.continuation.finish() }
            else if case .dropped = chunks.continuation.yield(data) { chunks.continuation.finish() }
        }
        child.terminationHandler = { _ in chunks.continuation.finish() }
        do { try child.run() }
        catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            chunks.continuation.finish()
            throw BrowserHostError.unavailable
        }
        process = child; input = stdinPipe.fileHandleForWriting; output = stdoutPipe.fileHandleForReading
        reader = Task { [weak self] in
            for await data in chunks.stream {
                guard !Task.isCancelled else { break }
                await self?.receive(data, generation: token)
            }
            await self?.transportEnded(generation: token)
        }
    }

    private func send<T: Decodable>(_ request: Request, timeout: TimeInterval) async throws -> T {
        try Task.checkCancellation()
        guard process?.isRunning == true, let input else { throw BrowserHostError.notRunning }
        guard pending == nil else { throw BrowserHostError.busy }
        nextID += 1
        var request = request; request.id = nextID
        var bytes = try JSONEncoder().encode(request)
        guard bytes.count <= DemoSpec.maximumBytes else { throw DemoSpecError.invalid("Browser request exceeds size limit") }
        bytes.append(10)
        let id = nextID
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = (id, continuation)
                timeoutTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                    await self?.expire(id: id)
                }
                let payload = bytes
                writer.async { [weak self] in
                    do { try input.write(contentsOf: payload) }
                    catch { Task { await self?.writeFailed(id: id) } }
                }
            }
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
        try Task.checkCancellation()
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { stop(error: BrowserHostError.invalidResponse); throw BrowserHostError.invalidResponse }
    }

    private func writeFailed(id: Int) {
        if pending?.id == id { stop(error: BrowserHostError.terminated) }
    }

    private func expire(id: Int) {
        if pending?.id == id { stop(error: BrowserHostError.timedOut) }
    }
    private func cancel(id: Int) {
        if pending?.id == id { stop(error: CancellationError()) }
    }
    private func transportEnded(generation token: UUID) {
        if token == generation { stop(error: BrowserHostError.terminated) }
    }

    private func receive(_ data: Data, generation token: UUID) {
        guard token == generation, process != nil else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
            guard line.count <= DemoSpec.maximumBytes else { stop(error: BrowserHostError.invalidResponse); return }
            do {
                let message = try JSONDecoder().decode(Message.self, from: line)
                if message.event == "frame" {
                    guard let jpeg = message.data.flatMap({ Data(base64Encoded: $0) }),
                          let address = message.url.flatMap(URL.init(string:)) else { throw BrowserHostError.invalidResponse }
                    frames?.yield(BrowserFrame(jpeg: jpeg, address: address))
                } else if message.event != nil {
                    try publish(message)
                } else {
                    guard let pending, message.id == pending.id, let ok = message.ok else { throw BrowserHostError.invalidResponse }
                    self.pending = nil; timeoutTask?.cancel(); timeoutTask = nil
                    if ok { pending.continuation.resume(returning: line) }
                    else {
                        // Only accept machine codes, never an arbitrary page/Playwright error message.
                        let code = message.error ?? "browserFailure"
                        let safe = code.count <= 64 && code.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
                        pending.continuation.resume(throwing: BrowserHostError.refused(safe ? code : "browserFailure"))
                    }
                }
            } catch { stop(error: BrowserHostError.invalidResponse); return }
        }
        if buffer.count > DemoSpec.maximumBytes { stop(error: BrowserHostError.invalidResponse) }
    }

    private func publish(_ message: Message) throws {
        let event: BrowserEvent
        switch message.event {
        case "mouseMoved", "mouseDown", "mouseUp":
            guard let x = message.x, let y = message.y, x.isFinite, y.isFinite else { throw BrowserHostError.invalidResponse }
            let point = CGPoint(x: x, y: y)
            if message.event == "mouseMoved" { event = .mouseMoved(to: point) }
            else if message.event == "mouseDown" { event = .mouseDown(at: point) }
            else { event = .mouseUp(at: point) }
        case "navigated", "navigationRefused":
            guard let raw = message.url, let url = URL(string: raw) else { throw BrowserHostError.invalidResponse }
            event = message.event == "navigated" ? .navigated(url, clean: message.clean ?? false) : .navigationRefused(url)
        case "closed": event = .closed(reason: "Browser closed")
        default: throw BrowserHostError.invalidResponse
        }
        if case .dropped = eventContinuation.yield(event) { stop(error: BrowserHostError.invalidResponse) }
    }

    private func stop(error: Error) {
        let child = process; process = nil; generation = UUID()
        if child != nil { eventContinuation.yield(.closed(reason: "Browser host stopped")) }
        frames?.finish(); frames = nil
        timeoutTask?.cancel(); timeoutTask = nil
        reader?.cancel(); reader = nil
        output?.readabilityHandler = nil
        try? input?.close(); input = nil
        try? output?.close(); output = nil
        buffer.removeAll()
        let waiting = pending; pending = nil
        waiting?.continuation.resume(throwing: error)
        if let child, child.isRunning { Self.terminate(child) }
    }

    private nonisolated static func terminate(_ child: Process) {
        child.terminate()
        // Node normally closes Chrome within 1s. A blocked Node event loop cannot handle SIGTERM,
        // so the fallback must reap its descendants too, before killing their parent.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            guard child.isRunning else { return }
            let listing = Process(), pipe = Pipe()
            listing.executableURL = URL(fileURLWithPath: "/bin/ps")
            listing.arguments = ["-axo", "pid=,ppid="]
            listing.standardOutput = pipe; listing.standardError = FileHandle.nullDevice
            var descendants: Set<Int32> = [child.processIdentifier]
            if (try? listing.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                listing.waitUntilExit()
                let tree = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line -> (Int32, Int32)? in
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    guard fields.count == 2, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else { return nil }
                    return (pid, parent)
                }
                for _ in tree { for (pid, parent) in tree where descendants.contains(parent) { descendants.insert(pid) } }
            }
            guard child.isRunning else { return }
            for pid in descendants where pid != child.processIdentifier { kill(pid, SIGKILL) }
            kill(child.processIdentifier, SIGKILL)
        }
    }

    private struct Request: Encodable {
        var id: Int? = nil
        var cmd: String
        var profileDir: String? = nil
        var executablePath: String? = nil
        var username: String? = nil
        var password: String? = nil
        var host: String? = nil
        var startURL: URL? = nil
        var url: URL? = nil
        var window: WindowSize? = nil
        var allowedOrigins: [String]? = nil
        var openWeb: Bool? = nil
        var scale: Double? = nil
        var dir: String? = nil
        var pagesDir: String? = nil
        var preview: String? = nil
        var sound: Bool?
        var shown: [String]? = nil
        var drawn: [String]? = nil
        var action: DemoAction? = nil
        var pacing: ActionPacing? = nil
        var expectation: Expectation? = nil
        var timeout: Double? = nil
        var personal: Bool? = nil
        var keep: [String]? = nil
        var others: [String: String]? = nil
        var call: String? = nil
        var options: JSONValue? = nil
        var output: String? = nil
        var on: Bool? = nil
        var input: BrowserInput? = nil
    }
    private struct Message: Decodable {
        var id: Int?; var ok: Bool?; var error: String?; var event: String?
        var x: Double?; var y: Double?; var url: String?
        var clean: Bool?
        var data: String?
    }
    private struct ScreenshotResponse: Decodable { let jpeg: String }
    private struct LaunchResponse: Decodable { var chromePid: Int32; var restored: String? }
    private struct AddressResponse: Decodable { let url: String }
    private struct CheckResponse: Decodable { var satisfied: Bool }
    private struct EmptyResponse: Decodable {}
}
