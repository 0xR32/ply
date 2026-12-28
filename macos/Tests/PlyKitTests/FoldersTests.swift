import CoreGraphics
import Foundation
import Testing
@testable import PlyKit

private func pane(_ id: PaneID, _ project: String?, _ status: PaneStatus = .idle, cli: Cli = .claude, cwd: String = "/Users/example/code/x",
                  progress: PlyKit.Progress? = nil, exit: Int32? = nil) -> Pane {
    Pane(id: id, workspaceId: 1, tabId: 1, position: 0, cli: cli, cwd: cwd, title: "", status: status, progress: progress,
         project: project, exitCode: exit, createdAt: 0)
}

private func infos(_ ps: [Pane]) -> [PaneID: Pane] { Dictionary(uniqueKeysWithValues: ps.map { ($0.id, $0) }) }

/// ledger has two screens with another folder's tab between them.
private let bar: [Folder] = folders(
    tabs: [[1, 2, 3], [10, 11, 12, 13], [20], [14, 15]], homes: [nil, nil, nil, nil],
    infos: infos([pane(1, "api"), pane(2, "api"), pane(3, "api"), pane(20, "infra")] + (10...15).map { pane($0, "ledger") }))

struct FoldersTests {
    @Test func tabsOfOneFolderAreItsScreens() {
        #expect(bar.map(\.name) == ["api", "ledger", "infra"])
        #expect(bar[1].screens == [1, 3])
        #expect(bar[1].ids == [10, 11, 12, 13, 14, 15])
    }

    @Test func aFolderIsNamedByItsProjectThenItsDirectory() {
        let i = infos([pane(1, "api"), pane(2, nil, cwd: "/Users/example/notes"), pane(3, nil, cwd: "/"), pane(4, "example")])
        let f = folders(tabs: [[1], [2], [3], [9], [4]], homes: [nil, nil, nil, nil, Home(name: "Claude sign-in", path: nil)], infos: i)
        #expect(f.map(\.name) == ["/", "api", "notes", "Tab 4", "Claude sign-in"])
        #expect(folders(tabs: [], homes: [], infos: [:]).isEmpty)
    }

    @Test func aTabBelongsToItsFirstPanesFolder() {
        let f = folders(tabs: [[1, 2], [3]], homes: [], infos: infos([pane(1, "api"), pane(2, "ledger"), pane(3, "ledger")]))
        #expect(f.map(\.name) == ["api", "ledger"])
        #expect(f[0].ids == [1, 2])
    }

    @Test func aTabStaysInTheFolderItOpenedInWhenItsAgentGoesElsewhere() {
        var homes = [home(of: pane(1, "api"), on: "api-fix-worktree")]
        #expect(homes == [Home(name: "api", path: "/Users/example/code/x")])
        let moved = infos([pane(1, "docs"), pane(2, "api"), pane(3, "docs")])
        homes += [nil, nil]
        #expect(folders(tabs: [[1], [2], [3]], homes: homes, infos: moved).map(\.screens) == [[0, 1], [2]])
    }

    @Test func aPanesFolderIsUnknownUntilPlydReadTheDirectory() {
        #expect(home(of: pane(1, nil), on: "api-fix-worktree") == nil)
        #expect(home(of: pane(1, nil, cwd: "/"), on: "/") == Home(name: "/", path: "/"), "it has no name to wait for")
        #expect(home(of: pane(1, "example"), on: "Codex sign-in") == Home(name: "Codex sign-in", path: nil))
    }

    private func tabs(_ panes: [[PaneID]], zoomed: Bool = false) -> [Tab] {
        panes.enumerated().map { i, ids in Tab(id: UInt64(i + 1), name: "t\(i + 1)", position: UInt32(i), paneIds: ids, focusPaneId: ids.last, zoomed: zoomed) }
    }

    private func homes(_ folders: [String: [PaneID]]) -> [PaneID: Home] {
        Dictionary(uniqueKeysWithValues: folders.flatMap { f in f.value.map { ($0, Home(name: f.key, path: "/c/" + f.key)) } })
    }

    @Test func everyPaneMovesToAScreenOfItsOwnFolder() throws {
        let h = homes(["ply": [13], "web": [14], "api": [51, 53, 45, 40, 50, 47, 49], "example": [12], "Desktop": [48]])
        let out = try #require(regrouped(tabs([[13, 14, 51, 53], [12, 45], [40, 50], [47, 48, 49]]), homes: h, limit: 4))
        #expect(out.map(\.paneIds) == [[51, 53, 45], [12], [40, 50], [47, 49], [13], [14], [48]])
        #expect(out.map(\.id) == [1, 2, 3, 4, 0, 0, 0], "a folder without a screen gets a new one")
        #expect(out.map(\.position) == [0, 1, 2, 3, 4, 5, 6])
        #expect(out[5].name == "web")
        #expect(out.map(\.focusPaneId) == [53, nil, 50, 49, nil, nil, nil], "a pane that left takes the focus along")
        #expect(regrouped(out, homes: h, limit: 4) == nil, "and then they stay")
    }

    @Test func aScreenKeepsWhatBelongsThere() {
        #expect(regrouped(tabs([[1, 2], [3], [4]]), homes: homes(["api": [1, 2, 3], "web": [4]]), limit: 4) == nil, "two screens of a folder are not joined")
        #expect(regrouped(tabs([[1, 2, 3, 4]]), homes: homes(["ply": [1], "web": [2], "api": [3]]), limit: 4) == nil, "all wait for the last folder: 4 could make it api's screen")
        #expect(regrouped([], homes: [:], limit: 4) == nil)
    }

    @Test func aFullScreenGivesItsPlaceBeforeANewOneIsOpened() throws {
        let h = homes(["api": [1, 2, 3, 4], "web": [5, 6]])
        #expect(try #require(regrouped(tabs([[1, 2, 3, 5], [6, 4]]), homes: h, limit: 4)).map(\.paneIds) == [[1, 2, 3, 4], [6, 5]])
        let full = homes(["api": [1, 2, 3, 4, 9, 10], "web": [5, 6, 7, 8]])
        #expect(try #require(regrouped(tabs([[1, 2, 3, 4], [5, 6, 9], [7, 8, 10]]), homes: full, limit: 4)).map(\.paneIds) == [[1, 2, 3, 4], [5, 6], [7, 8], [9, 10]], "those without room share the new one")
    }

    @Test func onePaneThatWentElsewhereMovesAloneEvenTheFirst() throws {
        let h = homes(["web": [1, 5], "api": [2, 3, 4]])
        #expect(try #require(regrouped(tabs([[1, 2, 3, 4], [5]]), homes: h, limit: 4)).map(\.paneIds) == [[2, 3, 4], [5, 1]])
    }

    /// Screens: [1, 2] of api in view, [3, 4] of api and [5] of web behind it.
    private func followed(_ now: [Pane], shown: Int = 0, sent: Set<PaneID> = []) -> [PaneID: String]? {
        let known = homes(["api": [1, 2, 3, 4], "web": [5]])
        let all = [1, 2, 3, 4].map { pane($0, "api") } + [pane(5, "web")]
        return PlyKit.followed(tabs([[1, 2], [3, 4], [5]]), homes: known, infos: infos(all).merging(infos(now)) { $1 }, shown: shown, sent: sent, limit: 4)?.mapValues(\.name)
    }

    @Test func aPaneFollowsItsFolderOnceItsTurnIsOver() {
        #expect(followed([]) == nil)
        #expect(followed([pane(4, "web")]) == [1: "api", 2: "api", 3: "api", 4: "web", 5: "web"])
        #expect(followed([pane(4, "web", .running)]) == nil, "not in the middle of a turn")
        #expect(followed([pane(4, "web", .waitingPermission)]) == nil)
        #expect(followed([pane(4, nil)]) == nil, "its new folder is not known yet")
        #expect(followed([pane(4, "api", cwd: "/Users/example/code/x/sub")]) == nil, "the same project")
    }

    @Test func aPaneInViewStaysUntilAnotherScreenIsShown() {
        #expect(followed([pane(2, "web")]) == nil)
        #expect(followed([pane(2, "web")], shown: 1)?[2] == "web")
        #expect(followed([pane(2, "web")], shown: 2)?[2] == "web", "also to the screen shown now, or two screens would never settle")
        #expect(followed([pane(2, "web"), pane(4, "web")]) == [1: "api", 2: "api", 3: "api", 4: "web", 5: "web"], "2 does not hold 4 back")
        #expect(followed([pane(5, "docs")], shown: 2)?[5] == "docs", "a pane alone only renames its folder")
    }

    @Test func aPaneTheUserSentAwayLeavesTheScreenInView() {
        #expect(followed([pane(2, "web")], sent: [2])?[2] == "web")
        #expect(followed([pane(2, "web", .running)], sent: [2])?[2] == "web", "also when the next prompt was faster")
        #expect(followed([pane(1, "web"), pane(2, "web")], sent: [2]) == [1: "api", 2: "web", 3: "api", 4: "api", 5: "web"], "1 went there by itself")
    }

    @Test func onlyAnAgentAtRestIsSentByTheUser() {
        #expect(pane(1, "api").isSent(to: "/Users/example/web"))
        #expect(!pane(1, "api").isSent(to: pane(1, "api").cwd))
        #expect(!pane(1, "api", .running).isSent(to: "/Users/example/web"), "the agent's own cd")
        #expect(!pane(1, "api", cli: .shell).isSent(to: "/Users/example/web"))
    }

    @Test func aPaneLeftAloneIsNoLongerGrown() throws {
        let out = try #require(regrouped(tabs([[2, 1], [3, 4, 5]], zoomed: true), homes: homes(["api": [2], "web": [1, 3, 4, 5]]), limit: 4))
        #expect(out.map(\.zoomed) == [false, true])
    }

    @Test func foldersStandInTheOrderOfTheirPathsHoweverTheyWereOpened() {
        let i = infos([
            pane(1, "web", cwd: "/Users/example/work/web"), pane(2, "ply", cwd: "/Users/example/desk/ply/crates"), pane(3, "ply-site", cwd: "/Users/example/desk/ply-site"),
            pane(4, "API", cwd: "/Users/example/work/API"), pane(5, "run10", cwd: "/Users/example/desk/run10"), pane(6, "run9", cwd: "/Users/example/desk/run9"),
            pane(7, "example", cwd: "/Users/example"), pane(8, "ply", cwd: "/Users/example/desk/ply"),
        ])
        let f = folders(tabs: (1...8).map { [$0] }, homes: [], infos: i)
        #expect(f.map(\.name) == ["example", "ply", "ply-site", "run9", "run10", "API", "web"], "a parent before its folders, names as Finder orders them")
        #expect(f[1].screens == [1, 7], "a folder's own screens keep the order they were opened in")
        #expect(f.next(newAt: "/Users/example/desk/quill").text == "4.1")
        #expect(f.next(newAt: "/Users/example/zoo").text == "8.1")
    }

    @Test func anAgentThatGoesElsewhereMovesNoFolderInTheBar() {
        let opened = infos([pane(1, "api", cwd: "/c/api"), pane(2, "web", cwd: "/c/web")])
        let homes = [1, 2].map { home(of: opened[$0]!, on: "api") }
        let gone = infos([pane(1, "zoo", cwd: "/c/zoo"), pane(2, "web", cwd: "/c/web")])
        #expect(folders(tabs: [[1], [2]], homes: homes, infos: gone).map(\.name) == ["api", "web"])
    }

    @Test func numberingCarriesOnAcrossAFoldersScreens() {
        #expect(bar.address(of: 11)?.text == "2.2")
        #expect(bar.address(of: 14)?.text == "2.5")
        #expect(bar.address(of: 20)?.text == "3.1")
        #expect(bar.address(of: 99) == nil)
    }

    @Test func screensLieAboveAndBelowAndFoldersBeside() {
        #expect(bar.screen(.down, of: 1) == 3)
        #expect(bar.screen(.up, of: 3) == 1)
        #expect(bar.screen(.down, of: 3) == nil)
        #expect(bar.screen(.up, of: 0) == nil)
        #expect(bar.screen(.left, of: 3) == nil)
        #expect(bar.side(from: 1, to: 3) == .down)
        #expect(bar.side(from: 3, to: 1) == .up)
        #expect(bar.side(from: 3, to: 2) == .right)
        #expect(bar.side(from: 2, to: 1) == .left)
        #expect(bar.side(from: 2, to: 2) == nil)
    }

    @Test func onlyReadPanesFoldAway() {
        let f = Folder(name: "ledger", path: nil, screens: [0, 1, 2], panes: [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10]])
        let quiet: (PaneID) -> CellState = { _ in .yourTurn(planDone: false) }
        #expect(f.folded(limit: 10, focused: 1, state: quiet).isEmpty)
        #expect(f.folded(limit: 8, focused: 1, state: quiet) == [2, 3, 4])
        #expect(f.folded(limit: 8, focused: nil) { [1, 3, 5].contains($0) ? .shell : .needsYou } == [1, 3, 5])
        #expect(f.folded(limit: 8, focused: nil) { _ in .running(0) }.isEmpty)
    }

    @Test func neighboursStopAtTheEdges() {
        #expect(Direction.allCases.map { neighbour(of: 0, count: 4, $0) } == [nil, 1, nil, 2])
        #expect(Direction.allCases.map { neighbour(of: 3, count: 4, $0) } == [2, nil, 1, nil])
        #expect(Direction.allCases.map { neighbour(of: 1, count: 3, $0) } == [0, 2, nil, nil])
        #expect(Direction.allCases.allSatisfy { neighbour(of: 0, count: 1, $0) == nil })
    }

    @Test(arguments: 1...4) func rectsFillTheScreenWithoutOverlap(_ n: Int) {
        let size = CGSize(width: 1427.5, height: 853)
        let r = paneRects(count: n, in: size, gutter: 6)
        #expect(r.count == n)
        #expect(r.reduce(CGRect.null) { $0.union($1) } == CGRect(origin: .zero, size: size))
        for i in r.indices {
            for j in r.indices where j > i { #expect(!r[i].insetBy(dx: -5.9, dy: -5.9).intersects(r[j]) || r[i].maxX + 6 == r[j].minX || r[i].maxY + 6 == r[j].minY) }
        }
        #expect(paneRects(count: n, in: .zero, gutter: 6).allSatisfy { $0.width >= 0 && $0.height >= 0 })
    }

    @Test func aCellSaysWhatThePaneWants() {
        let done = PlyKit.Progress(done: 6, total: 6), half = PlyKit.Progress(done: 2, total: 4)
        #expect(CellState(pane(1, "a", .waitingPermission), unread: true) == .needsYou)
        #expect(CellState(pane(1, "a", .waitingInput), unread: false) == .needsYou)
        #expect(CellState(pane(1, "a", .running, progress: half), unread: false) == .running(0.5))
        #expect(CellState(pane(1, "a", .running, progress: PlyKit.Progress(done: 0, total: 0)), unread: false) == .running(0))
        #expect(CellState(pane(1, "a", .starting), unread: false) == .running(0))
        #expect(CellState(pane(1, "a", .idle, progress: done), unread: true) == .finished(planDone: true))
        #expect(CellState(pane(1, "a", .idle, progress: half), unread: true) == .finished(planDone: false))
        #expect(CellState(pane(1, "a", .idle), unread: false) == .yourTurn(planDone: false))
        #expect(CellState(pane(1, "a", .idle, cli: .shell), unread: false) == .shell)
        #expect(CellState(pane(1, "a", .exited, cli: .shell, exit: 1), unread: false) == .failed)
        #expect(CellState(pane(1, "a", .exited, exit: 0), unread: false) == .ended)
        #expect(CellState(pane(1, "a", .lost), unread: false) == .ended)
    }

    @Test func onlyAnAgentsTurnEnds() {
        #expect(turnEnded(.claude, from: .running, to: .idle))
        #expect(turnEnded(.codex, from: .waitingPermission, to: .idle))
        #expect(!turnEnded(.claude, from: .starting, to: .idle))
        #expect(!turnEnded(.claude, from: .idle, to: .idle))
        #expect(!turnEnded(.claude, from: .running, to: .waitingInput))
        #expect(!turnEnded(.shell, from: .running, to: .idle))
    }

    @Test func theOthersStayAsSliversInTheirOrder() {
        let size = CGSize(width: 1000, height: 500)
        #expect(grownRects(count: 3, grown: 1, in: size, gutter: 6, sliver: 52).map(\.minX) == [0, 58, 948])
        #expect(grownRects(count: 3, grown: 1, in: size, gutter: 6, sliver: 52).map(\.width) == [52, 884, 52])
        #expect(grownRects(count: 4, grown: 3, in: size, gutter: 6, sliver: 52).map(\.width) == [52, 52, 52, 826])
        #expect(grownRects(count: 1, grown: 0, in: size, gutter: 6, sliver: 52) == [CGRect(origin: .zero, size: size)])
        #expect(neighbour(of: 1, count: 4, .right, grown: true) == 2)
        #expect(neighbour(of: 1, count: 4, .left, grown: true) == 0)
        #expect(neighbour(of: 1, count: 4, .down, grown: true) == nil)
    }

    @Test func theOverviewKeepsEveryPaneInItsPlace() throws {
        let size = CGSize(width: 1428, height: 856), o = overview(bar, in: size)
        #expect(o.titles.map(\.minX) == [18, 723, 18])
        #expect(o.titles.map(\.minY) == [14, 14, o.titles[2].minY])
        #expect(Set(o.panes.keys) == Set(bar.flatMap(\.ids)))
        let r = try [10, 11, 12, 13, 14, 15].map { try #require(o.panes[$0]) }
        #expect(r[0].minY == r[1].minY && r[2].minX == r[0].minX && r[2].minY > r[0].maxY, "four panes stay quadrants")
        #expect(r[4].minY == r[2].maxY + 14 && r[4].height > r[0].height, "the next screen lies below")
        #expect(o.panes.values.allSatisfy { CGRect(origin: .zero, size: o.size).contains($0) })
        #expect(o.size == size)
        let all = Array(o.panes.values)
        for i in all.indices { for j in all.indices where j > i { #expect(!all[i].intersects(all[j])) } }
    }

    @Test func anOverviewTooTallScrolls() {
        let many = (0..<30).map { Folder(name: "f\($0)", path: nil, screens: [$0], panes: [[PaneID($0)]]) }
        let o = overview(many, in: CGSize(width: 900, height: 500))
        #expect(o.size.height > 500)
        #expect(o.panes.values.allSatisfy { $0.height >= overviewMinimum })
        #expect(overview([], in: .zero).panes.isEmpty)
        #expect(overview([many[0]], in: CGSize(width: 900, height: 500)).panes[0]?.width == 864, "a lone folder takes the width")
    }

    @Test func aNewPaneGoesToTheNextScreenWithRoom() {
        #expect(bar.room(from: 0, limit: 4) { $0.count } == 0)
        #expect(bar.room(from: 1, limit: 4) { $0.count } == 3, "ledger's first screen is full")
        #expect(bar.room(from: 1, limit: 2) { $0.count } == nil)
        #expect(bar.next(inTab: 0)?.text == "1.4")
        #expect(bar.next(inTab: 3)?.text == "2.7")
        #expect(bar.next(inTab: 9) == nil)
    }

    @Test func theFormOffersTheBarsFoldersThenRecentOnes() {
        var i = infos([pane(1, "api", cwd: "/c/api-retry"), pane(2, "api", cwd: "/c/api"), pane(20, "infra", cwd: "/c/infra")])
        i[1]?.gitWorktree = "api-retry"
        let b = folders(tabs: [[1, 2], [20]], homes: [], infos: i)
        #expect(places(b, infos: i, here: 1, start: "/c/infra", recents: ["/c/infra", "/c/docs", "/d/docs", "/c/x"], limit: 4)
            == [Place(name: "api", path: "/c/api"), Place(name: "infra", path: "/c/infra"), Place(name: "docs", path: "/c/docs"), Place(name: "d/docs", path: "/d/docs")])
        #expect(places(b, infos: i, here: 0, start: "/c/api-retry", recents: [], limit: 4).first == Place(name: "api", path: "/c/api-retry"), "the current folder keeps the directory you are in")
        #expect(places([], infos: [:], here: nil, start: "/c/new", recents: [], limit: 4) == [Place(name: "new", path: "/c/new")])
    }

    @Test func aWorktreeIsNamedAfterThePrompt() {
        #expect(worktreeName(prompt: "Fix the rounding in refund totals, please", at: "1432") == "fix-the-rounding-in-refund")
        #expect(worktreeName(prompt: "  Überprüfe /src: 2 Tests!", at: "1432") == "uberprufe-src-2-tests")
        #expect(worktreeName(prompt: "日本語", at: "1432") == "work-1432")
        #expect(worktreeName(prompt: "", at: "1432") == "work-1432")
    }
}
