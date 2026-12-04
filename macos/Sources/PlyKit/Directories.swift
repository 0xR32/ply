import Foundation

private let slash = UInt8(ascii: "/")
private let dot = UInt8(ascii: ".")
private let tildeByte = UInt8(ascii: "~")

private func text<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
    String(decoding: bytes, as: UTF8.self)
}

private func bytesEqual(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
private func bytesPrecede(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }
private func hasPrefix(_ s: String, _ prefix: String) -> Bool { s.utf8.starts(with: prefix.utf8) }
private func dropPrefix(_ s: String, _ prefix: String) -> String? {
    hasPrefix(s, prefix) ? text(s.utf8.dropFirst(prefix.utf8.count)) : nil
}

private func join(_ base: String, _ child: String) -> String {
    if child.utf8.first == slash { return child }
    if let last = base.utf8.last, last != slash { return base + "/" + child }
    return base + child
}

private func isDirectory(_ path: String) -> Bool {
    var st = stat()
    return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
}

private func exists(_ path: String) -> Bool {
    var st = stat()
    return stat(path, &st) == 0
}

private struct Entry {
    let name: String
    let isRealDirectory: Bool
}

private func listDirectory(_ path: String) -> [Entry]? {
    guard let dir = opendir(path) else { return nil }
    defer { closedir(dir) }
    var entries: [Entry] = []
    while let entry = readdir(dir) {
        let name = withUnsafePointer(to: &entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
        }
        if name == "." || name == ".." { continue }
        let type = Int32(entry.pointee.d_type)
        var isDir = type == DT_DIR
        if type == DT_UNKNOWN {
            var st = stat()
            isDir = lstat(join(path, name), &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        }
        entries.append(Entry(name: name, isRealDirectory: isDir))
    }
    return entries
}

private func basename(_ path: String) -> String {
    var bytes = Array(path.utf8)
    while bytes.last == slash { bytes.removeLast() }
    guard let i = bytes.lastIndex(of: slash) else { return text(bytes) }
    return text(bytes[(i + 1)...])
}

private func trimmed(_ s: String) -> String {
    let scalars = Array(s.unicodeScalars)
    guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
          let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })
    else { return "" }
    var view = String.UnicodeScalarView()
    view.append(contentsOf: scalars[first...last])
    return String(view)
}

private func contains(_ hay: [Unicode.Scalar], _ needle: [Unicode.Scalar]) -> Bool {
    if needle.isEmpty { return true }
    if needle.count > hay.count { return false }
    for i in 0...(hay.count - needle.count) where hay[i] == needle[0] {
        if hay[i..<(i + needle.count)].elementsEqual(needle) { return true }
    }
    return false
}

/// The new-pane form's folder sources: recent folders, the bounded `$HOME` repository scan, path completion and their ranking.
public enum Directories {
    public static func home() -> String {
        getenv("HOME").map { String(cString: $0) } ?? ""
    }

    /// `path` with the home directory written as `~`.
    public static func tilde(_ path: String, home: String = Directories.home()) -> String {
        if bytesEqual(path, home) { return "~" }
        if let rest = dropPrefix(path, home + "/") { return "~/" + rest }
        return path
    }

    /// `~` and `~/…` expanded; anything else as typed.
    public static func expand(_ path: String, home: String = Directories.home()) -> String {
        if path == "~" { return home }
        if let rest = dropPrefix(path, "~/") { return join(home, rest) }
        return path
    }

    /// Breadth-first over home to depth 4 for folders holding `.git`; hidden folders, `node_modules`, `target`, `~/Library`, symlinks and a repository's own tree are skipped; stops at 5 000 folders or 2 s.
    public static func scanRepos(home: String = Directories.home()) -> [String] {
        let library = join(home, "Library")
        let started = ContinuousClock.now
        var found: [String] = []
        var listed = 0
        var queue = [(path: home, depth: 0)]
        var next = 0
        while next < queue.count {
            let (dir, depth) = queue[next]
            next += 1
            if listed >= 5_000 || started.duration(to: .now) > .milliseconds(2_000) { break }
            listed += 1
            guard let entries = listDirectory(dir) else { continue }
            var children: [String] = []
            for entry in entries where entry.isRealDirectory {
                if entry.name.utf8.first == dot || entry.name == "node_modules" || entry.name == "target" { continue }
                let path = join(dir, entry.name)
                if bytesEqual(path, library) { continue }
                children.append(path)
            }
            for path in children {
                if exists(join(path, ".git")) {
                    found.append(path)
                } else if depth + 1 < 4 {
                    queue.append((path, depth + 1))
                }
            }
        }
        found.sort(by: bytesPrecede)
        return found
    }

    public enum Kind: Int, Comparable, Sendable {
        case recent, repo, completion

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Suggestion: Equatable, Sendable {
        public let path: String
        public let kind: Kind
        let score: Int
        let recency: UInt64

        /// The parent shown dim and the folder name shown bright.
        public func split() -> (parent: String, name: String) {
            let bytes = Array(path.utf8)
            guard let i = bytes.lastIndex(of: slash), i + 1 < bytes.count else { return ("", path) }
            return (text(bytes[...i]), text(bytes[(i + 1)...]))
        }
    }

    /// 3 equal, 2 prefix, 1 substring, 0 subsequence, `nil` no match; case-insensitive.
    static func quality(_ needle: String, _ hay: String) -> Int? {
        let n = Array(needle.lowercased().unicodeScalars)
        let h = Array(hay.lowercased().unicodeScalars)
        if n == h { return 3 }
        if h.starts(with: n) { return 2 }
        if contains(h, n) { return 1 }
        var rest = h.makeIterator()
        for c in n {
            var found = false
            while let x = rest.next() {
                if x == c { found = true; break }
            }
            if !found { return nil }
        }
        return 0
    }

    /// Rust's `Path::parent` and `Path::file_name`: they drop empty and `.` components and keep the rest of the string as typed.
    static func parentAndName(of full: String) -> (parent: String, name: String?)? {
        enum Component: Equatable {
            case root, curDir, parentDir
            case normal([UInt8])
        }
        enum State { case body, startDir, done }

        var path = Array(full.utf8)
        let hasRoot = path.first == slash
        func includesCurDir() -> Bool {
            guard !hasRoot, path.first == dot else { return false }
            return path.count == 1 || path[1] == slash
        }
        func lenBeforeBody() -> Int { (hasRoot ? 1 : 0) + (includesCurDir() ? 1 : 0) }
        func parseBack() -> (size: Int, component: Component?) {
            let tail = path[lenBeforeBody()...]
            let piece: ArraySlice<UInt8>
            let separator: Int
            if let i = tail.lastIndex(of: slash) {
                piece = path[(i + 1)...]
                separator = 1
            } else {
                piece = tail
                separator = 0
            }
            let component: Component?
            if piece.isEmpty || piece.elementsEqual([dot]) {
                component = nil
            } else if piece.elementsEqual([dot, dot]) {
                component = .parentDir
            } else {
                component = .normal(Array(piece))
            }
            return (piece.count + separator, component)
        }

        var state = State.body
        var found: Component?
        while found == nil {
            switch state {
            case .body:
                if path.count > lenBeforeBody() {
                    let (size, component) = parseBack()
                    path.removeLast(size)
                    found = component
                } else {
                    state = .startDir
                }
            case .startDir:
                state = .done
                if hasRoot {
                    path.removeLast()
                    found = .root
                } else if includesCurDir() {
                    path.removeLast()
                    found = .curDir
                }
            case .done:
                return nil
            }
        }
        guard let component = found else { return nil }
        var name: String?
        switch component {
        case .root: return nil
        case .normal(let bytes): name = text(bytes)
        case .curDir, .parentDir: break
        }
        if state == .body {
            while path.count > lenBeforeBody() {
                let (size, component) = parseBack()
                if component != nil { break }
                path.removeLast(size)
            }
        }
        return (text(path), name)
    }

    /// Sub-folders of the deepest existing ancestor of the folder before the query's last `/`, matched on the segment after it.
    private static func completions(_ query: String, start: String, home: String) -> [Suggestion] {
        let expanded = expand(query, home: home)
        let bytes = Array(expanded.utf8)
        let dir: String
        var segment: String
        if let i = bytes.lastIndex(of: slash) {
            dir = text(bytes[...i])
            segment = text(bytes[(i + 1)...])
        } else if query == "~" {
            dir = home + "/"
            segment = ""
        } else {
            dir = ""
            segment = expanded
        }
        var base = dir.utf8.first == slash ? dir : join(start, dir)
        while !isDirectory(base) {
            guard let (parent, name) = parentAndName(of: base) else { return [] }
            segment = (name ?? "") + "/" + segment
            base = parent
        }
        guard let entries = listDirectory(base) else { return [] }
        let showHidden = segment.utf8.first == dot
        var names = entries.map(\.name).filter { ($0.utf8.first != dot || showHidden) && isDirectory(join(base, $0)) }
        names.sort(by: bytesPrecede)
        return names.prefix(1_000).compactMap { name in
            let q = segment.isEmpty ? 0 : quality(segment, name)
            guard let q else { return nil }
            return Suggestion(path: tilde(join(base, name), home: home), kind: .completion, score: 100 + q * 10, recency: 0)
        }
    }

    /// At most eight rows for `query`: recents only when it is empty, else recents, repositories and path completion ranked by match quality on the folder name (100 + q×10) or the path (q×10), recents +10.
    public static func suggest(
        _ query: String,
        start: String,
        recents: [(String, UInt64)],
        repos: [String],
        home: String = Directories.home()
    ) -> [Suggestion] {
        let query = trimmed(query)
        if query.isEmpty {
            return recents.prefix(8).map { path, at in
                Suggestion(path: tilde(path, home: home), kind: .recent, score: 0, recency: at)
            }
        }
        let last = basename(query)
        func score(_ path: String) -> Int? {
            let shown = tilde(path, home: home)
            if let q = quality(last, basename(shown)) { return 100 + q * 10 }
            return quality(query, shown).map { $0 * 10 }
        }
        var rows: [Suggestion] = []
        for (path, at) in recents {
            if let s = score(path) {
                rows.append(Suggestion(path: tilde(path, home: home), kind: .recent, score: s + 10, recency: at))
            }
        }
        for path in repos {
            if let s = score(path) {
                rows.append(Suggestion(path: tilde(path, home: home), kind: .repo, score: s, recency: 0))
            }
        }
        if let first = query.utf8.first, first == slash || first == tildeByte || first == dot {
            rows.append(contentsOf: completions(query, start: start, home: home))
        }
        rows.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.kind != b.kind { return a.kind < b.kind }
            if a.recency != b.recency { return a.recency > b.recency }
            let (la, lb) = (a.path.utf8.count, b.path.utf8.count)
            if la != lb { return la < lb }
            return bytesPrecede(a.path, b.path)
        }
        var seen = Set<[UInt8]>()
        rows.removeAll { !seen.insert(Array($0.path.utf8)).inserted }
        return Array(rows.prefix(8))
    }
}
