import AppKit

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
