import AppKit

@main
enum SecreteoMacOS15SmokeHost {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.run()
    }
}
