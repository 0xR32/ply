import Testing
@testable import PlyKit

private func pane(_ id: PaneID, _ cli: Cli, _ status: PaneStatus) -> Pane {
    Pane(id: id, workspaceId: 1, tabId: 1, position: 0, cli: cli, cwd: "/", title: "", status: status, createdAt: 0)
}

struct RestartTests {
    @Test func aRestartThatStopsNothingNeedsNoQuestion() {
        #expect(restartStops([]) == nil)
        #expect(restartStops([pane(1, .claude, .idle), pane(2, .codex, .lost), pane(3, .shell, .exited)]) == nil)
    }

    @Test func aRestartSaysWhatItStops() {
        #expect(restartStops([pane(1, .claude, .running), pane(2, .codex, .idle)])
            == "1 agent stops in the middle of its turn. Its conversation comes back, the turn does not.")
        #expect(restartStops([pane(1, .claude, .running), pane(2, .codex, .waitingPermission), pane(3, .claude, .waitingInput)])
            == "3 agents stop in the middle of their turns. Their conversations come back, the turns do not.")
        #expect(restartStops([pane(1, .shell, .idle)]) == "What runs in the shell ends.")
        #expect(restartStops([pane(1, .claude, .running), pane(2, .shell, .idle), pane(3, .shell, .idle)])
            == "1 agent stops in the middle of its turn. Its conversation comes back, the turn does not.\n\nWhat runs in the 2 shells ends.")
    }
}
