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
        let f = folders(tabs: [[1], [2], [3], [9], [4]], homes: [nil, nil, nil, nil, "Claude sign-in"], infos: i)
        #expect(f.map(\.name) == ["api", "notes", "/", "Tab 4", "Claude sign-in"])
        #expect(folders(tabs: [], homes: [], infos: [:]).isEmpty)
    }

    @Test func aTabBelongsToItsFirstPanesFolder() {
        let f = folders(tabs: [[1, 2], [3]], homes: [], infos: infos([pane(1, "api"), pane(2, "ledger"), pane(3, "ledger")]))
        #expect(f.map(\.name) == ["api", "ledger"])
        #expect(f[0].ids == [1, 2])
    }

    @Test func aTabStaysInTheFolderItOpenedInWhenItsAgentGoesElsewhere() {
        var homes: [String?] = [home(of: [1], name: "api-fix-worktree", infos: infos([pane(1, "api")]))]
        #expect(homes == ["api"])
        let moved = infos([pane(1, "docs"), pane(2, "api"), pane(3, "docs")])
        homes += [nil, nil]
        #expect(folders(tabs: [[1], [2], [3]], homes: homes, infos: moved).map(\.screens) == [[0, 1], [2]])
    }

    @Test func aTabsFolderIsUnknownUntilPlydReadTheDirectory() {
        #expect(home(of: [1], name: "api-fix-worktree", infos: infos([pane(1, nil)])) == nil)
        #expect(home(of: [1], name: "api-fix-worktree", infos: [:]) == nil)
        #expect(home(of: [1], name: "Codex sign-in", infos: infos([pane(1, "example")])) == "Codex sign-in")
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
        let f = Folder(name: "ledger", screens: [0, 1, 2], panes: [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10]])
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
        let many = (0..<30).map { Folder(name: "f\($0)", screens: [$0], panes: [[PaneID($0)]]) }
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
