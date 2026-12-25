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
    private var restoring = false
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
        restoring = false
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

    private func isPhoto(_ url: URL?) -> Bool { url?.deletingLastPathComponent().lastPathComponent == "lock" && url?.pathComponents.contains("ShanShui") == true }

    private func show(_ photos: [UInt32: URL]) {
        guard locked else { return }  // unlocked in the meantime
        let ws = NSWorkspace.shared
        var saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: String] ?? [:]
        for s in NSScreen.screens where photos[displayID(s)] != nil {
            // A photo of ours is not the picture of the user: then the one that is already saved stays.
            guard let old = ws.desktopImageURL(for: s), !isPhoto(old) else { continue }
            saved["\(displayID(s))"] = old.path
            options[displayID(s)] = ws.desktopImageOptions(for: s)
        }
        UserDefaults.standard.set(saved, forKey: Self.savedKey)  // before the change
        for s in NSScreen.screens where saved["\(displayID(s))"] != nil {
            guard let photo = photos[displayID(s)] else { continue }
            do { try ws.setDesktopImageURL(photo, for: s, options: [:]) } catch { NSLog("ShanShui lock screen: %@", "\(error)") }
        }
    }

    // On unlock and at launch.
    func unlock() {
        guard locked || !restoring else { return }
        locked = false
        restoring = true
        restore(tries: 6)
    }

    // macOS applies a change of the picture later, and two quick ones (lock, unlock) sometimes in the wrong order: then the
    // photo stays. So look again after a moment, and put the picture back until it is really there.
    private func restore(tries: Int) {
        guard !locked, tries > 0, let saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: String], !saved.isEmpty else {
            restoring = false
            return
        }
        for s in NSScreen.screens {
            guard let path = saved["\(displayID(s))"], tries == 6 || isPhoto(NSWorkspace.shared.desktopImageURL(for: s)) else { continue }
            do { try NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: s, options: options[displayID(s)] ?? [:]) } catch { NSLog("ShanShui restore: %@", "\(error)") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.locked else { return }
                if NSScreen.screens.contains(where: { saved["\(displayID($0))"] != nil && self.isPhoto(NSWorkspace.shared.desktopImageURL(for: $0)) }) { return self.restore(tries: tries - 1) }
                UserDefaults.standard.removeObject(forKey: Self.savedKey)
                self.options = [:]
                self.restoring = false
            }
        }
    }
}
