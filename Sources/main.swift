import AppKit

// The app: menu bar item, settings, one landscape per screen, and the launch.

// Defaults are registered at launch (see applicationDidFinishLaunching). double(forKey:) also reads the string of a
// launch argument like "-speed 30". The value is clamped to the slider range.
// The ranges of the two sliders are here (the top speed, K.maxSpeed, is in Render.swift: the lead uses it).
enum Settings {
    static let minSpeed = 2.0
    static let minDensity = 0.2  // 1 = upstream look
    static let maxDensity = 2.0

    static var speed: Double {  // screen points per second
        get { min(max(UserDefaults.standard.double(forKey: "speed"), minSpeed), K.maxSpeed) }
        set { UserDefaults.standard.set(newValue, forKey: "speed") }
    }
    static var density: Double {
        get { min(max(UserDefaults.standard.double(forKey: "density"), minDensity), maxDensity) }
        set { UserDefaults.standard.set(newValue, forKey: "density") }
    }
}

func displayID(_ s: NSScreen) -> UInt32 {
    (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
}

@MainActor
final class Wallpaper: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let loginTag = 9002  // marks the Open at Login item (Menu.swift)
    static let exportTag = 9001  // marks the Export Frame item of the menu (Export.swift)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let engine = Engine()
    var landscapes: [UInt32: Landscape] = [:]  // by display ID (in test mode: by window number)
    var nextWorld = 0
    var spaceChanges = 0  // counts them, see spaceChanged
    var syncTimer: Timer?
    var paused = false  // not saved: the app always starts running
    var systemHolds = Set<String>()  // screen lock, display sleep, system sleep. Any one pauses. The menu and `paused` do not change.
    var systemPaused: Bool { !systemHolds.isEmpty }
    var handledLock = false  // the lock screen has its photos or the plug-in its tiles
    let lockScreen = LockScreen()
    let lockExport = LockExport()
    var sweepStep = 0  // for --sweep (Debug.swift)
    let launched = Date()

    func applicationDidFinishLaunching(_ note: Notification) {
        UserDefaults.standard.register(defaults: ["speed": 15.0, "density": 1.0])
        NSApp.setActivationPolicy(.accessory)
        item.button?.title = "山水"
        // There is no public constant for the lock notifications, so the names are strings.
        let dnc = DistributedNotificationCenter.default(), wsc = NSWorkspace.shared.notificationCenter
        // One hold per reason: a wake while the screen is still locked must not resume.
        for (c, name, hold, pause) in [
            (dnc, Notification.Name("com.apple.screenIsLocked"), "lock", true),
            (dnc, Notification.Name("com.apple.screenIsUnlocked"), "lock", false),
            (wsc, NSWorkspace.willSleepNotification, "sleep", true),
            (wsc, NSWorkspace.didWakeNotification, "sleep", false),
            (wsc, NSWorkspace.screensDidSleepNotification, "screens", true),
            (wsc, NSWorkspace.screensDidWakeNotification, "screens", false),
        ] as [(NotificationCenter, Notification.Name, String, Bool)] {
            c.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if pause { self?.systemHolds.insert(hold) } else { self?.systemHolds.remove(hold) }
                    // The display is on again behind the lock screen: ask the plug-in once more. It may not have
                    // answered in time when the display went off before the lock.
                    if !pause && hold != "lock" { self?.handledLock = false }
                    self?.applyPause()
                }
            }
        }
        item.menu = makeMenu()
        engine.start()
        lockScreen.unlock()
        NotificationCenter.default.addObserver(
            self, selector: #selector(showError(_:)), name: .generatorFailed, object: nil)
        if Opt.window {
            #if !STORE
            makeTestWindows()
            #endif
        } else {
            NotificationCenter.default.addObserver(
                self, selector: #selector(screensChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
            wsc.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            syncScreens()
        }
        if let s = Opt.seconds {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { exit(0) }
        }
        #if !STORE
        startTestLog()
        if let dir = Opt.debug { startDebug(dir) }
        if Opt.sweep { startSweep() }
        #endif
    }

    // The generator did not start: a disabled line at the top of the menu says why.
    @objc func showError(_ n: Notification) {
        let reason = (n.userInfo?["reason"] as? String) ?? "unknown"
        let title = "Error: " + String(reason.prefix(80))
        if let e = item.menu?.item(at: 0), e.title.hasPrefix("Error: ") {
            e.title = title
            return
        }
        let e = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        e.isEnabled = false
        item.menu?.insertItem(e, at: 0)
    }

    // Pause stops the pan, the timer and the engine work of every screen (Landscape.setRunning). The frame stays.
    // It is the only thing that stops the animation: a window that covers the wallpaper does not.
    // Resume goes on from the same place. A new screen while paused is drawn once, then stops.
    @objc func togglePause(_ sender: NSMenuItem) {
        paused.toggle()
        sender.title = paused ? "Resume" : "Pause"
        applyPause()
    }

    func applyPause() {
        let locked = systemHolds.contains("lock") && LockScreen.enabled
        if !locked { lockExport.stop() }
        if locked && !handledLock {
            // The plug-in gets the tiles. Every other screen gets a photo.
            handledLock = true
            lockScreen.lock(landscapes.filter { !LockScreen.maybePlugin($0.key) })
            lockExport.start(landscapes.filter { LockScreen.maybePlugin($0.key) })
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.lockExport.active, !self.lockExport.answered else { return }
                    self.lockExport.stop()  // nobody shows the tiles
                    self.applyPause()
                }
            }
        }
        // While the plug-in shows a landscape, the lock is no reason to pause it (the display sleep is).
        for (id, l) in landscapes {
            l.paused = paused || !systemHolds.subtracting(lockExport.has(id) ? ["lock"] : []).isEmpty
        }
        lockExport.update()
        if !locked {
            handledLock = false
            lockScreen.unlock()
        }
    }

    @objc func toggleLockScreen(_ sender: NSMenuItem) {
        if !LockScreen.enabled && !setPaperForLockScreen() { return }
        LockScreen.enabled.toggle()
        sender.state = LockScreen.enabled ? .on : .off
    }

    @objc func speedChanged(_ s: NSSlider) { applySpeed(s.doubleValue) }
    @objc func densityChanged(_ s: NSSlider) { applyDensity(s.doubleValue) }

    // The sliders and --sweep use these two. They apply to all screens.
    func applySpeed(_ v: Double) {
        Settings.speed = v
        landscapes.values.forEach { $0.repan(speed: v) }  // at once, without a jump. The lead does not depend on the speed.
    }

    func applyDensity(_ d: Double) {
        Settings.density = d  // new chunks only: tiles that are drawn stay
        landscapes.values.forEach { $0.engine.setDensity(id: $0.id, d) }
    }

    // The screen setup changed. The notification comes several times in a row: wait until it is quiet.
    @objc func screensChanged() {
        syncTimer?.invalidate()
        syncTimer = commonTimer(0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncScreens() }
        }
    }

    // One landscape per screen, found by display ID.
    //  - same ID, frame and scale: nothing happens, the landscape keeps running
    //  - another frame or scale: a new landscape (a new world). The old one stays on the screen until the new one is
    //    ready and has faded in (see Landscape.checkReady), then the old one closes
    //  - a new screen: a new landscape
    //  - a screen that is gone: its landscape stops
    func syncScreens() {
        asRegular(makeLandscapes)
        if !systemHolds.contains("lock") { lockScreen.unlock() }  // a screen that was unplugged while locked is back
    }

    func makeLandscapes() {
        var seen = Set<UInt32>()
        for screen in NSScreen.screens {
            let key = displayID(screen)
            seen.insert(key)
            let cur = landscapes[key]
            if let cur = cur, cur.screenFrame == screen.frame, cur.backing == screen.backingScaleFactor { continue }
            var old: Landscape? = nil
            if let cur = cur {
                // if cur is not shown yet, the one on the screen is the one that cur would replace
                old = cur.started ? cur : cur.replaced
                cur.replaced = nil
                if !cur.started { cur.stop() }
            }
            let land = makeLandscape(screen)
            land.replaced = old
            landscapes[key] = land
        }
        for (key, land) in landscapes where !seen.contains(key) {
            land.stop()
            landscapes[key] = nil
        }
    }

    // The first visit to a Space makes its window (see asRegular). A Space with an app in full screen gets none:
    // trying it would switch the Dock icon on and off at each visit, in the middle of the next swipe.
    @objc func spaceChanged() {
        #if !STORE
        testLog("SPACE changed")
        #endif
        landscapes.values.forEach { $0.updateDrive(spaceChanged: true) }
        coverSpaces()
        // The notification can come before the Space is ready (seen with a new desktop that is clicked in Mission Control:
        // the old one was still there 0.24 s later). So look again, until the next change.
        spaceChanges += 1
        let n = spaceChanges
        for s in [0.4, 1, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                MainActor.assumeIsolated { if let self, self.spaceChanges == n { self.coverSpaces() } }
            }
        }
    }

    func coverSpaces() {
        landscapes.values.forEach { $0.closeExtraPanes() }
        let bare = landscapes.filter { $0.value.needsPane && desktopIsShown(on: $0.key) }.values
        if bare.isEmpty { return }
        #if !STORE
        testLog("new window for this Space")
        #endif
        asRegular { bare.forEach { $0.coverActiveSpace() } }
    }

    // A normal Space shows the desktop icons (a window of the Finder), a full screen Space does not.
    func desktopIsShown(on display: UInt32) -> Bool {
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty { return true }
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow)), screen = CGDisplayBounds(display)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { w in
            guard w[kCGWindowLayer as String] as? Int == icons, let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b) else { return false }
            // At its place: during a swipe the desktop that comes in is on the screen too, but the active Space is still the
            // old one. A window made then would be for the wrong Space (and the Dock icon would show for it).
            return abs(r.minX - screen.minX) < 1 && r.width > screen.width / 2
        }
    }

    // Windows made while the app is .regular are drawn live in Space swipes and Mission Control. Windows made
    // while it is .accessory are not (they show the static desktop picture). So the app is .regular, briefly,
    // while the windows are made. The Dock icon shows for that time only.
    func asRegular(_ make: () -> Void) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.setActivationPolicy(.accessory) }
        make()
    }

    // One borderless, click-through, desktop-level window. Desktop icons stay above it.
    // It is shown later by the landscape, when the first screen is ready.
    func makeLandscape(_ screen: NSScreen) -> Landscape {
        let win = Landscape.makeWindow(frame: screen.frame, level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow))),
                                       wallpaper: true)
        nextWorld += 1
        let land = Landscape(engine: engine, id: nextWorld, window: win, scale: screen.backingScaleFactor,
                             frame: screen.frame, speed: Settings.speed, density: Settings.density)
        land.paused = paused || systemPaused  // a screen that comes while paused starts stopped (checkReady stops it)
        win.setFrame(screen.frame, display: false)
        return land
    }
}

#if !STORE
if let path = Opt.still { MainActor.assumeIsolated { renderStill(path) } }  // never returns
#endif
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = Wallpaper()
    app.delegate = delegate
    app.run()
}
