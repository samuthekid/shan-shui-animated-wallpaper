import AppKit
import ImageIO

// The landscape on the lock screen (menu item, off by default). No public API draws there: macOS shows the desktop picture.
// So on lock the animation pauses, and the desktop picture of each screen becomes a photo of its landscape, at that place.
// On unlock the picture of before is put back and the animation goes on from the same place.
// Turning it on sets the paper picture as wallpaper, after a question (Wallpaper.toggleLockScreen): that one can always be put back.
// If the app was stopped while locked, the picture is put back at the next launch.
@MainActor
final class LockScreen {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "lockScreen") }
        set { UserDefaults.standard.set(newValue, forKey: "lockScreen") }
    }
    private static let savedKey = "lockScreenSaved"  // display ID -> path of the picture to put back
    private var locked = false
    private var restoring = false
    private var options: [UInt32: [NSWorkspace.DesktopImageOptionKey: Any]] = [:]  // scaling and color of the picture of the user
    private let dir = URL.applicationSupportDirectory.appendingPathComponent("ShanShui/lock")

    // Is the wallpaper of this screen a picture that can be put back? For everything else (the plug-in, one of Apple's moving
    // ones) macOS answers with its default picture (seen on 27.3).
    static func hasPicture(_ id: UInt32) -> Bool {
        guard let s = NSScreen.screens.first(where: { displayID($0) == id }), let url = NSWorkspace.shared.desktopImageURL(for: s) else { return false }
        return url.lastPathComponent != "DefaultDesktop.heic"
    }

    // The plug-in is a wallpaper too, and must not be replaced. macOS does not say that it is chosen, only that it is installed.
    // ponytail: with the plug-in installed and a moving wallpaper of Apple chosen, nothing is shown on the lock screen.
    static func maybePlugin(_ id: UInt32) -> Bool {
        !hasPicture(id) && NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.samuapps.shanshui.lockplugin") != nil
    }

    // The plain paper picture. A copy outside the app, so it survives a rebuild, move or delete of the app.
    // One copy for every Space (each Space is applied separately), so we never delete it.
    // ponytail: if a future version ships a different picture, change this file name.
    static let paperName = "background-4k.jpg"
    static func paperPicture() throws -> URL {
        guard let url = Bundle.main.url(forResource: paperName, withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        let dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("ShanShui")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appendingPathComponent(paperName)
        if !fm.fileExists(atPath: copy.path) { try fm.copyItem(at: url, to: copy) }
        return copy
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
            // A Space that still has a wallpaper that can't be put back: from now on it has the paper picture.
            let known = Self.hasPicture(displayID(s))
            guard let back = known ? old : try? Self.paperPicture() else { continue }
            saved["\(displayID(s))"] = back.path
            options[displayID(s)] = known ? ws.desktopImageOptions(for: s) : nil
        }
        UserDefaults.standard.set(saved, forKey: Self.savedKey)  // before the change
        for s in NSScreen.screens where saved["\(displayID(s))"] != nil {
            guard let photo = photos[displayID(s)] else { continue }
            do { try ws.setDesktopImageURL(photo, for: s, options: [:]) } catch { NSLog("ShanShui lock screen: %@", "\(error)") }
        }
    }

    // On unlock, at launch, and when a screen comes back (Wallpaper.syncScreens).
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
                // A screen that was unplugged while locked still has the photo: macOS keeps the picture of each display.
                // Its entry stays until the screen is back.
                let here = Set(NSScreen.screens.map(displayID))
                UserDefaults.standard.set(saved.filter { id, _ in !here.contains { "\($0)" == id } }, forKey: Self.savedKey)
                self.options = self.options.filter { !here.contains($0.key) }
                self.restoring = false
            }
        }
    }
}
