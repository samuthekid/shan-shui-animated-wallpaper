import AppKit
import ImageIO

// The landscape on the lock screen (menu item, off by default). No public API draws there: macOS shows the desktop picture.
// So while the screen is locked, the desktop picture is a photo of the landscape, and a new one comes every few seconds.
// The picture of the user is put back on unlock (or at the next launch, if the app was stopped while locked).
@MainActor
final class LockScreen {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "lockScreen") }
        set { UserDefaults.standard.set(newValue, forKey: "lockScreen") }
    }
    private static let savedKey = "lockScreenSaved"  // display ID -> path of the picture of the user
    private let seconds = max(0.5, UserDefaults.standard.object(forKey: "lockSeconds") == nil ? 3 : UserDefaults.standard.double(forKey: "lockSeconds"))
    private var timer: Timer?
    private var activity: NSObjectProtocol?  // without it App Nap slows the timer down
    private var busy = false
    // macOS keeps its own copy of every photo in a cache (about 6 MB each, measured on 27.2; I found no cleanup). With a
    // reused file name it shows the old copy. So the number of photos is limited: after that the last one stays.
    private var left = 0
    private static let maxPhotos = 20  // per lock or display wake
    private var count = Int(Date().timeIntervalSince1970)  // every photo has a new name: macOS keeps the old picture for the same name
    private let dir = URL.applicationSupportDirectory.appendingPathComponent("ShanShui/lock")

    func start(_ landscapes: @escaping @MainActor () -> [UInt32: Landscape]) {
        guard timer == nil else { return }
        left = Self.maxPhotos
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Lock screen landscape")
        timer = commonTimer(seconds) { [weak self] _ in MainActor.assumeIsolated { self?.shoot(landscapes()) } }
        shoot(landscapes())
    }

    // The display sleeps: no new photos, the last one stays.
    func pause() {
        timer?.invalidate()
        timer = nil
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
    }

    private func shoot(_ landscapes: [UInt32: Landscape]) {
        guard !busy, left > 0 else { return }
        busy = true
        left -= 1
        count += 1
        let shots = landscapes.filter { $0.value.started }.map { (id: $0.key, frame: $0.value.captureFrame(), url: dir.appendingPathComponent("\($0.key)-\(count).jpg")) }
        DispatchQueue.global(qos: .userInitiated).async {
            for s in shots {
                guard let img = composeFrame(s.frame), let d = CGImageDestinationCreateWithURL(s.url as CFURL, "public.jpeg" as CFString, 1, nil) else { continue }
                CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                CGImageDestinationFinalize(d)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.show(shots.map { ($0.id, $0.url) }) } }
        }
    }

    private func show(_ shots: [(UInt32, URL)]) {
        busy = false
        guard timer != nil else { return }  // unlocked in the meantime
        let ws = NSWorkspace.shared
        var saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: String] ?? [:]
        for s in NSScreen.screens {
            guard let url = shots.first(where: { $0.0 == displayID(s) })?.1 else { continue }
            if saved["\(displayID(s))"] == nil, let old = ws.desktopImageURL(for: s) {
                saved["\(displayID(s))"] = old.path
                UserDefaults.standard.set(saved, forKey: Self.savedKey)
            }
            do { try ws.setDesktopImageURL(url, for: s, options: [:]) } catch { NSLog("ShanShui lock screen: %@", "\(error)") }
        }
        // the older photos go, except the one before: it may still be on the screen
        let keep = Set([count, count - 1].map { "-\($0).jpg" })
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        where !keep.contains(where: f.lastPathComponent.hasSuffix) { try? FileManager.default.removeItem(at: f) }
    }

    func restore() {
        pause()
        let saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: String] ?? [:]
        for s in NSScreen.screens {
            guard let path = saved["\(displayID(s))"] else { continue }
            do { try NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: s, options: [:]) } catch { NSLog("ShanShui restore: %@", "\(error)") }
        }
        UserDefaults.standard.removeObject(forKey: Self.savedKey)
    }
}
