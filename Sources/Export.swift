import AppKit
import ImageIO
import IOSurface
import QuartzCore
import ServiceManagement
import UniformTypeIdentifiers

// "Export Current Frame…": a PNG through a save panel. The frame is composed in Compose.swift.

extension Landscape {
    // The tiles that cover the visible range, and the pan offset, at one `now`. Main thread. The pan keeps running.
    func captureFrame() -> FrameCapture {
        let u = currentU(CACurrentMediaTime())
        func visible(_ tiles: [Int: CALayer], from: Double) -> TileList {
            var r: TileList = []
            for k in visibleTiles(from: from, width: geo.wUnits) {
                if let s = tiles[k]?.contents as? IOSurface { r.append((k, s)) }
            }
            return r
        }
        return FrameCapture(geo: geo, u: u, near: visible(nearTiles, from: u), far: visible(farTiles, from: u * K.parallax))
    }

    // The geometry of the PNG export: the tiles are drawn again at the backing scale.
    var exportGeo: Geo { Geo(wPts: geo.wPts, hPts: geo.hPts, scale: geo.scale, pixelScale: geo.scale) }
}

// Writes the frame as a PNG (sRGB, DPI = 72 x backing scale, so that macOS shows the size in points).
// Returns nil, or the message of the error.
func writePNG(_ f: FrameCapture, to url: URL) -> String? {
    guard let img = composeFrame(f) else { return "The frame could not be composed." }
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return "The file could not be created." }
    let dpi = 72 * f.geo.px
    let props = [kCGImagePropertyDPIWidth as String: dpi, kCGImagePropertyDPIHeight as String: dpi] as CFDictionary
    CGImageDestinationAddImage(dest, img, props)
    return CGImageDestinationFinalize(dest) ? nil : "The PNG could not be written."
}

extension Wallpaper {
    // The Export Frame item follows the screens: it is made again when the menu opens.
    // One screen: the item exports it at once. Several: a submenu with one item per screen.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.item(withTag: Wallpaper.loginTag)?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        guard let e = menu.items.first(where: { $0.tag == Wallpaper.exportTag }) else { return }
        e.submenu = nil
        e.title = "Export Frame"
        e.action = nil
        e.isHidden = Opt.window || landscapes.isEmpty
        if e.isHidden { return }
        let keys = landscapes.keys.sorted()
        let screens = NSScreen.screens
        if screens.count > 1 {
            let sub = NSMenu()
            for key in keys {
                let name = screens.first { displayID($0) == key }?.localizedName ?? "Screen"
                let i = sub.addItem(withTitle: "\(name)…", action: #selector(exportFrame(_:)), keyEquivalent: "")
                i.representedObject = NSNumber(value: key)
                i.target = self
            }
            e.submenu = sub
        } else {
            e.title = "Export Current Frame…"
            e.action = #selector(exportFrame(_:))
            e.target = self
            e.representedObject = NSNumber(value: keys[0])
        }
    }

    @objc func exportFrame(_ sender: NSMenuItem) {
        guard let key = (sender.representedObject as? NSNumber)?.uint32Value, landscapes[key] != nil else { return }
        NSApp.activate(ignoringOtherApps: true)  // the app has no Dock icon: bring the panel to the front
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        panel.nameFieldStringValue = "ShanShui \(stamp.string(from: Date())).png"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url, let land = landscapes[key], !land.stopped else { return }
        // The state is taken now, on the main thread. The panning goes on while the PNG is made.
        // The tiles are drawn again at the backing scale (the live tiles have K.pixelScale): temporary, freed after the PNG.
        let u = land.currentU(CACurrentMediaTime())
        let geo = land.exportGeo, engine = land.engine, id = land.id
        DispatchQueue.global(qos: .utility).async {
            let capture = engine.q.sync { engine.exportTiles(id: id, u: u, geo: geo) }
            let error = writePNG(capture, to: url)
            relieveMallocPressure()  // the screen-size bitmap is freed by now
            guard let message = error else { return }
            DispatchQueue.main.async {
                NSLog("ShanShui export failed: %@", message)
                let alert = NSAlert()
                alert.messageText = "The frame could not be exported."
                alert.informativeText = message
                alert.runModal()
            }
        }
    }
}
