import AppKit
import IOSurface

// Constants, tile geometry, chunk data, and drawing the tiles. (Ink.swift reads the chunks, Paper.swift is the paper.)
// Globals here (sRGB) and in Paper.swift (paper) are lazy in Swift: no order between files matters.
// Layers, bottom to top: paper, far hills, near mountains. Plain alpha blending only.
// Upstream multiplies the drawing onto the paper. The same picture comes from normal blending when
//   near pixel = paper * ink, with the alpha of the shape (the paper is baked into the near tiles), and
//   far pixel  = black with alpha (1 - gray)  (far hills are gray, so multiply = black ink with alpha).

enum K {
    static let viewH = 700.0   // world units from top to bottom (upstream: 800 px / zoom 1.142)
    static let tileW = 128.0   // world units per tile
    static let paperW = 512    // paper texture in texels. One texel is one world unit.
    static let paperH = 700
    static let parallax = 0.5  // far layer speed relative to the near layer
    static let ahead = 2       // least number of tiles that stay ready past the right edge
    static let leadSeconds = 10.0  // ...and at least this many seconds of pan travel (matters at high speed only)
    static let reach = 1200.0  // an item can reach this far from the slice that planned it
    static let maxSpeed = 60.0    // the top of the speed slider, points per second. The lead is made for this speed.
    static let farMaxHeight = 1000.0  // a far tile is at most about this many pixels high (far hills are soft)
    static let pixelScale = 1.0  // tile pixels per point (1 = 1x tiles, 2 = Retina). Tiles are stretched to the point size.
    static let rebaseDistance = 20000.0  // points of travel (from the base) after which the layers start again near zero
    static let paperColor = CGColor(red: 0.96, green: 0.91, blue: 0.82, alpha: 1)  // the paper, until the first tile is there
    static let maxStep = 0.5  // points that the pan may move from one frame to the next. More is cheaper, less is smoother: at 0.75 it stuttered.
    // The frames per second of the pan. Each frame makes the window server draw the whole screen again, and that is nearly
    // all that the app costs. So a slow pan gets few frames. All values divide 60 and 120: every frame stays equally long.
    static func fps(_ speed: Double) -> Double { [10, 12, 15, 20, 30].first { $0 * maxStep >= speed } ?? 60 }
    static let swipeCheckSeconds = 0.07  // how often to look if a Space swipe is going on (see Frames.swift)
    static let restSeconds = 0.3  // the end of a swipe is a slow creep: the pan starts this long after it (see Landscape.updateDrive)
    static let easeSeconds = 0.8  // the pan needs this time to reach its speed after a stop
    static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue  // BGRA
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

// MARK: geometry

// A tile is tileW world units wide and as high as the screen. All sizes are whole pixels.
struct Geo {
    let scale: Double          // backing scale of the screen (only for the PNG export size in points)
    let px: Double             // pixels per point of the tiles (K.pixelScale, or the backing scale for the PNG export)
    let wPts: Double, hPts: Double
    let pxW: Int, pxH: Int     // near tile in pixels
    let fpxW: Int, fpxH: Int   // far tile in pixels (smaller, shown stretched to the size of a near tile)
    let pn: Double, pf: Double // pixels per world unit, near and far
    var sPts: Double { pn / px }  // points per world unit
    var wUnits: Double { wPts / sPts }  // visible width in world units

    init(wPts: Double, hPts: Double, scale: Double, pixelScale: Double = K.pixelScale) {
        px = pixelScale
        self.wPts = wPts
        self.hPts = hPts
        self.scale = scale
        let half = max(1, Int((K.tileW * hPts * px / K.viewH / 2).rounded()))
        pxW = half * 2
        pxH = Int((hPts * px).rounded(.up))
        pn = Double(pxW) / K.tileW
        // Far pixels per point: half of the backing scale, but not more than farMaxHeight pixels for the whole height.
        // The far tile covers the same world area as a near tile, so it fits the near tile exactly when stretched.
        let farScale = min(px / 2, K.farMaxHeight / hPts)
        fpxW = max(1, Int((Double(pxW) / px * farScale).rounded()))
        pf = Double(fpxW) / K.tileW
        fpxH = max(1, Int((Double(pxH) / pn * pf).rounded()))
    }
}

// MARK: chunks

struct Poly {
    var fill: UInt32, stroke: UInt32  // packed r g b a, a = 0 means none
    var width: Float
    var start: Int32, count: Int32    // the points are Chunk.pts[start ..< start + 2 * count]
    var minX: Float, maxX: Float      // relative to the origin of the chunk
}

final class Chunk {
    let near: Bool
    let ox: Double  // origin of the chunk (local world units). Points are relative to it: a Float is exact enough there,
                    // but not at x = millions (days of panning).
    let y: Double   // painter's order key
    let polys: [Poly]
    let pts: [UInt16]  // x y x y ...  as steps from `low`: half the memory of Floats, and at most 0.03 pixels off
    let low: (Float, Float), step: (Float, Float)
    var minX = Double.infinity, maxX = -Double.infinity  // the extent in local world units

    @inline(__always) func x(_ v: UInt16) -> Float { low.0 + Float(v) * step.0 }
    @inline(__always) func y(_ v: UInt16) -> Float { low.1 + Float(v) * step.1 }

    init(near: Bool, ox: Double, y: Double, polys: [Poly], pts: UnsafeBufferPointer<Float>) {
        self.near = near
        self.ox = ox
        self.y = y
        self.polys = polys
        var lo = (Float.infinity, Float.infinity), hi = (-Float.infinity, -Float.infinity)
        for i in stride(from: 0, to: pts.count, by: 2) {
            lo = (min(lo.0, pts[i]), min(lo.1, pts[i + 1]))
            hi = (max(hi.0, pts[i]), max(hi.1, pts[i + 1]))
        }
        let d = (max((hi.0 - lo.0) / 65535, 1e-9), max((hi.1 - lo.1) / 65535, 1e-9))
        self.pts = pts.indices.map { UInt16(min(65535, ($0 & 1 == 0 ? (pts[$0] - lo.0) / d.0 : (pts[$0] - lo.1) / d.1).rounded())) }
        low = lo
        step = d
        for p in polys {
            minX = min(minX, ox + Double(p.minX - p.width))
            maxX = max(maxX, ox + Double(p.maxX + p.width))
        }
    }
}

// MARK: rasterizer

func rgba(_ c: UInt32) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
    (CGFloat(c >> 24) / 255, CGFloat((c >> 16) & 255) / 255, CGFloat((c >> 8) & 255) / 255, CGFloat(c & 255) / 255)
}

// Linear mix of two packed 0x00RRGGBB colors. t is 0...255 (the weight of b).
@inline(__always) func mix(_ a: UInt32, _ b: UInt32, _ t: UInt32) -> UInt32 {
    let s = 256 - t
    let r = (((a >> 16) & 255) * s + ((b >> 16) & 255) * t) >> 8
    let g = (((a >> 8) & 255) * s + ((b >> 8) & 255) * t) >> 8
    let bl = ((a & 255) * s + (b & 255) * t) >> 8
    return (r << 16) | (g << 8) | bl
}

// A tile lives in an IOSurface: BGRA, premultiplied, rows of 64 bytes. The window server reads the same memory,
// so there is one copy of the pixels. No CGImage is kept (a CGImage as layer contents costs a second copy).
// The drawing goes straight into the surface: there is no other pixel buffer. A new surface is all zero.
func makeSurface(w: Int, h: Int) -> IOSurface? {
    let bytesPerRow = (w * 4 + 63) & ~63
    guard let s = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .bytesPerRow: bytesPerRow,
                                         .pixelFormat: 0x42475241])  // 'BGRA'
    else { return nil }
    // The colors are sRGB, like the paper image. Without this tag the window server reads them in the display
    // color space, and on a wide-gamut screen the tiles would not match the paper layer.
    if let plist = sRGB.copyPropertyList() {
        IOSurfaceSetValue(s, "IOSurfaceColorSpace" as CFString, plist)
    }
    return s
}

// A finished tile: the rows top ..< top + surface.height of a picture that is `height` rows high. The other rows are empty.
struct Tile {
    let surface: IOSurface
    let top: Int, height: Int
}

// The pixel rows of the tile at x0 that can have ink: the lines of the polygons over the tile, with their width.
func inkRows(_ polys: [(Chunk, Poly)], x0: Double, pn: Double, h: Int) -> Range<Int> {
    var top = Float.infinity, bottom = -Float.infinity
    for (c, p) in polys {
        let lo = Float(x0 - c.ox), hi = Float(x0 + K.tileW - c.ox), m = 2 * p.width  // a miter reaches 4 times half of the width
        c.pts.withUnsafeBufferPointer { pts in
            var i = Int(p.start), j = i + 2 * (Int(p.count) - 1)  // from the last point to the first: a fill is closed
            for _ in 0..<p.count {
                let ax = c.x(pts[i]), bx = c.x(pts[j])
                if max(ax, bx) + m >= lo && min(ax, bx) - m <= hi {
                    let ay = c.y(pts[i + 1]), by = c.y(pts[j + 1])
                    top = min(top, ay - m, by - m)
                    bottom = max(bottom, ay + m, by + m)
                }
                j = i
                i += 2
            }
        }
    }
    guard top < bottom else { return 0..<1 }
    // one empty row more on each side: linear filtering reads it
    let a = min(max(Int((Double(top) * pn).rounded(.down)) - 1, 0), h - 1)
    return a..<min(max(Int((Double(bottom) * pn).rounded(.up)) + 1, a + 1), h)
}

// The polygons to draw for the tile at x0, back to front, without those that are hidden: a mountain covers what is behind it,
// and that is a good part of all lines. The tile is a grid of cells of 2 units: one row is 64 bits. From front to back,
// an opaque polygon covers the cells that are fully inside it, and a polygon that touches only covered cells is not drawn.
func seenPolys(_ chunks: [Chunk], x0: Double, pn: Double) -> [(Chunk, Poly)] {
    let cell = Float(K.tileW / 64), rows = Int(K.viewH / K.tileW * 64)
    var covered = [UInt64](repeating: 0, count: rows)
    var seen: [(Chunk, Poly)] = []
    // the bits of the cells from a to b
    @inline(__always) func bits(_ a: Float, _ b: Float) -> UInt64 {
        let i = Int(max(a.rounded(.down), 0)), j = Int(min(b.rounded(.down), 63))
        return i > j ? 0 : (~0 << UInt64(i)) & (~0 >> UInt64(63 - j))
    }
    for c in chunks.reversed() where c.maxX >= x0 && c.minX <= x0 + K.tileW {
        let dx = Float(c.ox - x0)
        c.pts.withUnsafeBufferPointer { pts in
            for p in c.polys.reversed() where p.maxX + p.width >= -dx && p.minX - p.width <= -dx + Float(K.tileW) {
                let stroked = p.stroke & 255 != 0 && p.width > 0
                if p.fill & 255 == 0 && !stroked { continue }
                // Calls f(row, from, to, a, b) for each row of cells that the line a-b comes near to. `all`: also beside the tile.
                @inline(__always) func lines(_ margin: Float, all: Bool = true, _ f: (Int, Float, Float, SIMD2<Float>, SIMD2<Float>) -> Bool) -> Bool {
                    func point(_ i: Int) -> SIMD2<Float> { SIMD2(c.x(pts[i]) + dx, c.y(pts[i + 1])) / cell }
                    var a = point(Int(p.start) + 2 * (Int(p.count) - 1))  // from the last point to the first: a fill is closed
                    for n in 0..<Int(p.count) {
                        let b = point(Int(p.start) + 2 * n)
                        let top = max(Int((min(a.y, b.y) - margin).rounded(.down)), 0), bottom = min(Int((max(a.y, b.y) + margin).rounded(.down)), rows - 1)
                        if top <= bottom, all || (max(a.x, b.x) + margin >= 0 && min(a.x, b.x) - margin < 64) {
                            for r in top...bottom {
                                var from = min(a.x, b.x), to = max(a.x, b.x)
                                if top < bottom, abs(b.y - a.y) > 0.01 {  // only the part of the line in this row
                                    let k = (b.x - a.x) / (b.y - a.y)
                                    let u = a.x + (Float(r) - margin - a.y) * k, v = a.x + (Float(r + 1) + margin - a.y) * k
                                    (from, to) = (max(from, min(u, v)), min(to, max(u, v)))
                                }
                                if !f(r, from - margin, to + margin, a, b) { return false }
                            }
                        }
                        a = b
                    }
                    return true
                }
                let edge = 1.5 / Float(pn) / cell  // smoothed edges
                // Hidden? Each row, from its first to its last line, must be covered.
                var left = [Float](), right = [Float]()
                let reach = edge + (stroked ? 2 * p.width / cell : 0)  // a miter reaches 4 times half of the width
                let maybe = lines(reach, all: false) { r, from, to, _, _ in ~covered[r] & bits(from, to) == 0 }
                if maybe {
                    left = [Float](repeating: .infinity, count: rows)
                    right = [Float](repeating: -.infinity, count: rows)
                    _ = lines(reach) { r, from, to, _, _ in
                        left[r] = min(left[r], from)
                        right[r] = max(right[r], to)
                        return true
                    }
                    if (0..<rows).allSatisfy({ left[$0] > right[$0] || ~covered[$0] & bits(left[$0], right[$0]) == 0 }) { continue }
                }
                seen.append((c, p))
                guard p.fill & 255 == 255, p.maxX - p.minX > 4 * cell else { continue }
                var touched = [UInt64](repeating: 0, count: rows), inside = touched
                _ = lines(edge) { r, from, to, a, b in
                    touched[r] |= bits(from, to)
                    let y = Float(r) + 0.5
                    if (a.y <= y) != (b.y <= y) { inside[r] ^= bits(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y), 64) }
                    return true
                }
                for r in 0..<rows { covered[r] |= inside[r] & ~touched[r] }
            }
        }
    }
    return seen.reversed()
}

// Draws tile k of the near or far layer. chunks are sorted by y, the order of upstream.
// The only buffers besides the surface are small: one row of the paper (2 KB) and three arrays of one tile width.
func rasterize(near: Bool, k: Int, chunks: [Chunk], geo: Geo) -> Tile? {
    let w = near ? geo.pxW : geo.fpxW
    let height = near ? geo.pxH : geo.fpxH
    let pn = near ? geo.pn : geo.pf
    let x0 = Double(k) * K.tileW
    let polys = seenPolys(chunks, x0: x0, pn: pn)
    let rows = inkRows(polys, x0: x0, pn: pn, h: height), h = rows.count
    guard let surface = makeSurface(w: w, h: h) else { return nil }
    surface.lock(options: [], seed: nil)
    defer { surface.unlock(options: [], seed: nil) }
    let base = surface.baseAddress
    let bytesPerRow = surface.bytesPerRow
    guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                              space: sRGB, bitmapInfo: K.bitmapInfo)
    else { return nil }

    ctx.translateBy(x: 0, y: CGFloat(rows.upperBound))  // world y goes down, the first row is the top
    ctx.scaleBy(x: 1, y: -1)
    ctx.scaleBy(x: CGFloat(pn), y: CGFloat(pn))
    ctx.setLineJoin(.miter)  // SVG defaults
    ctx.setMiterLimit(4)
    ctx.setLineCap(.butt)

    for (c, p) in polys {
        let dx = c.ox - x0  // the points are relative to the origin of the chunk
        let doFill = p.fill & 255 != 0, doStroke = p.stroke & 255 != 0 && p.width > 0
        c.pts.withUnsafeBufferPointer { pts in
            withUnsafeTemporaryAllocation(of: CGPoint.self, capacity: Int(p.count)) { line in
                for n in 0..<line.count {
                    let i = Int(p.start) + 2 * n
                    line[n] = CGPoint(x: CGFloat(c.x(pts[i])) + dx, y: CGFloat(c.y(pts[i + 1])))
                }
                ctx.beginPath()
                ctx.__addLines(between: line.baseAddress!, count: line.count)
            }
        }
        if doFill {
            let f = rgba(p.fill)
            ctx.setFillColor(red: f.0, green: f.1, blue: f.2, alpha: f.3)
        }
        if doStroke {
            let s = rgba(p.stroke)
            ctx.setStrokeColor(red: s.0, green: s.1, blue: s.2, alpha: s.3)
            ctx.setLineWidth(CGFloat(p.width))
        }
        ctx.drawPath(using: doFill ? (doStroke ? .fillStroke : .fill) : .stroke)
    }

    let px = base.assumingMemoryBound(to: UInt32.self)
    let stride = bytesPerRow / 4
    if near {
        // pixel = paper * ink. Premultiplied, so the alpha stays. The paper is sampled with bilinear
        // interpolation, like the GPU does for the paper layer (texel centers at +0.5), so the paper inside
        // the mountains and outside of them match.
        var xa = [Int](repeating: 0, count: w)
        var xt = [UInt32](repeating: 0, count: w)
        for i in 0..<w {
            let fx = x0 + (Double(i) + 0.5) / pn - 0.5
            let ix = fx.rounded(.down)
            xt[i] = UInt32((fx - ix) * 256)
            xa[i] = Int(ix - x0) + 1
        }
        // the paper rows of this pixel row, mixed: the columns of this tile, and one more on each side
        var vrow = [UInt32](repeating: 0, count: Int(K.tileW) + 2)
        let column = Int(x0) - 1
        paper.texels.withUnsafeBufferPointer { tex in
            for j in 0..<h {
                let row = px + j * stride
                let fy = (Double(rows.lowerBound + j) + 0.5) / pn - 0.5
                let iy = fy.rounded(.down)
                let ty = UInt32((fy - iy) * 256)
                let y0 = min(max(Int(iy), 0), K.paperH - 1) * K.paperW
                let y1 = min(max(Int(iy) + 1, 0), K.paperH - 1) * K.paperW
                for i in vrow.indices {
                    let x = (column + i) & (K.paperW - 1)
                    vrow[i] = mix(tex[y0 + x], tex[y1 + x], ty)
                }
                for i in 0..<w {
                    let v = row[i]
                    let a = v >> 24
                    if a == 0 { continue }
                    let t = mix(vrow[xa[i]], vrow[xa[i] + 1], xt[i])
                    let r = ((v >> 16) & 255) * (t >> 16) / 255
                    let g = ((v >> 8) & 255) * ((t >> 8) & 255) / 255
                    let bl = (v & 255) * (t & 255) / 255
                    row[i] = (a << 24) | (r << 16) | (g << 8) | bl
                }
            }
        }
    } else {
        // gray ink -> black with alpha (a - gray). Exact for opaque gray shapes that overlap. In place.
        for j in 0..<h {
            let row = px + j * stride
            for i in 0..<w {
                let v = row[i]
                let a = v >> 24
                if a == 0 { continue }
                let g = (v >> 16) & 255
                row[i] = (a > g ? a - g : 0) << 24
            }
        }
    }
    return Tile(surface: surface, top: rows.lowerBound, height: height)
}
