import Foundation
import JavaScriptCore

// The heavy part of the generator, in Swift: the noise, and the three functions of upstream that make nearly all points
// (blob, stroke, texture). The app has no JavaScript JIT, and in the interpreter they were 90 % of the work. They give the
// same points as upstream (checked with the same random numbers), and generator.js calls them in place of the originals.
//
// The points go to Swift through shared memory: `ink` is an array of Doubles that both sides write.
//   ink[0]  the end of what is written, ink[1]  the new end of what this world has generated (local units)
//   from ink[2]:  -1, near (1 or 0), x, y                    a chunk starts. x is its origin (local units, a whole number),
//                                                            y is the painter's order key (low = far away)
//                 fill, stroke, width, n, then n times x, y  a polygon. x is relative to the origin, y is absolute.
//                                                            Colors are packed as r*2^24 + g*2^16 + b*2^8 + a (0..255).
// `tmp` is for the arguments: lists of points, and values of the functions that upstream passes around.
// Both are virtual memory: only the used part is real.
let inkSize = 1 << 22, tmpSize = 1 << 20
let ink = UnsafeMutablePointer<Double>.allocate(capacity: inkSize)
private let tmp = UnsafeMutablePointer<Double>.allocate(capacity: tmpSize)

// The Perlin noise of p5.js. Same numbers as the JavaScript, for the same table.
private let table: UnsafeMutablePointer<Double> = {
    let t = UnsafeMutablePointer<Double>.allocate(capacity: 4096)
    for i in 0..<4096 { t[i] = .random(in: 0..<1) }
    return t
}()

func noise(_ x: Double, _ y: Double, _ z: Double, _ t: UnsafeMutablePointer<Double> = table) -> Double {
    // 0.5 * (1 - cos(i * pi)) for i in 0 ..< 1, as a series around the middle: 3 times faster, right to 9 digits
    func fade(_ i: Double) -> Double {
        let x = (i - 0.5) * .pi, q = x * x
        return 0.5 + 0.5 * x * (1 + q * (-1 / 6 + q * (1 / 120 + q * (-1 / 5040 + q * (1 / 362880 + q * (-1 / 39916800 + q / 6227020800))))))
    }
    func whole(_ v: Double) -> Int { Int(truncatingIfNeeded: Int64(exactly: v.rounded(.down)) ?? 0) }
    let x = abs(x), y = abs(y), z = abs(z)
    var xi = whole(x), yi = whole(y), zi = whole(z)
    var xf = x - x.rounded(.down), yf = y - y.rounded(.down), zf = z - z.rounded(.down)
    var r = 0.0, ampl = 0.5
    for _ in 0..<4 {
        let rx = fade(xf), ry = fade(yf)
        func plane(_ of: Int) -> Double {
            let a = t[of & 4095], b = t[(of + 16) & 4095]
            let n1 = a + rx * (t[(of + 1) & 4095] - a), n2 = b + rx * (t[(of + 17) & 4095] - b)
            return n1 + ry * (n2 - n1)
        }
        let of = xi &+ (yi << 4) &+ (zi << 8)
        var n = plane(of)
        if zf != 0 { n += fade(zf) * (plane(of &+ 256) - n) }  // most calls have no z
        r += n * ampl
        ampl *= 0.5
        xi <<= 1; xf *= 2
        yi <<= 1; yf *= 2
        zi <<= 1; zf *= 2
        if xf >= 1 { xi += 1; xf -= 1 }
        if yf >= 1 { yi += 1; yf -= 1 }
        if zf >= 1 { zi += 1; zf -= 1 }
    }
    return r
}

// Writes one polygon at `at`. Returns the new end, or `at` if there is nothing to draw or no room.
private func polygon(_ at: Int, fill: Double, stroke: Double, width: Double, room: Int, _ points: ((Double, Double) -> Void) -> Void) -> Int {
    guard at >= 2, at + 4 + 2 * room <= inkSize else { return at }
    var end = at + 4
    points { x, y in
        guard x.isFinite && y.isFinite else { return }
        ink[end] = x
        ink[end + 1] = y
        end += 2
    }
    let n = (end - at - 4) / 2
    if n < 2 { return at }
    (ink[at], ink[at + 1], ink[at + 2], ink[at + 3]) = (fill, stroke, width, Double(n))
    return end
}

// blob() of upstream: a leaf, 21 points around (x, y). The values of its shape function are in tmp[0 ..< 21] if `custom`.
private func blob(_ a: UnsafeBufferPointer<Double>) -> Double {
    let at = Int(a[0]), fill = a[1], x = a[2], y = a[3], len = a[4], wid = a[5], ang = a[6], noi = a[7], n0 = a[8], custom = a[9] != 0
    let c = cos(ang), s = sin(ang)
    return withUnsafeTemporaryAllocation(of: Double.self, capacity: 21) { ns in
        for i in 0..<21 { ns[i] = noise(Double(i) * 0.05, n0, 0) }
        // loopNoise() of upstream: the end meets the start, then all of it from 0 to 1
        let dif = ns[20] - ns[0]
        var lo = 100.0, hi = -100.0
        for i in 0..<21 {
            ns[i] += dif * Double(20 - i) / 20
            lo = min(lo, ns[i])
            hi = max(hi, ns[i])
        }
        return Double(polygon(at, fill: fill, stroke: 0, width: 0, room: 21) { add in
            for i in 0..<21 {
                let p = Double(i) / 20 * 2
                let f = custom ? tmp[i] : p <= 1 ? pow(sin(p * .pi), 0.5) : -pow(sin((p + 1) * .pi), 0.5)
                let xo = len / 2 - abs(p - 1) * len, yo = f * wid / 2
                let k = (ns[i] - lo) / (hi - lo) * noi + (1 - noi)
                add(x + (xo * c - yo * s) * k, y + (xo * s + yo * c) * k)
            }
        })
    }
}

// stroke() of upstream: a brush line along the n points at tmp[from]. The values of its width function are in
// tmp[0 ..< n] if `custom`.
private func stroke(_ a: UnsafeBufferPointer<Double>) -> Double {
    let at = Int(a[0]), color = a[1], out = a[2], from = Int(a[3]), n = Int(a[4])
    let dx = a[5], dy = a[6], wid = a[7], noi = a[8], n0 = a[9], custom = a[10] != 0
    guard n > 0, from >= 0, from + 2 * n <= tmpSize else { return a[0] }
    let p = tmp + from
    return withUnsafeTemporaryAllocation(of: Double.self, capacity: 2 * n) { d in
        for i in stride(from: 1, to: n - 1, by: 1) {
            var w = wid * (custom ? tmp[i] : sin(Double(i) / Double(n) * .pi))
            w = w * (1 - noi) + w * noi * noise(Double(i) * 0.5, n0, 0)
            let x = p[2 * i], y = p[2 * i + 1]
            let a1 = atan2(y - p[2 * i - 1], x - p[2 * i - 2]), a2 = atan2(y - p[2 * i + 3], x - p[2 * i + 2])
            var ang = (a1 + a2) / 2
            if ang < a2 { ang += .pi }
            d[2 * i] = w * cos(ang)
            d[2 * i + 1] = w * sin(ang)
        }
        return Double(polygon(at, fill: color, stroke: out > 0 ? color : 0, width: out, room: 2 * n + 1) { add in
            add(p[0] + dx, p[1] + dy)
            for i in stride(from: 1, to: n - 1, by: 1) { add(p[2 * i] + d[2 * i] + dx, p[2 * i + 1] + d[2 * i + 1] + dy) }
            add(p[2 * n - 2] + dx, p[2 * n - 1] + dy)
            for i in stride(from: n - 2, to: 0, by: -1) { add(p[2 * i] - d[2 * i] + dx, p[2 * i + 1] - d[2 * i + 1] + dy) }
            add(p[0] + dx, p[1] + dy)
        })
    }
}

// The inner loop of texture() of upstream: one line of a mountain, between two rows of the grid at tmp[grid].
private func textureLine(_ a: UnsafeBufferPointer<Double>) -> Double {
    let grid = Int(a[0]), columns = Int(a[1]), layer = a[2], start = Int(a[3]), end = Int(a[4]), amount = a[5]
    var to = Int(a[6])
    let r0 = Int(layer.rounded(.down)), r1 = Int(layer.rounded(.up)), p = layer - layer.rounded(.down)
    guard start >= 0, end <= columns, start < end, r0 >= 0, grid >= 0, grid + 2 * (r1 + 1) * columns <= tmpSize, to >= 0, to + 2 * (end - start) <= tmpSize else { return a[6] }
    let a0 = tmp + grid + 2 * r0 * columns, a1 = tmp + grid + 2 * r1 * columns
    for j in start..<end {
        let x = a0[2 * j] * p + a1[2 * j] * (1 - p), y = a0[2 * j + 1] * p + a1[2 * j + 1] * (1 - p)
        tmp[to] = x + amount * (noise(x, Double(j) * 0.5, 0) - 0.5)
        tmp[to + 1] = y + amount * (noise(y, Double(j) * 0.5, 0) - 0.5)
        to += 2
    }
    return Double(to)
}

// Gives JavaScript the two arrays and the functions. Plain C callbacks: a Swift block would box every number.
func addInk(_ ctx: JSContext) {
    let c = ctx.jsGlobalContextRef
    func array(_ name: String, _ p: UnsafeMutablePointer<Double>, _ n: Int) {
        let a = JSObjectMakeTypedArrayWithBytesNoCopy(c, kJSTypedArrayTypeFloat64Array, p, n * 8, nil, nil, nil)
        ctx.setObject(JSValue(jsValueRef: a, in: ctx), forKeyedSubscript: name as NSString)
    }
    func function(_ name: String, _ f: JSObjectCallAsFunctionCallback) {
        ctx.setObject(JSValue(jsValueRef: JSObjectMakeFunctionWithCallback(c, nil, f), in: ctx), forKeyedSubscript: name as NSString)
    }
    array("ink", ink, inkSize)
    array("tmp", tmp, tmpSize)
    function("nativeNoise") { ctx, _, _, n, args, _ in call(ctx, n, args, 3) { noise($0[0], $0[1], $0[2]) } }
    function("nativeBlob") { ctx, _, _, n, args, _ in call(ctx, n, args, 10, blob) }
    function("nativeStroke") { ctx, _, _, n, args, _ in call(ctx, n, args, 11, stroke) }
    function("nativeTextureLine") { ctx, _, _, n, args, _ in call(ctx, n, args, 7, textureLine) }
}

// The arguments as numbers. One that is missing or not finite is 0.
private func call(_ ctx: JSContextRef?, _ n: Int, _ args: UnsafePointer<JSValueRef?>?, _ want: Int, _ f: (UnsafeBufferPointer<Double>) -> Double) -> JSValueRef? {
    withUnsafeTemporaryAllocation(of: Double.self, capacity: want) { a in
        for i in 0..<want {
            let d = i < n ? args?[i].map { JSValueToNumber(ctx, $0, nil) } ?? 0 : 0
            a[i] = d.isFinite ? d : 0
        }
        return JSValueMakeNumber(ctx, f(UnsafeBufferPointer(a)))
    }
}

// Reads what the generator wrote to `ink`.
func readInk() -> (chunks: [Chunk], edge: Double) {
    let end = min(max(Int(ink[0]), 2), inkSize)
    var chunks: [Chunk] = [], polys: [Poly] = [], pts: [Float] = []
    var i = 2, header = 0
    func finish() {
        guard header > 0, !polys.isEmpty else { return }
        // copies of exactly the needed size
        chunks.append(pts.withUnsafeBufferPointer { Chunk(near: ink[header + 1] != 0, ox: ink[header + 2], y: ink[header + 3], polys: polys.withUnsafeBufferPointer { Array($0) }, pts: $0) })
        polys.removeAll(keepingCapacity: true)
        pts.removeAll(keepingCapacity: true)
    }
    while i + 4 <= end {
        if ink[i] < 0 {
            finish()
            header = i
            i += 4
            continue
        }
        let n = Int(ink[i + 3])
        guard header > 0, n > 0, i + 4 + 2 * n <= end else { break }
        var p = Poly(fill: UInt32(ink[i]), stroke: UInt32(ink[i + 1]), width: Float(ink[i + 2]), start: Int32(pts.count), count: Int32(n), minX: .infinity, maxX: -.infinity)
        i += 4
        for _ in 0..<n {
            let x = Float(ink[i])
            pts.append(x)
            pts.append(Float(ink[i + 1]))
            p.minX = min(p.minX, x)
            p.maxX = max(p.maxX, x)
            i += 2
        }
        polys.append(p)
    }
    finish()
    let edge = ink[1]
    // The pages go back to the system: a slice is a few MB, and the next one comes in a minute.
    madvise(ink, inkSize * 8, MADV_FREE_REUSABLE)
    madvise(tmp, tmpSize * 8, MADV_FREE_REUSABLE)
    return (chunks, edge)
}
