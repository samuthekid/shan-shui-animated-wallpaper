import AppKit
import IOSurface

// A timer that also runs while a menu is open (the "common" run loop modes).
func commonTimer(_ interval: TimeInterval, repeats: Bool = true, _ block: @escaping @Sendable (Timer) -> Void) -> Timer {
    let t = Timer(timeInterval: interval, repeats: repeats, block: block)
    RunLoop.main.add(t, forMode: .common)
    return t
}

// A layer for one tile. Its edges are not smoothed: the tiles move by fractions of a pixel, and two smoothed edges side by
// side let the paper through (a lighter line of 1 px, up to 19 of 255 levels in dark ink).
func tileLayer() -> CALayer {
    let l = CALayer()
    l.anchorPoint = .zero
    l.edgeAntialiasingMask = []
    l.magnificationFilter = .linear
    l.minificationFilter = .linear
    return l
}

// Puts a tile into its layer: `size` is the whole tile in points, `x` its left edge. The layer covers only the rows that have
// ink. The empty sky above a mountain costs as much to blend as the mountain, 25 % of a near tile and 88 % of a far one.
func fill(_ l: CALayer, with t: Tile, x: Double, size: CGSize) {
    let s = t.surface
    s.lock(options: .readOnly, seed: nil)
    let rows = 0..<s.height
    func hasInk(_ y: Int) -> Bool {
        let row = s.baseAddress.advanced(by: y * s.bytesPerRow).assumingMemoryBound(to: UInt32.self)
        return (0..<s.width).contains { row[$0] != 0 }
    }
    let first = rows.first(where: hasInk), last = rows.last(where: hasInk)
    s.unlock(options: .readOnly, seed: nil)
    guard let first, let last else {  // nothing in it
        l.contents = nil
        l.bounds = .zero
        return
    }
    // One empty row more on each side: linear filtering reads it at the edge. y goes up in a layer.
    let point = size.height / Double(t.height)  // points per row
    let h = Double(s.height), top = Double(max(first - 1, 0)) / h, bottom = Double(min(last + 2, s.height)) / h
    l.contents = s
    l.contentsRect = CGRect(x: 0, y: 1 - bottom, width: 1, height: bottom - top)
    l.bounds = CGRect(x: 0, y: 0, width: size.width, height: point * h * (bottom - top))
    l.position = CGPoint(x: x, y: size.height - point * (Double(t.top) + h * bottom))
}

// Removes the tiles for which drop(k) is true. The surface is freed when the window server lets go of it.
func prune(_ tiles: inout [Int: CALayer], _ drop: (Int) -> Bool) {
    for (k, l) in tiles where drop(k) {
        l.contents = nil
        l.removeFromSuperlayer()
        tiles[k] = nil
    }
}

// The tiles that a view covers: from a scroll position (world units) to `width` units further.
func visibleTiles(from: Double, width: Double) -> ClosedRange<Int> {
    Int((from / K.tileW).rounded(.down))...Int(((from + width) / K.tileW).rounded(.down))
}
