import Testing
import Foundation
import AppKit
@testable import ClaudeBlobsLib

/// Serialized because the grouping setting lives in `UserDefaults`.
@Suite("Grouped board keys", .serialized)
struct BoardGroupingKeysTests {
    private static let returnKey: UInt16 = 36, down: UInt16 = 125, right: UInt16 = 124, delete: UInt16 = 51

    /// Two sessions on ENG-100, one of them asking; two finished automation runs; one loose session.
    private func makeModel(tickets: [NotionTicket] = [], grouped: Bool = true) throws -> (BoardViewModel, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("group-\(UUID().uuidString)")
        let status = dir.appendingPathComponent("status")
        try FileManager.default.createDirectory(at: status, withIntermediateDirectories: true)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let sessions: [(id: String, folder: String, reason: String, prompt: String)] = [
            ("ask", "ENG-100-api", "question", "Go"), ("done", "ENG-100-web", "done", "Go"),
            ("run1", "a", "done", "/watch-verification"), ("run2", "b", "done", "/watch-verification"),
            ("loose", "c", "done", "Go"),
        ]
        for (index, session) in sessions.enumerated() {
            let at = now + Int64(index)
            try """
            {"sessionId":"\(session.id)","pid":\(index + 1),"cwd":"\(dir.path)/\(session.folder)","status":"waiting",\
            "waitReason":"\(session.reason)","firstPrompt":"\(session.prompt)","updatedAt":\(at),"statusChangedAt":\(at),"createdAt":\(at)}
            """.write(to: status.appendingPathComponent("\(session.id).json"), atomically: true, encoding: .utf8)
        }
        let model = BoardViewModel(
            store: AgentStore(statusDirectory: status, enableWatcher: false, isProcessAlive: { _ in true }, isHeadlessInvocation: { _ in false }),
            tagStore: TagStore(fileURL: dir.appendingPathComponent("tags.json")), themeConfig: ThemeConfig(), inference: nil,
            history: SessionHistoryStore(fileURL: dir.appendingPathComponent("history.json")),
            conductor: ConductorStore(fileURL: dir.appendingPathComponent("conductor.json"), settleSeconds: 0) { _ in "{}" },
            ticketStore: NotionTicketStore(tickets: Dictionary(uniqueKeysWithValues: tickets.map { ($0.id, $0) }))
        )
        model.mode = .board
        model.collapsedColumns = []
        model.groupsByTicket = grouped
        model.resetSelection()
        return (model, status)
    }

    private func press(_ model: BoardViewModel, _ chars: String = "", code: UInt16 = 0, mods: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
        )!
        model.handleKey(event, isEditingText: false)
    }

    private let open = NotionTicket(id: "ENG-300", title: "Open", status: "Ready", url: URL(string: "https://example.com/300")!)

    @Test func arrowsWalkGroupedCardsAndReturnOpensTheLead() throws {
        let (model, _) = try makeModel(tickets: [open])
        var opened: [String] = [], links: [URL] = []
        model.onOpenAgent = { opened.append($0.sessionId) }
        model.onOpenLink = { links.append($0) }

        #expect(model.selectedItem?.id == "automation:watch-verification-")
        press(model, "\r", code: Self.returnKey)
        press(model, code: Self.down)
        #expect(model.selectedItem?.id == "claude-code:loose")
        press(model, code: Self.down)
        #expect(model.selectedItem?.id == "claude-code:loose")
        press(model, code: Self.right)
        #expect(model.selectedItem?.id == "ticket:ENG-100")
        press(model, "\r", code: Self.returnKey)
        press(model, code: Self.right)
        #expect(model.selectedItem?.id == "notion:ENG-300")
        press(model, "\r", code: Self.returnKey)
        #expect(opened == ["run2", "ask"])
        #expect(links == [open.url])
    }

    @Test func snoozeTagAndDismissDoNothingOnAnOpenTicket() throws {
        let (model, status) = try makeModel(tickets: [open])
        model.select(.notionTicket(open))
        for key in ["s", "t", "u", "e", "o"] { press(model, key) }
        press(model, code: Self.delete)
        #expect(model.snoozePickerAgentId == nil)
        #expect(model.tagEditorAgentId == nil)
        #expect(model.expandedItemIds.isEmpty)
        #expect(model.store.snoozedSessionIds.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: status.path).count == 5)
    }

    @Test func groupSnoozesWakesAndDismissesTogether() throws {
        let (model, status) = try makeModel()
        press(model, code: Self.right)
        press(model, "S", mods: [.shift])
        #expect(model.snoozePickerAgentId == "ticket:ENG-100")
        press(model, "2")
        #expect(model.store.snoozedSessionIds == ["claude-code:ask", "claude-code:done"])
        #expect(model.store.snoozeUntil.count == 2)
        #expect(model.snoozePickerAgentId == nil)

        // One wakes on its own: the card comes back, and U wakes the rest.
        let ask = try #require(model.agent(id: "claude-code:ask"))
        model.store.unsnooze(ask)
        let partly = try #require(model.items(in: .needsAttention).first)
        #expect(partly.sessions.filter(\.isSnoozed).map(\.agent.sessionId) == ["done"])
        model.select(partly)
        press(model, "u")
        #expect(model.store.snoozedSessionIds.isEmpty)

        model.snooze(partly, for: .untilNextMessage)
        model.select(try #require(model.items(in: .snoozed).first))
        press(model, "s")
        #expect(model.store.snoozedSessionIds.isEmpty)

        model.snooze(partly, for: .untilNextMessage)
        model.select(try #require(model.items(in: .snoozed).first))
        press(model, code: Self.delete)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: status.path)) == ["run1.json", "run2.json", "loose.json"])
    }

    @Test func oneKeySnoozeCoversTheGroupAndKeepsLongerSnoozes() throws {
        let (model, _) = try makeModel()
        model.store.snooze(try #require(model.agent(id: "claude-code:done")), for: .tomorrowMorning)
        let wake = try #require(model.store.snoozeUntil["claude-code:done"])
        press(model, code: Self.right)
        #expect(model.selectedItem?.id == "ticket:ENG-100")
        press(model, "s")
        #expect(model.snoozePickerAgentId == nil)
        #expect(model.store.snoozedSessionIds == ["claude-code:ask", "claude-code:done"])
        #expect(model.store.snoozeUntil == ["claude-code:done": wake])
    }

    @Test func tagEditorTakesTheLeadAndExpandToggles() throws {
        let (model, _) = try makeModel()
        press(model, "e")
        #expect(model.expandedItemIds == ["automation:watch-verification-"])
        press(model, "e")
        #expect(model.expandedItemIds.isEmpty)
        press(model, code: Self.right)
        press(model, "t")
        #expect(model.tagEditorAgentId == "claude-code:ask")
        press(model, "1")
        #expect(model.tagStore.resolvedTags(for: "ask").count == 1)
        #expect(model.tagStore.resolvedTags(for: "done").isEmpty)
    }

    @Test func groupingOffIsTheSessionBoardAndIsRemembered() throws {
        defer { UserDefaults.standard.removeObject(forKey: "boardGroupsByTicket") }
        let (model, _) = try makeModel(tickets: [open])
        press(model, code: Self.right)
        press(model, "g")
        #expect(!model.groupsByTicket)
        #expect(model.itemColumns == BoardGrouping.ungrouped(model.columns))
        #expect(model.itemColumns.flatMap(\.items).count == 5)
        #expect(model.itemColumns.map(\.column) == BoardColumn.sessionColumns)
        // The selection stays on the session it was on.
        #expect(model.selectedItem?.id == "claude-code:ask")
        #expect(!(UserDefaults.standard.object(forKey: "boardGroupsByTicket") as? Bool ?? true))
        press(model, "g")
        #expect(model.selectedItem?.id == "ticket:ENG-100")
        #expect(model.groupsByTicket)
    }
}
