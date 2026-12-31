import AppKit
import SwiftUI
import Combine

final class BoardViewModel: ObservableObject {
    let store: AgentStore
    let tagStore: TagStore
    let themeConfig: ThemeConfig
    let inference: TagInferenceCoordinator?
    let history: SessionHistoryStore
    let conductor: ConductorStore
    let ticketStore: NotionTicketStore

    @Published var selectedColumn: BoardColumn = .needsAttention
    @Published var selectedRow: Int = 0
    /// The session being tagged: on a group its lead, which can change while the editor is open.
    @Published var tagEditorAgentId: String?
    /// The `BoardItem` being snoozed. A single session's item has its agent's id.
    @Published var snoozePickerAgentId: String?
    /// Highlighted row in whichever snooze menu is open, so arrows work the
    /// same way here as they do in the HUD.
    @Published var snoozeIndex: Int = 0
    /// The Conductor's snooze menu, opened by ⇧Z or a right-click on Snooze.
    @Published var isConductorSnoozeShown = false
    @Published var isTagManagerShown = false
    @Published var isHelpShown = false
    @Published var tagEditorIndex: Int = 0
    @Published var collapsedColumns: Set<BoardColumn> = BoardViewModel.loadCollapsedColumns() {
        didSet {
            UserDefaults.standard.set(collapsedColumns.map(\.rawValue).sorted(), forKey: "boardCollapsedColumns")
        }
    }
    @Published var closesAfterDeepLink: Bool = {
        UserDefaults.standard.object(forKey: "boardClosesAfterDeepLink") == nil
            ? true : UserDefaults.standard.bool(forKey: "boardClosesAfterDeepLink")
    }() {
        didSet { UserDefaults.standard.set(closesAfterDeepLink, forKey: "boardClosesAfterDeepLink") }
    }
    /// Off shows one card per session, with no folding and no To Do column.
    @Published var groupsByTicket: Bool = {
        UserDefaults.standard.object(forKey: "boardGroupsByTicket") == nil
            ? true : UserDefaults.standard.bool(forKey: "boardGroupsByTicket")
    }() {
        didSet { UserDefaults.standard.set(groupsByTicket, forKey: "boardGroupsByTicket") }
    }
    @Published var expandedItemIds: Set<String> = []
    @Published var historyRange: HistoryRange = {
        HistoryRange(rawValue: UserDefaults.standard.integer(forKey: "boardHistoryRange")) ?? .month
    }() {
        didSet { UserDefaults.standard.set(historyRange.rawValue, forKey: "boardHistoryRange") }
    }
    @Published var statsWindowHours: Int = {
        let v = UserDefaults.standard.integer(forKey: "boardStatsWindowHours")
        return v == 0 ? 24 : v
    }() {
        didSet { UserDefaults.standard.set(statsWindowHours, forKey: "boardStatsWindowHours") }
    }

    enum BoardMode: String, CaseIterable, Identifiable {
        case board, conductor, stats
        var id: String { rawValue }
        var title: String {
            switch self {
            case .board: return "Board"
            case .conductor: return "Conductor"
            case .stats: return "Stats"
            }
        }
        var number: Int {
            switch self {
            case .board: return 1
            case .conductor: return 2
            case .stats: return 3
            }
        }
    }

    @Published var mode: BoardMode = {
        BoardMode(rawValue: UserDefaults.standard.string(forKey: "boardMode") ?? "") ?? .board
    }() {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "boardMode") }
    }
    @Published var conductorIndex: Int = 0
    /// Nil follows the top of the queue; set so a re-sort never swaps the focused session.
    @Published var conductorPinnedId: String?
    @Published var isInstructionsShown = false
    @Published var conductorDraft: String = ""
    @Published var conductorDraftDirty = false
    /// question index → 1-based option
    @Published var conductorChoices: [Int: Int] = [:]
    @Published var conductorStatus: String?
    @Published var conductorSending = false

    private static func loadCollapsedColumns() -> Set<BoardColumn> {
        guard let raw = UserDefaults.standard.stringArray(forKey: "boardCollapsedColumns") else {
            return [.monitoring]
        }
        return Set(raw.compactMap(BoardColumn.init(rawValue:)))
    }

    func isCollapsed(_ column: BoardColumn) -> Bool { collapsedColumns.contains(column) }

    func toggleCollapsed(_ column: BoardColumn) {
        if collapsedColumns.contains(column) {
            collapsedColumns.remove(column)
        } else {
            collapsedColumns.insert(column)
            if selectedColumn == column { clampSelection(force: true) }
        }
    }

    var expandedColumns: [BoardItemColumn] { itemColumns.filter { !collapsedColumns.contains($0.column) } }

    var onOpenAgent: ((Agent) -> Void)?
    var onOpenLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var onClose: (() -> Void)?

    init(store: AgentStore, tagStore: TagStore, themeConfig: ThemeConfig, inference: TagInferenceCoordinator?, history: SessionHistoryStore, conductor: ConductorStore, ticketStore: NotionTicketStore = NotionTicketStore()) {
        self.store = store
        self.tagStore = tagStore
        self.themeConfig = themeConfig
        self.inference = inference
        self.history = history
        self.conductor = conductor
        self.ticketStore = ticketStore
    }

    var focusedConductorItem: ConductorItem? {
        let queue = conductor.queue
        if let pinned = conductorPinnedId, let item = queue.first(where: { $0.id == pinned }) { return item }
        guard conductorIndex >= 0, conductorIndex < queue.count else { return queue.first }
        return queue[conductorIndex]
    }

    func focusConductor(_ item: ConductorItem) {
        conductorIndex = conductor.queue.firstIndex { $0.id == item.id } ?? 0
        conductorPinnedId = item.id
        loadConductorProposal(item)
    }

    func moveConductorFocus(by delta: Int) {
        let queue = conductor.queue
        guard !queue.isEmpty else { return }
        let current = focusedConductorItem.flatMap { item in queue.firstIndex { $0.id == item.id } } ?? 0
        let next = min(max(0, current + delta), queue.count - 1)
        focusConductor(queue[next])
    }

    private func loadConductorProposal(_ item: ConductorItem) {
        conductorDraft = item.assessment?.action.kind == .reply ? (item.assessment?.action.text ?? "") : ""
        conductorDraftDirty = false
        conductorChoices = [:]
        if let option = item.assessment?.action.option, item.assessment?.action.kind == .choose {
            conductorChoices[0] = option
        }
    }

    /// Unpinned focus follows the top of the queue, but never mid-edit.
    func syncConductorFocus() {
        let queue = conductor.queue
        if queue.isEmpty {
            conductorIndex = 0; conductorPinnedId = nil; conductorDraft = ""; conductorDraftDirty = false; conductorChoices = [:]
            return
        }
        if let pinned = conductorPinnedId {
            if let index = queue.firstIndex(where: { $0.id == pinned }) {
                conductorIndex = index
                reloadProposalIfStale(queue[index])
                return
            }
            conductorPinnedId = nil
        }
        conductorIndex = 0
        reloadProposalIfStale(queue[0])
    }

    private func reloadProposalIfStale(_ item: ConductorItem) {
        guard !conductorDraftDirty else { return }
        let proposedText = item.assessment?.action.text ?? ""
        let proposedOption = item.assessment?.action.kind == .choose ? item.assessment?.action.option : nil
        if conductorDraft != proposedText || conductorChoices[0] != proposedOption {
            loadConductorProposal(item)
        }
    }

    func markConductorDraftEdited() {
        guard let item = focusedConductorItem else { return }
        if conductorDraft != (item.assessment?.action.text ?? "") {
            conductorDraftDirty = true
            conductorPinnedId = item.id
        }
    }

    func chooseConductorOption(question: Int, option: Int) {
        guard let item = focusedConductorItem else { return }
        conductorPinnedId = item.id
        conductorDraftDirty = true
        if conductorChoices[question] == option {
            conductorChoices.removeValue(forKey: question)
        } else {
            conductorChoices[question] = option
        }
    }

    func conductorOpen() {
        guard let item = focusedConductorItem else { return }
        open(item.card)
    }

    private func releaseConductorFocus() {
        conductorPinnedId = nil
        conductorDraft = ""
        conductorDraftDirty = false
        conductorChoices = [:]
        conductorIndex = 0
        syncConductorFocus()
    }

    func conductorSkip() {
        guard let item = focusedConductorItem else { return }
        conductor.skip(sessionId: item.agent.sessionId)
        releaseConductorFocus()
    }

    /// Opens the snooze menu on the focused session.
    func showConductorSnooze() {
        guard focusedConductorItem != nil else { return }
        snoozeIndex = 0
        isConductorSnoozeShown = true
    }

    func conductorSnooze(_ duration: SnoozeDuration) {
        isConductorSnoozeShown = false
        guard let item = focusedConductorItem, let agent = agent(id: item.card.id) else { return }
        store.snooze(agent, for: duration)
        releaseConductorFocus()
    }

    var conductorCanSend: Bool {
        guard let item = focusedConductorItem, SessionMessenger.canMessage(item.agent) else { return false }
        if !conductorDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !conductorChoices.isEmpty { return true }
        return item.assessment?.action.kind == .approve
    }

    func conductorSend() {
        guard let item = focusedConductorItem, let agent = agent(id: item.card.id) else { return }
        let kind = item.assessment?.action.kind ?? .open
        let text = conductorDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let questions = agent.pendingQuestions ?? []
        // Per-question answers: a chosen option, or the typed text through the
        // question's "Type something" slot (the UI appends it after the options).
        var selections: [SessionMessenger.Selection] = []
        if !questions.isEmpty, conductorChoices.isEmpty, !text.isEmpty, let first = questions.first {
            // "Chat about this" sits after "Type something" in Claude Code's menu.
            selections = [.chat(optionIndex: first.options.count + 2, text: text)]
        } else if !questions.isEmpty {
            let typed = conductorDraftDirty || questions.indices.contains { conductorChoices[$0] == nil } ? text : ""
            for (index, question) in questions.enumerated() {
                if let option = conductorChoices[index] {
                    selections.append(.option(option))
                } else if !typed.isEmpty {
                    selections.append(.typed(optionIndex: question.options.count + 1, text: typed))
                } else {
                    conductorStatus = "Choose an option for every question, or type an answer"
                    return
                }
            }
        }
        guard !conductorSending else { return }
        if kind == .approve, text.isEmpty, questions.isEmpty, agent.isPlanApproval {
            conductorStatus = "Plan approvals need a look — open the session"
            return
        }
        conductorSending = true
        conductorStatus = "Sending…"
        Task { @MainActor in
            defer { conductorSending = false }
            let result: Result<Void, Error>
            if !selections.isEmpty {
                result = await SessionMessenger.answer(selections: selections, to: agent)
            } else if kind == .approve && text.isEmpty {
                // The proposal was scored on a snapshot; never approve a prompt the model did not see.
                guard agent.status == .permission,
                      agent.lastToolUse == item.agent.lastToolUse,
                      agent.statusChangedAt == item.agent.statusChangedAt else {
                    conductorStatus = "Session changed since it was assessed — review before approving"
                    conductorSending = false
                    return
                }
                result = await SessionMessenger.approve(agent)
            } else {
                guard !text.isEmpty else { conductorStatus = "Nothing to send"; conductorSending = false; return }
                result = await SessionMessenger.send(text: text, to: agent)
            }
            switch result {
            case .success:
                conductorStatus = "Sent to \(store.displayName(for: agent))"
                conductor.skip(sessionId: agent.sessionId)
                releaseConductorFocus()
                if !questions.isEmpty, SessionMessenger.channel(for: agent) == .superset {
                    // Answering focused the terminal; come back unless the board closes on deep link.
                    if closesAfterDeepLink { onClose?() } else { NSApp.activate(ignoringOtherApps: true) }
                }
            case .failure(let error):
                conductorStatus = "Send failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Derived data

    /// One card per session. The board shows `itemColumns`.
    var columns: [BoardColumnData] {
        BoardModel.build(
            agents: store.topLevelAgents,
            children: { [store] id in store.children(of: id) },
            snoozedIds: store.snoozedSessionIds,
            snoozedAt: store.snoozedAt,
            snoozeUntil: store.snoozeUntil,
            indefiniteSnoozeIds: store.indefiniteSnoozeIds,
            cronSessionIds: store.cronSessionIds,
            dismissedClockIds: store.dismissedClockIds,
            orchestratedIds: store.orchestratedSessionIds,
            orchestrateOptedOutIds: store.orchestrateOptedOutIds,
            orchestrateUnits: store.orchestrateUnits,
            passesFilter: { [tagStore] agent in tagStore.matchesFilter(sessionId: agent.sessionId) }
        )
    }

    var itemColumns: [BoardItemColumn] {
        guard groupsByTicket else { return BoardGrouping.ungrouped(columns) }
        var ticketIds: [String: [String]] = [:]
        for agent in store.topLevelAgents {
            ticketIds[agent.id] = BoardGrouping.ticketIds(
                for: agent, unit: store.orchestrateUnits[agent.id], displayName: store.displayName(for: agent),
                branch: agent.cwd.flatMap { RepoInfo.resolve(cwd: $0)?.branch }
            )
        }
        return BoardGrouping.build(
            columns: columns, ticketIds: ticketIds, displayName: store.displayName(for:),
            tickets: ticketStore.tickets, isFiltered: tagStore.isFilterActive
        )
    }

    func items(in column: BoardColumn) -> [BoardItem] {
        itemColumns.first { $0.column == column }?.items ?? []
    }

    var selectedItem: BoardItem? { selectedItem(in: itemColumns) }

    /// Same as `selectedItem`, against an already-built board.
    func selectedItem(in columns: [BoardItemColumn]) -> BoardItem? {
        let list = columns.first { $0.column == selectedColumn }?.items ?? []
        guard selectedRow >= 0, selectedRow < list.count else { return nil }
        return list[selectedRow]
    }

    /// Live agent for an id (cards hold snapshots; actions want fresh state).
    func agent(id: String) -> Agent? {
        store.agents.first { $0.id == id }
    }

    // MARK: - Selection

    func resetSelection() {
        let all = expandedColumns.filter { !$0.items.isEmpty }
        // To Do is the first column, but Enter should open a session.
        if let first = all.first(where: { $0.column != .toDo }) ?? all.first {
            selectedColumn = first.column
        } else {
            selectedColumn = .needsAttention
        }
        selectedRow = 0
    }

    func clampSelection(force: Bool = false) {
        let count = items(in: selectedColumn).count
        if count == 0 || force || collapsedColumns.contains(selectedColumn) {
            if let other = expandedColumns.first(where: { !$0.items.isEmpty }) {
                selectedColumn = other.column
                selectedRow = 0
            } else {
                selectedRow = 0
            }
        } else if selectedRow >= count {
            selectedRow = count - 1
        }
    }

    func select(_ item: BoardItem) {
        selectedColumn = item.column
        selectedRow = items(in: item.column).firstIndex { $0.id == item.id } ?? 0
    }

    func moveRow(by delta: Int) {
        let count = items(in: selectedColumn).count
        guard count > 0 else { return }
        selectedRow = min(max(0, selectedRow + delta), count - 1)
    }

    func moveColumn(by direction: Int) {
        let order = BoardColumn.allCases
        guard let current = order.firstIndex(of: selectedColumn) else { return }
        let all = expandedColumns
        for step in 1..<order.count {
            let index = (current + direction * step + order.count * step) % order.count
            let column = order[index]
            if let data = all.first(where: { $0.column == column }), !data.items.isEmpty {
                selectedColumn = column
                selectedRow = min(selectedRow, data.items.count - 1)
                return
            }
        }
    }

    // MARK: - Actions

    func open(_ card: BoardCard) {
        let agent = agent(id: card.id) ?? card.agent
        DebugLog.shared.log("Board open agent: \(agent.sessionId)")
        onOpenAgent?(agent)
    }

    func open(_ item: BoardItem) {
        if case .notionTicket(let ticket) = item { onOpenLink(ticket.url) }
        if let lead = item.lead { open(lead) }
    }

    func openSelected() {
        guard let item = selectedItem else { return }
        open(item)
    }

    func isExpanded(_ item: BoardItem) -> Bool { expandedItemIds.contains(item.id) }

    func toggleExpanded(_ item: BoardItem) {
        guard item.isExpandable else { return }
        if expandedItemIds.remove(item.id) == nil { expandedItemIds.insert(item.id) }
    }

    /// Keeps the selection on the same session.
    func toggleGrouping() {
        let lead = selectedItem?.lead
        tagEditorAgentId = nil
        snoozePickerAgentId = nil
        groupsByTicket.toggle()
        let visible = expandedColumns.flatMap(\.items)
        if let lead, let item = visible.first(where: { $0.sessions.contains { $0.id == lead.id } }) {
            select(item)
        } else {
            clampSelection()
        }
    }

    func toggleTagEditor(for card: BoardCard) {
        snoozePickerAgentId = nil
        if tagEditorAgentId == card.id {
            tagEditorAgentId = nil
            return
        }
        // Start on the first inferred tag so Enter confirms it; otherwise the first tag.
        let tags = tagStore.tags
        let inferredIndex = tags.firstIndex { tagStore.source(of: $0.id, on: card.agent.sessionId) == .inferred }
        tagEditorIndex = inferredIndex ?? 0
        tagEditorAgentId = card.id
    }

    func toggleSnoozePicker(for item: BoardItem) {
        guard !item.sessions.isEmpty else { return }
        tagEditorAgentId = nil
        snoozeIndex = 0
        snoozePickerAgentId = snoozePickerAgentId == item.id ? nil : item.id
    }

    /// Arrows / J K move the highlight, Return picks it, 1–N picks directly.
    /// Returns true when the key was consumed by the menu.
    private func handleSnoozeMenuKey(_ event: NSEvent, chars: String, select: (SnoozeDuration) -> Void) -> Bool {
        let options = SnoozeDuration.allCases
        switch event.keyCode {
        case Key.up: snoozeIndex = max(0, snoozeIndex - 1); return true
        case Key.down: snoozeIndex = min(options.count - 1, snoozeIndex + 1); return true
        case Key.returnKey: select(options[min(snoozeIndex, options.count - 1)]); return true
        default: break
        }
        switch chars {
        case "k": snoozeIndex = max(0, snoozeIndex - 1); return true
        case "j": snoozeIndex = min(options.count - 1, snoozeIndex + 1); return true
        default: break
        }
        if let digit = chars.first, let num = Int(String(digit)), num >= 1, num <= options.count {
            select(options[num - 1])
            return true
        }
        return false
    }

    /// Every snooze on the board goes through here: one session, or all sessions of a group.
    func snooze(_ item: BoardItem, for duration: SnoozeDuration) {
        // The one-key snooze must not shorten a longer snooze already set on one of the sessions.
        let targets = duration == .untilNextMessage ? item.sessions.filter { !store.snoozedSessionIds.contains($0.id) } : item.sessions
        targets.forEach { snooze($0, for: duration) }
    }

    func unsnooze(_ item: BoardItem) {
        item.sessions.filter(\.isSnoozed).forEach(unsnooze)
    }

    /// Hands every worker of the card back to the user when the orchestrator drives
    /// any of them, otherwise back to the orchestrator.
    func toggleOrchestrated(_ item: BoardItem) {
        let driven = item.sessions.filter { $0.column == .orchestrated }
        (driven.isEmpty ? item.sessions.filter(\.isOrchestrateWorker) : driven).forEach(toggleOrchestrated)
    }

    func dismiss(_ item: BoardItem) {
        item.sessions.forEach(dismiss)
    }

    func snooze(_ card: BoardCard, for duration: SnoozeDuration) {
        guard let agent = agent(id: card.id) else { return }
        store.snooze(agent, for: duration)
        snoozePickerAgentId = nil
        tagEditorAgentId = nil
    }

    /// Callers ignore key repeats: the selection moves on after a snooze, so a
    /// held key would snooze the whole column and then dismiss snoozed cards.
    private func snoozeKey(on item: BoardItem, mods: NSEvent.ModifierFlags) {
        if mods.contains(.shift) { toggleSnoozePicker(for: item) } else { snooze(item, for: .untilNextMessage) }
    }

    func unsnooze(_ card: BoardCard) {
        guard let agent = agent(id: card.id) else { return }
        store.unsnooze(agent)
    }

    /// Takes an orchestrated worker back from its orchestrator, or hands it back.
    func toggleOrchestrated(_ card: BoardCard) {
        guard let agent = agent(id: card.id) else { return }
        if card.column == .orchestrated {
            store.stopOrchestrating(agent)
        } else {
            store.resumeOrchestrating(agent)
        }
    }

    func dismiss(_ card: BoardCard) {
        guard let agent = agent(id: card.id) else { return }
        store.dismiss(agent)
    }

    func toggleTag(_ tagId: String, on card: BoardCard) {
        tagStore.toggleTag(tagId, on: card.agent.sessionId)
    }

    func confirmInferredTags(on card: BoardCard) {
        for (tag, source) in tagStore.resolvedTags(for: card.agent.sessionId) where source == .inferred {
            tagStore.confirmTag(tag.id, on: card.agent.sessionId)
        }
    }

    func reinfer(_ card: BoardCard) {
        guard let agent = agent(id: card.id) else { return }
        inference?.infer(agent, force: true)
    }

    func toggleFilter(at index: Int) {
        let tags = tagStore.tags
        guard index >= 0, index < tags.count else { return }
        tagStore.toggleFilter(tagId: tags[index].id)
        clampSelection()
    }

    func closeOverlays() {
        tagEditorAgentId = nil
        snoozePickerAgentId = nil
        isTagManagerShown = false
        isHelpShown = false
        isInstructionsShown = false
    }

    // MARK: - Keyboard

    private enum Key {
        static let escape: UInt16 = 53
        static let returnKey: UInt16 = 36
        static let tab: UInt16 = 48
        static let delete: UInt16 = 51
        static let left: UInt16 = 123
        static let right: UInt16 = 124
        static let down: UInt16 = 125
        static let up: UInt16 = 126
    }

    @discardableResult
    func handleKey(_ event: NSEvent, isEditingText: Bool) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        let plain = mods.isEmpty
        let chars = event.charactersIgnoringModifiers ?? ""

        // Before the `isEditingText` guard so these work while a text field has focus.
        if mods == [.command], let digit = chars.first, let number = Int(String(digit)),
           let target = BoardMode.allCases.first(where: { $0.number == number }) {
            mode = target
            return true
        }
        if mode == .conductor {
            if event.keyCode == Key.returnKey, mods.contains(.command) {
                conductorSend()
                return true
            }
            if mods == [.option], let digit = chars.first, let number = Int(String(digit)), number >= 1,
               let first = focusedConductorItem?.agent.pendingQuestions?.first, number <= first.options.count {
                conductorChoices[0] = number
                if let item = focusedConductorItem { conductorPinnedId = item.id }
                conductorSend()
                return true
            }
        }
        if isEditingText {
            return false
        }

        if isHelpShown {
            if event.keyCode == Key.escape || chars == "?" { isHelpShown = false }
            return true
        }
        if mode == .stats {
            if event.keyCode == Key.escape { mode = .board; return true }
            guard plain else { return false }
            switch chars {
            case "1": statsWindowHours = 24
            case "2": statsWindowHours = 168
            case "3": historyRange = .week
            case "4": historyRange = .month
            case "5": historyRange = .quarter
            case "b": mode = .board
            case "d": mode = .conductor
            case "?": isHelpShown = true
            default: return false
            }
            return true
        }
        if mode == .conductor {
            if isConductorSnoozeShown {
                if event.keyCode == Key.escape { isConductorSnoozeShown = false; return true }
                _ = handleSnoozeMenuKey(event, chars: chars, select: { self.conductorSnooze($0) })
                return true
            }
            switch event.keyCode {
            case Key.escape: mode = .board; return true
            case Key.returnKey:
                if mods.contains(.command) { conductorSend() } else { conductorOpen() }
                return true
            case Key.up: moveConductorFocus(by: -1); return true
            case Key.down: moveConductorFocus(by: 1); return true
            default: break
            }
            if plain, let digit = chars.first, let number = Int(String(digit)), number >= 1,
               let questions = focusedConductorItem?.agent.pendingQuestions, let first = questions.first,
               number <= first.options.count {
                chooseConductorOption(question: 0, option: number)
                return true
            }
            switch chars {
            case "k": moveConductorFocus(by: -1)
            case "j": moveConductorFocus(by: 1)
            case "s": conductorSkip()
            case "z", "Z":
                // ⌘Z is the undo reflex after a wrong snooze; it must not snooze the next session.
                guard mods.isDisjoint(with: [.command, .control, .option]) else { return false }
                if event.isARepeat { return true }
                if mods.contains(.shift) { showConductorSnooze() } else { conductorSnooze(.untilNextMessage) }
            case "i": isInstructionsShown = true
            case "r": conductor.reassessAll()
            case "b": mode = .board
            case "y": mode = .stats
            case "?": isHelpShown = true
            default: return false
            }
            return true
        }
        if isTagManagerShown {
            if event.keyCode == Key.escape { isTagManagerShown = false; return true }
            return false
        }
        if let id = snoozePickerAgentId {
            if event.keyCode == Key.escape { snoozePickerAgentId = nil; return true }
            if let item = item(id: id), handleSnoozeMenuKey(event, chars: chars, select: { self.snooze(item, for: $0) }) {
                return true
            }
            return true
        }
        if let id = tagEditorAgentId {
            if event.keyCode == Key.escape { tagEditorAgentId = nil; return true }
            guard let card = card(id: id) else { tagEditorAgentId = nil; return true }
            if let digit = chars.first, let num = Int(String(digit)), num >= 1, num <= tagStore.tags.count {
                toggleTag(tagStore.tags[num - 1].id, on: card)
                return true
            }
            let tagCount = tagStore.tags.count
            switch event.keyCode {
            case Key.up: tagEditorIndex = max(0, tagEditorIndex - 1); return true
            case Key.down: tagEditorIndex = min(tagCount - 1, tagEditorIndex + 1); return true
            case Key.returnKey:
                if tagEditorIndex < tagCount { toggleTag(tagStore.tags[tagEditorIndex].id, on: card) }
                return true
            default: break
            }
            switch chars.lowercased() {
            case "k": tagEditorIndex = max(0, tagEditorIndex - 1)
            case "j": tagEditorIndex = min(tagCount - 1, tagEditorIndex + 1)
            case " ": if tagEditorIndex < tagCount { toggleTag(tagStore.tags[tagEditorIndex].id, on: card) }
            case "r": reinfer(card)
            case "c":
                confirmInferredTags(on: card)
                tagEditorAgentId = nil
            case "m": tagEditorAgentId = nil; isTagManagerShown = true
            default: break
            }
            return true
        }

        switch event.keyCode {
        case Key.escape:
            onClose?()
            return true
        case Key.returnKey:
            openSelected()
            return true
        case Key.tab:
            moveColumn(by: mods.contains(.shift) ? -1 : 1)
            return true
        case Key.left: moveColumn(by: -1); return true
        case Key.right: moveColumn(by: 1); return true
        case Key.up: moveRow(by: -1); return true
        case Key.down: moveRow(by: 1); return true
        case Key.delete:
            if let item = selectedItem, !event.isARepeat {
                if item.column == .snoozed { dismiss(item) } else { snoozeKey(on: item, mods: mods) }
            }
            return true
        default:
            break
        }

        guard plain || mods == [.shift] else { return false }
        switch chars {
        case "h": moveColumn(by: -1)
        case "l": moveColumn(by: 1)
        case "k": moveRow(by: -1)
        case "j": moveRow(by: 1)
        case "t":
            if let card = selectedItem?.lead { toggleTagEditor(for: card) }
        case "e":
            if let item = selectedItem { toggleExpanded(item) }
        case "g":
            toggleGrouping()
        case "s", "S":
            if let item = selectedItem, !event.isARepeat {
                if item.column != .snoozed { snoozeKey(on: item, mods: mods) } else if plain { unsnooze(item) }
            }
        case "u":
            if let item = selectedItem { unsnooze(item) }
        case "o":
            if let item = selectedItem { toggleOrchestrated(item) }
        case "m":
            isTagManagerShown = true
        case "c":
            toggleCollapsed(selectedColumn)
        case "y":
            mode = .stats
        case "d":
            mode = .conductor
        case "n":
            tagStore.toggleUntaggedFilter()
            clampSelection()
        case "0":
            tagStore.clearFilter()
            clampSelection()
        case "1", "2", "3", "4", "5", "6", "7", "8", "9":
            toggleFilter(at: Int(chars)! - 1)
        case "?":
            isHelpShown = true
        default:
            return false
        }
        return true
    }

    private func card(id: String) -> BoardCard? {
        for column in columns {
            if let card = column.cards.first(where: { $0.id == id }) { return card }
        }
        return nil
    }

    private func item(id: String) -> BoardItem? {
        itemColumns.lazy.flatMap(\.items).first { $0.id == id }
    }
}
