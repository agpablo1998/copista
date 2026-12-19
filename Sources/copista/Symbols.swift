import Accelerate
import CoreGraphics
import CoreText
import Foundation
import ImageIO

// Vision cannot read key symbols, arrows or check marks (⌘ comes back as "H", ⇧ as "T" or a
// Chinese character). They are found here by shape, painted over with a stand-in that Vision
// reads reliably ("#"), and put back into the recognised text afterwards.

/// A group of adjacent symbols and where its stand-in was drawn (normalized, origin bottom-left).
struct SymbolRun: Sendable {
    var text: String
    var rect: CGRect
    /// Gap to the glyph before / after the run, as a fraction of the text height. Infinite when
    /// there is none. Small means the run touches that word ("⌘C"); large means a space.
    var gapBefore = Double.infinity
    var gapAfter = Double.infinity
    /// The glyph right after the run is a bare vertical stroke: a sans-serif capital I,
    /// which Vision tends to read as the digit 1 after a symbol.
    var nextIsBar = false
}

let symbolStandIn: Character = "#"

private let symbolChars: [Character] = [
    "⌘", "⇧", "⌥", "⌃", "⏎", "↩", "⌫", "⌦", "⎋", "⇪",
    "←", "↑", "↓", "✓", "✔", "✗", "✘", "★", "☆", "≠", "±",
]

/// Ordinary characters a symbol could be mistaken for. A glyph that matches one of these
/// at least as well as it matches a symbol is left alone.
private let decoyChars: [Character] = Array("xX+*^vV×=TtHOo0AYyKkZzNn<>~lI1/\\&%@#$?!÷•→-:;.,'\"()[]{}aegmsw23456789")

/// Minimum match score per symbol: the highest score any ordinary glyph reached for it on the
/// symbol-free test images, plus a margin. Shapes close to a letter need the most.
private func threshold(_ c: Character) -> Float {
    if let t = thresholdOverride { return t }
    switch c {
    case "⌘", "⌥", "⌫", "⌦", "⏎", "↩", "⇪", "←", "☆": return 0.77
    case "★", "✓", "✔": return 0.81
    case "⇧", "⎋": return 0.83
    case "≠", "↓": return 0.84
    case "±", "✘": return 0.86
    case "↑": return 0.87
    case "✗": return 0.90
    default: return 0.86  // ⌃ is handled apart: it is a caret unless it sits beside another symbol
    }
}

private let gridN = 16
private let inkLevel = ProcessInfo.processInfo.environment["COPISTA_INKLEVEL"].flatMap(Double.init) ?? 0.4
private let symbolDebug = ProcessInfo.processInfo.environment["COPISTA_SYMDEBUG"] ?? ""
private let thresholdOverride = ProcessInfo.processInfo.environment["COPISTA_SYMTHRESHOLD"].flatMap(Float.init)

private struct Glyph {
    var x0: Int, y0: Int, x1: Int, y1: Int  // x1, y1 exclusive; y grows downward
    var w: Int { x1 - x0 }
    var h: Int { y1 - y0 }
}

private struct Segmentation {
    let w: Int, h: Int
    var diff: [UInt8]  // distance from the local background
    var glyphs: [Glyph]
}

/// Sliding median over `count` values read through `at`, written through `put`.
@inline(__always)
private func slidingMedian(count n: Int, radius: Int, step: Int, at: (Int) -> Int, put: (Int, UInt8) -> Void) {
    var hist = [Int](repeating: 0, count: 256)
    var lo = 0, hi = -1, count = 0, m = 0, below = 0
    var i = 0
    while i < n {
        let wantLo = max(0, i - radius), wantHi = min(n - 1, i + radius)
        while hi < wantHi {
            hi += 1
            let v = at(hi)
            hist[v] += 1
            count += 1
            if v < m { below += 1 }
        }
        while lo < wantLo {
            let v = at(lo)
            hist[v] -= 1
            count -= 1
            if v < m { below -= 1 }
            lo += 1
        }
        let half = count / 2
        while below > half { m -= 1; below -= hist[m] }
        while below + hist[m] <= half { below += hist[m]; m += 1 }
        put(i, UInt8(m))
        i += step
    }
}

/// Background per pixel: a running median along each row, then down each column of those.
/// It follows striped rows and filled cells, swallows long rules, and is not fooled by rows
/// where the letters' horizontal strokes line up.
private func localBackground(_ px: [UInt8], _ w: Int, _ h: Int) -> (bg: [UInt8], stride: Int, width: Int) {
    let stride = 4
    let sw = (w + stride - 1) / stride
    var rowMedian = [UInt8](repeating: 0, count: sw * h)
    var out = [UInt8](repeating: 0, count: sw * h)
    px.withUnsafeBufferPointer { src in
        rowMedian.withUnsafeMutableBufferPointer { mid in
            out.withUnsafeMutableBufferPointer { dst in
                nonisolated(unsafe) let src = src
                nonisolated(unsafe) let mid = mid
                nonisolated(unsafe) let dst = dst
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    slidingMedian(count: w, radius: 40, step: stride, at: { Int(src[y * w + $0]) }, put: { mid[y * sw + $0 / stride] = $1 })
                }
                DispatchQueue.concurrentPerform(iterations: sw) { c in
                    slidingMedian(count: h, radius: 8, step: 1, at: { Int(mid[$0 * sw + c]) }, put: { dst[$0 * sw + c] = $1 })
                }
            }
        }
    }
    return (out, stride, sw)
}

/// Splits the image into glyphs: connected ink, with detached parts (the bar of ⌥, the dot
/// of an i) attached to the piece they sit over.
private func segment(_ px: [UInt8], _ w: Int, _ h: Int, whiteBackground: Bool = false) -> Segmentation {
    var diff = [UInt8](repeating: 0, count: w * h)
    if whiteBackground {
        for i in 0..<(w * h) { diff[i] = 255 - px[i] }
    } else {
        let (bg, stride, sw) = localBackground(px, w, h)
        for y in 0..<h {
            for x in 0..<w { diff[y * w + x] = UInt8(abs(Int(px[y * w + x]) - Int(bg[y * sw + x / stride]))) }
        }
    }

    // Ink threshold relative to the contrast found nearby.
    let tile = 16
    let tw = (w + tile - 1) / tile, th = (h + tile - 1) / tile
    var tileMax = [UInt8](repeating: 0, count: tw * th)
    for y in 0..<h {
        let ty = y / tile
        for x in 0..<w {
            let d = diff[y * w + x]
            if d > tileMax[ty * tw + x / tile] { tileMax[ty * tw + x / tile] = d }
        }
    }
    var tileThreshold = [UInt8](repeating: 0, count: tw * th)
    for ty in 0..<th {
        for tx in 0..<tw {
            var c: UInt8 = 0
            for yy in max(0, ty - 1)...min(th - 1, ty + 1) {
                for xx in max(0, tx - 1)...min(tw - 1, tx + 1) { c = max(c, tileMax[yy * tw + xx]) }
            }
            tileThreshold[ty * tw + tx] = UInt8(max(22.0, inkLevel * Double(c)))
        }
    }

    var seen = [Bool](repeating: false, count: w * h)
    var comps: [Glyph] = []
    var stack: [Int] = []
    for y in 0..<h {
        for x in 0..<w {
            let i = y * w + x
            if seen[i] || diff[i] < tileThreshold[(y / tile) * tw + x / tile] { continue }
            var g = Glyph(x0: x, y0: y, x1: x + 1, y1: y + 1)
            var n = 0
            seen[i] = true
            stack.append(i)
            while let p = stack.popLast() {
                let py = p / w, pxx = p - py * w
                n += 1
                if pxx < g.x0 { g.x0 = pxx }
                if pxx >= g.x1 { g.x1 = pxx + 1 }
                if py < g.y0 { g.y0 = py }
                if py >= g.y1 { g.y1 = py + 1 }
                for ny in max(0, py - 1)...min(h - 1, py + 1) {
                    for nx in max(0, pxx - 1)...min(w - 1, pxx + 1) {
                        let q = ny * w + nx
                        if !seen[q], diff[q] >= tileThreshold[(ny / tile) * tw + nx / tile] {
                            seen[q] = true
                            stack.append(q)
                        }
                    }
                }
            }
            if n >= 2, g.h <= 160, g.w <= 200 { comps.append(g) }
            if comps.count > 30000 { return Segmentation(w: w, h: h, diff: diff, glyphs: []) }
        }
    }

    // Attach parts that sit above or below one another.
    comps.sort { $0.x0 < $1.x0 }
    var parent = Array(comps.indices)
    func find(_ i: Int) -> Int {
        var i = i
        while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
        return i
    }
    for a in comps.indices {
        var b = a + 1
        while b < comps.count, comps[b].x0 < comps[a].x1 {
            let overlap = min(comps[a].x1, comps[b].x1) - max(comps[a].x0, comps[b].x0)
            let gap = max(comps[a].y0, comps[b].y0) - min(comps[a].y1, comps[b].y1)
            let tall = Double(max(comps[a].h, comps[b].h))
            // Stacked parts of equal width (the bar under ±) may sit a little further apart.
            let aligned = abs(comps[a].x0 - comps[b].x0) <= 2 && abs(comps[a].x1 - comps[b].x1) <= 2
            if Double(overlap) >= 0.5 * Double(min(comps[a].w, comps[b].w)),
                Double(gap) <= (aligned ? 0.5 : 0.25) * tall
            {
                parent[find(a)] = find(b)
            }
            b += 1
        }
    }
    var merged: [Int: Glyph] = [:]
    for i in comps.indices {
        let r = find(i)
        if var g = merged[r] {
            g.x0 = min(g.x0, comps[i].x0); g.y0 = min(g.y0, comps[i].y0)
            g.x1 = max(g.x1, comps[i].x1); g.y1 = max(g.y1, comps[i].y1)
            merged[r] = g
        } else {
            merged[r] = comps[i]
        }
    }
    // Dictionary order changes from run to run: keep the glyphs in reading order.
    let glyphs = merged.values.sorted { ($0.y0, $0.x0, $0.x1, $0.y1) < ($1.y0, $1.x0, $1.x1, $1.y1) }
    return Segmentation(w: w, h: h, diff: diff, glyphs: glyphs)
}

/// The glyph's ink resampled to a fixed grid, zero mean and unit length, so that two
/// glyphs compare by a dot product (normalised cross-correlation).
private func signature(_ s: Segmentation, _ g: Glyph) -> [Float]? {
    var peak: UInt8 = 0
    for y in g.y0..<g.y1 { for x in g.x0..<g.x1 { peak = max(peak, s.diff[y * s.w + x]) } }
    guard peak >= 22 else { return nil }
    // Horizontal pass: each row to gridN columns by area.
    var rows = [Float](repeating: 0, count: g.h * gridN)
    let sx = Float(g.w) / Float(gridN)
    for y in 0..<g.h {
        for k in 0..<gridN {
            let a = Float(k) * sx, b = Float(k + 1) * sx
            var acc: Float = 0
            var x = Int(a)
            while Float(x) < b, x < g.w {
                let cover = min(b, Float(x + 1)) - max(a, Float(x))
                acc += cover * min(1, Float(s.diff[(g.y0 + y) * s.w + g.x0 + x]) / Float(peak))
                x += 1
            }
            rows[y * gridN + k] = acc / sx
        }
    }
    var out = [Float](repeating: 0, count: gridN * gridN)
    let sy = Float(g.h) / Float(gridN)
    for k in 0..<gridN {
        let a = Float(k) * sy, b = Float(k + 1) * sy
        for c in 0..<gridN {
            var acc: Float = 0
            var y = Int(a)
            while Float(y) < b, y < g.h {
                acc += (min(b, Float(y + 1)) - max(a, Float(y))) * rows[y * gridN + c]
                y += 1
            }
            out[k * gridN + c] = acc / sy
        }
    }
    let mean = out.reduce(0, +) / Float(out.count)
    var norm: Float = 0
    for i in out.indices { out[i] -= mean; norm += out[i] * out[i] }
    guard norm > 1e-6 else { return nil }
    let inv = 1 / norm.squareRoot()
    for i in out.indices { out[i] *= inv }
    return out
}

// MARK: - Templates

private struct Template {
    let ch: Character
    let decoy: Bool
    let font: String
    let w: Int, h: Int
    let vec: [Float]
}

/// Each symbol rendered in the fonts macOS falls back to, at several sizes, so small
/// on-screen glyphs are compared with a rendering of about the same size.
private final class TemplateStore: @unchecked Sendable {
    static let shared = TemplateStore()
    let groups: [[Template]]  // one per character and font, ascending height
    /// For each glyph height: the template of the nearest size from every group, with the
    /// glyph widths it can match. Symbols first, so ordinary characters are only compared
    /// when a symbol is in the running.
    private(set) var byHeight: [[(lo: Int, hi: Int, t: Int)]] = []  // t indexes `templates`
    private(set) var templates: [Template] = []
    static let maxHeight = 160

    private init() {
        func uiFont(_ type: CTFontUIFontType, _ size: CGFloat) -> CTFont {
            CTFontCreateUIFontForLanguage(type, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }
        // Fonts whose fallback chain supplies the glyph, and fonts that carry symbols themselves.
        let viaFallback = ["Helvetica", "Times New Roman", "Menlo", "Arial", "Georgia", "Courier New"]
        let direct = [
            "Apple Symbols", "Lucida Grande", "Hiragino Sans", "Arial Unicode MS", "Zapf Dingbats", "STIXGeneral",
            "PingFang SC", "Apple Color Emoji",
        ]
        func fonts(_ size: CGFloat) -> [(CTFont, Bool)] {
            [(uiFont(.system, size), true), (uiFont(.emphasizedSystem, size), true)]
                + viaFallback.map { (CTFontCreateWithName($0 as CFString, size, nil), true) }
                + direct.dropLast().map { (CTFontCreateWithName($0 as CFString, size, nil), false) }
        }
        func resolve(_ f: (CTFont, Bool), _ ch: Character) -> CTFont? {
            let s = String(ch) as CFString
            let font = f.1 ? CTFontCreateForString(f.0, s, CFRange(location: 0, length: CFStringGetLength(s))) : f.0
            var units = Array(String(ch).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            return CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) && glyphs[0] != 0 ? font : nil
        }
        var jobs: [(Character, Bool, Int, [CGFloat])] = []  // character, decoy, font index, sizes
        let probe = fonts(20)
        for ch in symbolChars {
            var seen = Set<String>()
            for i in probe.indices {
                guard let f = resolve(probe[i], ch), seen.insert(CTFontCopyPostScriptName(f) as String).inserted else { continue }
                jobs.append((ch, false, i, [9, 11, 13, 15, 18, 22, 27, 34]))
            }
        }
        for ch in decoyChars {
            for i in [0, 3, 4] where resolve(probe[i], ch) != nil { jobs.append((ch, true, i, [10, 14, 20, 30])) }
        }
        let bySize = Dictionary(uniqueKeysWithValues: [9, 10, 11, 13, 14, 15, 18, 20, 22, 27, 30, 34].map { (CGFloat($0), fonts(CGFloat($0))) })
        var out = [[Template]](repeating: [], count: jobs.count)
        out.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let buf = buf
            DispatchQueue.concurrentPerform(iterations: jobs.count) { j in
                let (ch, decoy, fi, sizes) = jobs[j]
                var tiers: [Template] = []
                for size in sizes {
                    guard let f = bySize[size].flatMap({ resolve($0[fi], ch) }) else { continue }
                    if let t = TemplateStore.render(ch, decoy: decoy, font: f, size: size) { tiers.append(t) }
                }
                buf[j] = tiers.sorted { $0.h < $1.h }
            }
        }
        groups = out.filter { !$0.isEmpty }
        var all: [Template] = []
        var starts: [Int] = []
        for tiers in groups { starts.append(all.count); all += tiers }
        templates = all
        byHeight = (0...TemplateStore.maxHeight).map { h in
            var list: [(lo: Int, hi: Int, t: Int)] = []
            for (gi, tiers) in groups.enumerated() {
                var best = 0
                for (i, c) in tiers.enumerated() where abs(c.h - h) < abs(tiers[best].h - h) { best = i }
                let t = tiers[best]
                if Double(h) < 0.75 * Double(t.h) { continue }
                let expected = Double(t.w) * Double(h) / Double(t.h)
                let slack = max(1.6, 0.2 * expected)
                list.append((Int((expected - slack).rounded(.up)), Int((expected + slack).rounded(.down)), starts[gi] + best))
            }
            return list.sorted { !all[$0.t].decoy && all[$1.t].decoy }
        }
    }

    private static func render(_ ch: Character, decoy: Bool, font: CTFont, size: CGFloat) -> Template? {
        var units = Array(String(ch).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count), glyphs[0] != 0 else { return nil }
        let side = Int(size * 2.4) + 12
        var px = [UInt8](repeating: 255, count: side * side)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard
                let ctx = CGContext(
                    data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            ctx.setFillColor(gray: 0, alpha: 1)
            var pos = CGPoint(x: CGFloat(side) * 0.25 + 0.37, y: CGFloat(side) * 0.35 + 0.21)
            CTFontDrawGlyphs(font, &glyphs, &pos, 1, ctx)
            return true
        }
        guard ok else { return nil }
        let seg = segment(px, side, side, whiteBackground: true)
        guard seg.glyphs.count == 1, let g = seg.glyphs.first, g.h >= 3, let vec = signature(seg, g) else { return nil }
        return Template(ch: ch, decoy: decoy, font: CTFontCopyPostScriptName(font) as String, w: g.w, h: g.h, vec: vec)
    }
}

func warmSymbolTemplates() {
    let groups = TemplateStore.shared.groups
    if symbolDebug == "3" {
        for g in groups where !g[0].decoy {
            FileHandle.standardError.write(Data("TEMPLATE \(g[0].ch) \(g[0].font): \(g.map { "\($0.w)x\($0.h)" }.joined(separator: " "))\n".utf8))
        }
    }
}

private struct Hit {
    var glyph: Glyph
    var ch: Character
    var score: Float
}

/// Best symbol for a glyph, if it clears its threshold and beats every ordinary character.
/// `besideSymbol` is the second look given to a glyph that touches an accepted symbol:
/// only there can a caret shape be the Control key.
private func match(_ seg: Segmentation, _ g: Glyph, debug: Bool, besideSymbol: Bool = false) -> Hit? {
    // Beside an accepted symbol the bar is lower: small glyphs, and scores a little under.
    guard g.h >= (besideSymbol ? 4 : 6), g.w >= 5, g.w * 3 >= g.h, g.h * 3 >= g.w else { return nil }
    var best: (Character, Float)? = nil
    var decoy: (Character, Float) = (" ", -1)
    var vec: [Float]? = nil
    let verbose = debug && symbolDebug == "2"
    let store = TemplateStore.shared
    let list = store.byHeight[min(max(g.h, 0), TemplateStore.maxHeight)]
    for k in list.indices where g.w >= list[k].lo && g.w <= list[k].hi {
        let c = store.templates[list[k].t]
        // Ordinary characters only matter once a symbol has scored well enough to be accepted.
        if c.decoy, !verbose, (best?.1 ?? -1) < 0.77 { break }
        if c.ch == "⌃", !besideSymbol, !verbose { continue }
        if c.decoy, c.ch == "^", besideSymbol { continue }
        if vec == nil { vec = signature(seg, g) }
        guard let v = vec else { return nil }
        var dot: Float = 0
        vDSP_dotpr(v, 1, c.vec, 1, &dot, vDSP_Length(gridN * gridN))
        if c.decoy {
            if dot > decoy.1 { decoy = (c.ch, dot) }
        } else if best == nil || dot > best!.1 {
            best = (c.ch, dot)
        }
    }
    if debug, let b = best, b.1 >= (verbose ? -1 : 0.6) {
        FileHandle.standardError.write(
            Data("SYM\t\(b.0)\t\(String(format: "%.3f", b.1))\tvs \(decoy.0) \(String(format: "%.3f", decoy.1))\t\(g.x0),\(g.y0) \(g.w)x\(g.h)\n".utf8))
    }
    guard let b = best else { return nil }
    if b.0 == "⌃" && !besideSymbol { return nil }
    // A small ✗ cannot be told from a multiplication sign: leave those to Vision.
    if "✗✘".contains(b.0), min(g.w, g.h) < 12 { return nil }
    // A few pixels across, most shapes look alike: ask for much more.
    let tiny = min(g.w, g.h) < 7 && !besideSymbol
    let needed = (tiny ? max(0.90, threshold(b.0)) : threshold(b.0)) - (besideSymbol ? 0.04 : 0)
    guard b.1 >= needed, b.1 >= decoy.1 + (tiny ? 0.10 : 0.05) else { return nil }
    return Hit(glyph: g, ch: b.0, score: b.1)
}

/// A symbol set tight against a letter ("⌘C") comes out as one blob. Cuts it at the thin
/// bridges between the shapes; pieces are only kept if they then match a symbol.
private func pieces(_ seg: Segmentation, _ g: Glyph) -> [Glyph] {
    guard g.w >= 10, g.h >= 6 else { return [] }
    var peak: UInt8 = 0
    for y in g.y0..<g.y1 { for x in g.x0..<g.x1 { peak = max(peak, seg.diff[y * seg.w + x]) } }
    guard peak >= 22 else { return [] }
    var col = [Float](repeating: 0, count: g.w)
    for x in 0..<g.w {
        for y in g.y0..<g.y1 { col[x] += min(1, Float(seg.diff[y * seg.w + g.x0 + x]) / Float(peak)) }
    }
    if symbolDebug == "2" {
        FileHandle.standardError.write(Data("COL \(g.x0),\(g.y0) \(g.w)x\(g.h): \(col.map { String(format: "%.1f", $0) }.joined(separator: " "))\n".utf8))
    }
    var cuts: [Int] = []
    let bridge = max(1.1, 0.1 * Float(g.h))
    for x in 3..<(g.w - 3) where col[x] <= bridge && col[x] <= col[x - 1] && col[x] < col[x + 1] { cuts.append(x) }
    guard !cuts.isEmpty, cuts.count <= 6 else { return [] }
    let edges = [0] + cuts.map { $0 + 1 } + [g.w]
    return zip(edges, edges.dropFirst()).compactMap { a, b -> Glyph? in
        // Tighten to the ink inside the slice.
        var y0 = g.y1, y1 = g.y0, x0 = g.x0 + b, x1 = g.x0 + a
        for y in g.y0..<g.y1 {
            for x in (g.x0 + a)..<(g.x0 + b) where Float(seg.diff[y * seg.w + x]) >= 0.4 * Float(peak) {
                y0 = min(y0, y); y1 = max(y1, y + 1); x0 = min(x0, x); x1 = max(x1, x + 1)
            }
        }
        return y1 > y0 && x1 > x0 ? Glyph(x0: x0, y0: y0, x1: x1, y1: y1) : nil
    }
}

private func classify(_ seg: Segmentation, debug: Bool) -> (hits: [Hit], others: [Glyph]) {
    var hits: [Hit] = []
    var others: [Glyph] = []
    for g in seg.glyphs {
        if let hit = match(seg, g, debug: debug) { hits.append(hit); continue }
        let parts = pieces(seg, g)
        var i = 0
        var any = false
        while i < parts.count {
            var taken = false
            var j = parts.count - 1
            while j >= i {
                if !(i == 0 && j == parts.count - 1) {
                    var u = parts[i]
                    for p in parts[i...j] {
                        u.x0 = min(u.x0, p.x0); u.y0 = min(u.y0, p.y0); u.x1 = max(u.x1, p.x1); u.y1 = max(u.y1, p.y1)
                    }
                    if let hit = match(seg, u, debug: debug) {
                        hits.append(hit)
                        taken = true
                        any = true
                        break
                    }
                }
                j -= 1
            }
            if taken { i = j + 1 } else { others.append(parts[i]); i += 1 }
        }
        if !any { others.append(g) }
    }
    // Second look: a glyph touching an accepted symbol on the same line.
    var changed = !hits.isEmpty
    while changed {
        changed = false
        for (i, g) in others.enumerated().reversed() {
            let touches = hits.contains { h in
                let hg = h.glyph
                let gap = max(g.x0 - hg.x1, hg.x0 - g.x1)
                return gap >= -1 && Double(gap) <= 0.5 * Double(max(hg.h, g.h)) && g.y0 < hg.y1 + hg.h / 2 && g.y1 > hg.y0 - hg.h / 2
            }
            if touches, let hit = match(seg, g, debug: debug, besideSymbol: true) {
                hits.append(hit)
                others.remove(at: i)
                changed = true
            }
        }
    }
    return (hits, others)
}

// MARK: - Stand-in drawing

private func median(_ v: [Int]) -> Int { v.isEmpty ? 0 : v.sorted()[v.count / 2] }

/// Finds symbols in the image. Returns the image with each one replaced by "#", and the
/// runs of symbols to put back. With no symbols the image is returned untouched.
func substituteSymbols(in image: CGImage, grayPixels px: [UInt8]) -> (image: CGImage, runs: [SymbolRun]) {
    let w = image.width, h = image.height
    let env = ProcessInfo.processInfo.environment
    guard env["COPISTA_NOSYMBOLS"] == nil, w >= 8, h >= 8, px.count == w * h else { return (image, []) }
    let t0 = Date()
    warmSymbolTemplates()
    let t1 = Date()
    let seg = segment(px, w, h)
    let t2 = Date()
    if let path = env["COPISTA_INKDUMP"] {
        var d = seg.diff
        d.withUnsafeMutableBytes { buf in
            if let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue), let im = c.makeImage(),
                let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, im, nil)
                CGImageDestinationFinalize(dest)
            }
        }
    }
    var (found, others) = classify(seg, debug: env["COPISTA_SYMDEBUG"] != nil)
    // Filled or outline star: compare the centre with the pixels just outside the glyph. The
    // background estimate is not used here, since it can mistake a row of solid stars for background.
    for i in found.indices where found[i].ch == "★" || found[i].ch == "☆" {
        let g = found[i].glyph
        var ring: [Int] = []
        for x in max(0, g.x0 - 2)..<min(w, g.x1 + 2) {
            ring.append(Int(px[max(0, g.y0 - 2) * w + x])); ring.append(Int(px[min(h - 1, g.y1 + 1) * w + x]))
        }
        let outside = median(ring)
        var centre = 0, n = 0, peak = 0
        for y in g.y0..<g.y1 {
            for x in g.x0..<g.x1 {
                let d = abs(Int(px[y * w + x]) - outside)
                peak = max(peak, d)
                if abs(2 * x - (g.x0 + g.x1 - 1)) <= 2, abs(2 * y - (g.y0 + g.y1 - 1)) <= 2 { centre += d; n += 1 }
            }
        }
        if n > 0, peak > 0 { found[i].ch = Double(centre) / Double(n) > 0.5 * Double(peak) ? "★" : "☆" }
    }
    if env["COPISTA_TIMING"] != nil {
        let ms = { (a: Date, b: Date) in Int(b.timeIntervalSince(a) * 1000) }
        FileHandle.standardError.write(Data("TIMING templates \(ms(t0, t1)) ms (\(TemplateStore.shared.groups.count) groups), segment \(ms(t1, t2)) ms (\(seg.glyphs.count) glyphs), classify \(ms(t2, Date())) ms\n".utf8))
    }
    guard !found.isEmpty else { return (image, []) }

    // Runs: neighbours on the same row.
    let hits = found.sorted { $0.glyph.x0 < $1.glyph.x0 }
    var runs: [[Hit]] = []
    var taken = [Bool](repeating: false, count: hits.count)
    for i in hits.indices where !taken[i] {
        var run = [hits[i]]
        taken[i] = true
        var last = hits[i].glyph
        for j in (i + 1)..<max(i + 1, hits.count) where !taken[j] {
            let g = hits[j].glyph
            let overlap = min(last.y1, g.y1) - max(last.y0, g.y0)
            let tall = max(last.h, g.h)
            if overlap > 0 || abs((last.y0 + last.y1) - (g.y0 + g.y1)) < tall,
                g.x0 - last.x1 <= max(2, Int(0.5 * Double(tall))), g.x0 >= last.x0
            {
                run.append(hits[j])
                taken[j] = true
                last = g
            }
        }
        runs.append(run)
    }

    guard
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let data = ctx.data
    else { return (image, []) }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let rgba = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
    func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (min(h - 1, max(0, y)) * w + min(w - 1, max(0, x))) * 4
        return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
    }

    guard let font = CTFontCreateUIFontForLanguage(.system, 100, nil) else { return (image, []) }
    var units = Array(String(symbolStandIn).utf16)
    var glyph = [CGGlyph](repeating: 0, count: 1)
    guard CTFontGetGlyphsForCharacters(font, &units, &glyph, 1) else { return (image, []) }
    var box = CGRect.zero
    CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &box, 1)

    var out: [SymbolRun] = []
    var jobs: [(slots: [Glyph], top: Int, bottom: Int, bg: (Int, Int, Int), ink: (Int, Int, Int))] = []
    for run in runs {
        let x0 = run.map(\.glyph.x0).min()!, x1 = run.map(\.glyph.x1).max()!
        let y0 = run.map(\.glyph.y0).min()!, y1 = run.map(\.glyph.y1).max()!
        let rh = y1 - y0
        // The row's text band, from the letters beside the run.
        // Only glyphs on the run's own line: a wrapped cell beside it has lines above and below.
        let near = others.filter { g in
            let overlap = min(g.y1, y1) - max(g.y0, y0)
            return g.h >= 5 && Double(overlap) >= 0.6 * Double(min(g.h, rh)) && g.x1 > x0 - 8 * rh && g.x0 < x1 + 8 * rh
                && Double(g.h) < 1.8 * Double(rh)
        }
        var top = y0, bottom = y1
        if near.count >= 2 {
            top = near.map(\.y0).sorted()[near.count / 5]  // capital and ascender tops
            bottom = median(near.map(\.y1))  // the baseline
        } else if let g = near.first, Double(g.h) >= 0.6 * Double(rh) {
            top = g.y0
            bottom = g.y1
        }
        if bottom - top < 6 { top = min(top, y0); bottom = max(bottom, y1) }

        var ring: [(Int, Int, Int)] = []
        for x in (x0 - 2)...(x1 + 1) { ring.append(pixel(x, y0 - 2)); ring.append(pixel(x, y1 + 1)) }
        for y in (y0 - 2)...(y1 + 1) { ring.append(pixel(x0 - 2, y)); ring.append(pixel(x1 + 1, y)) }
        let bg = (median(ring.map(\.0)), median(ring.map(\.1)), median(ring.map(\.2)))
        var ink = bg, far = -1
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = pixel(x, y)
                let d = abs(p.0 - bg.0) + abs(p.1 - bg.1) + abs(p.2 - bg.2)
                if d > far { far = d; ink = p }
            }
        }
        jobs.append((run.map(\.glyph), top, bottom, bg, ink))
        // Does the run touch the letters beside it ("⌘C"), or is there a space ("⏎ Return")?
        var gapBefore = Int.max, gapAfter = Int.max
        var following: Glyph? = nil
        for g in others where g.y1 > min(top, y0) && g.y0 < max(bottom, y1) {
            if g.x0 >= x1 - 1, g.x0 - x1 < gapAfter { gapAfter = g.x0 - x1; following = g }
            if g.x1 <= x0 + 1 { gapBefore = min(gapBefore, x0 - g.x1) }
        }
        let scaleRef = Double(max(bottom - top, run.map(\.glyph.h).max() ?? 0, 6))
        if env["COPISTA_SYMDEBUG"] != nil {
            FileHandle.standardError.write(Data("RUN \(String(run.map(\.ch))) run y \(y0)..<\(y1) x \(x0)..<\(x1) band \(top)..<\(bottom) near \(near.map { "\($0.x0),\($0.y0) \($0.w)x\($0.h)" }) gapBefore \(gapBefore) gapAfter \(gapAfter)\n".utf8))
        }
        out.append(
            SymbolRun(
                text: String(run.map(\.ch)),
                rect: CGRect(
                    x: Double(x0) / Double(w), y: 1 - Double(max(bottom, y1)) / Double(h),
                    width: Double(x1 - x0) / Double(w), height: Double(max(bottom, y1) - min(top, y0)) / Double(h)),
                gapBefore: gapBefore == Int.max ? .infinity : Double(gapBefore) / scaleRef,
                gapAfter: gapAfter == Int.max ? .infinity : Double(gapAfter) / scaleRef,
                nextIsBar: following.map { $0.h >= 8 && $0.w * 4 <= $0.h } ?? false))
    }
    // Erase every symbol first, then draw the stand-ins, so one never paints over another.
    for job in jobs {
        ctx.setFillColor(
            red: CGFloat(job.bg.0) / 255, green: CGFloat(job.bg.1) / 255, blue: CGFloat(job.bg.2) / 255, alpha: 1)
        for g in job.slots {
            ctx.fill(CGRect(x: g.x0 - 1, y: h - g.y1 - 1, width: g.w + 2, height: g.h + 2))
        }
    }
    for job in jobs {
        ctx.setFillColor(
            red: CGFloat(job.ink.0) / 255, green: CGFloat(job.ink.1) / 255, blue: CGFloat(job.ink.2) / 255, alpha: 1)
        let scale = CGFloat(job.bottom - job.top) / box.height
        for g in job.slots {
            let natural = box.width * scale
            let squeeze = min(1.4, max(0.6, CGFloat(g.w) / natural))
            ctx.saveGState()
            ctx.translateBy(
                x: CGFloat(g.x0 + g.x1) / 2 - squeeze * scale * box.midX, y: CGFloat(h - job.bottom) - scale * box.minY)
            ctx.scaleBy(x: squeeze * scale, y: scale)
            var pos = CGPoint.zero
            CTFontDrawGlyphs(font, &glyph, &pos, 1, ctx)
            ctx.restoreGState()
        }
    }
    guard let result = ctx.makeImage() else { return (image, []) }
    if let path = env["COPISTA_SYMDUMP"] {
        if let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, result, nil)
            CGImageDestinationFinalize(dest)
        }
    }
    return (result, out)
}
