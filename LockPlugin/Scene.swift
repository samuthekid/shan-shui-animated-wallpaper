import AppKit

// The landscape in one surface of the system wallpaper. No engine: the tiles come from the app (Sources/LockLink.swift).
// While the screen is locked it shows the landscape and moves it. All the other time, and without the app, it is plain
// paper (the picture of "Apply App Background") and costs nothing. The landscape picture is for System Settings only.
@MainActor
final class LockScene {
    let root: CALayer, screen: UInt32?, preview: Bool
    var suspended = false { didSet { drive() } }
    private let stage = CALayer(), paperBox = CALayer(), farBox = CALayer(), nearBox = CALayer()  // the boxes are in the stage
    private var near: [Int: CALayer] = [:], far: [Int: CALayer] = [:], papers: [Int: CALayer] = [:]
    private var geo: Geo?, state: LockState.Screen?, base = 0.0
    private var session = ""  // of the tiles that are here
    private var step: Timer?, load: Timer?
    private var locked = false
    private static var paper: (session: String, image: CGImage)?

    init(root: CALayer, screen: UInt32?, preview: Bool) {
        self.root = root
        self.screen = screen
        self.preview = preview
        root.backgroundColor = K.paperColor
        root.contentsGravity = .resizeAspectFill
        root.contents = Self.still(preview: preview)
        stage.opacity = 0
        root.addSublayer(stage)
        for b in [stage, paperBox, farBox, nearBox] {
            b.anchorPoint = .zero
            b.position = .zero
            b.bounds = CGRect(origin: .zero, size: root.bounds.size)
            if b !== stage { stage.addSublayer(b) }
        }
        refresh()
    }

    static func still(preview: Bool) -> CGImage? {
        Bundle.main.url(forResource: preview ? "landscape" : "background-4k", withExtension: "jpg")
            .flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    // The app wrote a new state or a new tile. (The preview in System Settings always shows its picture.)
    func refresh() {
        guard !preview, let all = LockLink.read() else { return }
        guard all.locked else { return unlock() }
        // Every lock is a session. The tile numbers start again with each launch of the app, so tiles of another session
        // must go: they would mix with the new ones.
        if all.session != session {
            clear()
            session = all.session
        }
        let id = screen.map { "\($0)" }.flatMap { all.screens[$0] == nil ? nil : $0 } ?? all.screens.keys.sorted().first
        guard let id, let s = all.screens[id] else { return unlock() }
        locked = true
        let g = Geo(wPts: s.wPts, hPts: s.hPts, scale: s.scale)
        geo = g
        state = s
        tiles(id, g)
        move()
        // The view has moved past the last tile: the app is gone. Stop, or this would go on after the unlock.
        if near.isEmpty { return unlock() }
        show(true)
        drive()
        log.notice("scene: near \(self.near.count) far \(self.far.count) paper \(self.papers.count)")
    }

    var shown: Bool { locked && !near.isEmpty }

    // The landscape stands still, and stays for a moment: the lock screen fades out over it. Then paper again.
    private func unlock() {
        guard locked else { return }
        move()
        locked = false
        drive()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.locked else { return }
                self.show(false)
                self.clear()
            }
        }
    }

    private func show(_ on: Bool) {
        guard stage.opacity != (on ? 1 : 0) else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(on ? 0.4 : 0)
        stage.opacity = on ? 1 : 0
        CATransaction.commit()
    }

    // What this surface shows now, for the host.
    func picture() -> CGImage? {
        guard shown, let g = geo, let paper = paperImage() else { return Self.still(preview: preview) }
        let u = u()
        func list(_ d: [Int: CALayer], _ from: Double) -> TileList {
            visibleTiles(from: from, width: g.wUnits).compactMap { k in (d[k]?.contents as? IOSurface).map { (k, Tile(surface: $0, top: 0, height: $0.height)) } }
        }
        return composeFrame(FrameCapture(geo: g, u: u, near: list(near, u), far: list(far, u * K.parallax)), paper: paper)
    }

    private func clear() {
        for l in [near, far, papers].flatMap(\.values) { l.removeFromSuperlayer() }
        near = [:]; far = [:]; papers = [:]
        base = 0
        session = ""
    }

    private func u() -> Double {
        guard let s = state, let g = geo else { return 0 }
        return s.u + s.speed / g.sPts * (CACurrentMediaTime() - s.t0)
    }

    private func drive() {
        let go = locked && !suspended && (state?.speed ?? 0) > 0
        if go == (step != nil) { return }
        step?.invalidate(); load?.invalidate()
        step = nil; load = nil
        guard go else { return }
        step = commonTimer(1 / K.fps(state?.speed ?? 0)) { [weak self] _ in MainActor.assumeIsolated { self?.move() } }
        load = commonTimer(2) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        // All screens at the same moment: the processor wakes up once for all of them.
        for t in [step, load] { t?.fireDate = Date(timeIntervalSinceReferenceDate: (Date.timeIntervalSinceReferenceDate / t!.timeInterval).rounded(.up) * t!.timeInterval) }
    }

    private func move() {
        guard let g = geo else { return }
        let u = u(), sp = g.sPts
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paperBox.bounds.origin.x = (u - base) * sp
        nearBox.bounds.origin.x = (u - base) * sp
        farBox.bounds.origin.x = (u * K.parallax - base * K.parallax) * sp
        CATransaction.commit()
    }

    private func tiles(_ id: String, _ g: Geo) {
        if near.isEmpty { base = u() }
        let u = u(), sp = g.sPts
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func fill(_ d: inout [Int: CALayer], _ box: CALayer, _ isNear: Bool, _ from: Double, _ base: Double) {
            let r = visibleTiles(from: from, width: g.wUnits)
            prune(&d) { $0 < r.lowerBound }
            for k in r.lowerBound...(r.upperBound + 3) where d[k] == nil {  // three tiles ahead: 25 s at the normal speed
                guard let f = LockLink.tileFile(id, near: isNear, k), let s = surface(f, isNear ? g.pxW : g.fpxW, isNear ? g.pxH : g.fpxH) else { continue }
                let l = tileLayer()
                ShanShuiLock.fill(l, with: Tile(surface: s, top: 0, height: s.height), x: (Double(k) * K.tileW - base) * sp, size: CGSize(width: Double(g.pxW) / g.px, height: Double(g.pxH) / g.px))
                box.addSublayer(l)
                d[k] = l
            }
        }
        fill(&near, nearBox, true, u, base)
        fill(&far, farBox, false, u * K.parallax, base * K.parallax)
        guard let image = paperImage() else { return }
        let w = Double(K.paperW), a = Int((u / w).rounded(.down)), b = Int(((u + g.wUnits) / w).rounded(.down)) + 1
        prune(&papers) { $0 < a }
        for j in a...b where papers[j] == nil {
            let l = tileLayer()
            l.bounds = CGRect(x: 0, y: 0, width: w * sp, height: Double(g.pxH) / g.px)
            l.position = CGPoint(x: (Double(j) * w - base) * sp, y: 0)
            l.contents = image
            l.contentsRect = Paper.contentsRect
            paperBox.addSublayer(l)
            papers[j] = l
        }
    }

    private func surface(_ f: URL, _ w: Int, _ h: Int) -> IOSurface? {
        guard let d = try? Data(contentsOf: f), let s = makeSurface(w: w, h: h), d.count == s.bytesPerRow * h else { return nil }
        s.lock(options: [], seed: nil)
        d.copyBytes(to: UnsafeMutableRawBufferPointer(start: s.baseAddress, count: d.count))
        s.unlock(options: [], seed: nil)
        return s
    }

    // One image for all surfaces of a session.
    private func paperImage() -> CGImage? {
        if let p = Self.paper, p.session == session { return p.image }
        guard let f = LockLink.paperFile, let d = try? Data(contentsOf: f), d.count == K.paperW * K.paperH * 4 else { return nil }
        let image = Paper(texels: d.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }).image
        Self.paper = (session, image)
        return image
    }

    func stop() {
        locked = false
        step?.invalidate(); load?.invalidate()
        step = nil; load = nil
        clear()
        stage.removeFromSuperlayer()
    }
}
