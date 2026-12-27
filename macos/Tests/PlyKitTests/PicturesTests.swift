import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PlyKit

/// Style 1 is the block a CLI paints behind a prompt.
private let styles: [UInt16: Style] = {
    var s = Style()
    s.bg = .rgb(0x30, 0x30, 0x30)
    return [1: s]
}()

private func rows(_ lines: [String], cols: Int = 60) -> [ReplicaRow?] {
    lines.map { line in
        let filled = line.hasPrefix("#"), text = filled ? String(line.dropFirst()) : line
        var cells = text.unicodeScalars.map { Cell(codepoint: $0.value, style: filled ? 1 : 0) }
        if filled { cells += [Cell](repeating: Cell(codepoint: 0, style: 1), count: cols - cells.count) }
        return ReplicaRow(wrapped: false, cells: cells, generation: 1)
    }
}

private func found(_ lines: [String], _ cli: Cli, live: Bool = true) -> [ImageRow] {
    imageRows(rows(lines), styles: styles, cli: cli, live: live)
}

struct ImageRowTests {
    @Test func claudeListsAPromptsImagesUnderIt() {
        #expect(found([
            "❯ [Image #1] and [Image #12] compare these",
            "  two",
            "  ⎿ \u{a0}[Image #1]",
            "  ⎿  [Image #12]",
            "",
            "⏺ They differ",
            "  ⎿  [Image #3]",
        ], .claude) == [
            ImageRow(row: 3, col: 5, labels: [ImageLabel(number: 1), ImageLabel(number: 12)]),
            ImageRow(row: 6, col: 5, labels: [ImageLabel(number: 3)]),
        ])
    }

    @Test func otherTextNamesNoImage() {
        #expect(found(["❯ [Image #1] still typing", "  ⎿  Read 3 files", "  ⎿  [Image #1] and more", "  ⎿  [Image #x]", "  [Image #1]", "⎿"], .claude).isEmpty)
        #expect(found(["  ⎿  [Image #1]"], .shell).isEmpty)
        #expect(imageRows([nil, nil], styles: [:], cli: .claude, live: true).isEmpty)
    }

    @Test func codexShowsAPromptsImagesInItsText() {
        let screen = [
            "#",
            "#› [Image #1]  and [Image",
            "#  #2]  which is better",
            "#",
            "#  for the front page?",
            "#",
            "",
            "• The second",
            "› Ask Codex to do anything",
        ]
        let prompt = "[Image #1]  and [Image\n  #2]  which is better\n\n  for the front page?"
        #expect(found(screen, .codex) == [ImageRow(row: 4, col: 2, labels: [ImageLabel(number: 1, prompt: prompt), ImageLabel(number: 2, prompt: prompt)])])
    }

    @Test func aPromptBeingTypedInCodexHasNoImagesYet() {
        let screen = ["› [Image #1]  first", "", "• ok", "", "› [Image #1]  next", ""]
        #expect(found(screen, .codex).map(\.row) == [0], "the last one is where the user types")
        #expect(found(screen, .codex, live: false).map(\.row) == [0, 4], "scrolled back, every one was sent")
    }

    @Test func aPromptCutOffAtTheBottomWaitsForItsEnd() {
        #expect(found(["#› [Image #1]  one", "#  two"], .codex, live: false).isEmpty)
        #expect(found(["#› [Image #1]  one", "#  two", "#"], .codex, live: false).isEmpty)
        #expect(found(["#› [Image #1]  one", "#  two", ""], .codex, live: false).map(\.row) == [1])
    }
}

struct SpreadTests {
    private func blanks(_ s: String) -> [Bool] { s.map { $0 == "." } }

    @Test func withoutImagesEveryRowStaysPut() {
        let s = Spread(blank: blanks("x..x"), gaps: [], above: nil)
        #expect(s.places == [0, 1, 2, 3])
        #expect((-1...4).map(s.row(at:)) == [0, 0, 1, 2, 3, 3])
    }

    @Test func emptyRowsBelowGiveUpTheirRoomFirst() {
        let s = Spread(blank: blanks("ixx.....xx"), gaps: [Gap(after: 0, rows: 3)], above: nil)
        #expect(s.places == [0, 4, 5, 6, 7, nil, nil, nil, 8, 9], "the rows above and the input below stay where they were")
        #expect((0..<10).map(s.row(at:)) == [0, 0, 0, 0, 1, 2, 3, 4, 8, 9], "the image belongs to the row above it")
    }

    @Test func oneEmptyRowIsLeftAndTheRestGoesOffTheTop() {
        let s = Spread(blank: blanks("xxi...x.x"), gaps: [Gap(after: 2, rows: 4)], above: nil)
        #expect(s.places == [-2, -1, 0, 5, nil, nil, 6, 7, 8])
        #expect(s.row(at: 0) == 2)
    }

    @Test func emptyRowsAboveAnImageMakeNoRoomForIt() {
        #expect(Spread(blank: blanks("....ix"), gaps: [Gap(after: 4, rows: 2)], above: nil).places == [-2, -1, 0, 1, 2, 5])
    }

    @Test func eachImageTakesItsRoomInOrder() {
        let s = Spread(blank: blanks("ixjx...x"), gaps: [Gap(after: 0, rows: 1), Gap(after: 2, rows: 1)], above: nil)
        #expect(s.places == [0, 2, 3, 5, 6, nil, nil, 7])
    }

    @Test func scrollingUpBringsBackWhatTheTopGaveUp() {
        func spread(up: Int) -> Spread { Spread(blank: blanks("xxixx"), gaps: [Gap(after: 2, rows: 3)], above: nil, up: up) }
        #expect(spread(up: 0).places == [-3, -2, -1, 3, 4])
        #expect(spread(up: 0).hidden == 3)
        #expect(spread(up: 2).places == [-1, 0, 1, 5, 6])
        #expect(spread(up: 2).hidden == 3, "the same, however far up")
        #expect(spread(up: 9).places == [0, 1, 2, 6, 7])
        #expect(Spread(blank: blanks("i...x"), gaps: [Gap(after: 0, rows: 2)], above: nil).hidden == 0)
    }

    @Test func scrolledBackNothingGoesOutOfReach() {
        let rows = blanks("xixxx...")
        #expect(Spread(blank: rows, gaps: [Gap(after: 1, rows: 3)], above: 0).places == [0, 1, 5, 6, 7, 8, 9, 10], "at the oldest line the bottom goes instead")
        #expect(Spread(blank: rows, gaps: [Gap(after: 1, rows: 3)], above: 2).places == [-2, -1, 3, 4, 5, 6, 7, 8])
        #expect(Spread(blank: rows, gaps: [Gap(after: 1, rows: 3)], above: 9).places == [-3, -2, 2, 3, 4, 5, 6, 7])
    }
}

struct StripTests {
    @Test func imagesStandSideBySideAsHighAsTheRoom() {
        let f = strip([CGSize(width: 800, height: 400), CGSize(width: 100, height: 200)], width: 600, height: 100)
        #expect(f == [CGRect(x: 0, y: 0, width: 200, height: 100), CGRect(x: 208, y: 0, width: 50, height: 100)])
    }

    @Test func aSmallImageIsNotBlownUp() {
        #expect(strip([CGSize(width: 40, height: 20)], width: 600, height: 100) == [CGRect(x: 0, y: 0, width: 40, height: 20)])
    }

    @Test func manyShrinkTogetherToFitTheWidth() {
        let f = strip([CGSize](repeating: CGSize(width: 400, height: 200), count: 3), width: 316, height: 100)
        #expect(f.map(\.width) == [100, 100, 100])
        #expect(f.map(\.height) == [50, 50, 50])
        #expect(f.last?.maxX == 316)
    }

    @Test func aGrownImageFillsItsPaneUpToItsOwnSize() {
        let pane = CGRect(x: 0, y: 0, width: 500, height: 400)
        #expect(grown(CGSize(width: 2000, height: 1000), in: pane, margin: 20) == CGRect(x: 20, y: 85, width: 460, height: 230))
        #expect(grown(CGSize(width: 100, height: 50), in: pane, margin: 20) == CGRect(x: 200, y: 175, width: 100, height: 50))
    }
}

/// Stands in for plyd: answers what `files` holds and counts the questions.
private final class Desk: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [ImageLabel: String] = [:]
    private var count = 0

    func put(_ label: ImageLabel, _ path: String?) { lock.withLock { files[label] = path } }
    var asked: Int { lock.withLock { count } }
    func answer(_ label: ImageLabel) throws -> String {
        try lock.withLock {
            count += 1
            guard let path = files[label] else { throw CocoaError(.fileNoSuchFile) }
            return path
        }
    }
}

private func png(_ width: Int, _ height: Int) throws -> String {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("ply-test-\(UUID().uuidString).png")
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let out = try #require(CGImageDestinationCreateWithURL(path as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(out, try #require(ctx.makeImage()), nil)
    #expect(CGImageDestinationFinalize(out))
    return path.path
}

@MainActor
struct PicturesTests {
    private let one = ImageLabel(number: 1)

    private func until(_ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    @Test func anImageIsAskedForOnceWhenItsLabelComesOnScreen() async throws {
        let desk = Desk(), pictures = Pictures { try desk.answer($0) }
        var changes = 0
        pictures.onChange = { changes += 1 }
        desk.put(one, try png(40, 20))
        pictures.show([one])
        #expect(pictures[one] == nil)
        await until { pictures[one] != nil }
        #expect(pictures[one]?.size == CGSize(width: 40, height: 20))
        #expect(changes == 1)
        pictures.show([one])
        #expect(desk.asked == 1)
    }

    @Test func anImageTheCLIHasNotSavedYetIsAskedForAgain() async throws {
        let desk = Desk(), pictures = Pictures { try desk.answer($0) }
        pictures.show([one])
        await until { desk.asked == 1 }
        desk.put(one, try png(40, 20))
        await until { pictures[one] != nil }
        #expect(pictures[one] != nil)
        #expect(desk.asked == 2)
    }

    @Test func aLabelBackOnScreenShowsWhatItHadUntilTheAnswerIsAnother() async throws {
        let desk = Desk(), pictures = Pictures { try desk.answer($0) }
        desk.put(one, try png(40, 20))
        pictures.show([one])
        await until { pictures[one] != nil }
        desk.put(one, try png(60, 30))
        pictures.show([])
        pictures.show([one])
        #expect(pictures[one]?.size.width == 40)
        await until { pictures[one]?.size.width == 60 }
        #expect(pictures[one]?.size.width == 60, "another session, another image under the number")

        desk.put(one, nil)
        pictures.show([])
        pictures.show([one])
        await until { desk.asked == 3 }
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(pictures[one]?.size.width == 60, "not found is no reason to take it away")
    }

    @Test func manyImagesOffScreenAreForgotten() async throws {
        let desk = Desk(), pictures = Pictures { try desk.answer($0) }
        let labels = (1...30).map { ImageLabel(number: $0) }, path = try png(4, 4)
        for l in labels { desk.put(l, path) }
        pictures.show(labels)
        await until { labels.allSatisfy { pictures[$0] != nil } }
        pictures.show([labels[0]])
        #expect(pictures[labels[0]] != nil)
        #expect(pictures[labels[1]] == nil)
    }

    @Test func aBigImageIsKeptNoLargerThanAStripNeeds() throws {
        let p = try #require(PromptImage.read(try png(3000, 2000), rows: 240))
        #expect(p.size == CGSize(width: 3000, height: 2000))
        #expect(p.image.height == 240)
        #expect(try #require(PromptImage.read(try png(100, 50), rows: 240)).image.height == 50)
    }
}
