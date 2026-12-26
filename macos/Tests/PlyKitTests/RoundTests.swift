import Testing
@testable import PlyKit

private func pane(_ id: PaneID, _ status: PaneStatus, seen: UInt64 = 0) -> Pane {
    Pane(id: id, workspaceId: 1, tabId: 1, position: 0, cli: .claude, cwd: "/", title: "", status: status, createdAt: 0, lastActivityAt: seen)
}

struct RoundTests {
    @Test func theLongestWaitComesFirstAndFinishedPanesLast() {
        let panes = [pane(1, .idle), pane(2, .waitingInput), pane(3, .running), pane(4, .idle), pane(5, .waitingPermission), pane(6, .idle, seen: 5)]
        #expect(waitingOrder(panes, unread: [1, 4, 6], since: [1: 90, 2: 80, 4: 70, 5: 60]) == [5, 2, 6, 4, 1])
        #expect(waitingOrder([pane(7, .waitingInput), pane(8, .waitingInput)], unread: [], since: [7: 9, 8: 9]) == [7, 8])
    }

    @Test func aRoundVisitsEachPaneOnceAndEndsWhereItBegan() {
        var r = Round()
        #expect(r.next([5, 2, 1], here: 3, asked: [:]) == 5)
        #expect(r.home == 3)
        #expect(r.next([5, 2, 1], here: 5, asked: [:]) == 2, "5 is still open, but it had its turn")
        #expect(r.next([5, 2, 1], here: 2, asked: [:]) == 1)
        #expect(r.left([5, 2], here: 1, asked: [:]).isEmpty)
        #expect(r.next([5, 2], here: 1, asked: [:]) == 3)
        #expect(r.home == nil)
        #expect(r.next([5, 2], here: 3, asked: [:]) == 5, "a new round begins")
    }

    @Test func aNewQuestionInAVisitedPaneCountsAgain() {
        var r = Round()
        #expect(r.next([5], here: 3, asked: [5: 1]) == 5)
        #expect(r.next([5], here: 2, asked: [5: 2]) == 5)
        #expect(r.home == 3)
    }

    @Test func nothingToVisitGoesNowhere() {
        var r = Round()
        #expect(r.next([], here: 3, asked: [:]) == nil)
        #expect(r.next([3], here: 3, asked: [:]) == nil)
        #expect(r.next([4], here: nil, asked: [:]) == 4)
        #expect(r.next([], here: 4, asked: [:]) == nil)
        #expect(r.next([4], here: 3, asked: [:]) == 4)
        r.forget(3)
        #expect(r.next([], here: 4, asked: [:]) == nil, "the pane it began in is closed")
        r.leave()
        #expect(r.home == nil)
    }

    @Test func agesReadAsWords() {
        #expect([0, 59, 60, 3599, 3600, 86_399, 86_400, 200_000].map { age(seconds: $0) } == ["now", "now", "1 min", "59 min", "1 h", "23 h", "1 d", "2 d"])
    }

    @Test func aClosedPaneComesBackInItsPlace() {
        #expect(reopened([1, 3], pane: 2, at: 1) == [1, 2, 3])
        #expect(reopened([], pane: 2, at: 1) == [2])
        #expect(reopened([1, 2], pane: 2, at: 0) == [1, 2])
    }
}
