import Combine
import CryptoKit
import Foundation

/// Everything a browser demo needs, pinned: Node, Playwright, and the Chromium Playwright was
/// built against, so an update to any browser on the Mac cannot break a recording.
struct BrowserEngineBundle: Equatable, Sendable {
    struct Archive: Equatable, Sendable {
        let url: URL
        let sha256: String
        let bytes: Int64
    }

    let nodeVersion: String
    let playwrightVersion: String
    let chromiumVersion: String
    let node: Archive
    let playwright: Archive
    let chromium: Archive

    var revision: String { "node-\(nodeVersion)-playwright-\(playwrightVersion)-chromium-\(chromiumVersion)" }
    var totalBytes: Int64 { node.bytes + playwright.bytes + chromium.bytes }

    /// Apple Silicon only, like the rest of Aura.
    static let current = BrowserEngineBundle(
        nodeVersion: "22.22.0", playwrightVersion: "1.66.1", chromiumVersion: "161.0.8219.4",
        // https://nodejs.org/dist/v22.22.0/SHASUMS256.txt
        node: Archive(
            url: URL(string: "https://nodejs.org/dist/v22.22.0/node-v22.22.0-darwin-arm64.tar.gz")!,
            sha256: "5ed4db0fcf1eaf84d91ad12462631d73bf4576c1377e192d222e48026a902640", bytes: 49_000_000
        ),
        playwright: Archive(
            url: URL(string: "https://registry.npmjs.org/playwright-core/-/playwright-core-1.66.1.tgz")!,
            sha256: "278b23535e0c0047aba3e773dc6733320afcc029d045664ee56b6e0d272ec743", bytes: 3_275_857
        ),
        // Chrome for Testing, from the address Playwright itself downloads it from.
        chromium: Archive(
            url: URL(string: "https://cdn.playwright.dev/builds/cft/161.0.8219.4/mac-arm64/chrome-mac-arm64.zip")!,
            sha256: "8a19ebf4f00a0c1a45565d5bdba8d256dcdca26c1abc467515b01e0ad95a85bf", bytes: 203_772_932
        )
    )
}

struct BrowserEngineAcceptance: Codable, Equatable, Sendable {
    let revision: String
    let acceptedAt: Date
}

/// Call only after the explanation UI has been shown. Installing downloads the pinned archives and
/// checks each against its hash; it never runs npm or package scripts.
@MainActor
final class BrowserEngineInstaller: ObservableObject {
    enum State: Equatable {
        case off, awaitingConsent, installing(fraction: Double), ready
        case unavailable(String), failed(String)
    }

    @Published private(set) var state: State = .off
    let bundle: BrowserEngineBundle
    private let engineDirectory: URL
    private let defaults: UserDefaults
    private let downloader: any FileDownloading
    private let freeSpace: @Sendable (URL) -> Int64?
    private var installTask: Task<Void, Never>?
    private var removing = false
    private static let acceptanceKey = "Aura.browserEngineAcceptance"
    /// The archives, and Chromium unpacked beside its archive while installing.
    private static let spaceNeeded: Int64 = 1_000_000_000

    init(
        bundle: BrowserEngineBundle = .current,
        engineDirectory: URL = BrowserEngineInstaller.defaultDirectory,
        defaults: UserDefaults = .standard,
        downloader: any FileDownloading = URLSessionDownloader(),
        freeSpace: @escaping @Sendable (URL) -> Int64? = SpeechEngineInstaller.availableBytes
    ) {
        self.bundle = bundle; self.engineDirectory = engineDirectory; self.defaults = defaults
        self.downloader = downloader; self.freeSpace = freeSpace
        refreshAvailability()
    }

    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aura/Engines/browser", isDirectory: true)
    }

    var workingDirectory: URL { engineDirectory.appendingPathComponent(bundle.revision, isDirectory: true) }
    var nodeURL: URL { workingDirectory.appendingPathComponent("node/bin/node") }
    var chromiumURL: URL { workingDirectory.appendingPathComponent(Self.chromiumPath) }
    nonisolated static let chromiumPath =
        "chromium/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
    var isReady: Bool { state == .ready }
    var acceptance: BrowserEngineAcceptance? {
        defaults.data(forKey: Self.acceptanceKey).flatMap { try? JSONDecoder().decode(BrowserEngineAcceptance.self, from: $0) }
    }

    func refreshAvailability() {
        guard installTask == nil, !removing else { return }
        state = acceptance?.revision == bundle.revision && Self.isInstalled(at: workingDirectory, bundle: bundle) ? .ready : .off
    }

    func beginEnabling() {
        guard installTask == nil, !removing, !isReady else { return }
        guard freeSpace(engineDirectory).map({ $0 >= Self.spaceNeeded }) ?? true else {
            state = .failed("The browser engine needs at least 1 GB of free disk space."); return
        }
        state = .awaitingConsent
    }

    func declineConsent() {
        guard state == .awaitingConsent else { return }
        state = .off
    }

    func acceptConsent() {
        guard state == .awaitingConsent, installTask == nil, !removing else { return }
        let record = BrowserEngineAcceptance(revision: bundle.revision, acceptedAt: Date())
        defaults.set(try? JSONEncoder().encode(record), forKey: Self.acceptanceKey)
        install()
    }

    func retry() {
        guard case .failed = state, installTask == nil, !removing else { return }
        guard acceptance?.revision == bundle.revision else { beginEnabling(); return }
        install()
    }

    func cancelInstall() { installTask?.cancel() }

    /// Wait for the worker to stop before deleting, so a late extraction cannot resurrect the engine.
    func uninstall() async throws {
        guard !removing else { return }
        removing = true
        defer { removing = false }
        installTask?.cancel()
        await installTask?.value
        do {
            if FileManager.default.fileExists(atPath: engineDirectory.path) {
                try FileManager.default.removeItem(at: engineDirectory)
            }
            defaults.removeObject(forKey: Self.acceptanceKey)
            state = .off
        } catch {
            state = .failed("The browser engine could not be removed: \(error.localizedDescription)")
            throw error
        }
    }

    private func install() {
        state = .installing(fraction: 0)
        let bundle = bundle, directory = workingDirectory, downloader = downloader
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in
                guard let self, case .installing = self.state, self.installTask?.isCancelled == false else { return }
                self.state = .installing(fraction: fraction)
            }
        }
        installTask = Task { [weak self] in
            let worker = Task.detached {
                try await Self.install(bundle, at: directory, downloader: downloader, progress: report)
            }
            do {
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                self?.state = .ready
            } catch is CancellationError { self?.state = .off }
            catch { self?.state = .failed(error.localizedDescription) }
            self?.installTask = nil
        }
    }

    nonisolated private static func isInstalled(at directory: URL, bundle: BrowserEngineBundle) -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: directory.appendingPathComponent("node/bin/node").path),
              fm.isExecutableFile(atPath: directory.appendingPathComponent(chromiumPath).path),
              fm.fileExists(atPath: directory.appendingPathComponent("node_modules/playwright-core/index.mjs").path),
              let receipt = try? String(contentsOf: directory.appendingPathComponent(".installed"), encoding: .utf8),
              let data = try? Data(contentsOf: directory.appendingPathComponent("node_modules/playwright-core/package.json")),
              let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return receipt == bundle.revision && package["name"] as? String == "playwright-core"
            && package["version"] as? String == bundle.playwrightVersion
    }

    nonisolated private static func install(
        _ bundle: BrowserEngineBundle, at directory: URL, downloader: any FileDownloading,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let fm = FileManager.default, parent = directory.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        let runtime = staging.appendingPathComponent("runtime", isDirectory: true)
        try fm.createDirectory(at: runtime, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let archives = [(bundle.node, "node"), (bundle.playwright, "node_modules/playwright-core"),
                        (bundle.chromium, "chromium")]
        var finished: Int64 = 0
        for (archive, folder) in archives {
            try Task.checkCancellation()
            let downloaded = staging.appendingPathComponent(archive.url.lastPathComponent)
            let done = finished
            try await downloader.download(archive.url, to: downloaded) {
                progress(min(1, Double(done + $0) / Double(bundle.totalBytes)))
            }
            try Task.checkCancellation()
            guard try hash(downloaded) == archive.sha256 else { throw InstallError.checksum(archive.url.lastPathComponent) }
            let destination = runtime.appendingPathComponent(folder, isDirectory: true)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            try extract(downloaded, to: destination)
            try fm.removeItem(at: downloaded)
            finished += archive.bytes
            progress(min(1, Double(finished) / Double(bundle.totalBytes)))
        }
        try Data("{\"private\":true}".utf8).write(to: runtime.appendingPathComponent("package.json"))
        try Data(bundle.revision.utf8).write(to: runtime.appendingPathComponent(".installed"))
        guard isInstalled(at: runtime, bundle: bundle) else { throw InstallError.incomplete }
        try Task.checkCancellation()
        // Keep a previous runtime intact until every archive and the extracted layout have passed.
        let backup = staging.appendingPathComponent("previous", isDirectory: true)
        let hadPrevious = fm.fileExists(atPath: directory.path)
        if hadPrevious { try fm.moveItem(at: directory, to: backup) }
        do { try fm.moveItem(at: runtime, to: directory) }
        catch {
            if hadPrevious { try fm.moveItem(at: backup, to: directory) }
            throw error
        }
    }

    nonisolated private static func hash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func extract(_ archive: URL, to directory: URL) throws {
        let process = Process()
        // `ditto` keeps an application bundle's links and permissions, which a zip of one needs.
        if archive.pathExtension == "zip" {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", archive.path, directory.path]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xzf", archive.path, "--strip-components=1", "-C", directory.path]
        }
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(120)
        while process.isRunning {
            if Task.isCancelled || Date() > deadline {
                process.terminate(); process.waitUntilExit()
                try Task.checkCancellation()
                throw InstallError.extraction
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard process.terminationStatus == 0 else { throw InstallError.extraction }
    }

    enum InstallError: Error, LocalizedError {
        case checksum(String), extraction, incomplete
        var errorDescription: String? {
            switch self {
            case .checksum(let file): "\(file) failed its SHA-256 check and was discarded. Try again."
            case .extraction: "The browser engine archive could not be unpacked."
            case .incomplete: "The browser engine archive has an incomplete runtime layout."
            }
        }
    }
}
