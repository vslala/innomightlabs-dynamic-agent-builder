import AppKit

/// A browser installed on this Mac that Aura can drive for websites, with a profile of Aura's own.
///
/// That profile is apart from the person's everyday browsing: it holds only what they sign into
/// for Aura, and every project shares it, so they sign in once.
struct WebBrowser: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let executable: URL
    /// Whether it loads an extension it is started with. Elsewhere the person adds Aura's once.
    let loadsExtension: Bool

    static let preference = "Aura.webBrowser"
    /// The app of a browser the person pointed Aura at.
    static let customPreference = "Aura.customBrowser"

    static let known = [
        WebBrowser("brave", "Brave", "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"),
        WebBrowser("edge", "Microsoft Edge", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"),
        // Since version 137 Google Chrome ignores the switch that loads one.
        WebBrowser("chrome", "Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                   loadsExtension: false),
    ]

    private init(_ id: String, _ name: String, _ path: String, loadsExtension: Bool = true) {
        self.id = id
        self.name = name
        executable = URL(fileURLWithPath: path)
        self.loadsExtension = loadsExtension
    }

    /// The browser at `app`, or nil when it is not built on Chromium and so cannot run the extension.
    static func at(_ app: URL) -> WebBrowser? {
        let path = app.standardizedFileURL.path
        if let found = known.first(where: { $0.app.path == path }) { return found }
        guard isChromium(app), let bundle = Bundle(url: app), let id = bundle.bundleIdentifier,
              let executable = bundle.executableURL else { return nil }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        // One Aura does not know may or may not load it by itself, so the person adds it.
        return WebBrowser(id, name, executable.path, loadsExtension: false)
    }

    /// A Chromium browser keeps the process that draws its pages inside its framework.
    static func isChromium(_ app: URL) -> Bool {
        let files = FileManager.default
        let frameworks = app.appendingPathComponent("Contents/Frameworks")
        return ((try? files.contentsOfDirectory(atPath: frameworks.path)) ?? []).contains { framework in
            let helpers = frameworks.appendingPathComponent(framework).appendingPathComponent("Helpers")
            return ((try? files.contentsOfDirectory(atPath: helpers.resolvingSymlinksInPath().path)) ?? [])
                .contains { $0.hasSuffix("(Renderer).app") }
        }
    }

    static var custom: WebBrowser? {
        UserDefaults.standard.string(forKey: customPreference).flatMap { at(URL(fileURLWithPath: $0)) }
    }

    /// Whether websites can be opened in it now.
    var isReady: Bool { loadsExtension || AuraExtension.isAdded(to: profile) }

    /// The browser Aura downloads for itself, run like a person's own: a normal window with the
    /// extension. It is what websites open in where no other browser here can run the extension.
    static let builtIn = WebBrowser(
        "aura-own", "Aura's own browser",
        BrowserEngineInstaller.defaultDirectory
            .appendingPathComponent(BrowserEngineBundle.current.revision)
            .appendingPathComponent(BrowserEngineInstaller.chromiumPath).path)

    static func installed(
        _ exists: (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path) }
    ) -> [WebBrowser] {
        var browsers = known
        if let custom, !browsers.contains(where: { $0.id == custom.id }) { browsers.append(custom) }
        return (browsers + [builtIn]).filter { exists($0.executable) }
    }

    /// The app this browser is, to tell whether it is the person's default.
    var app: URL { executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    func isDefault(_ defaultApp: URL?) -> Bool {
        defaultApp?.standardizedFileURL.path == app.standardizedFileURL.path
    }

    static var defaultApp: URL? {
        URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    }

    /// The browser websites are opened in: the one chosen, else the person's default, else the first
    /// installed, Aura's own being last. Unasked, only one that is ready is used. Nil only before any
    /// is there.
    static func chosen(
        _ preference: String?, from installed: [WebBrowser], defaultApp: URL? = nil,
        isReady: (WebBrowser) -> Bool = { $0.isReady }
    ) -> WebBrowser? {
        let ready = installed.filter(isReady)
        return installed.first { $0.id == preference } ?? ready.first { $0.isDefault(defaultApp) } ?? ready.first
    }

    static var current: WebBrowser? {
        chosen(UserDefaults.standard.string(forKey: preference), from: installed(), defaultApp: defaultApp)
    }

    var profile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aura/BrowserProfiles/\(id)", isDirectory: true)
    }

    /// The profile website work uses: the shared one, or with no browser yet the project's own.
    static func profile(otherwise project: URL) -> URL { current?.profile ?? project }
}
