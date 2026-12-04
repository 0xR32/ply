import Foundation
import ImageIO
import Testing
@testable import PlyKit

@Suite struct DropsTests {
    private static func withTempDir<T>(_ body: (URL) throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plydrops-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        return try body(dir)
    }

    private static func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private static func inode(_ url: URL) throws -> NSNumber? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
    }

    private static func sampleImage(_ uti: String) -> Data {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, uti as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private static func stagedFile(in root: URL, name: String = "Screenshot 1.png", contents: String = "shot") throws -> URL {
        let folder = root.appendingPathComponent("T/TemporaryItems/NSIRD_screencaptureui_x")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try Data(contents.utf8).write(to: file)
        return file
    }

    @Test func droppedPathsAreEscapedAsTerminalsTypeThem() {
        let paths = [
            URL(fileURLWithPath: "/Users/example/My Shot (1).png"),
            URL(fileURLWithPath: "/tmp/a&b.jpg"),
        ]
        #expect(Drops.typed(paths: paths) == #"/Users/example/My\ Shot\ \(1\).png /tmp/a\&b.jpg"#)
    }

    @Test func everyMetacharacterIsEscapedAndNothingElseIs() {
        let meta = "\\ ()[]{}<>\"'`!#$&;|*?\t"
        let typed = Drops.typed(paths: [URL(fileURLWithPath: "/x/\(meta)é-_.,:@%+=~^")])
        let expected = "/x/" + meta.map { "\\\($0)" }.joined() + "é-_.,:@%+=~^"
        #expect(typed == expected)
    }

    @Test func pathsAreJoinedByOneSpaceWithNoneAfter() {
        let paths = [URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b"), URL(fileURLWithPath: "/c d")]
        #expect(Drops.typed(paths: paths) == #"/a /b /c\ d"#)
        #expect(Drops.typed(paths: []) == "")
    }

    @Test func aMetacharacterBeforeACombiningMarkIsStillEscaped() {
        #expect(Drops.typed(paths: [URL(fileURLWithPath: "/x/(\u{301}")]) == "/x/\\(\u{301}")
    }

    @Test func theDirectoryIsUnderPlyHomeWhenSetElseTheTemporaryDirectory() {
        #expect(Drops.directory(environment: ["PLY_HOME": "/Users/example/home"]).path == "/Users/example/home/ply-drops")
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("ply-drops")
        #expect(Drops.directory(environment: [:]) == temporary)
        #expect(Drops.directory(environment: ["PLY_HOME": ""]) == temporary)
    }

    @Test func aPathOutsideTemporaryItemsIsKeptAsIs() throws {
        try Self.withTempDir { root in
            let file = root.appendingPathComponent("Shot.png")
            try Data("shot".utf8).write(to: file)
            let drops = root.appendingPathComponent("drops")
            #expect(Drops.keepDropped(path: file, paneId: 1, in: drops) == file)
            #expect(Self.names(drops).isEmpty)
        }
    }

    @Test func aStagedPathThatDoesNotExistIsKeptAsIs() throws {
        try Self.withTempDir { root in
            let gone = root.appendingPathComponent("T/TemporaryItems/NSIRD_screencaptureui_x/Gone.png")
            let drops = root.appendingPathComponent("drops")
            #expect(Drops.keepDropped(path: gone, paneId: 1, in: drops) == gone)
            #expect(Self.names(drops).isEmpty)
        }
    }

    @Test func aStagedDropIsHardLinkedUnderItsOwnNameIntoAFreshPaneFolder() throws {
        try Self.withTempDir { root in
            let source = try Self.stagedFile(in: root)
            let drops = root.appendingPathComponent("drops")
            let kept = Drops.keepDropped(path: source, paneId: 7, in: drops)

            #expect(kept != source)
            #expect(kept.lastPathComponent == "Screenshot 1.png")
            #expect(kept.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == drops.standardizedFileURL)
            let parts = kept.deletingLastPathComponent().lastPathComponent.split(separator: "-")
            #expect(parts.count == 5)
            #expect(parts.prefix(2) == ["pane", "7"])
            #expect(UInt64(parts[2]) != nil)
            #expect(parts[3] == "\(getpid())")
            #expect(parts[4] == "0")
            #expect(try Self.inode(kept) == Self.inode(source))
            try FileManager.default.removeItem(at: source)
            #expect(try String(contentsOf: kept, encoding: .utf8) == "shot")
        }
    }

    @Test func eachKeptDropGetsItsOwnFolder() throws {
        try Self.withTempDir { root in
            let source = try Self.stagedFile(in: root)
            let drops = root.appendingPathComponent("drops")
            let first = Drops.keepDropped(path: source, paneId: 2, in: drops)
            let second = Drops.keepDropped(path: source, paneId: 2, in: drops)
            #expect(first.deletingLastPathComponent() != second.deletingLastPathComponent())
            #expect(Self.names(drops).count == 2)
        }
    }

    @Test func aPastedPngIsSavedAsIsAndNotConverted() throws {
        try Self.withTempDir { root in
            let drops = root.appendingPathComponent("drops")
            let png = Self.sampleImage("public.png")
            let saved = try #require(Drops.savePastedImage(data: png, uti: "public.png", paneId: 5, in: drops))
            #expect(saved.lastPathComponent == "pasted.png")
            #expect(saved.deletingLastPathComponent().lastPathComponent.hasPrefix("pane-5-"))
            #expect(try Data(contentsOf: saved) == png)
            #expect(Self.names(saved.deletingLastPathComponent()) == ["pasted.png"])
        }
    }

    @Test func aPastedJpegKeepsItsFormat() throws {
        try Self.withTempDir { root in
            let drops = root.appendingPathComponent("drops")
            let jpeg = Self.sampleImage("public.jpeg")
            let saved = try #require(Drops.savePastedImage(data: jpeg, uti: "public.jpeg", paneId: 5, in: drops))
            #expect(saved.lastPathComponent == "pasted.jpg")
            #expect(try Data(contentsOf: saved) == jpeg)
        }
    }

    @Test(arguments: ["public.tiff", "com.microsoft.bmp"])
    func aPastedImageTheCLIsCannotReadBecomesPng(uti: String) throws {
        try Self.withTempDir { root in
            let drops = root.appendingPathComponent("drops")
            let saved = try #require(Drops.savePastedImage(data: Self.sampleImage(uti), uti: uti, paneId: 5, in: drops))
            #expect(saved.lastPathComponent == "pasted.png")
            #expect(try Data(contentsOf: saved).prefix(8) == Self.pngSignature)
            #expect(Self.names(saved.deletingLastPathComponent()).count == 2)
        }
    }

    @Test func aFormatSipsCannotConvertFallsBackToTheRawFile() throws {
        try Self.withTempDir { root in
            let drops = root.appendingPathComponent("drops")
            let junk = Data("not an image".utf8)
            let saved = try #require(Drops.savePastedImage(data: junk, uti: "public.tiff", paneId: 5, in: drops))
            #expect(saved.lastPathComponent == "pasted.tiff")
            #expect(try Data(contentsOf: saved) == junk)
        }
    }

    @Test func anImageThatCannotBeSavedYieldsNil() throws {
        try Self.withTempDir { root in
            let blocker = root.appendingPathComponent("blocker")
            try Data().write(to: blocker)
            #expect(Drops.savePastedImage(data: Data([1]), uti: "public.png", paneId: 5, in: blocker.appendingPathComponent("drops")) == nil)
        }
    }

    @Test func releaseDeletesOnlyThePanesCopiesMadeBefore() throws {
        try Self.withTempDir { drops in
            let folders = [
                "pane-3-100-1-0", "pane-3-200-1-0", "pane-3-300-1-0",
                "pane-33-100-1-0", "pane-4-100-1-0", "pane-3-abc-1-0", "pane-3--1-0", "notes",
            ]
            for name in folders {
                let folder = drops.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: folder.appendingPathComponent("pasted.png"))
            }
            Drops.release(paneId: 3, before: 300, in: drops)
            #expect(Self.names(drops) == folders.filter { $0 != "pane-3-100-1-0" && $0 != "pane-3-200-1-0" }.sorted())
        }
    }

    @Test func releasingWithMaxDeletesAllOfThePanesCopies() throws {
        try Self.withTempDir { drops in
            let folders = ["pane-3-100-1-0", "pane-3-18446744073709551614-1-0", "pane-4-100-1-0"]
            for name in folders {
                try FileManager.default.createDirectory(at: drops.appendingPathComponent(name), withIntermediateDirectories: true)
            }
            Drops.release(paneId: 3, before: .max, in: drops)
            #expect(Self.names(drops) == ["pane-4-100-1-0"])
        }
    }

    @Test func releaseWithoutADropsFolderDoesNothing() throws {
        try Self.withTempDir { root in
            Drops.release(paneId: 3, before: .max, in: root.appendingPathComponent("missing"))
            #expect(Self.names(root).isEmpty)
        }
    }

    @Test func stampIsTheCurrentTimeInMilliseconds() {
        let before = UInt64(Date().timeIntervalSince1970 * 1000)
        let stamp = Drops.stamp()
        let after = UInt64(Date().timeIntervalSince1970 * 1000)
        #expect(before <= stamp && stamp <= after)
    }
}
