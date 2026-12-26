import AppKit
import IOSurface
import QuartzCore

// One screen: its windows (one per Space, all with the same picture), the pan, the tiles that the engine delivers.

// One window and its layers (paper, far, near). Each Space has its own: such a window slides with its Space and stays
// in Mission Control, like the system wallpaper. One window on all Spaces cannot do that: it leaves with the old Space,
// and is on the new one only when the swipe has ended (measured on macOS 27.2).
@MainActor
final class Pane {
    let window: NSWindow
    let paperBox = CALayer(), farBox = CALayer(), nearBox = CALayer()
    var near: [Int: CALayer] = [:]
    var far: [Int: CALayer] = [:]
    var paper: [Int: CALayer] = [:]  // paperW wide, in the paper box. The paper box moves exactly like the near box.

    var visible: Bool { window.occlusionState.contains(.visible) }

    init(_ window: NSWindow, size: CGSize) {
        self.window = window
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        window.contentView = view
        let root = view.layer!
        root.backgroundColor = K.paperColor
        for box in [paperBox, farBox, nearBox] {
            box.anchorPoint = .zero
            box.position = .zero
            box.bounds = CGRect(origin: .zero, size: size)
            root.addSublayer(box)
        }
    }
}

// Main thread only. Time model: near scroll position u (world units) at time t0, moving with `speed`.
@MainActor
final class Landscape: NSObject {
    var panes: [Pane]  // never empty. The first one comes with the landscape, the others with coverActiveSpace().
    let engine: Engine
    let id: Int              // the world of this screen in the engine
    let screenFrame: CGRect  // to see if the screen changed
    let backing: CGFloat
    let geo: Geo
    var nearTiles: [Int: Tile] = [:]  // the pixels, shared by the layers of all panes
    var farTiles: [Int: Tile] = [:]
    var u = 0.0
    var t0 = CACurrentMediaTime()  // the time of u. Set by repan() only.
    var started = false  // the window is hidden until the first screen and the lead are ready, see checkReady()
    var running = false  // pan and generation are on. Starts with the window.
    var stopped = false
    var paused = false { didSet { if started { setRunning(!paused) } } }  // the menu item Pause. It is the only reason to stop.
    var replaced: Landscape?  // the landscape of the same screen before a change: it stays until this one is shown
    var speed: Double  // the pan speed (slider), points per second. Constant: nothing slows the pan.
    var baseN = 0.0, baseF = 0.0  // world x at x = 0 of the near and far box. Moves forward from time to time: small floats.
    var rangeN: ClosedRange<Int> = 0...0
    var rangeF: ClosedRange<Int> = 0...0
    var timer: Timer?

    // The window of a landscape. The wallpaper window is borderless, click-through, on one Space, at the desktop
    // level (desktop icons stay above it). The test window is a normal titled window at the given level.
    // Either way, it is shown later by the landscape, when the first screen is ready.
    static func makeWindow(frame: NSRect, level: NSWindow.Level, wallpaper: Bool) -> NSWindow {
        let win = NSWindow(contentRect: frame, styleMask: wallpaper ? .borderless : [.titled], backing: .buffered, defer: false)
        win.level = level
        if wallpaper {
            // .stationary: Mission Control does not hide it. Not .canJoinAllSpaces: it slides with its own Space (see Pane).
            win.collectionBehavior = [.stationary, .ignoresCycle]
            win.ignoresMouseEvents = true
            win.animationBehavior = .none  // it is there at once, without the zoom of a new window
        }
        win.isReleasedWhenClosed = false  // the landscape owns it
        return win
    }

    init(engine: Engine, id: Int, window: NSWindow, scale: CGFloat, frame: CGRect, speed: Double, density: Double) {
        self.engine = engine
        self.id = id
        self.panes = [Pane(window, size: frame.size)]
        self.screenFrame = frame
        self.backing = scale
        self.speed = speed
        let size = frame.size
        let g = Geo(wPts: Double(size.width), hPts: Double(size.height), scale: Double(scale))
        geo = g
        super.init()
        engine.register(id: id, geo: g, density: density) { [weak self] isNear, k, surface in
            self?.place(near: isNear, k: k, surface: surface)
        }
        repan()
        tick()
        scheduleTimer()
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }

    @objc func visibilityChanged(_ n: Notification) {
        guard let p = panes.first(where: { $0.window === n.object as? NSWindow }) else { return }
        if p.visible { moveAll(to: currentU()) }  // it was hidden, see Frames.step
        updateDrive()
    }

    // The Space on the screen has no window of ours. One that is visible counts too: at the end of a swipe the window is there
    // a moment before its Space is the active one.
    var needsPane: Bool { started && !stopped && !panes.contains { $0.window.isOnActiveSpace || $0.visible } }

    // A Space was closed: macOS moved its window to this one. One is enough.
    func closeExtraPanes() {
        for extra in panes.filter({ $0.window.isOnActiveSpace }).dropFirst() {
            extra.window.close()
            panes.removeAll { $0 === extra }
        }
    }

    // Gives the Space on the screen a window. Called when the active Space changes.
    // ponytail: no public API puts a window on another Space, so a Space gets its window at the first visit after the
    // launch. Until then it shows the desktop picture. (Window restoration was tried: macOS puts all of them on one Space.)
    func coverActiveSpace() {
        guard needsPane else { return }
        let first = panes[0].window
        let pane = Pane(Landscape.makeWindow(frame: screenFrame, level: first.level, wallpaper: true), size: screenFrame.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (k, s) in nearTiles { setTile(pane, near: true, k: k, s) }
        for (k, s) in farTiles { setTile(pane, near: false, k: k, s) }
        panes.append(pane)
        repan()  // all panes start again from the same moment, so they show the same picture
        CATransaction.commit()
        tick()   // the paper
        pane.window.setFrame(screenFrame, display: false)
        pane.window.alphaValue = 0
        pane.window.orderFrontRegardless()
        if !pane.window.isOnActiveSpace {  // this Space takes no such window
            pane.window.close()
            panes.removeLast()
            return
        }
        fadeIn(pane.window, 1.5)
    }

    // The window is on the screen already, with alpha 0.
    func fadeIn(_ window: NSWindow, _ seconds: Double) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = seconds
        window.animator().alphaValue = 1
        NSAnimationContext.endGrouping()
    }

    func scheduleTimer() {
        timer = commonTimer(1) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.5
    }

    func currentU(_ now: Double = CACurrentMediaTime()) -> Double {
        guard running && !held else { return u }
        let t = now - t0, e = min(t, ease)
        return u + speed / geo.sPts * (ease > 0 ? easeFrom * e + (1 - easeFrom) * e * e / (2 * ease) + (t - e) : t)
    }

    // A start eases in: at t0 the pan has the part easeFrom of its speed, and after `ease` seconds all of it.
    var held = false  // see updateDrive
    var ease = 0.0, easeFrom = 1.0

    // Moves u to this moment. Then the state (speed, running, held, ease) can change without a jump.
    func sync(_ now: Double) {
        let t = now - t0
        u = currentU(now)
        if running && !held && t < ease {
            easeFrom += (1 - easeFrom) * t / ease
            ease -= t
        } else {
            ease = 0
            easeFrom = 1
        }
        t0 = now
    }

    // Not for the lock screen plug-in: it goes on with a constant speed.
    func startEase() {
        ease = onTile == nil ? K.easeSeconds : 0
        easeFrom = onTile == nil ? 0 : 1
    }

    // When the landscape moves.
    // It stands still during a Space swipe (also in Mission Control) and while nobody sees it. While a swipe is held
    // halfway macOS often does not refresh the screen (a video in a browser stops too, seen on macOS 27.2). A landscape that
    // went on would jump to its new place when the screen is refreshed again. Now there is nothing to catch up with:
    // it goes on from the same place, slowly at first (ease).
    // Frames.swift moves the layers.
    func updateDrive() {
        guard started, !stopped else { return }
        let now = CACurrentMediaTime(), visible = panes.contains { $0.visible }
        // The last point of a swipe takes a moment, and the window server gives whole points only. A slow pan that starts in it
        // looks like a step back: after a swipe to the left the window still creeps to the right (measured on macOS 27.3).
        if visible { Frames.shared.look(self) }
        let still = onTile == nil && (!visible || now - lastMoving < K.restSeconds)
        if still != held {
            sync(now)
            held = still
            moveAll(to: u)
            if !still { startEase() }
        }
        Frames.shared.set(self, shown: running && visible)  // a window that comes back calls visibilityChanged
    }

    // The three layers of a pane at scroll position u. Paper and near: the same numbers, so the paper grain does not
    // move against the paper baked into the tiles.
    func move(_ p: Pane, to u: Double) {
        let sp = geo.sPts
        p.paperBox.bounds.origin.x = (u - baseN) * sp
        p.nearBox.bounds.origin.x = (u - baseN) * sp
        p.farBox.bounds.origin.x = (u * K.parallax - baseF) * sp
    }

    func moveAll(to u: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panes.forEach { move($0, to: u) }
        CATransaction.commit()
    }

    // Changes the speed or the running state without a jump: u is moved to this moment under the old ones.
    func repan(speed newSpeed: Double? = nil, running newRunning: Bool? = nil) {
        sync(CACurrentMediaTime())
        if let s = newSpeed { speed = s }
        if let r = newRunning {
            if r && !running { startEase() }
            running = r
        }
        moveAll(to: u)
        updateDrive()
    }

    var onTile: ((Bool, Int, Tile) -> Void)?  // near, k, tile: the lock screen plug-in gets a copy (LockExport.swift)
    var lastMoving = 0.0  // when a window was not at its place, see Frames.look

    // Every wanted tile is there (first screen plus lead): show the window with a fade. Until then the normal
    // desktop wallpaper (or the old landscape of this screen) stays visible. The pan starts now.
    func checkReady() {
        for k in rangeN where nearTiles[k] == nil { return }
        for k in rangeF where farTiles[k] == nil { return }
        started = true
        repan(running: true)
        let window = panes[0].window
        window.alphaValue = 0
        window.orderFrontRegardless()
        updateDrive()
        fadeIn(window, 1)
        if paused { setRunning(false) }  // a screen that comes while paused is drawn once, then stops
        if let old = replaced {
            // this landscape fades in above the old one of the same screen. When it is solid, the old one goes.
            replaced = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { MainActor.assumeIsolated { old.stop() } }
        }
    }

    // Paused: no animation, no generation, no timer. A covered window does not stop it, and no Space swipe does.
    func setRunning(_ r: Bool) {
        if r == running { return }
        repan(running: r)
        engine.setActive(id: id, r)
        timer?.invalidate()
        timer = nil
        if r {
            tick()
            scheduleTimer()
        }
    }

    func tileX(_ isNear: Bool, _ k: Int) -> Double {
        (Double(k) * K.tileW - (isNear ? baseN : baseF)) * geo.sPts
    }

    // Once per second: which tiles are wanted, drop old tiles, move the origin forward when it is far from zero.
    func tick() {
        guard running || !started else { return }  // before the window is shown, tiles are wanted too
        if (currentU() - baseN) * geo.sPts > K.rebaseDistance { rebase() }
        let now = currentU()
        let w = geo.wUnits
        // Lead: leadSeconds of travel at the MAXIMUM speed, at least K.ahead tiles. It does not depend on the
        // current speed, so a jump of the slider never outruns the tiles. The engine plans K.reach units further.
        let speedU = K.maxSpeed / geo.sPts  // world units per second
        let leadN = max(K.ahead, Int((speedU * K.leadSeconds / K.tileW).rounded(.up)))
        let leadF = max(K.ahead, Int((speedU * K.parallax * K.leadSeconds / K.tileW).rounded(.up)))
        let n = visibleTiles(from: now, width: w), f = visibleTiles(from: now * K.parallax, width: w)
        let newN = n.lowerBound...(n.upperBound + leadN), newF = f.lowerBound...(f.upperBound + leadF)
        engine.request(id: id, near: newN, far: newF, u: now)
        if newN == rangeN && newF == rangeF && panes.allSatisfy({ !$0.paper.isEmpty }) { return followHidden(now) }
        rangeN = newN
        rangeF = newF
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Only tiles behind the view go. A tile ahead stays even if the lead gets shorter: it is drawn from chunks
        // that may be freed already, and the view will use it soon.
        let lowN = rangeN.lowerBound, lowF = rangeF.lowerBound
        // paper layers: the same range as the near tiles, made here (they need no engine)
        let paperFrom = Int((Double(rangeN.lowerBound) * K.tileW / Double(K.paperW)).rounded(.down))
        let paperTo = Int(((Double(rangeN.upperBound) + 1) * K.tileW / Double(K.paperW)).rounded(.down))
        nearTiles = nearTiles.filter { $0.key >= lowN }
        farTiles = farTiles.filter { $0.key >= lowF }
        for p in panes {
            prune(&p.near) { $0 < lowN }
            prune(&p.far) { $0 < lowF }
            prune(&p.paper) { $0 < paperFrom || $0 > paperTo }
            for j in paperFrom...paperTo where p.paper[j] == nil {
                let l = makeTile(p.paperBox)
                l.bounds = CGRect(x: 0, y: 0, width: Double(K.paperW) * geo.sPts, height: Double(geo.pxH) / geo.px)
                l.position = CGPoint(x: paperX(j), y: 0)
                l.contents = paper.image  // one image for all of them
                l.contentsRect = Paper.contentsRect
                p.paper[j] = l
            }
            move(p, to: now)
        }
        CATransaction.commit()
    }

    // The windows on other Spaces, see Frames.step.
    func followHidden(_ u: Double) {
        if panes.contains(where: { !$0.visible }) { moveAll(to: u) }
    }

    func paperX(_ j: Int) -> Double { (Double(j) * Double(K.paperW) - baseN) * geo.sPts }

    // Float precision of the layers: after K.rebaseDistance points of travel the tiles and the boxes start again near zero.
    // The picture does not change.
    func rebase() {
        let now = currentU()
        baseN = (now / K.tileW).rounded(.down) * K.tileW
        baseF = (now * K.parallax / K.tileW).rounded(.down) * K.tileW
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for p in panes {
            for (k, l) in p.near { l.position.x = tileX(true, k) }
            for (k, l) in p.far { l.position.x = tileX(false, k) }
            for (j, l) in p.paper { l.position = CGPoint(x: paperX(j), y: 0) }
        }
        panes.forEach { move($0, to: now) }  // in the same transaction: no frame shows tiles moved but the boxes not
        CATransaction.commit()
    }

    // All moving layers use linear filtering: at a fraction of a pixel nothing snaps and nothing steps.
    func makeTile(_ box: CALayer) -> CALayer {
        let l = tileLayer()
        box.addSublayer(l)
        return l
    }

    // Puts a tile into one pane. True if the pane did not have it.
    // A far tile has fewer pixels than a near tile, but the same size in points: it is stretched to fit.
    @discardableResult
    func setTile(_ p: Pane, near isNear: Bool, k: Int, _ s: Tile) -> Bool {
        let old = isNear ? p.near[k] : p.far[k]
        let layer = old ?? makeTile(isNear ? p.nearBox : p.farBox)
        fill(layer, with: s, x: tileX(isNear, k), size: CGSize(width: Double(geo.pxW) / geo.px, height: Double(geo.pxH) / geo.px))
        if isNear { p.near[k] = layer } else { p.far[k] = layer }
        return old == nil
    }

    // A finished tile from the engine (main thread).
    func place(near isNear: Bool, k: Int, surface: Tile) {
        guard !stopped, k >= (isNear ? rangeN : rangeF).lowerBound else { return }  // behind the view: not needed
        if isNear { nearTiles[k] = surface } else { farTiles[k] = surface }
        let inView = visibleTiles(from: currentU() * (isNear ? 1 : K.parallax), width: geo.wUnits).contains(k)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for p in panes where setTile(p, near: isNear, k: k, surface) && started && inView {
            // A tile that comes late, already in view, fades in: no hard edge.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0
            fade.duration = 0.8
            (isNear ? p.near : p.far)[k]?.add(fade, forKey: "fade")
        }
        CATransaction.commit()
        if !started { checkReady() }
        onTile?(isNear, k, surface)
    }

    // Safe to call twice. Also stops the landscape that this one has replaced (if it is still there).
    func stop() {
        if stopped { return }
        stopped = true
        NotificationCenter.default.removeObserver(self)
        Frames.shared.set(self, shown: false)
        timer?.invalidate()
        timer = nil
        engine.unregister(id: id)
        replaced?.stop()
        replaced = nil
        panes.forEach { $0.window.close() }
    }
}
