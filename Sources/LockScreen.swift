import AppKit
import ImageIO

// The landscape on the lock screen (menu item, off by default). No public API draws there: macOS shows the desktop picture.
// So on lock the animation pauses, and the desktop picture of each screen becomes a photo of its landscape, at that place.
// On unlock the picture of the user is put back and the animation goes on from the same place.
// If the app was stopped while locked, the picture is put back at the next launch.
@MainActor
final class LockScreen {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "lockScreen") }
        set { UserDefaults.standard.set(newValue, forKey: "lockScreen") }
    }
    private static let savedKey = "lockScreenSaved"  // display ID -> path of the picture of the user
    private var locked = false
    private var options: [UInt32: [NSWorkspace.DesktopImageOptionKey: Any]] = [:]  // scaling and color of the picture of the user
    private let dir = URL.applicationSupportDirectory.appendingPathComponent("ShanShui/lock")

    // Is the wallpaper of this screen a picture that can be put back? For everything else macOS answers with its default
    // picture (seen on 27.3). A user of exactly that default picture gets no photo: better than to lose a wallpaper.
    static func hasPicture(_ id: UInt32) -> Bool {
        guard let s = NSScreen.screens.first(where: { displayID($0) == id }), let url = NSWorkspace.shared.desktopImageURL(for: s) else { return false }
        return url.lastPathComponent != "DefaultDesktop.heic"
    }

    // Takes the photo of the frame that stays: the landscape pauses in the same turn (Wallpaper.applyPause).
    func lock(_ landscapes: [UInt32: Landscape]) {
        guard !locked, !landscapes.isEmpty else { return }
        locked = true
        // A new name for every photo: with a known name macOS shows its old copy.
        let stamp = Int(Date().timeIntervalSince1970), dir = dir
        let shots = landscapes.filter { $0.value.started }.map { (id: $0.key, frame: $0.value.captureFrame(), url: dir.appendingPathComponent("\($0.key)-\(stamp).jpg")) }
        DispatchQueue.global(qos: .userInitiated).async {
            try? FileManager.default.removeItem(at: dir)  // the photos of the last lock
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var done: [UInt32: URL] = [:]
            for s in shots {
                guard let img = composeFrame(s.frame), let d = CGImageDestinationCreateWithURL(s.url as CFURL, "public.jpeg" as CFString, 1, nil) else { continue }
                CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                if CGImageDestinationFinalize(d) { done[s.id] = s.url }
            }
            relieveMallocPressure()  // the screen-size bitmaps
            DispatchQueue.main.async { MainActor.assumeIsolated { self.show(done) } }
        }
    }

    private func show(_ photos: [UInt32: URL]) {
        guard locked else { return }  // unlocked in the meantime
        let ws = NSWorkspace.shared
        var saved: [String: String] = [:]
        for s in NSScreen.screens where photos[displayID(s)] != nil {
            guard let old = ws.desktopImageURL(for: s) else { continue }
            saved["\(displayID(s))"] = old.path
            options[displayID(s)] = ws.desktopImageOptions(for: s)
        }
        UserDefaults.standard.set(saved, forKey: Self.savedKey)  // before the change
        for s in NSScreen.screens where saved["\(displayID(s))"] != nil {
            do { try ws.setDesktopImageURL(photos[displayID(s)]!, for: s, options: [:]) } catch { NSLog("ShanShui lock screen: %@", "\(error)") }
        }
    }

    // On unlock and at launch.
    func unlock() {
        locked = false
        guard let saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: String] else { return }
        for s in NSScreen.screens {
            guard let path = saved["\(displayID(s))"] else { continue }
            do { try NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: s, options: options[displayID(s)] ?? [:]) } catch { NSLog("ShanShui restore: %@", "\(error)") }
        }
        UserDefaults.standard.removeObject(forKey: Self.savedKey)
        options = [:]
    }
}
