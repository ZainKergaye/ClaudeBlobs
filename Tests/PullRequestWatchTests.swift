import Testing
import Foundation
@testable import ClaudeBlobsLib

@Suite("PullRequestWatch")
struct PullRequestWatchTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    @discardableResult
    private func watch(
        _ name: String, pr: Int, terminal: String = "t1", outcome: String? = nil,
        ready: Bool = false, pollerTerminal: String? = nil, age: TimeInterval = 0
    ) throws -> String {
        let url = dir.appendingPathComponent("\(name).md.poller.json")
        let ended = pollerTerminal.map { "\"\($0)\"" } ?? "null"
        try #"{"owner":"n","repo":"api","prNumber":\#(pr),"lastReadyToMerge":\#(ready),"terminal":\#(ended),"relay":{"terminalId":"\#(terminal)"}}"#
            .write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        if let outcome {
            try "## Watcher state\n\nTerminal state: \(outcome)\n"
                .write(to: dir.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
        }
        return url.path
    }

    private func load(running: Set<String> = [], isOpen: (PullRequest) -> Bool? = { _ in true }) -> [Int: PullRequestWatch.State] {
        let watches = PullRequestWatchLoader.load(directory: dir, runningStatePaths: running, terminalIds: ["t1"], isOpen: isOpen)
        return Dictionary(uniqueKeysWithValues: (watches["t1"] ?? []).map { ($0.pullRequest.number, $0.state) })
    }

    @Test func statesFollowTheRecordedOutcome() throws {
        let running = try watch("running", pr: 1, outcome: "none")
        try watch("approved", pr: 2, outcome: "surfaced_approval", ready: true)
        try watch("ready-unrecorded", pr: 3, outcome: "none", ready: true)
        try watch("crashed", pr: 4, outcome: "none")
        try watch("failed", pr: 5, outcome: "surfaced_failure", ready: true)
        try watch("cancelled", pr: 6, outcome: "cancelled")
        try watch("merged", pr: 7, pollerTerminal: "merged")
        try watch("other-session", pr: 8, terminal: "t2")
        try watch("old", pr: 9, age: 30 * 86400)
        try "not json".write(to: dir.appendingPathComponent("bad.md.poller.json"), atomically: true, encoding: .utf8)
        #expect(load(running: [running]) == [1: .watching, 2: .readyToMerge, 3: .readyToMerge, 4: .stopped, 5: .stopped])
    }

    @Test func finishedOrUnknownPullRequestsGetNoMark() throws {
        try watch("approved", pr: 2, outcome: "surfaced_approval")
        try watch("crashed", pr: 4)
        #expect(load(isOpen: { $0.number == 2 ? false : nil }).isEmpty)
    }

    @Test func runningWatchWinsOverOtherFilesForTheSamePullRequest() throws {
        let running = try watch("first", pr: 1, age: 3600)
        try watch("second", pr: 1, outcome: "surfaced_approval")
        #expect(load(running: [running]) == [1: .watching])
        #expect(load() == [1: .readyToMerge])
    }

    @Test func findsTheStateArgument() {
        let args = ["/opt/homebrew/bin/node", "/Users/me/.claude/skills/watch-pr/poller.js", "--state", "/a/x.md.poller.json"]
        #expect(PullRequestWatchStore.statePath(inArguments: args) == "/a/x.md.poller.json")
        #expect(PullRequestWatchStore.statePath(inArguments: ["node", "/s/verification-watcher/poller.js", "--state", "/a"]) == nil)
        #expect(PullRequestWatchStore.statePath(inArguments: ["node", "/s/watch-pr/poller.js", "--state"]) == nil)
    }

    @Test func watchedSessionMonitorsOnlyWhenNothingNeedsTheUser() {
        let pr = PullRequest(repo: "n/api", number: 1)
        func column(_ status: AgentStatus, _ reason: String?, _ state: PullRequestWatch.State) -> BoardColumn {
            var agent = Agent.fixture(status: status, waitReason: reason)
            agent.pullRequestWatches = [PullRequestWatch(pullRequest: pr, terminalId: "t1", state: state)]
            let clock = BoardModel.isClockBearing(agent, cronSessionIds: [], dismissedClockIds: [])
            return BoardModel.column(for: agent, effectiveStatus: status, isSnoozed: false, isClockBearing: clock)
        }
        #expect(column(.waiting, "done", .watching) == .monitoring)
        #expect(column(.waiting, "question", .watching) == .needsAttention)
        #expect(column(.permission, nil, .watching) == .needsAttention)
        #expect(column(.waiting, "done", .readyToMerge) == .idle)
        #expect(column(.waiting, "done", .stopped) == .idle)
    }

    @Test func storeJoinsWatchesByTerminal() throws {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        for (id, terminal) in [("a", "t1"), ("b", "t2")] {
            try #"{"sessionId":"\#(id)","pid":1,"status":"waiting","waitReason":"done","supersetTerminal":"\#(terminal)","updatedAt":\#(now)}"#
                .write(to: dir.appendingPathComponent("\(id).json"), atomically: true, encoding: .utf8)
        }
        let store = AgentStore(statusDirectory: dir, enableWatcher: false, isProcessAlive: { _ in true }, isHeadlessInvocation: { _ in false })
        store.pullRequestWatches = ["t1": [PullRequestWatch(pullRequest: PullRequest(repo: "n/api", number: 1), terminalId: "t1", state: .watching)]]
        let watching = store.agents.filter { $0.isWatchingPullRequest }.map { $0.sessionId }
        #expect(watching == ["a"])
        store.pullRequestWatches = [:]
        let stillWatching = store.agents.contains { $0.isWatchingPullRequest }
        #expect(!stillWatching)
    }
}
