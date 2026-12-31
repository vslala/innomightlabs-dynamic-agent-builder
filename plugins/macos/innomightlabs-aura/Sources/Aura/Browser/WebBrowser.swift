import Foundation

/// A browser installed on this Mac that Aura can drive for websites, with a profile of Aura's own.
///
/// That profile is apart from the person's everyday browsing: it holds only what they sign into
/// for Aura, and every project shares it, so they sign in once.
struct WebBrowser: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let executable: URL

    static let preference = "Aura.webBrowser"
    /// The choice of Aura's own test browser, which some sites turn away.
    static let testBrowser = "aura"

    static let known = [
        WebBrowser("chrome", "Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
        WebBrowser("brave", "Brave", "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"),
        WebBrowser("edge", "Microsoft Edge", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"),
    ]

    private init(_ id: String, _ name: String, _ path: String) {
        self.id = id
        self.name = name
        executable = URL(fileURLWithPath: path)
    }

    static func installed(
        _ exists: (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path) }
    ) -> [WebBrowser] {
        known.filter { exists($0.executable) }
    }

    /// The browser websites are opened in, or nil for the test browser. With no choice made, or
    /// one that is no longer installed, the first installed.
    static func chosen(_ preference: String?, from installed: [WebBrowser]) -> WebBrowser? {
        if preference == testBrowser { return nil }
        return installed.first { $0.id == preference } ?? installed.first
    }

    static var current: WebBrowser? {
        chosen(UserDefaults.standard.string(forKey: preference), from: installed())
    }

    var profile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aura/BrowserProfiles/\(id)", isDirectory: true)
    }

    /// The profile website work uses: the shared one, or with the test browser the project's own.
    static func profile(otherwise project: URL) -> URL { current?.profile ?? project }
}
