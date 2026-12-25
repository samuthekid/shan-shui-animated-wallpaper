import AppKit
import notify

// The link between the app and the lock screen plug-in (LockPlugin/, not in the store). Only the app has an engine.
// While the screen is locked the app writes its finished tiles into the shared folder of the App Group, and says where the
// landscape is and how fast it goes. The plug-in, a wallpaper of the system, shows the same tiles and moves them.
// Both read the same clock (CACurrentMediaTime), so there is nothing to send for each frame.
struct LockState: Codable {
    struct Screen: Codable {
        var wPts, hPts, scale: Double
        var u, t0, speed: Double  // like Landscape: near scroll position u at time t0. speed 0: it stands still.
    }
    var locked = false
    var session = ""  // a new one for each lock
    var screens: [String: Screen] = [:]  // by display ID
}

enum LockLink {
    // The App Group comes from the signature, so there is no team ID in the source. nil: signed without one, no plug-in.
    static let group: String? = SecTaskCreateFromSelf(nil).flatMap {
        (SecTaskCopyValueForEntitlement($0, "com.apple.security.application-groups" as CFString, nil) as? [String])?.first
    }
    static let dir = group.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)?.appendingPathComponent("lock") }
    static var stateFile: URL? { dir?.appendingPathComponent("state.json") }
    static var paperFile: URL? { dir?.appendingPathComponent("paper") }
    static func tileFile(_ screen: String, near: Bool, _ k: Int) -> URL? { dir?.appendingPathComponent("\(screen)-\(near ? "n" : "f")\(k)") }

    // Darwin notifications carry no data: "state" = read the state again, "shown" = the plug-in shows the landscape.
    static func post(_ name: String) { if let group { notify_post("\(group).\(name)") } }
    static func on(_ name: String, _ f: @escaping @MainActor () -> Void) {
        guard let group else { return }
        var token: Int32 = 0
        notify_register_dispatch("\(group).\(name)", &token, .main) { _ in MainActor.assumeIsolated(f) }
    }

    static func read() -> LockState? { stateFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(LockState.self, from: $0) } }
}
