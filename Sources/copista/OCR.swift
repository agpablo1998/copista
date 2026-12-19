import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Result of turning an image into Markdown.
struct OCROutput {
    var markdown: String
    var tableShapes: [(rows: Int, cols: Int)]
    var summary: String {
        if markdown.isEmpty { return "No text found" }
        if let t = tableShapes.first, tableShapes.count == 1 {
            return "Table \(t.rows)×\(t.cols) copied"
        }
        if tableShapes.count > 1 { return "\(tableShapes.count) tables copied" }
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: true).count
        return lines == 1 ? "Text copied" : "\(lines) lines copied"
    }
}

enum OCRError: Error, CustomStringConvertible {
    case cannotLoad(String)
    var description: String {
        switch self {
        case .cannotLoad(let p): return "Cannot load image: \(p)"
        }
    }
}

// MARK: - Model

/// One whitespace-delimited word with its position (normalized, origin bottom-left).
struct Tok: Sendable {
    var text: String
    var rect: CGRect
    var bold = false
    var italic = false
    var weight: Double? = nil  // stroke width / line height
    var slant: Double? = nil  // degrees
    var xHeight: Double? = nil  // pixels, this word alone
    var height: Double = 0  // pixels: x-height of the word's row, the font-size measure
    var slantReliable = false
}

typealias Line = [Tok]

private enum Content: Sendable {
    case table([[[Tok]]])  // rows -> cells -> words
    case text([Line])  // an empty line is a paragraph break
}

private struct Block {
    var rect: CGRect
    var content: Content
    var lineRects: [CGRect] = []  // only for prose paragraphs
    var raw: [(rect: CGRect, toks: [Tok])] = []  // prose paragraphs: the lines as they sit on screen
}

private func plain(_ toks: [Tok]) -> String { toks.map(\.text).joined(separator: " ") }

private func bbox(_ region: NormalizedRegion) -> CGRect {
    region.normalizedPath.boundingBoxOfPath
}

func loadImage(_ url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

private func scaled(_ image: CGImage, by scale: Double) -> CGImage {
    guard abs(scale - 1.0) > 0.01 else { return image }
    let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
    guard
        w > 0, h > 0,
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return image }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? image
}

/// Recognition errors depend on glyph size, and differ from one scale to the next.
/// Reading the image at three scales and voting removes most of them.
private func passScales(for image: CGImage) -> [Double] {
    if let f = ProcessInfo.processInfo.environment["COPISTA_SCALES"] {
        let v = f.split(separator: ",").compactMap { Double($0) }
        if !v.isEmpty { return v }
    }
    let minSide = Double(min(image.width, image.height))
    let maxSide = Double(max(image.width, image.height))
    // Tiny captures (a word, a label) need a base upscale to be read at all.
    let base = minSide < 220 && minSide > 0 ? min(3.0, 220.0 / minSide) : 1.0
    var out: [Double] = []
    for m in [1.5, 1.25, 1.0] {
        let s = min(base * m, max(1.0, 7000.0 / maxSide))
        if !out.contains(where: { abs($0 - s) < 0.05 }) { out.append(s) }
    }
    return out
}

// MARK: - Number and table helpers

private let numericPattern = try! NSRegularExpression(
    pattern: #"^[\s(\-+−–]*[$€£¥₡₲]?\s*[\d][\d.,'\s]*\s*(%|[A-Za-z$€£¥₡₲]{0,4})\)?$"#)

func looksNumeric(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespaces)
    if t.isEmpty { return false }
    return numericPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
}

private let strayNumberSpaces: [(NSRegularExpression, String)] = [
    (try! NSRegularExpression(pattern: #"^([(\-+−–$€£¥₡]+)\s+(?=[\d$€£¥₡(])"#), "$1"),  // "- 19.7%" -> "-19.7%"
    (try! NSRegularExpression(pattern: #"(?<=\d)([.,])\s+(?=\d)"#), "$1"),  // "3, 105" -> "3,105"
    (try! NSRegularExpression(pattern: #"(?<=\d)\s+(?=[%)])"#), ""),  // "12 %" -> "12%"
]

/// OCR sometimes inserts a space inside a number. Only touches cells that are purely numeric.
func tidyNumber(_ s: String) -> String {
    guard looksNumeric(s) else { return s }
    var t = s
    for (re, template) in strayNumberSpaces {
        t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: template)
    }
    return t
}

/// Renders a grid as a padded Markdown table. First row is the header.
func markdownTable(_ grid: [[String]]) -> String {
    guard let nCols = grid.map(\.count).max(), nCols > 0, !grid.isEmpty else { return "" }
    let rows = grid.map { $0 + Array(repeating: "", count: nCols - $0.count) }
    var right = Array(repeating: false, count: nCols)
    for c in 0..<nCols {
        let body = rows.dropFirst().map { $0[c] }.filter { !$0.isEmpty }
        right[c] = !body.isEmpty && body.allSatisfy { looksNumeric($0.replacingOccurrences(of: "*", with: "")) }
    }
    let widths = (0..<nCols).map { c in max(3, rows.map { $0[c].count }.max() ?? 0) }
    func pad(_ s: String, _ c: Int) -> String {
        let fill = String(repeating: " ", count: max(0, widths[c] - s.count))
        return right[c] ? fill + s : s + fill
    }
    var out: [String] = []
    for (i, row) in rows.enumerated() {
        out.append("| " + (0..<nCols).map { pad(row[$0], $0) }.joined(separator: " | ") + " |")
        if i == 0 {
            let sep = (0..<nCols).map { c -> String in
                let dashes = String(repeating: "-", count: widths[c] - (right[c] ? 1 : 0))
                return right[c] ? dashes + ":" : dashes
            }
            out.append("| " + sep.joined(separator: " | ") + " |")
        }
    }
    return out.joined(separator: "\n")
}

// MARK: - Vision structure -> words

private func tokens(of line: RecognizedTextObservation) -> [Tok] {
    let lineRect = bbox(line.boundingRegion)
    // The transcript is the corrected text; the top candidate is what carries word boxes.
    // Vision now and then returns the stand-in for a symbol as a full-width "＃".
    let words = line.transcript.replacingOccurrences(of: "＃", with: "#").split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.isEmpty else { return [] }
    var boxes: [CGRect] = []
    if let cand = line.topCandidates(1).first {
        let s = cand.string
        var i = s.startIndex
        while i < s.endIndex {
            while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
            guard i < s.endIndex else { break }
            var j = i
            while j < s.endIndex, !s[j].isWhitespace { j = s.index(after: j) }
            boxes.append(cand.boundingBox(for: i..<j)?.boundingBox.cgRect ?? .null)
            i = j
        }
    }
    if boxes.count == words.count, !boxes.contains(where: \.isNull) {
        return zip(words, boxes).map { Tok(text: $0, rect: $1) }
    }
    // Word counts differ: place each word along the line in proportion to its length.
    let total = CGFloat(words.reduce(0) { $0 + $1.count } + words.count - 1)
    var offset: CGFloat = 0
    return words.map { w in
        let r = CGRect(
            x: lineRect.minX + lineRect.width * offset / total, y: lineRect.minY,
            width: lineRect.width * CGFloat(w.count) / total, height: lineRect.height)
        offset += CGFloat(w.count + 1)
        return Tok(text: w, rect: r)
    }
}

/// Carries word boxes over to a corrected word list, merging boxes where words were joined.
private func retokenize(_ words: [String], _ toks: [Tok]) -> [Tok] {
    if words.count == toks.count { return zip(words, toks).map { Tok(text: $0, rect: $1.rect) } }
    var out: [Tok] = []
    var k = 0
    for w in words {
        guard k < toks.count else { out.append(Tok(text: w, rect: out.last?.rect ?? .null)); continue }
        var length = toks[k].text.count
        var r = toks[k].rect
        k += 1
        while length < w.count, k < toks.count {
            length += toks[k].text.count
            r = r.union(toks[k].rect)
            k += 1
        }
        out.append(Tok(text: w, rect: r))
    }
    return out
}

private func union(_ toks: [Tok]) -> CGRect {
    toks.map(\.rect).filter { !$0.isNull }.reduce(CGRect.null) { $0.union($1) }
}

private func grid(from table: DocumentObservation.Container.Table) -> [[[Tok]]] {
    let nRows = table.rows.count
    let nCols = table.columns.count
    guard nRows > 0, nCols > 0 else { return [] }
    var g = Array(repeating: Array(repeating: [Tok](), count: nCols), count: nRows)
    for row in table.rows {
        for cell in row {
            let r = cell.rowRange.lowerBound, c = cell.columnRange.lowerBound
            guard r >= 0, r < nRows, c >= 0, c < nCols, g[r][c].isEmpty else { continue }
            // The cell transcript joins its lines properly ("2021-07-" + "01" is one word).
            var toks = retokenize(
                cell.content.text.transcript.replacingOccurrences(of: "＃", with: "#").split(whereSeparator: \.isWhitespace).map(String.init),
                cell.content.text.lines.flatMap(tokens(of:)))
            let joined = plain(toks)
            let tidy = tidyNumber(joined)
            if tidy != joined { toks = [Tok(text: tidy, rect: union(toks))] }
            g[r][c] = toks
        }
    }
    // Drop rows and columns that came out completely empty.
    g = g.filter { $0.contains { !$0.isEmpty } }
    guard let first = g.first else { return [] }
    let keep = first.indices.filter { c in g.contains { !$0[c].isEmpty } }
    return g.map { row in keep.map { row[$0] } }
}

/// Soft-wrapped lines are re-joined so pasted prose flows; hard line breaks are kept.
private func proseLines(_ p: DocumentObservation.Container.Text) -> [Line] {
    var out: [Line] = []
    var cur: Line = []
    var glue = false
    let lines = p.lines
    for (i, line) in lines.enumerated() {
        var toks = tokens(of: line)
        if glue, let first = toks.first, !cur.isEmpty {
            cur[cur.count - 1].text += first.text  // "forty-" + "five"
            toks.removeFirst()
        }
        cur += toks
        glue = false
        if line.shouldWrapToNextLine == true, i < lines.count - 1 {
            if let last = cur.last?.text, last.hasSuffix("-"), last.dropLast().last?.isLetter == true,
                lines[i + 1].transcript.first?.isLowercase == true
            {
                glue = true
            }
        } else {
            if !cur.isEmpty { out.append(cur) }
            cur = []
        }
    }
    if !cur.isEmpty { out.append(cur) }
    return out
}

private func listLines(_ list: DocumentObservation.Container.List) -> [Line] {
    var n = 0
    return list.items.map { item -> Line in
        n += 1
        var toks = item.content.text.lines.flatMap(tokens(of:))
        let marker = item.markerString.trimmingCharacters(in: .whitespaces)
        if let first = toks.first, !marker.isEmpty, first.text == marker { toks.removeFirst() }
        if toks.isEmpty {
            toks = item.itemString.split(separator: " ").map { Tok(text: String($0), rect: .null) }
        }
        let shown: String
        switch item.markerType {
        case .decimal?, .decorativeDecimal?, .compositeDecimal?: shown = marker.isEmpty ? "\(n)." : marker
        case .lowercaseLatin?, .uppercaseLatin?: shown = marker.isEmpty ? "-" : marker
        default: shown = "-"
        }
        return [Tok(text: shown, rect: .null)] + toks
    }
}

// MARK: - Single pass

private func analyze(_ image: CGImage, debug: Bool) async throws -> [Block] {
    var request = RecognizeDocumentsRequest()
    request.textRecognitionOptions.useLanguageCorrection = true
    request.barcodeDetectionOptions.enabled = false
    request.textRecognitionOptions.automaticallyDetectLanguage = true
    let observations = try await request.perform(on: image)

    var blocks: [Block] = []
    for obs in observations {
        let doc = obs.document
        var claimed: [CGRect] = []
        func isClaimed(_ r: CGRect) -> Bool {
            let center = CGPoint(x: r.midX, y: r.midY)
            return claimed.contains { $0.insetBy(dx: -0.005, dy: -0.005).contains(center) }
        }
        for table in doc.tables {
            let g = grid(from: table)
            guard !g.isEmpty else { continue }
            let r = bbox(table.boundingRegion)
            if looksLikeProseColumns(g) {
                // Read down each column in turn.
                let columns = g[0].indices.map { c in g.flatMap { $0[c] } }.filter { !$0.isEmpty }
                blocks.append(Block(rect: r, content: .text(Array(columns.map { [$0] }.joined(separator: [[]])))))
            } else if g.count >= 2, g[0].count >= 2 {
                blocks.append(Block(rect: r, content: .table(g)))
            } else {
                blocks.append(Block(rect: r, content: .text(g.map { $0.flatMap { $0 } })))
            }
            claimed.append(r)
        }
        for list in doc.lists {
            let r = bbox(list.boundingRegion)
            if isClaimed(r) { continue }
            blocks.append(Block(rect: r, content: .text(listLines(list))))
            claimed.append(r)
        }
        for p in doc.paragraphs {
            let r = bbox(p.boundingRegion)
            if isClaimed(r) { continue }
            let lines = proseLines(p)
            if lines.isEmpty { continue }
            blocks.append(
                Block(
                    rect: r, content: .text(lines), lineRects: p.lines.map { bbox($0.boundingRegion) },
                    raw: p.lines.map { (bbox($0.boundingRegion), tokens(of: $0)) }))
        }
        if debug { FileHandle.standardError.write(Data(debugDump(doc).utf8)) }
    }
    if ProcessInfo.processInfo.environment["COPISTA_NOGRID"] == nil {
        // Whole paragraphs as cells first (cells that wrap), then single lines as cells
        // (Vision sometimes merges the cells of two rows into one paragraph).
        let aspect = Double(image.width) / Double(max(1, image.height))
        blocks = gridTables(gridTables(blocks, aspect: aspect, byParagraph: true), aspect: aspect, byParagraph: false)
        blocks = attachLooseRows(blocks, aspect: aspect)
    }
    // Reading order: top to bottom (Vision's origin is bottom-left), then left to right.
    blocks.sort { a, b in
        let overlap = min(a.rect.maxY, b.rect.maxY) - max(a.rect.minY, b.rect.minY)
        if overlap > 0.5 * min(a.rect.height, b.rect.height) { return a.rect.minX < b.rect.minX }
        return a.rect.maxY > b.rect.maxY
    }
    return rejoinSplitParagraphs(blocks)
}

/// Vision often leaves a table's header row (and now and then its last row) outside the table,
/// as loose paragraphs. A row of paragraphs right above or below a table, each sitting over
/// a different column, is put back into it.
private func attachLooseRows(_ blocks: [Block], aspect: Double) -> [Block] {
    let heights = blocks.flatMap { $0.raw.map(\.rect.height) }.sorted()
    guard !heights.isEmpty, blocks.contains(where: { if case .table = $0.content { return true } else { return false } })
    else { return blocks }
    let lineHeight = heights[heights.count / 2]
    var blocks = blocks
    var removed = Set<Int>()
    for t in blocks.indices {
        guard case .table(var g) = blocks[t].content, let nCols = g.first?.count, nCols >= 2 else { continue }
        var rect = blocks[t].rect
        let extents = (0..<nCols).map { c in union(g.flatMap { $0[c] }) }
        func column(_ r: CGRect) -> Int? {
            let hits = (0..<nCols).filter { c in
                !extents[c].isNull && r.midX * aspect > extents[c].minX * aspect - lineHeight
                    && r.midX * aspect < extents[c].maxX * aspect + lineHeight
            }
            return hits.count == 1 ? hits[0] : nil
        }
        for above in [true, false] {
            for _ in 0..<2 {
                // Loose paragraphs within a couple of lines of the table edge, nearest row first.
                let near = blocks.indices.filter { i in
                    guard !removed.contains(i), !blocks[i].raw.isEmpty, case .text = blocks[i].content else { return false }
                    let r = blocks[i].rect
                    let gap = above ? r.minY - rect.maxY : rect.minY - r.maxY
                    return gap > -0.5 * lineHeight && gap < 2.5 * lineHeight && r.maxX > rect.minX && r.minX < rect.maxX
                }
                guard let anchor = near.min(by: { a, b in
                    above ? blocks[a].rect.minY < blocks[b].rect.minY : blocks[a].rect.maxY > blocks[b].rect.maxY
                }) else { break }
                let band = blocks[anchor].rect
                let row = near.filter { blocks[$0].rect.midY < band.maxY && blocks[$0].rect.midY > band.minY }
                let cols = row.map { column(blocks[$0].rect) }
                guard row.count >= 2, row.count * 2 >= nCols, !cols.contains(nil), Set(cols).count == cols.count else { break }
                var cells = Array(repeating: [Tok](), count: nCols)
                for (i, c) in zip(row, cols) {
                    if case .text(let lines) = blocks[i].content { cells[c!] = lines.flatMap { $0 } }
                    rect = rect.union(blocks[i].rect)
                    removed.insert(i)
                }
                if above { g.insert(cells, at: 0) } else { g.append(cells) }
            }
        }
        blocks[t] = Block(rect: rect, content: .table(g))
    }
    return blocks.indices.filter { !removed.contains($0) }.map { blocks[$0] }
}

/// Vision reports text set in two or three columns as a table, one line per row. Real tables
/// have a column of short entries, or cells that start like entries; prose columns are long
/// lines, many of which begin mid-sentence.
private func looksLikeProseColumns(_ g: [[[Tok]]]) -> Bool {
    guard g.count >= 3, let nCols = g.first?.count, nCols >= 2, nCols <= 3 else { return false }
    var cells = 0, lowercase = 0
    for c in 0..<nCols {
        let column = g.map { $0[c] }.filter { !$0.isEmpty }
        let counts = column.map(\.count).sorted()
        guard !counts.isEmpty, counts[counts.count / 2] >= 5 else { return false }
        for cell in column.dropFirst() {
            cells += 1
            if cell.first?.text.first?.isLowercase == true { lowercase += 1 }
        }
    }
    return cells > 0 && Double(lowercase) >= 0.4 * Double(cells)
}

/// Vision misses tables drawn without ruling (and some on dark backgrounds) and returns their
/// cells as loose paragraphs. This rebuilds such tables from layout alone: consecutive rows of
/// text whose pieces fall into the same columns, with clear gutters between the columns.
private func gridTables(_ blocks: [Block], aspect: Double, byParagraph: Bool) -> [Block] {
    struct Piece { var toks: [Tok]; var rect: CGRect; var block: Int; var line: Int }
    var pieces: [Piece] = []
    for (bi, b) in blocks.enumerated() {
        if byParagraph {
            guard !b.raw.isEmpty, case .text(let lines) = b.content else { continue }
            let r = b.raw.map(\.rect).reduce(CGRect.null) { $0.union($1) }
            if !r.isNull { pieces.append(Piece(toks: lines.flatMap { $0 }, rect: r, block: bi, line: -1)) }
            continue
        }
        for (li, raw) in b.raw.enumerated() {
            // A wide gap inside one recognised line is a column boundary too.
            var cur: [Tok] = []
            func flush() {
                let r = union(cur)
                if !cur.isEmpty, !r.isNull { pieces.append(Piece(toks: cur, rect: r, block: bi, line: li)) }
                cur = []
            }
            for t in raw.toks where !t.rect.isNull {
                if let last = cur.last, (t.rect.minX - last.rect.maxX) * aspect > 2.0 * raw.rect.height { flush() }
                cur.append(t)
            }
            flush()
        }
    }
    guard pieces.count >= 4 else { return blocks }
    let heights = blocks.flatMap { $0.raw.map(\.rect.height) }.sorted()
    guard !heights.isEmpty else { return blocks }
    let lineHeight = heights[heights.count / 2]

    // Rows, left to right. Lines: the same height. Paragraphs: overlapping vertically, since a
    // one-line cell may sit anywhere beside a cell that wraps.
    var rows: [(mid: CGFloat, top: CGFloat, bottom: CGFloat, items: [Int])] = []
    if byParagraph {
        for i in pieces.indices.sorted(by: { pieces[$0].rect.maxY > pieces[$1].rect.maxY }) {
            let r = pieces[i].rect
            if let last = rows.last, (r.midY < last.top && r.midY > last.bottom) || (last.mid < r.maxY && last.mid > r.minY) {
                let top = max(last.top, r.maxY), bottom = min(last.bottom, r.minY)
                rows[rows.count - 1] = ((top + bottom) / 2, top, bottom, last.items + [i])
            } else {
                rows.append((r.midY, r.maxY, r.minY, [i]))
            }
        }
    } else {
        for i in pieces.indices.sorted(by: { pieces[$0].rect.midY > pieces[$1].rect.midY }) {
            let r = pieces[i].rect
            if let last = rows.last, abs(r.midY - last.mid) < 0.5 * lineHeight {
                let n = CGFloat(last.items.count)
                rows[rows.count - 1] = ((last.mid * n + r.midY) / (n + 1), max(last.top, r.maxY), min(last.bottom, r.minY), last.items + [i])
            } else {
                rows.append((r.midY, r.maxY, r.minY, [i]))
            }
        }
    }
    for r in rows.indices { rows[r].items.sort { pieces[$0].rect.minX < pieces[$1].rect.minX } }

    // Columns of a set of rows: what is left when gaps narrower than a line height are closed.
    func columns(_ set: [Int]) -> [ClosedRange<Double>] {
        let spans = set.flatMap { rows[$0].items.map { pieces[$0].rect.minX * aspect...pieces[$0].rect.maxX * aspect } }
            .sorted { $0.lowerBound < $1.lowerBound }
        var out: [ClosedRange<Double>] = []
        for s in spans {
            if let last = out.last, s.lowerBound - last.upperBound < lineHeight {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, s.upperBound)
            } else {
                out.append(s)
            }
        }
        return out
    }
    func column(_ cols: [ClosedRange<Double>], _ i: Int) -> Int {
        let x = pieces[i].rect.midX * aspect
        return cols.indices.min { a, b in
            func d(_ c: ClosedRange<Double>) -> Double { max(0, max(c.lowerBound - x, x - c.upperBound)) }
            return d(cols[a]) < d(cols[b])
        } ?? 0
    }

    var tables: [(rows: [Int], cols: [ClosedRange<Double>])] = []
    var r = 0
    while r < rows.count {
        guard rows[r].items.count >= 2 else { r += 1; continue }
        var run = [r]
        var cols = columns(run)
        guard cols.count >= 2 else { r += 1; continue }
        var next = r + 1
        while next < rows.count, rows[next - 1].bottom - rows[next].top < 3.5 * lineHeight {
            let grown = columns(run + [next])
            guard grown.count >= cols.count else { break }
            run.append(next)
            cols = grown
            next += 1
        }
        func isMulti(_ row: Int) -> Bool { Set(rows[row].items.map { column(cols, $0) }).count >= 2 }
        // Row pitch: with wrapped cells the pitches are mixed; the larger ones separate rows.
        let pitches = zip(run, run.dropFirst()).map { rows[$0].mid - rows[$1].mid }.sorted()
        let pitch = pitches.isEmpty ? 0 : pitches[min(pitches.count - 1, pitches.count * 3 / 4)]
        // A single piece trailing the table at full row distance is the text after it, not a row.
        while run.count > 2, let last = run.last, !isMulti(last),
            rows[run[run.count - 2]].mid - rows[last].mid >= 0.75 * pitch
        { run.removeLast() }
        cols = columns(run)
        let multi = run.filter(isMulti)
        // Enough rows that really span columns, and at least one column of short entries:
        // two columns of running prose are not a table.
        var short = false
        for c in cols.indices {
            let counts = run.map { row in rows[row].items.filter { column(cols, $0) == c }.reduce(0) { $0 + pieces[$1].toks.count } }
                .filter { $0 > 0 }.sorted()
            if !counts.isEmpty, counts[counts.count / 2] <= 3 { short = true }
        }
        // With paragraphs as cells, two in one column of a row means Vision merged rows: leave
        // the table to the line pass.
        let clean = !byParagraph || run.allSatisfy { row in
            let c = rows[row].items.map { column(cols, $0) }
            return Set(c).count == c.count
        }
        if cols.count >= 2, multi.count >= 2, multi.count * 5 >= run.count * 3, short, clean {
            tables.append((run, cols))
            r = (run.last ?? r) + 1
        } else {
            r += 1
        }
    }
    guard !tables.isEmpty else { return blocks }

    var consumed = Set<[Int]>()  // [block, line]
    var out: [Block] = []
    for (run, cols) in tables {
        let pitches = zip(run, run.dropFirst()).map { rows[$0].mid - rows[$1].mid }.sorted()
        let pitch = pitches.isEmpty ? 0 : pitches[min(pitches.count - 1, pitches.count * 3 / 4)]
        var grid: [[[Tok]]] = []
        var rect = CGRect.null
        for (k, row) in run.enumerated() {
            var cells = Array(repeating: [Tok](), count: cols.count)
            for i in rows[row].items {
                cells[column(cols, i)] += pieces[i].toks
                rect = rect.union(pieces[i].rect)
                if pieces[i].line < 0 {
                    for l in blocks[pieces[i].block].raw.indices { consumed.insert([pieces[i].block, l]) }
                } else {
                    consumed.insert([pieces[i].block, pieces[i].line])
                }
            }
            // A wrapped cell continues on the next line, closer than the next row would be.
            let wrapped = !byParagraph && k > 0 && cells[0].isEmpty && rows[run[k - 1]].mid - rows[row].mid < 0.75 * pitch
            if wrapped, !grid.isEmpty {
                for c in cells.indices { grid[grid.count - 1][c] += cells[c] }
            } else {
                grid.append(cells)
            }
        }
        grid = grid.map { row in
            row.map { cell -> [Tok] in
                let joined = plain(cell)
                let tidy = tidyNumber(joined)
                return tidy != joined ? [Tok(text: tidy, rect: union(cell))] : cell
            }
        }
        if grid.count >= 2 { out.append(Block(rect: rect, content: .table(grid))) }
    }
    for (bi, b) in blocks.enumerated() {
        let left = b.raw.indices.filter { !consumed.contains([bi, $0]) }
        if left.count == b.raw.count { out.append(b); continue }
        guard !left.isEmpty else { continue }
        let rest = left.map { b.raw[$0] }
        out.append(
            Block(
                rect: rest.map(\.rect).reduce(CGRect.null) { $0.union($1) }, content: .text(rest.map(\.toks)),
                lineRects: rest.map(\.rect), raw: rest))
    }
    return out
}

/// Vision sometimes cuts a wrapped paragraph in two. Re-attach the pieces when the
/// geometry says the text simply ran on to the next line of the same column.
private func rejoinSplitParagraphs(_ blocks: [Block]) -> [Block] {
    var out: [Block] = []
    for b in blocks {
        guard let a = out.last, case .text(let la) = a.content, case .text(let lb) = b.content,
            a.lineRects.count + b.lineRects.count >= 3,
            let bFirst = b.lineRects.first, let aLast = a.lineRects.last,
            let ta = la.last?.last?.text, let tb = lb.first?.first?.text
        else { out.append(b); continue }
        let ref = a.lineRects.count >= 2 ? a.lineRects : b.lineRects
        let pitches = zip(ref, ref.dropFirst()).map { $0.midY - $1.midY }.sorted()
        let pitch = pitches[pitches.count / 2]
        let gap = aLast.midY - bFirst.midY
        let right = max(a.rect.maxX, b.rect.maxX)
        let width = right - min(a.rect.minX, b.rect.minX)
        let sameColumn = abs(a.rect.minX - b.rect.minX) < 0.02
        let nextLine = pitch > 0 && gap > 0.5 * pitch && gap < 1.3 * pitch
        // Mid-sentence break: clear. Break after a full stop: only if the line reached the margin.
        let midSentence =
            !(ta.last.map { ".!?:;".contains($0) } ?? true) && (tb.first.map { $0.isLowercase || $0.isNumber } ?? false)
        let lastIsFull = aLast.maxX >= right - (midSentence ? 0.12 : 0.03) * width
        if sameColumn, nextLine, lastIsFull {
            var merged = la
            merged[merged.count - 1] += lb[0]
            merged += lb.dropFirst()
            out[out.count - 1] = Block(
                rect: a.rect.union(b.rect), content: .text(merged), lineRects: a.lineRects + b.lineRects)
        } else {
            out.append(b)
        }
    }
    return out
}

// MARK: - Voting across passes

/// A pass reduced to alternating runs: consecutive text blocks joined, tables kept apart.
private func segments(_ blocks: [Block]) -> [Content] {
    var out: [Content] = []
    for b in blocks {
        if case .text(let t) = b.content, case .text(let prev)? = out.last {
            out[out.count - 1] = .text(prev + [[]] + t)
        } else {
            out.append(b.content)
        }
    }
    return out
}

private func signature(_ segs: [Content]) -> String {
    if segs.isEmpty { return "-" }
    return segs.map { seg -> String in
        switch seg {
        case .table(let g): return "T\(g.count)x\(g[0].count)"
        case .text: return "X"
        }
    }.joined(separator: ",")
}

/// Index of the majority value; ties go to the earliest candidate. Non-empty beats empty,
/// because a dropped glyph is far more common than an invented one.
func voteIndex(_ candidates: [String], latinDominant: Bool = false) -> Int {
    // In Latin text, a reading with a stray Cyrillic/Greek/Hangul look-alike loses to any clean one.
    let clean = candidates.map { c in !c.isEmpty && !(latinDominant && c.contains { $0.isLetter && !isLatin($0) }) }
    let usable = clean.contains(true) ? clean : candidates.map { !$0.isEmpty }
    var best = 0, bestCount = -1
    for (i, c) in candidates.enumerated() where usable[i] {
        let n = candidates.filter { $0 == c }.count
        if n > bestCount { best = i; bestCount = n }
    }
    return best
}

private func textKey(_ lines: [Line]) -> String { lines.map(plain).joined(separator: "\n") }

private func voteText(_ candidates: [[Line]], latinDominant: Bool) -> [Line] {
    guard candidates.count > 1 else { return candidates.first ?? [] }
    let shape = candidates.map { $0.map(\.count) }
    if shape.allSatisfy({ $0 == shape[0] }) {
        return candidates[0].indices.map { l in
            candidates[0][l].indices.map { t in
                candidates[voteIndex(candidates.map { $0[l][t].text }, latinDominant: latinDominant)][l][t]
            }
        }
    }
    return candidates[voteIndex(candidates.map(textKey), latinDominant: latinDominant)]
}

private func merge(_ allPasses: [[Content]], latinDominant: Bool) -> [Content] {
    // Now and then a pass reads only part of the image (Vision is not fully repeatable, and a
    // whole column can go missing). A pass with much less text than the best one gets no vote.
    let sizes = allPasses.map { allTokens($0).reduce(0) { $0 + $1.text.count } }
    let most = sizes.max() ?? 0
    let passes = zip(allPasses, sizes).filter { Double($0.1) >= 0.75 * Double(most) }.map(\.0)
    guard let first = passes.first else { return [] }
    let sigs = passes.map(signature)
    let winner = sigs[voteIndex(sigs)]
    let agreeing = zip(passes, sigs).filter { $0.1 == winner }.map(\.0)
    guard agreeing.count > 1, let lead = agreeing.first else { return agreeing.first ?? first }
    return lead.indices.map { i -> Content in
        switch lead[i] {
        case .table(let g):
            let grids = agreeing.compactMap { p -> [[[Tok]]]? in
                if case .table(let x) = p[i] { return x } else { return nil }
            }
            return .table(
                g.indices.map { r in
                    g[r].indices.map { c in grids[voteIndex(grids.map { plain($0[r][c]) }, latinDominant: latinDominant)][r][c] }
                })
        case .text:
            let texts = agreeing.compactMap { p -> [Line]? in
                if case .text(let x) = p[i] { return x } else { return nil }
            }
            return .text(voteText(texts, latinDominant: latinDominant))
        }
    }
}

private func runPasses(_ image: CGImage, debug: Bool) async throws -> [Content] {
    let scales = passScales(for: image)
    let passes = try await withThrowingTaskGroup(of: (Int, [Content]).self) { group -> [[Content]] in
        for (i, s) in scales.enumerated() {
            group.addTask {
                (i, segments(try await analyze(scaled(image, by: s), debug: debug && i == 0)))
            }
        }
        var out = Array(repeating: [Content](), count: scales.count)
        for try await (i, segs) in group { out[i] = segs }
        return out
    }
    return fixLookalikes(merge(passes, latinDominant: isLatinDominant(passes.flatMap(allTokens))))
}

// MARK: - Script consistency

private func isLatin(_ c: Character) -> Bool {
    c.unicodeScalars.allSatisfy { $0.value < 0x250 || (0x1E00...0x1EFF).contains($0.value) }
}

private func allTokens(_ segs: [Content]) -> [Tok] {
    segs.flatMap { seg -> [Tok] in
        switch seg {
        case .table(let g): return g.flatMap { $0.flatMap { $0 } }
        case .text(let l): return l.flatMap { $0 }
        }
    }
}

/// With automatic language detection a Latin word is occasionally read as look-alike
/// Cyrillic, Greek or Hangul. True when the text is Latin apart from a few such strays.
private func isLatinDominant(_ toks: [Tok]) -> Bool {
    var latin = 0, other = 0
    for t in toks {
        for c in t.text where c.isLetter { if isLatin(c) { latin += 1 } else { other += 1 } }
    }
    return latin > 0 && Double(latin) >= 0.9 * Double(latin + other)
}

private let lookalikes: [Character: Character] = [
    "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C", "Т": "T", "Х": "X",
    "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "х": "x", "у": "y", "і": "i", "ѕ": "s", "ј": "j",
    "Α": "A", "Β": "B", "Ε": "E", "Ζ": "Z", "Η": "H", "Ι": "I", "Κ": "K", "Μ": "M", "Ν": "N", "Ο": "O", "Ρ": "P",
    "Τ": "T", "Υ": "Y", "Χ": "X", "ο": "o", "ν": "v",
    "ㄱ": "7", "ㅇ": "0", "ㅣ": "1",
]

/// Strays that survived the vote are mapped back to the Latin letter they look like.
private func fixLookalikes(_ segs: [Content]) -> [Content] {
    guard isLatinDominant(allTokens(segs)) else { return segs }
    func fix(_ t: Tok) -> Tok {
        guard t.text.contains(where: { lookalikes[$0] != nil }) else { return t }
        var t = t
        t.text = String(t.text.map { lookalikes[$0] ?? $0 })
        return t
    }
    return segs.map { seg -> Content in
        switch seg {
        case .table(let g): return .table(g.map { $0.map { $0.map(fix) } })
        case .text(let l): return .text(l.map { $0.map(fix) })
        }
    }
}

// MARK: - Bold and italic, measured from pixels

/// Vision reports no font style, so weight and slant are measured on each word's pixels.
final class GrayImage {
    let w: Int, h: Int
    var px: [UInt8]
    init?(_ image: CGImage) {
        w = image.width
        h = image.height
        px = [UInt8](repeating: 0, count: w * h)
        let width = w, height = h
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard
                let ctx = CGContext(
                    data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        if !ok { return nil }
    }

    /// Ink coverage (0...1) of a normalized rect, plus its pixel size. Nil when there is no clear ink.
    func coverage(_ r: CGRect, minContrast: Double = 0) -> (cov: [Double], w: Int, h: Int, contrast: Double)? {
        let x0 = max(0, Int((r.minX * Double(w)).rounded(.down)) - 1)
        let x1 = min(w, Int((r.maxX * Double(w)).rounded(.up)) + 1)
        let y0 = max(0, Int(((1 - r.maxY) * Double(h)).rounded(.down)) - 1)
        let y1 = min(h, Int(((1 - r.minY) * Double(h)).rounded(.up)) + 1)
        let cw = x1 - x0, ch = y1 - y0
        guard cw >= 3, ch >= 6 else { return nil }
        var border: [UInt8] = []
        for x in x0..<x1 { border.append(px[y0 * w + x]); border.append(px[(y1 - 1) * w + x]) }
        for y in y0..<y1 { border.append(px[y * w + x0]); border.append(px[y * w + x1 - 1]) }
        border.sort()
        let bg = Double(border[border.count / 2])
        var diffs = [Double](repeating: 0, count: cw * ch)
        for y in 0..<ch { for x in 0..<cw { diffs[y * cw + x] = abs(Double(px[(y0 + y) * w + x0 + x]) - bg) } }
        let sorted = diffs.sorted()
        let contrast = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.98))]
        guard contrast >= 30 else { return nil }
        let c = max(contrast, minContrast)
        return (diffs.map { min(1, $0 / c) }, cw, ch, contrast)
    }
}

/// Mean stroke width in pixels: twice the ink area over its outline length.
/// Uses every pixel's coverage, so it stays meaningful for thin anti-aliased text.
private func strokeWeight(_ cov: [Double], _ w: Int, _ h: Int) -> Double? {
    var area = 0.0, perimeter = 0.0
    for y in 0..<h {
        for x in 0..<w {
            let c = cov[y * w + x]
            area += c
            perimeter += abs(c - (x + 1 < w ? cov[y * w + x + 1] : 0))
            perimeter += abs(c - (y + 1 < h ? cov[(y + 1) * w + x] : 0))
        }
    }
    guard perimeter > 4, area > 2 else { return nil }
    return 2 * area / perimeter
}

/// Slant in degrees: the shear that makes the vertical strokes line up into the sharpest columns.
/// Columns are binned at quarter-pixel resolution so that no angle (0° included) is favoured
/// by landing exactly on the pixel grid; that matters for small non-Retina text.
private func slantAngle(_ cov: [Double], _ w: Int, _ h: Int) -> Double {
    let fine = 4
    let mid = Double(h) / 2
    var best = 0.0, bestScore = -1.0
    var angle = -6.0
    while angle <= 24.0 {
        let t = tan(angle * .pi / 180)
        let pad = Int(mid * abs(t)) + 2
        var cols = [Double](repeating: 0, count: (w + 2 * pad + 2) * fine)
        for y in 0..<h {
            let shift = Double(pad) - (mid - Double(y)) * t
            let start = Int((shift * Double(fine)).rounded())
            for x in 0..<w {
                let c = cov[y * w + x]
                if c <= 0.05 { continue }
                let f = x * fine + start
                for k in 0..<fine { cols[f + k] += c }
            }
        }
        let score = cols.reduce(0) { $0 + $1 * $1 }
        if score > bestScore * 1.0001 { bestScore = score; best = angle }
        angle += 1
    }
    return best
}

/// Scripts differ in natural stroke width (CJK is drawn thinner than Latin digits beside it),
/// so weight is only compared within a class: 0 Latin/Greek/Cyrillic and digits, 1 everything else.
private func strokeClass(_ s: String) -> Int {
    let letters = s.unicodeScalars.filter { $0.properties.isAlphabetic }
    return letters.contains { $0.value >= 0x530 && !(0x1E00...0x1FFF).contains($0.value) } ? 1 : 0
}

/// Letters from scripts that have true italics (Latin, Greek, Cyrillic).
private func slantableLetters(_ s: String) -> Int {
    s.filter { c in c.isLetter && c.unicodeScalars.allSatisfy { $0.value < 0x530 || (0x1E00...0x1FFF).contains($0.value) } }.count
}

/// Height of the dense band of a word's ink (the x-height): a font-size measure that,
/// unlike the word's bounding box, does not depend on which ascenders and descenders it has.
private func xHeight(_ cov: [Double], _ w: Int, _ h: Int) -> Double {
    var profile = [Double](repeating: 0, count: h)
    for y in 0..<h { for x in 0..<w { profile[y] += cov[y * w + x] } }
    let peak = profile.max() ?? 0
    return Double(profile.filter { $0 >= 0.5 * peak && peak > 0 }.count)
}

/// Gives every word the median x-height of the words on its row.
private func assignRowSizes(_ segs: [Content]) -> [Content] {
    struct Ref { let seg: Int, a: Int, b: Int, c: Int; let rect: CGRect; let xh: Double? }
    var refs: [Ref] = []
    for (si, seg) in segs.enumerated() {
        switch seg {
        case .table(let g):
            for (r, row) in g.enumerated() {
                for (c, cell) in row.enumerated() {
                    for (k, t) in cell.enumerated() where !t.rect.isNull {
                        refs.append(Ref(seg: si, a: r, b: c, c: k, rect: t.rect, xh: t.xHeight))
                    }
                }
            }
        case .text(let lines):
            for (l, line) in lines.enumerated() {
                for (k, t) in line.enumerated() where !t.rect.isNull {
                    refs.append(Ref(seg: si, a: l, b: k, c: 0, rect: t.rect, xh: t.xHeight))
                }
            }
        }
    }
    refs.sort { $0.rect.midY > $1.rect.midY }
    var out = segs
    var rows: [(range: ClosedRange<Int>, mid: CGFloat, size: Double, solid: Bool)] = []
    var i = 0
    while i < refs.count {
        var j = i
        var mid = refs[i].rect.midY
        while j + 1 < refs.count, abs(refs[j + 1].rect.midY - mid) < 0.45 * max(refs[j + 1].rect.height, refs[i].rect.height) {
            j += 1
            mid = refs[i...j].map(\.rect.midY).reduce(0, +) / Double(j - i + 1)
        }
        let xs = refs[i...j].compactMap(\.xh).sorted()
        rows.append((i...j, mid, xs.isEmpty ? 0 : xs[xs.count / 2], xs.count >= 3))
        i = j + 1
    }
    // A row with only a word or two gives a shaky reading: borrow the nearest solid row's size
    // unless its own reading is clearly a different font size.
    for row in rows {
        var size = row.size
        if !row.solid, let near = rows.filter(\.solid).min(by: { abs($0.mid - row.mid) < abs($1.mid - row.mid) }) {
            if size == 0 || (size > near.size * 0.6 && size < near.size * 1.6) { size = near.size }
        }
        for r in refs[row.range] {
            switch out[r.seg] {
            case .table(var g):
                g[r.a][r.b][r.c].height = size
                out[r.seg] = .table(g)
            case .text(var lines):
                lines[r.a][r.b].height = size
                out[r.seg] = .text(lines)
            }
        }
    }
    return out
}

/// Slant is read off vertical stems. Words made mostly of round or diagonal letters
/// ("very", "over", "away") have too few of them to trust on their own.
private let stemLetters = Set("bdfhijklmnpqrtuBDEFHIJKLMNPRTU1")

private func hasEnoughStems(_ s: String) -> Bool {
    s.filter { stemLetters.contains($0) }.count >= 2
}

private func measureStyles(_ segs: [Content], on gray: GrayImage) -> [Content] {
    // Faint (thin, anti-aliased) words are normalised against the capture's usual ink contrast,
    // so thin strokes read as thin instead of being stretched to full black.
    let contrasts = allTokens(segs).filter { !$0.rect.isNull }.compactMap { gray.coverage($0.rect)?.contrast }.sorted()
    let inkContrast = contrasts.isEmpty ? 0 : contrasts[contrasts.count / 2]
    func measured(_ t: Tok) -> Tok {
        var t = t
        guard !t.rect.isNull, t.text.contains(where: { $0.isLetter || $0.isNumber }),
            let (cov, w, h, _) = gray.coverage(t.rect, minContrast: inkContrast)
        else { return t }
        let alnum = t.text.filter { $0.isLetter || $0.isNumber }.count
        if alnum >= 3 {
            t.weight = strokeWeight(cov, w, h)
            t.xHeight = xHeight(cov, w, h)
        }
        if slantableLetters(t.text) >= 2 {
            t.slant = slantAngle(cov, w, h)
            t.slantReliable = slantableLetters(t.text) >= 3 && hasEnoughStems(t.text) && (t.slant ?? 0) < 18
        }
        return t
    }
    return assignRowSizes(
        segs.map { seg -> Content in
            switch seg {
            case .table(let g): return .table(g.map { $0.map { $0.map(measured) } })
            case .text(let l): return .text(l.map { $0.map(measured) })
            }
        })
}

let boldRatio = 1.135  // stroke width vs. regular text of the same size
let boldRatioAcrossSizes = 1.25  // when there is no same-size text to compare with
let italicBoldRatio = 1.2  // bold italic vs. regular italic
let italicDegrees = 7.0

/// Flags bold and italic words. Bold is relative to the regular weight found in the capture.
private func classifyStyles(_ segs: [Content]) -> [Content] {
    let measuredToks = allTokens(segs).filter { $0.weight != nil && $0.height > 0 }
    func isItalic(_ t: Tok) -> Bool { t.slantReliable && (t.slant ?? 0) >= italicDegrees }

    // The reference weights depend only on script class and row size: work them out once each.
    struct Reference { var count = 0, peerCount = 0; var regularRelative = 0.0, regularAbsolute = 0.0, peerRef = 0.0; var italicLow: Double? = nil }
    var references: [String: Reference] = [:]
    func reference(_ script: Int, _ height: Double) -> Reference {
        let key = "\(script)/\(height)"
        if let r = references[key] { return r }
        var r = Reference()
        let sameScript = measuredToks.filter { strokeClass($0.text) == script }
        r.count = sameScript.count
        if sameScript.count >= 5 {
            let relative = sameScript.map { $0.weight! / $0.height }.sorted()
            r.regularRelative = relative[Int(Double(relative.count) * 0.35)]
            let absolute = sameScript.map { $0.weight! }.sorted()
            r.regularAbsolute = absolute[Int(Double(absolute.count) * 0.35)]
            let peerToks = sameScript.filter { $0.height > height * 0.7 && $0.height < height * 1.4 }
            let peers = peerToks.map { $0.weight! }.sorted()
            r.peerCount = peers.count
            if peers.count >= 5 {
                r.peerRef = peers[Int(Double(peers.count) * 0.35)]
                let italics = peerToks.filter(isItalic).map { $0.weight! }.sorted()
                if italics.count >= 4 { r.italicLow = italics[Int(Double(italics.count) * 0.2)] }
            }
        }
        references[key] = r
        return r
    }

    func isBold(_ t: Tok, italic: Bool) -> Bool? {
        guard let w = t.weight, t.height > 0 else { return nil }
        let ref = reference(strokeClass(t.text), t.height)
        guard ref.count >= 5 else { return false }
        if ref.peerCount >= 5 {
            if w >= boldRatio * ref.peerRef { return true }
            if italic, let low = ref.italicLow, low < 0.97 * ref.peerRef, w >= italicBoldRatio * low { return true }
            if ref.peerCount * 3 > measuredToks.count { return false }
        }
        return ref.regularRelative > 0 && (w / t.height) >= boldRatioAcrossSizes * ref.regularRelative
            && w >= boldRatio * ref.regularAbsolute
    }

    func classify(_ line: Line) -> Line {
        var out = line
        let n = line.count
        // Short words and symbols can't be measured reliably: they take their neighbours' style.
        func fillBold(_ known: [Bool?]) -> [Bool] {
            (0..<n).map { i -> Bool in
                if line[i].rect.isNull { return false }  // list markers
                if let k = known[i] { return k }
                let before = known[..<i].last { $0 != nil } ?? nil
                let after = known[(i + 1)...].first { $0 != nil } ?? nil
                switch (before, after) {
                case let (x?, y?): return x && y
                case let (x?, nil): return x
                case let (nil, y?): return y
                default: return false
                }
            }
        }
        var b = fillBold(line.map { isBold($0, italic: isItalic($0)) })

        let italicKnown: [Bool?] = line.map { t in
            guard let s = t.slant, t.slantReliable else { return nil }
            return s >= italicDegrees
        }
        var it = [Bool](repeating: false, count: n)
        for i in 0..<n where !line[i].rect.isNull {
            if let k = italicKnown[i] { it[i] = k; continue }
            let raw = line[i].slant
            let before = (0..<i).last { italicKnown[$0] != nil }
            let after = ((i + 1)..<n).first { italicKnown[$0] != nil }
            switch (before, after) {
            case let (x?, y?) where italicKnown[x] == italicKnown[y]:
                it[i] = italicKnown[x]!
            case let (x?, y?):
                // On a boundary: a clear reading of its own decides, then the neighbour
                // with the same weight (emphasis runs usually change weight and slant together).
                if let r = raw, r >= 9, r < 18 {
                    it[i] = true
                } else if let r = raw, r <= 3 {
                    it[i] = false
                } else if b[x] != b[y] {
                    it[i] = italicKnown[b[i] == b[x] ? x : y]!
                }
            case let (x?, nil): it[i] = italicKnown[x]!
            case let (nil, y?): it[i] = italicKnown[y]!
            default: break  // nothing reliable to lean on: leave it plain
            }
        }
        // Weight again, now that every word's slant is settled.
        b = fillBold(line.indices.map { isBold(line[$0], italic: it[$0]) })
        for i in out.indices { out[i].bold = b[i]; out[i].italic = it[i] }
        return out
    }

    var result = segs.map { seg -> Content in
        switch seg {
        case .table(let g):
            var rows = g.map { $0.map(classify) }
            // A Markdown header row is already rendered bold.
            rows[0] = rows[0].map { $0.map { var t = $0; t.bold = false; return t } }
            return .table(rows)
        case .text(let l): return .text(l.map(classify))
        }
    }
    // Emphasis only means something against plain text: if everything is bold (or italic), drop it.
    let all = allTokens(result).filter { !$0.rect.isNull }
    let dropBold = !all.isEmpty && all.allSatisfy(\.bold)
    let dropItalic = !all.isEmpty && all.allSatisfy(\.italic)
    if dropBold || dropItalic {
        func strip(_ t: Tok) -> Tok {
            var t = t
            if dropBold { t.bold = false }
            if dropItalic { t.italic = false }
            return t
        }
        result = result.map { seg -> Content in
            switch seg {
            case .table(let g): return .table(g.map { $0.map { $0.map(strip) } })
            case .text(let l): return .text(l.map { $0.map(strip) })
            }
        }
    }
    return result
}

// MARK: - Symbols back into the text

/// Gap between a symbol and the next glyph, as a fraction of the text height. Below the first
/// they belong to one word ("⌘C"), above the second there is a space ("⏎ Return"); in between,
/// Vision's own word split decides.
let symbolGapTouch = 0.28
let symbolGapSpace = 0.40

/// Replaces each stand-in "#" by the symbols it stood for. A run Vision dropped altogether
/// is attached to, or inserted beside, the nearest word on its row.
private func restoreSymbols(_ segs: [Content], _ runs: [SymbolRun], aspect: Double) -> [Content] {
    guard !runs.isEmpty else { return segs }
    var used = [Bool](repeating: false, count: runs.count)
    func sameRow(_ r: CGRect, _ t: CGRect) -> Bool {
        min(r.maxY, t.maxY) - max(r.minY, t.minY) > 0.3 * min(r.height, t.height)
    }
    // A line or cell at a time: stand-ins become their symbols (once per run, however Vision
    // split them), then symbols are joined to the word they touch ("⌘" + "C").
    func rewrite(_ toks: [Tok]) -> [Tok] {
        guard toks.contains(where: { $0.text.contains(symbolStandIn) }) else { return toks }
        var out: [Tok] = []
        var starts: [Int?] = [], ends: [Int?] = []  // run at the start / end of each output word
        for t in toks {
            let cands = t.rect.isNull || !t.text.contains(symbolStandIn)
                ? []
                : runs.indices.filter { i in
                    let r = runs[i].rect.insetBy(dx: -0.15 * runs[i].rect.height / aspect, dy: 0)
                    return sameRow(r, t.rect) && min(r.maxX, t.rect.maxX) > max(r.minX, t.rect.minX)
                }
            guard !cands.isEmpty else { out.append(t); starts.append(nil); ends.append(nil); continue }
            let chars = Array(t.text)
            var text = ""
            var first: Int? = nil, last: Int? = nil
            var i = 0
            while i < chars.count {
                guard chars[i] == symbolStandIn else {
                    // Vision glued the stand-in to a word that the image shows apart.
                    if let k = last, runs[k].gapAfter > symbolGapSpace, text.last != " " { text.append(" ") }
                    // "⌥⌘I": the stroke after the symbols is a capital I, not a one.
                    let lone = i + 1 == chars.count || !(chars[i + 1].isLetter || chars[i + 1].isNumber)
                    if let k = last, runs[k].nextIsBar, lone, "1l|".contains(chars[i]) { text.append("I") } else { text.append(chars[i]) }
                    last = nil; i += 1; continue
                }
                var j = i
                while j + 1 < chars.count, chars[j + 1] == symbolStandIn { j += 1 }
                let pos = t.rect.minX + t.rect.width * CGFloat(i + j + 1) / 2 / CGFloat(chars.count)
                let k = cands.min { abs(runs[$0].rect.midX - pos) < abs(runs[$1].rect.midX - pos) }!
                if !used[k] {
                    if text.isEmpty { first = k } else if runs[k].gapBefore > symbolGapSpace, last == nil { text.append(" ") }
                    text += runs[k].text
                    last = k
                    used[k] = true
                }
                i = j + 1
            }
            guard !text.isEmpty else { continue }
            var t = t
            t.text = text
            // A word that is nothing but the symbols takes their exact position.
            if let k = first, text == runs[k].text { t.rect = runs[k].rect }
            out.append(t)
            starts.append(first)
            ends.append(last)
        }
        var i = 0
        while i < out.count {
            if let k = ends[i], i + 1 < out.count, !out[i + 1].rect.isNull, runs[k].gapAfter < symbolGapTouch {
                let symbolsOnly = starts[i] != nil && out[i].text == runs[k].text
                if runs[k].nextIsBar, ["1", "l", "|"].contains(out[i + 1].text) { out[i + 1].text = "I" }
                out[i].text += out[i + 1].text
                out[i].rect = out[i].rect.union(out[i + 1].rect)
                if symbolsOnly {
                    out[i].bold = out[i + 1].bold
                    out[i].italic = out[i + 1].italic
                    out[i].weight = out[i + 1].weight
                }
                ends[i] = ends[i + 1]
                out.remove(at: i + 1); starts.remove(at: i + 1); ends.remove(at: i + 1)
                continue
            }
            if let k = starts[i], i > 0, !out[i - 1].rect.isNull, runs[k].gapBefore < symbolGapTouch {
                out[i - 1].text += out[i].text
                out[i - 1].rect = out[i - 1].rect.union(out[i].rect)
                ends[i - 1] = ends[i]
                out.remove(at: i); starts.remove(at: i); ends.remove(at: i)
                i -= 1
                continue
            }
            i += 1
        }
        return out
    }
    var out = segs.map { seg -> Content in
        switch seg {
        case .table(let g): return .table(g.map { $0.map(rewrite) })
        case .text(let l): return .text(l.map(rewrite))
        }
    }
    // Vision sometimes reads a lone stand-in into the neighbouring cell. A symbol belongs to the
    // column it sits in, judged by where that column's entries are in the other rows.
    out = out.map { seg -> Content in
        guard case .table(var g) = seg, let nCols = g.first?.count, nCols >= 2 else { return seg }
        for r in g.indices {
            for c in 0..<nCols {
                var k = 0
                while k < g[r][c].count {
                    let t = g[r][c][k]
                    guard runs.contains(where: { $0.text == t.text && $0.rect == t.rect }) else { k += 1; continue }
                    func distance(_ col: Int) -> CGFloat {
                        let e = union(g.indices.filter { $0 != r }.flatMap { g[$0][col] })
                        return e.isNull ? .infinity : max(0, max(e.minX - t.rect.midX, t.rect.midX - e.maxX))
                    }
                    let target = (0..<nCols).min { distance($0) < distance($1) } ?? c
                    if target != c, distance(target) < distance(c) {
                        g[r][c].remove(at: k)
                        let at = g[r][target].firstIndex { !$0.rect.isNull && $0.rect.midX > t.rect.midX } ?? g[r][target].count
                        g[r][target].insert(t, at: at)
                    } else {
                        k += 1
                    }
                }
            }
        }
        return .table(g)
    }
    for (k, run) in runs.enumerated() where !used[k] {
        // Nearest word on the same row, anywhere.
        var best: (seg: Int, a: Int, b: Int, c: Int, dist: CGFloat, tok: Tok)? = nil
        func consider(_ t: Tok, _ s: Int, _ a: Int, _ b: Int, _ c: Int) {
            guard !t.rect.isNull, sameRow(run.rect, t.rect) else { return }
            let d = max(0, max(t.rect.minX - run.rect.maxX, run.rect.minX - t.rect.maxX))
            if best == nil || d < best!.dist { best = (s, a, b, c, d, t) }
        }
        for (s, seg) in out.enumerated() {
            switch seg {
            case .table(let g):
                for (r, row) in g.enumerated() { for (c, cell) in row.enumerated() { for (i, t) in cell.enumerated() { consider(t, s, r, c, i) } } }
            case .text(let l):
                for (a, line) in l.enumerated() { for (i, t) in line.enumerated() { consider(t, s, a, i, 0) } }
            }
        }
        guard let b = best else {
            out.append(.text([[Tok(text: run.text, rect: run.rect)]]))
            continue
        }
        let before = run.rect.midX < b.tok.rect.midX
        let attach = (before ? run.gapAfter : run.gapBefore) < (symbolGapTouch + symbolGapSpace) / 2
        func place(_ words: inout [Tok], _ i: Int) {
            if attach {
                words[i].text = before ? run.text + words[i].text : words[i].text + run.text
                words[i].rect = words[i].rect.union(run.rect)
            } else {
                words.insert(Tok(text: run.text, rect: run.rect, bold: words[i].bold, italic: words[i].italic), at: before ? i : i + 1)
            }
        }
        switch out[b.seg] {
        case .table(var g):
            // The nearest word may sit in the next cell: go by the column the run falls in.
            func distance(_ c: Int) -> CGFloat {
                let r = union(g.flatMap { $0[c] })
                return r.isNull ? .infinity : max(0, max(r.minX - run.rect.midX, run.rect.midX - r.maxX))
            }
            let col = g[b.a].indices.min { distance($0) < distance($1) } ?? b.b
            if col != b.b, distance(col) < distance(b.b) {
                let at = g[b.a][col].firstIndex { !$0.rect.isNull && $0.rect.midX > run.rect.midX } ?? g[b.a][col].count
                g[b.a][col].insert(Tok(text: run.text, rect: run.rect), at: at)
            } else {
                place(&g[b.a][b.b], b.c)
            }
            out[b.seg] = .table(g)
        case .text(var l):
            place(&l[b.a], b.b)
            out[b.seg] = .text(l)
        }
    }
    return out
}

// MARK: - Rendering

private func render(_ toks: [Tok], escapingPipes: Bool = false) -> String {
    var out = ""
    var i = 0
    while i < toks.count {
        var j = i
        while j + 1 < toks.count, toks[j + 1].bold == toks[i].bold, toks[j + 1].italic == toks[i].italic { j += 1 }
        var text = toks[i...j].map(\.text).joined(separator: " ")
        if escapingPipes { text = text.replacingOccurrences(of: "|", with: "\\|") }
        let mark = (toks[i].bold ? "**" : "") + (toks[i].italic ? "*" : "")
        if !out.isEmpty { out += " " }
        out += mark + text + mark
        i = j + 1
    }
    return out
}

// MARK: - Entry point

func recognizeMarkdown(image original: CGImage, debug: Bool = false) async throws -> OCROutput {
    let env = ProcessInfo.processInfo.environment
    let tStart = Date()
    var image = original
    var runs: [SymbolRun] = []
    var gray = GrayImage(original)
    if let g = gray {
        let sub = substituteSymbols(in: original, grayPixels: g.px)
        if !sub.runs.isEmpty {
            image = sub.image
            runs = sub.runs
            gray = GrayImage(image)
        }
    }
    let tSym = Date()
    var merged = try await runPasses(image, debug: debug)
    let tOCR = Date()
    defer {
        if env["COPISTA_TIMING"] != nil {
            let ms = { (a: Date, b: Date) in Int(b.timeIntervalSince(a) * 1000) }
            FileHandle.standardError.write(Data("TIMING symbols \(ms(tStart, tSym)) ms, vision \(ms(tSym, tOCR)) ms, styles+render \(ms(tOCR, Date())) ms\n".utf8))
        }
    }
    if env["COPISTA_NOSTYLE"] == nil, let gray {
        merged = measureStyles(merged, on: gray)
        if env["COPISTA_STYLEDEBUG"] != nil {
            for t in allTokens(merged) {
                let w = t.weight.map { String(format: "%.4f", $0) } ?? "-"
                let s = t.slant.map { String(format: "%.0f", $0) } ?? "-"
                FileHandle.standardError.write(Data("STYLE\t\(t.text)\t\(w)\t\(s)\t\(t.height)\t\(t.slantReliable)\n".utf8))
            }
        }
        merged = classifyStyles(merged)
    }
    merged = restoreSymbols(merged, runs, aspect: Double(image.width) / Double(max(1, image.height)))
    var shapes: [(rows: Int, cols: Int)] = []
    let parts = merged.map { seg -> String in
        switch seg {
        case .table(let g):
            shapes.append((g.count, g[0].count))
            return markdownTable(g.map { $0.map { render($0, escapingPipes: true) } })
        case .text(let lines):
            return lines.map { render($0) }.joined(separator: "\n")
        }
    }
    let md = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return OCROutput(markdown: md, tableShapes: shapes)
}

func recognizeMarkdown(url: URL, debug: Bool = false) async throws -> OCROutput {
    guard let image = loadImage(url) else { throw OCRError.cannotLoad(url.path) }
    return try await recognizeMarkdown(image: image, debug: debug)
}

private func debugDump(_ doc: DocumentObservation.Container) -> String {
    var s = "== tables: \(doc.tables.count) lists: \(doc.lists.count) paragraphs: \(doc.paragraphs.count)\n"
    for (i, t) in doc.tables.enumerated() {
        s += "table[\(i)] rows=\(t.rows.count) cols=\(t.columns.count) rect=\(bbox(t.boundingRegion))\n"
    }
    for (i, l) in doc.lists.enumerated() {
        s += "list[\(i)] rect=\(bbox(l.boundingRegion))\n"
        for it in l.items {
            s += "   marker=\(it.markerString.debugDescription) item=\(it.itemString.debugDescription) text=\(it.content.text.transcript.debugDescription)\n"
        }
    }
    for (i, p) in doc.paragraphs.enumerated() {
        s += "para[\(i)] rect=\(bbox(p.boundingRegion))\n"
        for l in p.lines {
            s += "   wrap=\(String(describing: l.shouldWrapToNextLine)) title=\(l.isTitle) rect=\(bbox(l.boundingRegion)) \(l.transcript.debugDescription)\n"
        }
    }
    return s
}
