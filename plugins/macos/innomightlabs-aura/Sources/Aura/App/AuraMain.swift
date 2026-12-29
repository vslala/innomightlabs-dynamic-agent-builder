import Foundation

/// The same binary is the app and, when an agent starts it with a flag, the bridge to its tools.
@main
enum AuraMain {
    static func main() {
        if CommandLine.arguments.contains(MCPBridge.flag) { MCPBridge.run() }
        AuraApp.main()
    }
}
