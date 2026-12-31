import Foundation

/// What a session does for its ticket.
enum SessionRole: Equatable {
    case work, stagingCheck, productionCheck

    init(_ agent: Agent) {
        let folder = agent.cwd.map { ($0 as NSString).lastPathComponent.lowercased() } ?? ""
        switch SlashCommand(prompt: agent.firstPrompt)?.name {
        case "verify-ticket-staging": self = .stagingCheck
        case "ticket-verification": self = .productionCheck
        // Resumed checks lose their first prompt, so the folder name decides.
        case _ where folder.hasPrefix("verify-staging-"): self = .stagingCheck
        case _ where folder.hasPrefix("verify-eng-"): self = .productionCheck
        default: self = .work
        }
    }

    var label: String? {
        switch self {
        case .work: return nil
        case .stagingCheck: return "Staging check"
        case .productionCheck: return "Production check"
        }
    }
}

/// Why a session waits for the user, most urgent first.
enum SessionNeed: Int, Comparable {
    case permission, answer, error, interrupted

    static func < (a: SessionNeed, b: SessionNeed) -> Bool { a.rawValue < b.rawValue }
}

extension BoardCard {
    var isSnoozed: Bool { column == .snoozed }

    /// When the session last started or finished something. `enteredAt` is the
    /// snooze time on snoozed cards, and `updatedAt` moves with every tool call.
    var changedAt: Date {
        Date(timeIntervalSince1970: TimeInterval(agent.statusChangedAt ?? agent.updatedAt) / 1000)
    }

    /// Ignores the snooze, so a snoozed question is still known to be one.
    var need: SessionNeed? {
        let awake = isSnoozed ? BoardModel.column(
            for: agent, effectiveStatus: effectiveStatus, isSnoozed: false,
            isClockBearing: isClockBearing, isOrchestrated: isOrchestrateWorker
        ) : column
        guard awake == .needsAttention else { return nil }
        if effectiveStatus == .permission { return agent.isAskingQuestion ? .answer : .permission }
        if agent.isInterrupted { return .interrupted }
        return agent.toolFailure != nil || agent.isAPIError ? .error : .answer
    }

    /// The last message as plain text. Unlike `Agent.notificationMessage` it drops link
    /// addresses, which would fill the card, and keeps the `#` of pull request numbers.
    var resultText: String? {
        let text = (agent.rawLastMessage ?? agent.lastMessage ?? "")
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)\s]*\)?"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^(#{1,6}|>)\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*|`"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\n\s*"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(600))
    }
}

/// The one thing a ticket waits on.
enum NextStep: Equatable {
    case attention(SessionNeed)
    case merge([PullRequest])
    case watcherStopped([PullRequest])
    case working
    case waitingOnPullRequest([PullRequest])
    case waitingOnReview
    case waitingForVerification
    case blocked
    case scheduled
    case orchestrated
    case finished(SessionRole)

    var text: String {
        switch self {
        case .attention(.permission): return "Needs your permission"
        case .attention(.answer): return "Needs your answer"
        case .attention(.error): return "Hit an error"
        case .attention(.interrupted): return "Interrupted, tell it how to go on"
        case .merge(let prs): return "Ready to merge \(Self.list(prs))"
        case .watcherStopped(let prs): return "PR watcher stopped on \(Self.list(prs))"
        case .working: return "Working"
        case .waitingOnPullRequest(let prs): return "Waiting on \(Self.list(prs))"
        case .waitingOnReview: return "Waiting on review"
        case .waitingForVerification: return "Waiting for verification"
        case .blocked: return "Blocked"
        case .scheduled: return "Waiting for its next check"
        case .orchestrated: return "Driven by its orchestrator"
        case .finished(let role):
            return role.label.map { "\($0) finished, read the result" } ?? "Finished, your turn"
        }
    }

    private static func list(_ prs: [PullRequest]) -> String {
        switch prs.count {
        case 0...2: return prs.map(\.label).joined(separator: " and ")
        default: return "\(prs[0].label) and \(prs.count - 1) more"
        }
    }
}

/// The sessions that work on one ticket.
struct TicketGroup: Equatable {
    let ticketId: String
    /// Other tickets its sessions name, such as those verified together with this one.
    let otherTicketIds: [String]
    let notion: NotionTicket?
    let title: String
    /// Oldest first, so rows keep their place while sessions change state.
    let sessions: [BoardCard]
    let lead: BoardCard
    let watches: [PullRequestWatch]
    let nextStep: NextStep
    let column: BoardColumn
    let enteredAt: Date
}

/// The runs of one automation. Runs that need the user are not in here.
struct AutomationGroup: Equatable {
    let automation: Automation
    /// Newest first.
    let runs: [BoardCard]
    let column: BoardColumn
    let enteredAt: Date

    var isWorking: Bool { runs.contains { $0.column == .working } }
    /// The newest run with a result to show; a run in progress has none yet.
    var latestResult: BoardCard { runs.first { $0.column != .working } ?? runs[0] }
    var otherRuns: [BoardCard] { runs.filter { $0.id != latestResult.id } }
}

/// One card on the board.
enum BoardItem: Identifiable, Equatable {
    case session(BoardCard)
    case ticket(TicketGroup)
    case automation(AutomationGroup)
    case notionTicket(NotionTicket)

    /// A single session keeps its agent id; the prefixes cannot clash with one.
    var id: String {
        switch self {
        case .session(let card): return card.id
        case .ticket(let group): return "ticket:\(group.ticketId)"
        case .automation(let group): return "automation:\(group.automation.id)"
        case .notionTicket(let ticket): return "notion:\(ticket.id)"
        }
    }

    var column: BoardColumn {
        switch self {
        case .session(let card): return card.column
        case .ticket(let group): return group.column
        case .automation(let group): return group.column
        case .notionTicket: return .toDo
        }
    }

    /// Empty for a ticket nobody works on.
    var sessions: [BoardCard] {
        switch self {
        case .session(let card): return [card]
        case .ticket(let group): return group.sessions
        case .automation(let group): return group.runs
        case .notionTicket: return []
        }
    }

    /// The session that Enter, a click, and the tag key act on.
    var lead: BoardCard? {
        switch self {
        case .session(let card): return card
        case .ticket(let group): return group.lead
        case .automation(let group): return BoardGrouping.lead(of: group.runs)
        case .notionTicket: return nil
        }
    }

    var isExpandable: Bool {
        switch self {
        case .ticket: return true
        case .automation(let group): return group.runs.count > 1
        case .session, .notionTicket: return false
        }
    }

    fileprivate var enteredAt: Date {
        switch self {
        case .session(let card): return card.enteredAt
        case .ticket(let group): return group.enteredAt
        case .automation(let group): return group.enteredAt
        case .notionTicket: return .distantPast
        }
    }
}

struct BoardItemColumn: Identifiable, Equatable {
    let column: BoardColumn
    let items: [BoardItem]
    let hiddenCount: Int

    var id: BoardColumn { column }
}

/// Turns the per-session board into one card per ticket and per automation.
enum BoardGrouping {
    /// The board with grouping off: one card per session.
    static func ungrouped(_ columns: [BoardColumnData]) -> [BoardItemColumn] {
        columns.map { BoardItemColumn(column: $0.column, items: $0.cards.map(BoardItem.session), hiddenCount: $0.hiddenCount) }
    }

    /// - Parameters:
    ///   - ticketIds: from `ticketIds(for:…)`, by agent id, for every live session, also those the tag filter hides.
    ///   - isFiltered: whether a tag filter is on. Tickets have no tags, so it hides them.
    static func build(
        columns: [BoardColumnData],
        ticketIds: [String: [String]],
        displayName: (Agent) -> String,
        tickets: [String: NotionTicket] = [:],
        isFiltered: Bool = false
    ) -> [BoardItemColumn] {
        var items: [BoardItem] = []
        var runs: [String: [BoardCard]] = [:]
        var byTicket: [String: [BoardCard]] = [:]
        for card in columns.flatMap(\.cards) {
            if let automation = Automation.running(in: card.agent) {
                if card.need == nil {
                    runs[automation.id, default: []].append(card)
                } else {
                    items.append(.session(card))
                }
            } else if let ticketId = ticketIds[card.id]?.first {
                byTicket[ticketId, default: []].append(card)
            } else {
                items.append(.session(card))
            }
        }
        for automation in Automation.all {
            if let runs = runs[automation.id] { items.append(.automation(group(automation, runs: runs))) }
        }
        for (ticketId, sessions) in byTicket {
            items.append(.ticket(group(
                ticketId, sessions: sessions, ticketIds: ticketIds, notion: tickets[ticketId], displayName: displayName
            )))
        }

        let byColumn = Dictionary(grouping: items, by: \.column)
        var result = columns.map { data in
            let sorted = (byColumn[data.column] ?? []).sorted { ($0.enteredAt, $0.id) < ($1.enteredAt, $1.id) }
            return BoardItemColumn(column: data.column, items: sorted, hiddenCount: data.hiddenCount)
        }
        if !tickets.isEmpty {
            let live = Set(ticketIds.values.joined())
            let open = toDoOrder(tickets.values.filter { !live.contains($0.id) })
            result.insert(BoardItemColumn(
                column: .toDo, items: isFiltered ? [] : open.map(BoardItem.notionTicket), hiddenCount: isFiltered ? open.count : 0
            ), at: 0)
        }
        return result
    }

    /// The tickets a session works on, the one it belongs to first. Empty for automation
    /// runs: they mention tickets but belong to none.
    static func ticketIds(for agent: Agent, unit: OrchestrateUnit?, displayName: String, branch: String?) -> [String] {
        guard Automation.running(in: agent) == nil else { return [] }
        let ids = TicketID.resolve(from: [unit?.ticket, displayName, branch, agent.cwd])
        // Other prompts mention tickets the session does not work on.
        return ids.isEmpty ? SlashCommand(prompt: agent.firstPrompt)?.ticketIds ?? [] : ids
    }

    /// The session that needs the user, else one that is working, else the last to finish.
    static func lead(of cards: [BoardCard]) -> BoardCard {
        func rank(_ card: BoardCard) -> (Int, Int, Int, TimeInterval, String) {
            (
                card.isSnoozed ? 1 : 0, card.need?.rawValue ?? Int.max, card.column == .working ? 0 : 1,
                -card.changedAt.timeIntervalSince1970, card.id
            )
        }
        return cards.min { rank($0) < rank($1) }!
    }

    // MARK: - Automations

    private static func group(_ automation: Automation, runs: [BoardCard]) -> AutomationGroup {
        let runs = runs.sorted { ($0.changedAt, $0.id) > ($1.changedAt, $1.id) }
        let workingSince = runs.filter { $0.column == .working }.map(\.enteredAt).min()
        return AutomationGroup(
            automation: automation, runs: runs,
            column: workingSince == nil ? runs[0].column : .working,
            enteredAt: workingSince ?? runs[0].enteredAt
        )
    }

    // MARK: - Tickets

    private static func group(
        _ ticketId: String, sessions: [BoardCard], ticketIds: [String: [String]],
        notion: NotionTicket?, displayName: (Agent) -> String
    ) -> TicketGroup {
        let sessions = sessions.sorted {
            ($0.agent.createdAt ?? $0.agent.updatedAt, $0.id) < ($1.agent.createdAt ?? $1.agent.updatedAt, $1.id)
        }
        let lead = lead(of: sessions)
        let awake = sessions.filter { !$0.isSnoozed }
        let step = nextStep(sessions: awake.isEmpty ? sessions : awake, lead: lead, notionStatus: notion?.status)
        let (column, enteredAt) = placement(awake: awake, sessions: sessions)
        var others: [String] = []
        for id in sessions.flatMap({ ticketIds[$0.id] ?? [] }) where id != ticketId && !others.contains(id) { others.append(id) }
        return TicketGroup(
            ticketId: ticketId, otherTicketIds: others, notion: notion, title: notion?.title ?? displayName(lead.agent),
            sessions: sessions, lead: lead, watches: mergedWatches(sessions.flatMap(\.agent.pullRequestWatches)),
            nextStep: step, column: column, enteredAt: enteredAt
        )
    }

    private static func placement(awake: [BoardCard], sessions: [BoardCard]) -> (BoardColumn, Date) {
        let urgency: [BoardColumn] = [.needsAttention, .working, .monitoring, .orchestrated, .idle]
        guard let column = urgency.first(where: { column in awake.contains { $0.column == column } }) else {
            return (.snoozed, sessions.map(\.enteredAt).max() ?? .distantPast)
        }
        let times = awake.filter { $0.column == column }.map(\.enteredAt)
        // A ticket goes idle when its last session does, but needs the user from the first question on.
        let enteredAt = (column == .idle ? times.max() : times.min()) ?? .distantPast
        let isMergeable = !pullRequests(stepWatches(awake), .readyToMerge).isEmpty
        return (isMergeable && [.idle, .monitoring].contains(column) ? .needsAttention : column, enteredAt)
    }

    private static func nextStep(sessions: [BoardCard], lead: BoardCard, notionStatus: String?) -> NextStep {
        if let need = sessions.compactMap(\.need).min() { return .attention(need) }
        let watches = stepWatches(sessions)
        let ready = pullRequests(watches, .readyToMerge)
        if !ready.isEmpty { return .merge(ready) }
        let stopped = pullRequests(watches, .stopped)
        if !stopped.isEmpty { return .watcherStopped(stopped) }
        if sessions.contains(where: { $0.column == .working }) { return .working }
        let watching = pullRequests(watches, .watching)
        if !watching.isEmpty { return .waitingOnPullRequest(watching) }
        switch notionStatus.map(normalized) {
        case "in review": return .waitingOnReview
        case "in verification": return .waitingForVerification
        case "blocked": return .blocked
        default: break
        }
        switch lead.column {
        case .monitoring: return .scheduled
        case .orchestrated: return .orchestrated
        default: return .finished(SessionRole(lead.agent))
        }
    }

    /// A pull request the user only reviews is its author's to merge.
    private static func stepWatches(_ sessions: [BoardCard]) -> [PullRequestWatch] {
        mergedWatches(sessions.flatMap { card in
            let isReview = ConductorStore.isCodeReviewSession(card.agent)
            return card.agent.pullRequestWatches.filter { !(isReview && $0.state == .readyToMerge) }
        })
    }

    /// One watch per pull request. A running one wins, as in `PullRequestWatchLoader`.
    private static func mergedWatches(_ watches: [PullRequestWatch]) -> [PullRequestWatch] {
        let precedence: [PullRequestWatch.State] = [.watching, .readyToMerge, .stopped]
        var merged: [PullRequestWatch] = []
        for watch in precedence.flatMap({ state in watches.filter { $0.state == state } })
        where !merged.contains(where: { $0.pullRequest == watch.pullRequest }) {
            merged.append(watch)
        }
        return merged
    }

    private static func pullRequests(_ watches: [PullRequestWatch], _ state: PullRequestWatch.State) -> [PullRequest] {
        watches.filter { $0.state == state }.map(\.pullRequest)
    }

    // MARK: - To Do

    private static let toDoStatuses = ["ready", "in progress", "in review", "in verification", "blocked", "inbound"]

    static func toDoOrder(_ tickets: [NotionTicket]) -> [NotionTicket] {
        func rank(_ ticket: NotionTicket) -> (Int, String, Date) {
            let status = normalized(ticket.status)
            return (toDoStatuses.firstIndex(of: status) ?? toDoStatuses.count, status, ticket.dueDate ?? .distantFuture)
        }
        return tickets.sorted { a, b in
            let (rankA, rankB) = (rank(a), rank(b))
            // Numeric, so ENG-999 comes before ENG-1000.
            return rankA == rankB ? a.id.compare(b.id, options: .numeric) == .orderedAscending : rankA < rankB
        }
    }

    private static func normalized(_ status: String) -> String {
        status.trimmingCharacters(in: .whitespaces).lowercased()
    }
}
