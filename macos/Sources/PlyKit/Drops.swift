import Foundation

/// Dropped files and a pasted image reach the CLI as typed paths, escaped as terminals type them; the app reads none of them.
public enum Drops {

    // Ghostty's set (macOS `Shell.escape`): the CLIs recognise a dropped image path in this form, as iTerm2 and Terminal.app send it.
    private static let shellMeta: Set<Unicode.Scalar> = [
        "\\", " ", "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`", "!", "#", "$", "&", ";",
        "|", "*", "?", "\t",
    ]

    // AppKit's item-replacement staging (the ⌘⇧4 thumbnail's `NSIRD_screencaptureui_*`), which the source deletes when the drag ends.
    private static let staged = "/TemporaryItems/"

    private static let imageExtensions: [String: String] = [
        "public.png": "png",
        "public.jpeg": "jpg",
        "com.compuserve.gif": "gif",
        "org.webmproject.webp": "webp",
        "public.tiff": "tiff",
        "com.microsoft.bmp": "bmp",
        "public.svg-image": "svg",
    ]

    private static let readableExtensions: Set<String> = ["png", "jpg", "gif", "webp"]

    private static func nowMs() -> UInt64 {
        UInt64(max(0, Date().timeIntervalSince1970 * 1000))
    }

    private static func escaped(_ path: String) -> String {
        var out = String.UnicodeScalarView()
        for c in path.unicodeScalars {
            if shellMeta.contains(c) { out.append("\\") }
            out.append(c)
        }
        return String(out)
    }

    /// The text a terminal types for dropped files: each path escaped, joined by one space, none after.
    public static func typed(paths: [URL]) -> String {
        paths.map { escaped($0.path) }.joined(separator: " ")
    }

    /// `$PLY_HOME/ply-drops` when set and not empty, else `ply-drops` in the temporary directory, which macOS clears of old files.
    public static func directory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base = environment["PLY_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ply-drops")
    }

    /// A new `pane-<id>-<ms>-<pid>-<n>` folder under `dir` for pane `paneId`'s copies; throws when it cannot be created.
    private static func freshFolder(paneId: UInt64, in dir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ms = nowMs()
        for n in 0..<100 {
            let folder = dir.appendingPathComponent("pane-\(paneId)-\(ms)-\(getpid())-\(n)")
            if mkdir(folder.path, 0o777) == 0 { return folder }
            let code = errno
            if code != EEXIST {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
        throw POSIXError(.EEXIST)
    }

    /// A staged `TemporaryItems` drop is linked (else copied) into the pane's folder before its source deletes it; synchronous.
    public static func keepDropped(path: URL, paneId: UInt64, in dir: URL = directory()) -> URL {
        let fm = FileManager.default
        guard path.path.contains(staged), fm.fileExists(atPath: path.path) else { return path }
        let kept: URL
        do {
            kept = try freshFolder(paneId: paneId, in: dir).appendingPathComponent(path.lastPathComponent)
        } catch {
            Log.warn("pane \(paneId): a staged drop could not be kept; typing its own path: \(error.localizedDescription)")
            return path
        }
        do {
            try fm.linkItem(at: path, to: kept)
        } catch {
            do {
                try fm.copyItem(at: path, to: kept)
            } catch {
                Log.warn("pane \(paneId): a staged drop could not be kept; typing its own path: \(error.localizedDescription)")
                return path
            }
        }
        Log.info("pane \(paneId): kept a dropped file its source deletes when the drag ends: \(path.path) -> \(kept.path)")
        return kept
    }

    /// The pasted image (its bytes and pasteboard type identifier) as a file in the pane's folder, turned into PNG with `sips` when the CLIs cannot read its format.
    public static func savePastedImage(data: Data, uti: String, paneId: UInt64, in dir: URL = directory()) -> URL? {
        let folder: URL
        do {
            folder = try freshFolder(paneId: paneId, in: dir)
        } catch {
            Log.warn("pane \(paneId): a pasted image could not be saved: \(error.localizedDescription)")
            return nil
        }
        let ext = imageExtensions[uti] ?? "img"
        let raw = folder.appendingPathComponent("pasted.\(ext)")
        do {
            try data.write(to: raw)
        } catch {
            Log.warn("pane \(paneId): a pasted image could not be saved: \(error.localizedDescription)")
            return nil
        }
        if readableExtensions.contains(ext) { return raw }
        let png = folder.appendingPathComponent("pasted.png")
        let sips = Process()
        sips.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
        sips.arguments = ["-s", "format", "png", raw.path, "--out", png.path]
        sips.standardOutput = FileHandle.nullDevice
        sips.standardError = FileHandle.nullDevice
        do {
            try sips.run()
            sips.waitUntilExit()
            if sips.terminationReason == .exit, sips.terminationStatus == 0 { return png }
            Log.warn("pane \(paneId): sips could not turn a pasted image into PNG: status \(sips.terminationStatus)")
        } catch {
            Log.warn("pane \(paneId): sips could not be run for a pasted image: \(error.localizedDescription)")
        }
        return raw
    }

    /// Deletes pane `paneId`'s copies made before `before` (ms since the epoch; `UInt64.max` for all of them).
    public static func release(paneId: UInt64, before: UInt64, in dir: URL = directory()) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let prefix = "pane-\(paneId)-"
        for name in names where name.hasPrefix(prefix) {
            guard let made = UInt64(name.dropFirst(prefix.count).prefix(while: { $0 != "-" })), made < before else { continue }
            do {
                try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            } catch {
                Log.warn("pane \(paneId): a kept drop could not be deleted: \(error.localizedDescription)")
            }
        }
    }

    /// The time a pane's turn starts, for `release(paneId:before:)`.
    public static func stamp() -> UInt64 {
        nowMs()
    }
}
