import AppKit

// The app side of the link (LockLink.swift): on lock it gives the tiles to the plug-in, and new ones as they come.
@MainActor
final class LockExport {
    private(set) var active = false
    private(set) var answered = false  // the plug-in shows the landscape
    private var state = LockState()
    private var activity: NSObjectProtocol?  // behind the lock screen App Nap would slow the engine down, and tiles would be missing
    private var landscapes: [UInt32: Landscape] = [:]
    private let q = DispatchQueue(label: "lock-export", qos: .userInitiated)

    init() {
        LockLink.on("shown") { [weak self] in if self?.active == true { self?.answered = true } }
        // The app was stopped while locked: tell the plug-in that it is over.
        if var s = LockLink.read(), s.locked {
            s.locked = false
            state = s
            send()
        }
    }

    func start(_ landscapes: [UInt32: Landscape]) {
        guard !active, !landscapes.isEmpty, let dir = LockLink.dir else { return }
        self.landscapes = landscapes
        state.session = UUID().uuidString
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Lock screen landscape")
        active = true
        answered = false
        let texels = paper.texels
        q.async {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let f = LockLink.paperFile { try? texels.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: f) }
        }
        for (id, land) in landscapes where land.started {
            for (k, s) in land.nearTiles { write(s, LockLink.tileFile("\(id)", near: true, k)) }
            for (k, s) in land.farTiles { write(s, LockLink.tileFile("\(id)", near: false, k)) }
            land.onTile = { [weak self] near, k, s in
                self?.write(s, LockLink.tileFile("\(id)", near: near, k))
                self?.q.async { LockLink.post("state") }
            }
            // It was held (nobody sees the windows behind the lock screen) or easing in: on with the full speed.
            land.sync(CACurrentMediaTime())
            (land.ease, land.easeFrom) = (0, 1)
            land.updateDrive()
        }
        update()
    }

    func has(_ id: UInt32) -> Bool { active && landscapes[id] != nil }

    // Also when the landscapes pause or go on (display sleep).
    func update(locked: Bool = true) {
        guard active || !locked else { return }
        state.locked = locked
        state.screens = [:]
        for (id, l) in landscapes where l.started {
            let now = CACurrentMediaTime()
            state.screens["\(id)"] = .init(wPts: l.geo.wPts, hPts: l.geo.hPts, scale: l.geo.scale, u: l.currentU(now), t0: now, speed: l.running ? l.speed : 0)
        }
        send()
    }

    func stop() {
        guard active else { return }
        active = false
        landscapes.values.forEach { $0.onTile = nil }
        update(locked: false)
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
        landscapes = [:]
    }

    private func send() {
        guard let f = LockLink.stateFile, let d = try? JSONEncoder().encode(state) else { return }
        q.async {
            try? d.write(to: f, options: .atomic)
            LockLink.post("state")
        }
    }

    private func write(_ t: Tile, _ url: URL?) {
        guard let url else { return }
        let s = t.surface
        q.async {
            s.lock(options: .readOnly, seed: nil)
            defer { s.unlock(options: .readOnly, seed: nil) }
            // the file has all rows of the tile
            var d = Data(count: s.bytesPerRow * t.height)
            d.withUnsafeMutableBytes { $0.baseAddress!.advanced(by: s.bytesPerRow * t.top).copyMemory(from: s.baseAddress, byteCount: s.bytesPerRow * s.height) }
            try? d.write(to: url, options: .atomic)
        }
    }
}
