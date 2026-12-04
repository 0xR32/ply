import Foundation
import Testing
@testable import PlyKit

private let fixtureHome = "/Users/example"

private final class TempHome {
    let path: String

    init() throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("ply-dirs-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    func at(_ relative: String) -> String { path + "/" + relative }

    func folders(_ relatives: String...) throws {
        for r in relatives {
            try FileManager.default.createDirectory(atPath: at(r), withIntermediateDirectories: true)
        }
    }

    func file(_ relative: String) throws {
        try Data().write(to: URL(fileURLWithPath: at(relative)))
    }

    func symlink(_ relative: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: at(relative), withDestinationPath: target)
    }
}

private func paths(_ rows: [Directories.Suggestion]) -> [String] { rows.map(\.path) }

private func suggest(
    _ query: String,
    start: String = fixtureHome,
    recents: [(String, UInt64)] = [],
    repos: [String] = [],
    home: String = fixtureHome
) -> [Directories.Suggestion] {
    Directories.suggest(query, start: start, recents: recents, repos: repos, home: home)
}

@Suite struct HomeAndPaths {
    @Test func homeIsTheHomeEnvironmentVariable() {
        #expect(Directories.home() == (getenv("HOME").map { String(cString: $0) } ?? ""))
    }

    @Test func tildeWritesTheHomeDirectoryAsATilde() {
        #expect(Directories.tilde("/Users/example", home: fixtureHome) == "~")
        #expect(Directories.tilde("/Users/example/work/api", home: fixtureHome) == "~/work/api")
        #expect(Directories.tilde("/Users/example/", home: fixtureHome) == "~/")
    }

    @Test func tildeLeavesOtherPathsAlone() {
        #expect(Directories.tilde("/Users/example2", home: fixtureHome) == "/Users/example2")
        #expect(Directories.tilde("/opt/work", home: fixtureHome) == "/opt/work")
        #expect(Directories.tilde("~/work", home: fixtureHome) == "~/work")
    }

    @Test func expandTurnsATildeIntoTheHomeDirectory() {
        #expect(Directories.expand("~", home: fixtureHome) == "/Users/example")
        #expect(Directories.expand("~/work/api", home: fixtureHome) == "/Users/example/work/api")
        #expect(Directories.expand("~/", home: fixtureHome) == "/Users/example/")
    }

    @Test func expandLeavesEverythingElseAsTyped() {
        #expect(Directories.expand("/opt/work", home: fixtureHome) == "/opt/work")
        #expect(Directories.expand("~work", home: fixtureHome) == "~work")
        #expect(Directories.expand("./work", home: fixtureHome) == "./work")
        #expect(Directories.expand("", home: fixtureHome) == "")
    }

    @Test func expandThenTildeRoundTrips() {
        for path in ["~", "~/work", "~/a/b/c"] {
            #expect(Directories.tilde(Directories.expand(path, home: fixtureHome), home: fixtureHome) == path)
        }
    }

    @Test(arguments: [
        ("/a/b", "/a", "b"),
        ("/a/b/", "/a", "b"),
        ("/a//b", "/a", "b"),
        ("/a/./b", "/a", "b"),
        ("/a/.", "/", "a"),
        ("/a", "/", "a"),
        ("a", "", "a"),
        ("./a", ".", "a"),
        ("../a", "..", "a"),
    ])
    func parentAndNameFollowRustPath(path: String, parent: String, name: String) {
        let result = Directories.parentAndName(of: path)
        #expect(result?.parent == parent)
        #expect(result?.name == name)
    }

    @Test func aTrailingDotDotHasNoName() {
        let result = Directories.parentAndName(of: "/a/..")
        #expect(result?.parent == "/a")
        #expect(result?.name == nil)
    }

    @Test(arguments: ["/", ""])
    func rootAndEmptyPathsHaveNoParent(path: String) {
        #expect(Directories.parentAndName(of: path) == nil)
    }

    @Test func aCurrentDirectoryHasAnEmptyParentAndNoName() {
        let result = Directories.parentAndName(of: ".")
        #expect(result?.parent == "")
        #expect(result?.name == nil)
    }
}

@Suite struct Matching {
    @Test(arguments: [
        ("api", "api", 3),
        ("API", "api", 3),
        ("ap", "api", 2),
        ("pi", "api", 1),
        ("ai", "api", 0),
        ("", "api", 2),
        ("", "", 3),
        ("É", "é", 3),
    ])
    func qualityGradesAMatch(needle: String, hay: String, expected: Int) {
        #expect(Directories.quality(needle, hay) == expected)
    }

    @Test func qualityIsNilWhenTheLettersAreNotThere() {
        #expect(Directories.quality("xyz", "api") == nil)
        #expect(Directories.quality("ipa", "api") == nil)
        #expect(Directories.quality("apii", "api") == nil)
    }

    @Test(arguments: [
        ("~/work/api", "~/work/", "api"),
        ("/Users/example/x", "/Users/example/", "x"),
        ("~/work/", "", "~/work/"),
        ("api", "", "api"),
        ("/", "", "/"),
    ])
    func splitSeparatesTheParentFromTheFolderName(path: String, parent: String, name: String) {
        let row = Directories.Suggestion(path: path, kind: .repo, score: 0, recency: 0)
        #expect(row.split().parent == parent)
        #expect(row.split().name == name)
    }
}

@Suite struct Ranking {
    @Test func anExactMatchBeatsAPrefixBeatsAContiguousRunBeatsScatteredLetters() {
        let rows = suggest("api", repos: [
            "/Users/example/a-p-i",
            "/Users/example/zz-api-zz",
            "/Users/example/apix",
            "/Users/example/api",
        ])
        #expect(paths(rows) == ["~/api", "~/apix", "~/zz-api-zz", "~/a-p-i"])
    }

    @Test func matchingIsCaseInsensitive() {
        let rows = suggest("API", repos: ["/Users/example/api", "/Users/example/other"])
        #expect(paths(rows) == ["~/api"])
    }

    @Test func aMatchInTheNameBeatsAMatchInThePath() {
        let rows = suggest("api", repos: ["/Users/example/api/docs", "/Users/example/a-p-i"])
        #expect(paths(rows) == ["~/a-p-i", "~/api/docs"])
    }

    @Test func aPathOnlyMatchStillListsTheFolder() {
        let rows = suggest("work/docs", repos: ["/Users/example/work/docs/api", "/Users/example/other"])
        #expect(paths(rows) == ["~/work/docs/api"])
    }

    @Test func theLastSegmentOfTheQueryMatchesTheName() {
        let rows = suggest("work/api/", repos: ["/Users/example/api"])
        #expect(paths(rows) == ["~/api"])
    }

    @Test func aRecentFolderCountsOneStepMore() {
        let rows = suggest(
            "foo",
            recents: [("/Users/example/a-foo", 1)],
            repos: ["/Users/example/foobar", "/Users/example/foo"]
        )
        #expect(paths(rows) == ["~/foo", "~/a-foo", "~/foobar"])
        #expect(rows.map(\.kind) == [.repo, .recent, .repo])
    }

    @Test func tiesGoToRecentsThenReposThenCompletions() throws {
        let home = try TempHome()
        try home.folders("pc")
        let rows = suggest(
            "~/p",
            start: home.path,
            recents: [(home.at("x/ap"), 1)],
            repos: [home.at("y/pb")],
            home: home.path
        )
        #expect(paths(rows) == ["~/x/ap", "~/y/pb", "~/pc"])
        #expect(rows.map(\.kind) == [.recent, .repo, .completion])
    }

    @Test func tiesGoByRecencyThenTheShorterPathThenThePath() {
        let rows = suggest("foo", recents: [
            ("/Users/example/aa/foo", 5),
            ("/Users/example/b/foo", 5),
            ("/Users/example/a/foo", 5),
            ("/Users/example/zzz/foo", 9),
            ("/Users/example/c/foo", 1),
        ])
        #expect(paths(rows) == ["~/zzz/foo", "~/a/foo", "~/b/foo", "~/aa/foo", "~/c/foo"])
    }

    @Test func aFolderListedTwiceShowsOnceAsTheBetterRow() {
        let rows = suggest(
            "foo",
            recents: [("/Users/example/foo", 3)],
            repos: ["/Users/example/foo"]
        )
        #expect(paths(rows) == ["~/foo"])
        #expect(rows.map(\.kind) == [.recent])
    }

    @Test func atMostEightRowsComeBack() {
        let repos = (1...12).map { "/Users/example/proj\($0)" }
        let rows = suggest("proj", repos: repos)
        #expect(paths(rows) == (1...8).map { "~/proj\($0)" })
    }

    @Test func anEmptyQueryListsTheRecentsInTheOrderGiven() {
        let recents: [(String, UInt64)] = (1...10).map { ("/Users/example/r\($0)", UInt64($0)) }
        let rows = suggest("", recents: recents, repos: ["/Users/example/repo"])
        #expect(paths(rows) == (1...8).map { "~/r\($0)" })
        #expect(rows.allSatisfy { $0.kind == .recent })
        #expect(rows.map(\.recency) == (1...8).map { UInt64($0) })
    }

    @Test func aQueryOfOnlySpacesCountsAsEmpty() {
        let rows = suggest("  \t ", recents: [("/Users/example/r", 1)], repos: ["/Users/example/repo"])
        #expect(paths(rows) == ["~/r"])
    }

    @Test func theQueryIsTrimmed() {
        let rows = suggest("  api  ", repos: ["/Users/example/api"])
        #expect(paths(rows) == ["~/api"])
    }

    @Test func recentsThatDoNotMatchAreLeftOut() {
        let rows = suggest("api", recents: [("/Users/example/other", 9)], repos: [])
        #expect(rows.isEmpty)
    }

    @Test func aQueryThatDoesNotStartWithASlashTildeOrDotDoesNotCompleteFromDisk() throws {
        let home = try TempHome()
        try home.folders("alpha")
        #expect(suggest("al", start: home.path, home: home.path).isEmpty)
    }
}

@Suite struct Completion {
    @Test func aTrailingSlashListsTheSubFoldersWithoutHiddenOnesOrFiles() throws {
        let home = try TempHome()
        try home.folders("alpha", "beta", ".cfg")
        try home.file("gamma.txt")
        try home.symlink("link", to: home.at("alpha"))
        let rows = suggest("~/", start: home.path, home: home.path)
        #expect(paths(rows) == ["~/beta", "~/link", "~/alpha"])
        #expect(rows.allSatisfy { $0.kind == .completion })
    }

    @Test func theSegmentAfterTheLastSlashFilters() throws {
        let home = try TempHome()
        try home.folders("alpha", "beta", "link")
        #expect(paths(suggest("~/al", start: home.path, home: home.path)) == ["~/alpha"])
        #expect(paths(suggest("~/AL", start: home.path, home: home.path)) == ["~/alpha"])
        #expect(paths(suggest(home.at("al"), start: home.path, home: home.path)) == ["~/alpha"])
    }

    @Test func hiddenFoldersShowOnceTheSegmentStartsWithADot() throws {
        let home = try TempHome()
        try home.folders("alpha", ".cfg")
        try home.file(".env")
        #expect(paths(suggest("~/.", start: home.path, home: home.path)) == ["~/.cfg"])
        #expect(paths(suggest("~/", start: home.path, home: home.path)) == ["~/alpha"])
    }

    @Test func aPathInsideAFolderListsThatFoldersChildren() throws {
        let home = try TempHome()
        try home.folders("alpha/src", "alpha/docs")
        #expect(paths(suggest("~/alpha/", start: home.path, home: home.path)) == ["~/alpha/src", "~/alpha/docs"])
    }

    @Test func aRelativePathStartsFromTheFolderTheFormOpenedIn() throws {
        let home = try TempHome()
        try home.folders("alpha/src", "alpha/docs", "beta")
        let start = home.at("alpha")
        #expect(paths(suggest("./s", start: start, home: home.path)) == ["~/alpha/./src", "~/alpha/./docs"])
        #expect(paths(suggest("../b", start: start, home: home.path)) == ["~/alpha/../beta"])
        #expect(paths(suggest(".", start: start, home: home.path)).isEmpty)
    }

    @Test func aFolderThatDoesNotExistCompletesNothing() throws {
        let home = try TempHome()
        try home.folders("alpha/src")
        #expect(suggest("~/alpha/nope/s", start: home.path, home: home.path).isEmpty)
        #expect(suggest("~/nope/", start: home.path, home: home.path).isEmpty)
    }

    @Test func aFileInThePathCompletesNothing() throws {
        let home = try TempHome()
        try home.file("note.txt")
        #expect(suggest("~/note.txt/", start: home.path, home: home.path).isEmpty)
    }

    @Test func aCompletionThatIsAlsoARecentShowsOnceAsTheRecent() throws {
        let home = try TempHome()
        try home.folders("alpha")
        let rows = suggest("~/al", start: home.path, recents: [(home.at("alpha"), 5)], home: home.path)
        #expect(paths(rows) == ["~/alpha"])
        #expect(rows.map(\.kind) == [.recent])
    }

    @Test func aBareTildeCompletesTheHomeFolderItself() throws {
        let base = try TempHome()
        try base.folders("h")
        #expect(paths(suggest("~", start: base.path, home: base.at("h"))).first == "~")
    }

    @Test func aBareTildeWithAHomeWithoutASlashListsThatFolderRelativeToStart() throws {
        let base = try TempHome()
        try base.folders("h/one", "h/two")
        let rows = suggest("~", start: base.path, home: "h")
        #expect(paths(rows) == [base.at("h/one"), base.at("h/two")])
    }

    @Test func atMostAThousandNamesAreRead() throws {
        let home = try TempHome()
        for i in 0..<1_010 {
            try home.folders(String(format: "d%04d", i))
        }
        let rows = suggest("~/d", start: home.path, home: home.path)
        #expect(rows.count == 8)
        #expect(paths(rows) == (0..<8).map { String(format: "~/d%04d", $0) })
        #expect(paths(suggest("~/d0999", start: home.path, home: home.path)) == ["~/d0999"])
        #expect(suggest("~/d1009", start: home.path, home: home.path).isEmpty)
    }
}

@Suite struct RepositoryScan {
    @Test func findsRepositoriesDownToDepthFourAndSortsThem() throws {
        let home = try TempHome()
        try home.folders("a/.git", "b/c/d/e/.git", "p/q/r/s/t/.git", "x/y/z/w/v/.git", "k/.git")
        #expect(Directories.scanRepos(home: home.path) == [
            home.at("a"), home.at("b/c/d/e"), home.at("k"),
        ])
    }

    @Test func aGitFileCountsAsARepository() throws {
        let home = try TempHome()
        try home.folders("wt")
        try home.file("wt/.git")
        #expect(Directories.scanRepos(home: home.path) == [home.at("wt")])
    }

    @Test func doesNotLookInsideARepository() throws {
        let home = try TempHome()
        try home.folders("a/.git", "a/inner/.git")
        #expect(Directories.scanRepos(home: home.path) == [home.at("a")])
    }

    @Test func skipsHiddenFoldersNodeModulesAndTarget() throws {
        let home = try TempHome()
        try home.folders(".hidden/h/.git", "w/node_modules/n/.git", "w/target/t/.git", "w/ok/.git")
        #expect(Directories.scanRepos(home: home.path) == [home.at("w/ok")])
    }

    @Test func skipsOnlyTheHomeLibrary() throws {
        let home = try TempHome()
        try home.folders("Library/l/.git", "x/Library/m/.git")
        #expect(Directories.scanRepos(home: home.path) == [home.at("x/Library/m")])
    }

    @Test func doesNotFollowSymlinks() throws {
        let home = try TempHome()
        try home.folders("real/.git", "parent/inner")
        try home.symlink("lnk", to: home.at("real"))
        try home.symlink("parent/via", to: home.at("real"))
        #expect(Directories.scanRepos(home: home.path) == [home.at("real")])
    }

    @Test func aMissingOrEmptyHomeFindsNothing() throws {
        let home = try TempHome()
        #expect(Directories.scanRepos(home: home.at("missing")).isEmpty)
        #expect(Directories.scanRepos(home: "").isEmpty)
        #expect(Directories.scanRepos(home: home.path).isEmpty)
    }

    @Test func stopsAfterFiveThousandDirectories() throws {
        let home = try TempHome()
        for i in 0..<5_010 {
            try home.folders(String(format: "d%04d/r/.git", i))
        }
        let found = Directories.scanRepos(home: home.path)
        #expect(found.count > 0)
        #expect(found.count <= 4_999)
    }
}
