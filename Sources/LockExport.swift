import AppKit

// The app side of the link (LockLink.swift): on lock it gives the tiles to the plug-in, and new ones as they come.
@MainActor
final class LockExport {
    private(set) var active = false
    private(set) var answered = false  // the plug-in shows the landscape
    private var state = LockState()
    private let q = DispatchQueue(label: "lock-export", qos: .userInitiated)

    init() { LockLink.on("shown") { [weak self] in if self?.active == true { self?.answered = true } } }

    func start(_ landscapes: [UInt32: Landscape]) {
        guard !active, let dir = LockLink.dir else { return }
        active = true
        answered = false
        let texels = paper.texels
        q.async {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let f = LockLink.paperFile { try? texels.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: f) }
        }
        for (id, land) in landscapes where land.started {
            for (k, l) in land.nearTiles { if let s = l.contents as? IOSurface { write(s, LockLink.tileFile("\(id)", near: true, k)) } }
            for (k, l) in land.farTiles { if let s = l.contents as? IOSurface { write(s, LockLink.tileFile("\(id)", near: false, k)) } }
            land.onTile = { [weak self] near, k, s in
                self?.write(s, LockLink.tileFile("\(id)", near: near, k))
                self?.q.async { LockLink.post("state") }
            }
        }
        update(landscapes)
    }

    // Also when the landscapes pause or go on (display sleep).
    func update(_ landscapes: [UInt32: Landscape]) {
        guard active else { return }
        state.locked = true
        state.screens = [:]
        for (id, l) in landscapes where l.started {
            let now = CACurrentMediaTime()
            state.screens["\(id)"] = .init(wPts: l.geo.wPts, hPts: l.geo.hPts, scale: l.geo.scale, u: l.currentU(now), t0: now, speed: l.running ? l.speed : 0)
        }
        send()
    }

    func stop(_ landscapes: [UInt32: Landscape]) {
        guard active else { return }
        active = false
        landscapes.values.forEach { $0.onTile = nil }
        state.locked = false
        send()
    }

    private func send() {
        guard let f = LockLink.stateFile, let d = try? JSONEncoder().encode(state) else { return }
        q.async {
            try? d.write(to: f, options: .atomic)
            LockLink.post("state")
        }
    }

    private func write(_ s: IOSurface, _ url: URL?) {
        guard let url else { return }
        q.async {
            s.lock(options: .readOnly, seed: nil)
            defer { s.unlock(options: .readOnly, seed: nil) }
            try? Data(bytesNoCopy: s.baseAddress, count: s.bytesPerRow * s.height, deallocator: .none).write(to: url, options: .atomic)
        }
    }
}
