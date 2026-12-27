import CoreGraphics
import Foundation
import ImageIO

/// An `[Image #N]` a CLI shows for an image of a prompt.
public struct ImageLabel: Hashable, Sendable {
    public let number: UInt32
    /// The prompt as it stands on screen, for Codex, which starts the numbers over with every prompt.
    public let prompt: String?

    public init(number: UInt32, prompt: String? = nil) {
        self.number = number
        self.prompt = prompt
    }
}

/// A row of a view with a sent prompt's images to show below it, from column `col` on.
public struct ImageRow: Equatable, Sendable {
    public let row: Int
    public let col: Int
    public let labels: [ImageLabel]
}

/// The sent prompts' image rows among `rows`, a view's rows from its top; `live` while the view ends with the live screen, where the last prompt is the one being typed.
public func imageRows(_ rows: [ReplicaRow?], styles: [UInt16: Style], cli: Cli, live: Bool) -> [ImageRow] {
    switch cli {
    case .claude: claudeImageRows(rows)
    case .codex: codexImageRows(rows, styles: styles, live: live)
    case .shell: []
    }
}

private extension ReplicaRow {
    /// The first column that shows something, and what.
    var lead: (col: Int, codepoint: UInt32)? {
        cells.firstIndex { $0.codepoint != 0 && $0.codepoint != 32 }.map { ($0, cells[$0].codepoint) }
    }
}

/// Claude Code lists a sent prompt's images under it, one "⎿  [Image #N]" row each.
private func claudeImageRows(_ rows: [ReplicaRow?]) -> [ImageRow] {
    var out: [ImageRow] = []
    for (y, row) in rows.enumerated() {
        guard let row, let lead = row.lead, lead.codepoint == 0x23BF,
              let col = row.cells.firstIndex(where: { $0.codepoint == 0x5B }),
              let n = Replica.text(of: Array(row.cells[(lead.col + 1)...])).trimmingCharacters(in: .whitespaces).wholeMatch(of: #/\[Image #(\d+)\]/#).flatMap({ UInt32($0.1) })
        else { continue }
        let label = ImageLabel(number: n)
        if let last = out.last, last.row == y - 1 {
            out[out.count - 1] = ImageRow(row: y, col: last.col, labels: last.labels + [label])
        } else {
            out.append(ImageRow(row: y, col: col, labels: [label]))
        }
    }
    return out
}

/// Codex keeps a sent prompt's labels in its text, a block from "›" to where its background ends or, without one, to an empty row.
private func codexImageRows(_ rows: [ReplicaRow?], styles: [UInt16: Style], live: Bool) -> [ImageRow] {
    func ground(_ row: ReplicaRow) -> ColorSpec { row.cells.first.flatMap { styles[$0.style]?.bg } ?? .default }
    var starts = rows.indices.filter { rows[$0]?.cells.first?.codepoint == 0x203A }
    if live { _ = starts.popLast() }
    return starts.compactMap { start in
        guard let first = rows[start] else { return nil }
        let own = ground(first)
        guard let end = rows[(start + 1)...].firstIndex(where: { row in
            row.map { own == .default ? $0.lead == nil : ground($0) != own } ?? true
        }), rows[end] != nil else { return nil }
        var lines = rows[start..<end].compactMap { $0 }.map { Replica.text(of: $0.cells) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        lines[0] = String(lines[0].dropFirst()).trimmingCharacters(in: .whitespaces)
        let prompt = lines.joined(separator: "\n")
        let numbers = prompt.filter { !$0.isWhitespace }.matches(of: #/\[Image#(\d+)\]/#).compactMap { UInt32($0.1) }
        guard !numbers.isEmpty else { return nil }
        return ImageRow(row: start + lines.count - 1, col: 2, labels: numbers.map { ImageLabel(number: $0, prompt: prompt) })
    }
}

/// Room for images below row `after`, `rows` rows of it.
public struct Gap: Equatable, Sendable {
    public let after: Int
    public let rows: Int

    public init(after: Int, rows: Int) {
        self.after = after
        self.rows = rows
    }
}

/// Where a view's rows stand once images have room between them, which the program in the pane knows nothing of: the last row, with the input, stays where it is.
public struct Spread: Equatable, Sendable {
    /// Each row's place counted from the view's top, out of the view when negative or past the last; nil for an empty row that gave up its room.
    public let places: [Int?]
    /// The rows a live view's top gave up, for the wheel to bring back.
    public let hidden: Int

    /// Room comes from the empty rows below an image, all but one of a run of three or more, then from the view's top. Scrolled back over `above` older lines, the top gives up no more than those, and the bottom the rest; so does a live view scrolled `up` over what its top gave up.
    public init(blank: [Bool], gaps: [Gap], above: Int?, up: Int = 0) {
        var places: [Int?] = []
        var shift = 0, owed = 0
        var y = 0
        while y < blank.count {
            let run = above == nil && blank[y] ? blank[y...].prefix { $0 }.count : 0
            if owed > 0, run >= 3 {
                let given = min(owed, run - 1)
                places += (y..<(y + run - given)).map { $0 + shift }
                places += [Int?](repeating: nil, count: given)
                shift -= given
                owed -= given
                y += run
                continue
            }
            places.append(y + shift)
            for g in gaps where g.after == y {
                shift += g.rows
                owed += g.rows
            }
            y += 1
        }
        hidden = above == nil ? owed : 0
        let top = above.map { min($0, owed) } ?? max(owed - up, 0)
        self.places = top == 0 ? places : places.map { $0.map { $0 - top } }
    }

    /// The row at `place`, or the one above it when an image stands there.
    public func row(at place: Int) -> Int {
        places.lastIndex { $0.map { $0 <= place } ?? false } ?? places.firstIndex { $0 != nil } ?? 0
    }
}

/// The frames of images of `sizes` side by side from zero, as high as `height` and together as wide as `width` allow, none larger than its own size.
public func strip(_ sizes: [CGSize], width: CGFloat, height: CGFloat, space: CGFloat = 8) -> [CGRect] {
    let fitted = sizes.map { s in
        let k = min(1, height / max(s.height, 1))
        return CGSize(width: s.width * k, height: s.height * k)
    }
    let sum = fitted.reduce(0) { $0 + $1.width }, room = width - space * CGFloat(max(sizes.count - 1, 0))
    let k = min(1, max(room, 1) / max(sum, 1))
    var x: CGFloat = 0
    return fitted.map { s in
        defer { x += s.width * k + space }
        return CGRect(x: x, y: 0, width: s.width * k, height: s.height * k)
    }
}

/// The frame of an image of `size` grown in the middle of `pane`, `margin` from its edges and no larger than its own size.
public func grown(_ size: CGSize, in pane: CGRect, margin: CGFloat) -> CGRect {
    let room = pane.insetBy(dx: min(margin, pane.width / 4), dy: min(margin, pane.height / 4))
    let k = min(1, room.width / max(size.width, 1), room.height / max(size.height, 1))
    let s = CGSize(width: size.width * k, height: size.height * k)
    return CGRect(x: room.midX - s.width / 2, y: room.midY - s.height / 2, width: s.width, height: s.height)
}

/// A prompt's image, decoded at the size it is shown at; `size` is the image's own.
public struct PromptImage: @unchecked Sendable {
    public let path: String
    public let size: CGSize
    public let image: CGImage

    /// The image in `path` with at most `rows` pixel rows; blocks on file I/O.
    public static func read(_ path: String, rows: Int) -> PromptImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = about[kCGImagePropertyPixelWidth] as? CGFloat, let h = about[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0
        else { return nil }
        let turned = (about[kCGImagePropertyOrientation] as? UInt32 ?? 1) >= 5
        let size = turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        let longest = max(w, h) * min(1, CGFloat(rows) / size.height)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: Int(longest.rounded(.up)),
        ] as CFDictionary) else { return nil }
        return PromptImage(path: path, size: size, image: image)
    }
}

/// The images of one pane's prompts. Each is asked for whenever its label comes on screen, since the pane may have gone to another session, and again while the CLI has not saved it.
@MainActor
public final class Pictures {
    private struct Entry {
        var picture: PromptImage?
        var asks = 0
    }

    public var onChange: () -> Void = {}
    private let ask: @Sendable (ImageLabel) throws -> String
    private var entries: [ImageLabel: Entry] = [:]
    private var shown: Set<ImageLabel> = []

    /// `ask` answers the file of a label's image; it runs off the main thread.
    public init(ask: @escaping @Sendable (ImageLabel) throws -> String) {
        self.ask = ask
    }

    public subscript(_ label: ImageLabel) -> PromptImage? { entries[label]?.picture }

    /// Says which labels are on screen now.
    public func show(_ labels: [ImageLabel]) {
        let now = Set(labels)
        guard now != shown else { return }
        let new = now.subtracting(shown)
        shown = now
        for l in new { load(l, tries: 0) }
        if entries.count > 24 { entries = entries.filter { now.contains($0.key) } }
    }

    private func load(_ label: ImageLabel, tries: Int) {
        entries[label, default: Entry()].asks += 1
        let turn = entries[label]?.asks
        DispatchQueue.global(qos: .userInitiated).async { [ask] in
            let path = Result { try ask(label) }
            // Six rows of text at the largest sizes, on a Retina screen.
            let picture = (try? path.get()).flatMap { PromptImage.read($0, rows: 320) }
            if picture == nil, tries == 0 { Log.info("no image #\(label.number) yet: \(path)") }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.entries[label]?.asks == turn else { return }
                    self.settle(label, picture, tries: tries)
                }
            }
        }
    }

    private func settle(_ label: ImageLabel, _ picture: PromptImage?, tries: Int) {
        if let picture {
            let changed = entries[label]?.picture?.path != picture.path
            entries[label]?.picture = picture
            if changed { onChange() }
        } else if entries[label]?.picture == nil {
            let turn = entries[label]?.asks
            DispatchQueue.main.asyncAfter(deadline: .now() + min(0.3 * pow(3, Double(tries)), 20)) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.shown.contains(label), self.entries[label]?.asks == turn else { return }
                    self.load(label, tries: tries + 1)
                }
            }
        }
    }
}
