import AppKit
import ServiceManagement

// The menu of the status item, and what its items do besides pause, speed and density (those are in main.swift).

extension Wallpaper {
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self  // menuNeedsUpdate fills the Export Frame item (Export.swift)
        menu.addItem(withTitle: "Pause", action: #selector(togglePause(_:)), keyEquivalent: "").target = self
        menu.addItem(sliderItem("Speed", Settings.minSpeed, K.maxSpeed, Settings.speed, #selector(speedChanged(_:))))
        menu.addItem(sliderItem("Density", Settings.minDensity, Settings.maxDensity, Settings.density, #selector(densityChanged(_:))))
        menu.addItem(NSMenuItem.separator())
        let export = menu.addItem(withTitle: "Export Frame", action: nil, keyEquivalent: "")
        export.tag = Wallpaper.exportTag
        export.isHidden = true
        let lock = menu.addItem(withTitle: "Show on Lock Screen", action: #selector(toggleLockScreen(_:)), keyEquivalent: "")
        lock.target = self
        lock.state = LockScreen.enabled ? .on : .off
        let more = NSMenu()
        more.delegate = self  // menuNeedsUpdate sets the checkmark of Open at Login
        let login = more.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.tag = Wallpaper.loginTag
        more.addItem(withTitle: "Animate Lock Screen…", action: #selector(showLockScreenHelp), keyEquivalent: "").target = self
        more.addItem(withTitle: "Apply App Background…", action: #selector(applyBackground), keyEquivalent: "").target = self
        more.addItem(NSMenuItem.separator())
        more.addItem(withTitle: "GitHub", action: #selector(showGitHub), keyEquivalent: "").target = self
        more.addItem(withTitle: "Privacy Policy", action: #selector(showPrivacy), keyEquivalent: "").target = self
        more.addItem(withTitle: "About Shan Shui Animated Wallpaper", action: #selector(showAbout), keyEquivalent: "").target = self
        menu.addItem(withTitle: "More", action: nil, keyEquivalent: "").submenu = more
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        return menu
    }

    func say(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    // The app changes the desktop picture only after the user presses the second button of this question (and on the lock
    // screen, see LockScreen.swift). false: cancelled or failed.
    private func setPaper(on screens: [NSScreen], _ title: String, _ text: String, button: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Cancel")  // the first button is the default
        alert.addButton(withTitle: button)
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        do {
            let paper = try LockScreen.paperPicture()
            for s in screens { try NSWorkspace.shared.setDesktopImageURL(paper, for: s, options: [:]) }
            return true
        } catch {
            say("The desktop picture could not be changed.", error.localizedDescription)
            return false
        }
    }

    @objc func applyBackground() {
        _ = setPaper(on: NSScreen.screens, "Match Mission Control?", """
            Mission Control and the Spaces bar can't show the moving landscape. They show your desktop picture instead.

            Tap "This Space" to set a plain paper picture that matches the landscape. It only changes this Space. \
            To use it everywhere, choose "Show on all Spaces" in System Settings > Wallpaper.
            """, button: "This Space")
    }

    // Show on Lock Screen goes on: the paper picture becomes the wallpaper. Nothing to do where the plug-in is the wallpaper,
    // or where the paper is there already. false: the option stays off.
    func setPaperForLockScreen() -> Bool {
        let screens = NSScreen.screens.filter {
            !LockScreen.maybePlugin(displayID($0)) && NSWorkspace.shared.desktopImageURL(for: $0)?.lastPathComponent != LockScreen.paperName
        }
        return screens.isEmpty || setPaper(on: screens, "Replace your wallpaper?", """
            Show on Lock Screen replaces your wallpaper with a plain paper picture. When you lock your Mac, a still picture \
            of the landscape takes its place.

            This only changes the current Space. After you turn it on, go to System Settings > Wallpaper and turn on \
            "Show on all Spaces".

            To go back, choose your old wallpaper there.
            """, button: "Turn On")
    }

    // Off until the user turns it on (App Review 2.4.5). The system keeps the state, and System Settings can change it too:
    // so it is read each time the menu opens (menuNeedsUpdate).
    @objc func toggleLogin() {
        let app = SMAppService.mainApp
        do {
            switch app.status {
            case .enabled: try app.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()  // the user turned it off there: only there it goes on again
            default: try app.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Open at Login could not be changed."
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    func open(_ url: String) { NSWorkspace.shared.open(URL(string: url)!) }

    @objc func showPrivacy() { open("https://samuapps.dev/shan-shui/privacy.html") }

    @objc func showLockScreenHelp() { open("https://samuapps.dev/shan-shui/#lock-screen") }

    @objc func showGitHub() { open("https://github.com/samuthekid/shan-shui-animated-wallpaper") }

    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let credits = """
            Landscape generator: shan-shui-inf by Lingdong Huang, MIT License.
            https://github.com/LingDong-/shan-shui-inf

            """
        let license = Bundle.main.url(forResource: "LICENSE-shan-shui-inf", withExtension: nil)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let text = NSMutableAttributedString(
            string: credits + license, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
        text.addAttribute(.link, value: "https://github.com/LingDong-/shan-shui-inf",
                          range: (text.string as NSString).range(of: "https://github.com/LingDong-/shan-shui-inf"))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: text])
    }

    func sliderItem(_ title: String, _ lo: Double, _ hi: Double, _ value: Double, _ action: Selector) -> NSMenuItem {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 44))
        let label = NSTextField(labelWithString: title)
        label.frame = NSRect(x: 14, y: 24, width: 172, height: 16)
        let slider = MenuSlider(value: value, minValue: lo, maxValue: hi, target: self, action: action)
        slider.frame = NSRect(x: 14, y: 4, width: 172, height: 20)
        // The menu is as wide as its longest item. The row and the slider follow that width.
        view.autoresizingMask = .width
        label.autoresizingMask = .width
        slider.autoresizingMask = .width
        view.addSubview(label)
        view.addSubview(slider)
        let item = NSMenuItem()
        item.view = view
        return item
    }
}

// A slider that lets go. In a menu, the system slider misses the release of the mouse button outside the menu (easy at the
// end of the bar) and is stuck after that (seen on macOS 27.3). This one follows the mouse itself until the release.
final class MenuSlider: NSSlider {
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let cell = cell as? NSSliderCell, let window else { return }
        let bar = cell.barRect(flipped: isFlipped), knob = cell.knobRect(flipped: isFlipped)
        let from = bar.minX + knob.width / 2, length = max(1, bar.width - knob.width)
        let x = convert(event.locationInWindow, from: nil).x
        let grab = knob.insetBy(dx: -2, dy: -20).contains(NSPoint(x: x, y: knob.midY)) ? x - knob.midX : 0  // the knob stays under the mouse
        var e = event
        while true {
            let part = min(1, max(0, (convert(e.locationInWindow, from: nil).x - grab - from) / length))
            doubleValue = minValue + (maxValue - minValue) * Double(part)
            sendAction(action, to: target)
            if e.type == .leftMouseUp { return }
            // The timeout is a second way out: the button is up, but the event went somewhere else.
            while true {
                if let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: Date(timeIntervalSinceNow: 0.1), inMode: .eventTracking, dequeue: true) {
                    e = next
                    break
                }
                if NSEvent.pressedMouseButtons & 1 == 0 { return }
            }
        }
    }
}
