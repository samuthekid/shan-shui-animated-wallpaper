import AppKit
import IOSurface

// Composing one full frame from the tiles (paper, far, near): PNG export, photos for the lock screen, debug frames,
// and the picture of the lock screen plug-in.

// Everything that composeFrame needs, taken on the main thread at one moment. The surfaces are shared memory:
// holding them copies nothing.
typealias TileList = [(k: Int, tile: Tile)]

struct FrameCapture {
    let geo: Geo
    let u: Double  // near scroll position (world units) at that moment. Far and paper follow from it.
    let near: TileList
    let far: TileList
}

// Draws one tile into c. `rect` is the place of the whole tile. The pixels are read while the surface is locked.
func drawTile(_ t: Tile, in c: CGContext, rect: CGRect) {
    let s = t.surface, row = rect.height / Double(t.height)
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    guard let src = CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8,
                              bytesPerRow: s.bytesPerRow, space: sRGB, bitmapInfo: K.bitmapInfo),
          let img = src.makeImage()
    else { return }
    c.draw(img, in: CGRect(x: rect.minX, y: rect.maxY - row * Double(t.top + s.height), width: rect.width, height: row * Double(s.height)))
}

// The picture of the screen: paper, far, near, in the full pixel size of the screen. Far tiles have fewer pixels
// (see Geo): they are scaled up with high quality. One bitmap of the screen size; the image is made from it
// without a copy.
func composeFrame(_ f: FrameCapture, paper image: CGImage = paper.image) -> CGImage? {
    let geo = f.geo
    let pw = Int((geo.wPts * geo.px).rounded()), ph = geo.pxH
    guard let c = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: K.bitmapInfo),
          let paperImage = image.cropping(to: CGRect(x: 1, y: 0, width: K.paperW, height: K.paperH))  // without the border columns
    else { return nil }
    let paperPx = Double(K.paperW) * geo.pn
    // Whole pixels: CoreGraphics smooths the edge of a tile at a fraction of a pixel, and the paper shows as a thin line.
    let shift = (f.u * geo.pn).rounded(), farShift = (f.u * K.parallax * geo.pn).rounded()
    var x = -shift.truncatingRemainder(dividingBy: paperPx)
    c.interpolationQuality = .none
    while x < Double(pw) {
        c.draw(paperImage, in: CGRect(x: x, y: 0, width: paperPx, height: Double(ph)))
        x += paperPx
    }
    c.interpolationQuality = .high
    for t in f.far {
        drawTile(t.tile, in: c, rect: CGRect(x: Double(t.k * geo.pxW) - farShift, y: 0, width: Double(geo.pxW), height: Double(ph)))
    }
    for t in f.near {
        drawTile(t.tile, in: c, rect: CGRect(x: Double(t.k * geo.pxW) - shift, y: 0, width: Double(geo.pxW), height: Double(ph)))
    }
    return c.makeImage()
}
