import Testing
import Foundation
@testable import ClaudeBlobsLib

@Suite("BoardGrouping")
struct BoardGroupingTests {
    private let api = PullRequest(repo: "acme/api", number: 12)
    private let web = PullRequest(repo: "acme/web", number: 3)

    /// `at` is the second the session last changed status.
    private func agent(
        _ id: String, cwd: String? = nil, prompt: String? = nil, _ status: AgentStatus = .waiting, reason: String? = "done",
        tool: String? = nil, failure: String? = nil, monitor: Bool = false, at: Int64 = 1, watches: [(PullRequest, PullRequestWatch.State)] = []
    ) -> Agent {
        var agent = Agent.fixture(
            sessionId: id, cwd: cwd ?? "/s/\(id)", status: status, lastToolUse: tool, waitReason: status == .waiting ? reason : nil,
            toolFailure: failure, monitorActive: monitor, firstPrompt: prompt, updatedAt: at * 1000, statusChangedAt: at * 1000
        )
        agent.pullRequestWatches = watches.map { PullRequestWatch(pullRequest: $0.0, terminalId: id, state: $0.1) }
        return agent
    }

    private func build(
        _ agents: [Agent], snoozed: Set<String> = [], tickets: [NotionTicket] = [], names: [String: String] = [:],
        orchestrated: Set<String> = [], filter: ((Agent) -> Bool)? = nil
    ) -> [BoardItemColumn] {
        let name = { (agent: Agent) in names[agent.sessionId] ?? agent.directoryLabel }
        let ids = { (names: Set<String>) in Set(names.map { "claude-code:\($0)" }) }
        let columns = BoardModel.build(
            agents: agents, children: { _ in [] }, snoozedIds: ids(snoozed),
            snoozedAt: Dictionary(uniqueKeysWithValues: ids(snoozed).map { ($0, Date(timeIntervalSince1970: 500)) }), snoozeUntil: [:],
            cronSessionIds: [], dismissedClockIds: [], orchestratedIds: ids(orchestrated), passesFilter: filter ?? { _ in true }
        )
        return BoardGrouping.build(
            columns: columns,
            ticketIds: Dictionary(uniqueKeysWithValues: agents.map {
                ($0.id, BoardGrouping.ticketIds(for: $0, unit: nil, displayName: name($0), branch: nil))
            }),
            displayName: name,
            tickets: Dictionary(uniqueKeysWithValues: tickets.map { ($0.id, $0) }), isFiltered: filter != nil
        )
    }

    private func ids(_ columns: [BoardItemColumn], _ column: BoardColumn) -> [String] {
        columns.first { $0.column == column }?.items.map(\.id) ?? []
    }

    private func ticket(_ columns: [BoardItemColumn], _ id: String = "ENG-100") -> TicketGroup? {
        for case .ticket(let group) in columns.flatMap(\.items) where group.ticketId == id { return group }
        return nil
    }

    private func automation(_ columns: [BoardItemColumn]) -> AutomationGroup? {
        for case .automation(let group) in columns.flatMap(\.items) { return group }
        return nil
    }

    private func notion(_ id: String, _ status: String, due: TimeInterval? = nil) -> NotionTicket {
        NotionTicket(
            id: id, title: "Title of \(id)", status: status, url: URL(string: "https://example.com/\(id)")!,
            dueDate: due.map(Date.init(timeIntervalSince1970:))
        )
    }

    // MARK: Classification

    @Test func automationsAreFoundByCommandOrFolder() {
        func name(_ folder: String, _ prompt: String?) -> String? {
            Automation.running(in: agent("a", cwd: "/s/\(folder)", prompt: prompt))?.name
        }
        #expect(name("quiet-river", "/watch-release-signoff") == "Release sign-off")
        #expect(name("release-signoff-20300101-2", "Continue where you left off.") == "Release sign-off")
        #expect(name("quiet-river", "/watch-verification\nmore") == "Watch verification")
        #expect(name("watch-verification-203001-7", nil) == "Watch verification")
        #expect(name("quiet-river", "/start-my-day") == "Morning brief")
        #expect(name("quiet-river", "/some-plugin:morning please") == "Morning brief")
        #expect(name("start-my-day-1", nil) == "Morning brief")

        #expect(name("quiet-river", "Run /watch-verification for me") == nil)
        #expect(name("quiet-river", "/watch-verification-report") == nil)
        #expect(name("my-release-signoff-tool", nil) == nil)
    }

    @Test func ticketComesFromTheFirstSourceThatNamesOne() {
        func resolve(_ name: String, branch: String? = nil, folder: String = "calm-lake", prompt: String? = nil) -> [String] {
            BoardGrouping.ticketIds(for: agent("a", cwd: "/s/\(folder)", prompt: prompt), unit: nil, displayName: name, branch: branch)
        }
        #expect(resolve("Fix ENG-1001", branch: "ENG-1002/x") == ["ENG-1001"])
        #expect(resolve("Fix it", branch: "ENG-1002/x", folder: "verify-eng-1003") == ["ENG-1002"])
        #expect(resolve("Fix it", folder: "verify-eng-1003", prompt: "/ticket-verification ENG-1004") == ["ENG-1003"])
        #expect(resolve("Fix it", prompt: "/ticket-verification ENG-1004") == ["ENG-1004"])
        #expect(resolve("Fix it", prompt: "/verify-ticket-staging ENG-1004 ENG-1005 --release ENG-1006") == ["ENG-1004", "ENG-1005"])
        #expect(resolve("Fix it", prompt: "/summarize the work that follows ENG-1004") == [])
        #expect(resolve("Fix it", prompt: "This is like ENG-1004, but different") == [])
        #expect(resolve("Fix it", prompt: "/Users/me/shot.png ENG-1004 looks wrong") == [])
        #expect(resolve("ENG-1001", prompt: "/watch-verification") == [])
    }

    @Test func rolesLabelTheChecks() {
        #expect(SessionRole(agent("a", prompt: "/verify-ticket-staging ENG-1004")).label == "Staging check")
        #expect(SessionRole(agent("a", prompt: "/ticket-verification ENG-1004")).label == "Production check")
        #expect(SessionRole(agent("a", cwd: "/s/verify-staging-ENG-1004", prompt: "Continue where you left off.")) == .stagingCheck)
        #expect(SessionRole(agent("a", cwd: "/s/verify-eng-1004")) == .productionCheck)
        #expect(SessionRole(agent("a", cwd: "/s/ENG-1004")).label == nil)
    }

    // MARK: Automations

    @Test func finishedRunsFoldBehindTheLatest() throws {
        let runs = (1...3).map { agent("r\($0)", prompt: "/watch-verification", at: Int64($0)) }
        let columns = build(runs)
        #expect(ids(columns, .idle) == ["automation:watch-verification-"])
        let group = try #require(automation(columns))
        #expect(group.runs.map(\.agent.sessionId) == ["r3", "r2", "r1"])
        #expect(group.latestResult.agent.sessionId == "r3")
        #expect(group.otherRuns.count == 2)
    }

    @Test func runsThatNeedTheUserKeepTheirOwnCard() {
        let columns = build([
            agent("done", prompt: "/watch-verification"),
            agent("question", prompt: "/watch-verification", reason: "question"),
            agent("permission", prompt: "/watch-verification", .permission),
            agent("error", prompt: "/watch-verification", failure: "error"),
            agent("later", prompt: "/watch-verification", reason: "question"),
        ], snoozed: ["later"])
        #expect(Set(ids(columns, .needsAttention)) == ["claude-code:question", "claude-code:permission", "claude-code:error"])
        #expect(ids(columns, .snoozed) == ["claude-code:later"])
        #expect(automation(columns)?.runs.count == 1)
    }

    @Test func aWorkingRunMovesTheCardButTheResultStays() throws {
        let columns = build([
            agent("finished", prompt: "/watch-verification", at: 5),
            agent("running", prompt: "/watch-verification", .working, at: 9),
        ])
        #expect(ids(columns, .working) == ["automation:watch-verification-"])
        #expect(try #require(automation(columns)).latestResult.agent.sessionId == "finished")
        #expect(columns.flatMap(\.items).first?.lead?.agent.sessionId == "running")
    }

    @Test func automationFollowsItsLatestRunIntoSnoozed() {
        let runs = [agent("old", prompt: "/morning", at: 1), agent("new", prompt: "/morning", at: 2)]
        #expect(ids(build(runs, snoozed: ["old"]), .idle).count == 1)
        #expect(ids(build(runs, snoozed: ["old", "new"]), .snoozed).count == 1)
    }

    @Test func resultTextDropsMarkupButKeepsPullRequestNumbers() {
        var run = agent("a", prompt: "/morning")
        run.rawLastMessage = "## Result\n\n**[api#12](https://example.com/pull/12)** is `red`\n- [notes](https://example.com/cut-o"
        let card = build([run]).flatMap(\.items).first?.lead
        #expect(card?.resultText == "Result\napi#12 is red\n- notes")
    }

    // MARK: Tickets

    @Test func sessionsOfOneTicketShareACard() throws {
        let columns = build([
            agent("api", cwd: "/w/api/ENG-100", at: 1, watches: [(api, .stopped), (web, .watching)]),
            agent("web", cwd: "/w/web/ENG-100", at: 2, watches: [(api, .watching)]),
            agent("check", prompt: "/verify-ticket-staging ENG-100 ENG-101", at: 3),
            agent("alone", cwd: "/w/ENG-200"),
            agent("none"),
        ], tickets: [notion("ENG-100", "In progress")], names: ["alone": "ENG-200 rename"])
        #expect(Set(ids(columns, .idle)) == ["ticket:ENG-200", "claude-code:none"])
        #expect(ids(columns, .monitoring) == ["ticket:ENG-100"])
        let group = try #require(ticket(columns))
        #expect(group.sessions.map(\.agent.sessionId) == ["api", "web", "check"])
        #expect(group.title == "Title of ENG-100")
        #expect(group.otherTicketIds == ["ENG-101"])
        #expect(group.watches.map(\.state) == [.watching, .watching])
        #expect(ticket(columns, "ENG-200")?.title == "ENG-200 rename")
    }

    @Test func nextStepTakesTheFirstMatch() {
        let folder = "/w/ENG-100"
        // Each step is dropped in turn, so the next one must win.
        var steps: [(Agent, NextStep)] = [
            (agent("permission", cwd: folder, .permission), .attention(.permission)),
            (agent("question", cwd: folder, reason: "question"), .attention(.answer)),
            (agent("error", cwd: folder, failure: "error"), .attention(.error)),
            (agent("ready", cwd: folder, watches: [(api, .readyToMerge)]), .merge([api])),
            (agent("stopped", cwd: folder, watches: [(web, .stopped)]), .watcherStopped([web])),
            (agent("working", cwd: folder, .working), .working),
            (agent("watched", cwd: folder, watches: [(web, .watching)]), .waitingOnPullRequest([web])),
        ]
        // Without the watched copy, or it would win over the stopped one.
        let watched = steps.removeLast()
        while !steps.isEmpty {
            #expect(ticket(build(steps.map(\.0)))?.nextStep == steps[0].1)
            steps.removeFirst()
        }
        #expect(ticket(build([watched.0], tickets: [notion("ENG-100", "In review")]))?.nextStep == watched.1)
        let done = agent("done", cwd: folder)
        for (status, step) in [
            ("In review", NextStep.waitingOnReview), ("In verification", .waitingForVerification),
            ("Blocked", .blocked), ("In progress", .finished(.work)),
        ] {
            #expect(ticket(build([done], tickets: [notion("ENG-100", status)]))?.nextStep == step)
        }
        #expect(ticket(build([agent("check", prompt: "/ticket-verification ENG-100")]))?.nextStep == .finished(.productionCheck))
        let asks = agent("ask", cwd: folder, .permission, tool: "AskUserQuestion: {}")
        #expect(ticket(build([asks]))?.nextStep == .attention(.answer))
    }

    @Test func columnIsTheMostUrgentOne() {
        let folder = "/w/ENG-100"
        var agents = [
            agent("question", cwd: folder, reason: "question"),
            agent("working", cwd: folder, .working),
            agent("monitor", cwd: folder, monitor: true),
            agent("driven", cwd: folder),
            agent("idle", cwd: folder),
        ]
        for column in [BoardColumn.needsAttention, .working, .monitoring, .orchestrated, .idle] {
            #expect(ticket(build(agents, orchestrated: ["driven"]))?.column == column)
            agents.removeFirst()
        }
    }

    @Test func aMergeablePullRequestNeedsTheUserUnlessWorkGoesOn() {
        let folder = "/w/ENG-100"
        let ready = agent("ready", cwd: folder, watches: [(api, .readyToMerge)])
        #expect(ticket(build([ready]))?.column == .needsAttention)
        #expect(ticket(build([ready, agent("monitor", cwd: folder, monitor: true)]))?.column == .needsAttention)
        #expect(ticket(build([ready, agent("working", cwd: folder, .working)]))?.column == .working)
        #expect(ticket(build([ready, agent("again", cwd: folder, watches: [(api, .watching)])]))?.column == .monitoring)
        #expect(ticket(build([ready], snoozed: ["ready"]))?.column == .snoozed)
        #expect(ticket(build([ready, agent("idle", cwd: folder)], snoozed: ["ready"]))?.column == .idle)
        // Someone else's pull request is not the user's to merge.
        let review = agent("review", cwd: folder, prompt: "/review-pr 12", watches: [(api, .readyToMerge)])
        #expect(ticket(build([review]))?.column == .idle)
    }

    @Test func snoozedSessionsDoNotDecideUntilAllAre() throws {
        let agents = [
            agent("question", cwd: "/w/ENG-100", reason: "question", at: 1),
            agent("done", cwd: "/w/ENG-100", at: 2),
        ]
        let partly = try #require(ticket(build(agents, snoozed: ["question"])))
        #expect(partly.column == .idle)
        #expect(partly.nextStep == .finished(.work))
        #expect(partly.lead.agent.sessionId == "done")
        #expect(partly.sessions.map(\.isSnoozed) == [true, false])
        let fully = try #require(ticket(build(agents, snoozed: ["question", "done"])))
        #expect(fully.column == .snoozed)
        #expect(fully.lead.agent.sessionId == "question")
    }

    @Test func leadNeedsTheUserThenWorksThenFinishedLast() {
        func lead(_ agents: [Agent]) -> String? { ticket(build(agents))?.lead.agent.sessionId }
        let folder = "/w/ENG-100"
        let old = agent("old", cwd: folder, at: 1), new = agent("new", cwd: folder, at: 9)
        let working = agent("working", cwd: folder, .working, at: 2)
        #expect(lead([old, new]) == "new")
        #expect(lead([old, new, working]) == "working")
        #expect(lead([old, new, working, agent("ask", cwd: folder, reason: "question", at: 1)]) == "ask")
    }

    // MARK: To Do

    @Test func toDoHoldsTicketsWithoutASessionInOrder() {
        let tickets = [
            notion("ENG-1", "Inbound"), notion("ENG-2", "Someday"), notion("ENG-3", "Blocked"), notion("ENG-4", "In verification"),
            notion("ENG-5", "In review"), notion("ENG-6", "In progress"), notion("ENG-1000", "Ready"), notion("ENG-999", "Ready"),
            notion("ENG-1001", "Ready", due: 200), notion("ENG-1002", "Ready", due: 100), notion("ENG-100", "Ready"), notion("ENG-101", "Ready"),
        ]
        let columns = build([agent("a", prompt: "/ticket-verification ENG-100 ENG-101")], tickets: tickets)
        #expect(columns.first?.column == .toDo)
        #expect(ids(columns, .toDo) == [
            "ENG-1002", "ENG-1001", "ENG-999", "ENG-1000", "ENG-6", "ENG-5", "ENG-4", "ENG-3", "ENG-1", "ENG-2",
        ].map { "notion:\($0)" })
    }

    @Test func toDoIsHiddenWithoutTicketsAndEmptyUnderAFilter() throws {
        let agents = [agent("a", cwd: "/w/ENG-100"), agent("b")]
        #expect(build(agents).map(\.column) == BoardColumn.sessionColumns)
        // The filter hides the session of ENG-100, which still has one.
        let filtered = build(agents, tickets: [notion("ENG-100", "Ready"), notion("ENG-300", "Ready")], filter: { $0.sessionId == "b" })
        let toDo = try #require(filtered.first { $0.column == .toDo })
        #expect(toDo.items.isEmpty)
        #expect(toDo.hiddenCount == 1)
    }

    @Test func ungroupedIsTheSessionBoard() {
        let sessions = BoardModel.build(
            agents: [agent("a", cwd: "/w/ENG-100"), agent("b", cwd: "/w/ENG-100"), agent("c", prompt: "/morning")],
            children: { _ in [] }, snoozedIds: [], snoozedAt: [:], snoozeUntil: [:], cronSessionIds: [], dismissedClockIds: [],
            passesFilter: { $0.sessionId != "b" }
        )
        let columns = BoardGrouping.ungrouped(sessions)
        #expect(columns.map(\.column) == sessions.map(\.column))
        #expect(columns.map(\.hiddenCount) == sessions.map(\.hiddenCount))
        #expect(columns.map(\.items) == sessions.map { $0.cards.map(BoardItem.session) })
    }
}
