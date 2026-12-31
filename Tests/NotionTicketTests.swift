import Testing
import Foundation
@testable import ClaudeBlobsLib

private func row(
    _ number: Int?, title: String = "Paint the shed", status: String = "Ready", color: String = "blue",
    due: String = "null", extra: String = ""
) -> String {
    """
    {"object":"page","url":"https://notion.example/\(number ?? 0)","last_edited_time":"2026-03-04T05:06:00.000Z",\(extra)
     "properties":{
       "Key":{"type":"unique_id","unique_id":{"prefix":"ENG","number":\(number.map(String.init) ?? "null")}},
       "A step":{"type":"status","status":{"name":"Wrong one","color":"red"}},
       "Status":{"type":"status","status":{"name":"\(status)","color":"\(color)"}},
       "Heading":{"type":"title","title":[{"plain_text":"\(title)"},{"plain_text":" today"}]},
       "Due Date":{"type":"date","date":\(due)},
       "Blob":{"type":"formula","formula":null}}}
    """
}

private func page(_ rows: [String], next: String? = nil) -> Data {
    let cursor = next.map { "\"\($0)\"" } ?? "null"
    return Data(#"{"object":"list","has_more":\#(next != nil),"next_cursor":\#(cursor),"results":[\#(rows.joined(separator: ","))]}"#.utf8)
}

@Suite("NotionTicketPage")
struct NotionTicketPageTests {
    @Test func readsPropertiesByTypeWhateverTheirNames() throws {
        let ticket = try #require(try NotionTicketPage(data: page([row(12, status: "In review", color: "purple")])).tickets.first)
        #expect(ticket.id == "ENG-12")
        #expect(ticket.title == "Paint the shed today")
        #expect(ticket.status == "In review")
        #expect(ticket.statusColor == "purple")
        #expect(ticket.url.absoluteString == "https://notion.example/12")
        #expect(ticket.dueDate == nil)
        #expect(ticket.lastEditedAt == Date(timeIntervalSince1970: 1_772_600_760))
    }

    @Test func skipsBadRowsAndKeepsTheRest() throws {
        let rows = [
            row(nil), "null", "{}", #"{"properties":{"ID":7}}"#,
            row(1, extra: #""in_trash":true,"#), row(2, extra: #""is_archived":true,"#), row(3, extra: #""archived":true,"#),
            row(4, extra: #""in_trash":false,"is_archived":false,"#),
        ]
        #expect(try NotionTicketPage(data: page(rows)).tickets.map(\.id) == ["ENG-4"])
    }

    @Test func rejectsOutputThatIsNotAPage() {
        #expect(throws: NotionCLI.Failure.unreadable) { try NotionTicketPage(data: Data("oops".utf8)) }
        #expect(throws: NotionCLI.Failure.unreadable) { try NotionTicketPage(data: Data(#"{"object":"error"}"#.utf8)) }
    }

    @Test func plainDueDayIsLateOnlyOnceTheDayIsOver() throws {
        let ticket = try #require(try NotionTicketPage(data: page([row(1, due: #"{"start":"2026-03-10","end":null}"#)])).tickets.first)
        let due = try #require(ticket.dueDate)
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour], from: due)
        #expect([parts.year, parts.month, parts.day, parts.hour] == [2026, 3, 10, 0])
        #expect(!ticket.isOverdue(now: due.addingTimeInterval(23 * 3600)))
        #expect(ticket.isOverdue(now: due.addingTimeInterval(25 * 3600)))
    }

    @Test func dateRangeIsDueAtItsEnd() throws {
        let due = #"{"start":"2026-03-10T09:00:00.000+00:00","end":"2026-03-12T09:00:00.000+00:00"}"#
        let ticket = try #require(try NotionTicketPage(data: page([row(1, due: due)])).tickets.first)
        #expect(ticket.dueDate == ISO8601DateFormatter().date(from: "2026-03-12T09:00:00Z"))
    }
}

@Suite("NotionCLI")
struct NotionCLITests {
    private func shell(_ script: String, timeout: TimeInterval = 60) throws -> Data {
        try NotionCLI.run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: timeout)
    }

    @Test func readsOutputLargerThanAPipeBufferOnBothStreams() throws {
        let data = try shell("head -c 400000 /dev/zero >&2; head -c 400000 /dev/zero")
        #expect(data.count == 400_000)
    }

    @Test func stopsACommandThatHangs() {
        let start = Date()
        #expect(throws: NotionCLI.Failure.timedOut) { try shell("exec sleep 120", timeout: 0.3) }
        #expect(Date().timeIntervalSince(start) < 60)
    }

    @Test func namesTheCauseOfAFailure() {
        #expect(throws: NotionCLI.Failure.notSignedIn) { try shell("exit 4") }
        #expect(throws: NotionCLI.Failure.dataSourceNotFound) { try shell("echo 'failed (404 object_not_found)' >&2; exit 5") }
        #expect(throws: NotionCLI.Failure.failed) { try shell("echo secret >&2; exit 5") }
    }
}

@Suite("NotionTicketStore") @MainActor
final class NotionTicketStoreTests {
    /// Stands in for `ntn`; the store calls it off the main thread.
    private final class FakeCLI: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [[String]] = []
        private var answer: ([String]) throws -> Data = { _ in page([row(1)]) }
        var calls: [[String]] { lock.withLock { recorded } }
        func respond(_ answer: @escaping ([String]) throws -> Data) { lock.withLock { self.answer = answer } }
        func run(_ arguments: [String]) throws -> Data {
            let answer = lock.withLock { recorded.append(arguments); return self.answer }
            return try answer(arguments)
        }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }

    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notion-\(UUID().uuidString)")
    private let cli = FakeCLI()
    private let clock = Clock()
    private var settingsURL: URL { dir.appendingPathComponent("notion.json") }
    private var cacheURL: URL { dir.appendingPathComponent("notion-tickets.json") }

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try configure()
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    private func configure(user: String = "user-1") throws {
        try Data(#"{"dataSourceId":"source-1","userId":"\#(user)"}"#.utf8).write(to: settingsURL)
    }

    private func makeStore() -> NotionTicketStore {
        let cli = cli, clock = clock
        return NotionTicketStore(settingsURL: settingsURL, cacheURL: cacheURL, now: { clock.now }, run: { try cli.run($0) })
    }

    private func settle(_ store: NotionTicketStore) async throws {
        for _ in 0..<1000 where store.isRefreshing { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!store.isRefreshing)
    }

    private func refreshLater(_ store: NotionTicketStore) async throws {
        clock.advance(61)
        store.refreshIfStale()
        try await settle(store)
    }

    @Test func followsPagesAndAsksOnlyForTheUsersOpenTickets() async throws {
        cli.respond { $0.contains("--start-cursor") ? page([row(2)]) : page([row(1)], next: "cursor-2") }
        let store = makeStore()
        store.start()
        try await settle(store)
        #expect(Set(store.tickets.keys) == ["ENG-1", "ENG-2"])
        #expect(store.lastRefreshedAt == clock.now)

        #expect(cli.calls.count == 2)
        #expect(cli.calls[0].prefix(3) == ["datasources", "query", "source-1"])
        #expect(cli.calls[1].suffix(2) == ["--start-cursor", "cursor-2"])
        let filter = try #require(try JSONSerialization.jsonObject(with: Data(cli.calls[0][4].utf8)) as? [String: [[String: Any]]])
        let clauses = try #require(filter["and"])
        #expect((clauses[0]["people"] as? [String: String]) == ["contains": "user-1"])
        #expect((clauses[1]["or"] as? [Any])?.count == 6)
    }

    @Test func stopsAtThePageLimit() async throws {
        cli.respond { _ in page([row(1)], next: "again") }
        let store = makeStore()
        store.start()
        try await settle(store)
        #expect(cli.calls.count == NotionTicketStore.pageLimit)
        #expect(store.tickets.count == 1)
    }

    @Test(arguments: [nil, "{}", #"{"dataSourceId":"source-1","userId":""}"#, "not json"])
    func staysOffWithoutCompleteSettings(contents: String?) async throws {
        try FileManager.default.removeItem(at: settingsURL)
        if let contents { try Data(contents.utf8).write(to: settingsURL) }
        let store = makeStore()
        store.start()
        try await settle(store)
        #expect(cli.calls.isEmpty)
        #expect(store.tickets.isEmpty)
        #expect(store.lastError == nil)
    }

    @Test func removingTheSettingsDropsTicketsAndCache() async throws {
        let store = makeStore()
        store.start()
        try await settle(store)
        #expect(FileManager.default.fileExists(atPath: cacheURL.path))
        try FileManager.default.removeItem(at: settingsURL)
        try await refreshLater(store)
        #expect(store.tickets.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cacheURL.path))
    }

    @Test func failureKeepsTheLastTicketsUntilTheNextSuccess() async throws {
        let store = makeStore()
        store.start()
        try await settle(store)
        let refreshedAt = store.lastRefreshedAt

        cli.respond { _ in throw NotionCLI.Failure.notSignedIn }
        try await refreshLater(store)
        #expect(Array(store.tickets.keys) == ["ENG-1"])
        #expect(store.lastError == NotionCLI.Failure.notSignedIn.message)
        #expect(store.lastRefreshedAt == refreshedAt)

        cli.respond { _ in page([row(2)]) }
        try await refreshLater(store)
        #expect(Array(store.tickets.keys) == ["ENG-2"])
        #expect(store.lastError == nil)
    }

    @Test func aFailedLaterPageDoesNotDropTickets() async throws {
        cli.respond { _ in page([row(1), row(2)]) }
        let store = makeStore()
        store.start()
        try await settle(store)
        cli.respond { arguments in
            if arguments.contains("--start-cursor") { throw NotionCLI.Failure.timedOut }
            return page([row(1)], next: "cursor-2")
        }
        try await refreshLater(store)
        #expect(store.tickets.count == 2)
        #expect(store.lastError == NotionCLI.Failure.timedOut.message)
    }

    @Test func showsTheCacheBeforeTheFirstAnswer() async throws {
        let first = makeStore()
        first.start()
        try await settle(first)

        cli.respond { _ in throw NotionCLI.Failure.timedOut }
        let second = makeStore()
        #expect(second.tickets.isEmpty)
        second.start()
        #expect(second.tickets == first.tickets)
        try await settle(second)
        #expect(second.tickets == first.tickets)
    }

    @Test func anotherUsersTicketsAreNotShown() async throws {
        let first = makeStore()
        first.start()
        try await settle(first)

        cli.respond { _ in throw NotionCLI.Failure.timedOut }
        try configure(user: "user-2")
        try await refreshLater(first)
        #expect(first.tickets.isEmpty)

        let second = makeStore()
        second.start()
        #expect(second.tickets.isEmpty)
        try await settle(second)
    }

    @Test func keepsACorruptCacheAside() async throws {
        try Data("broken".utf8).write(to: cacheURL)
        let store = makeStore()
        store.start()
        try await settle(store)
        #expect(store.tickets.count == 1)
        let aside = dir.appendingPathComponent("notion-tickets.corrupt.json")
        #expect(try Data(contentsOf: aside) == Data("broken".utf8))
    }

    @Test func openingTheBoardRefreshesOnlyStaleData() async throws {
        let store = makeStore()
        store.refreshIfStale()
        #expect(!store.isRefreshing)
        store.start()
        try await settle(store)
        clock.advance(60)
        store.refreshIfStale()
        #expect(!store.isRefreshing)
        #expect(cli.calls.count == 1)
        try await refreshLater(store)
        #expect(cli.calls.count == 2)
    }

    @Test func neverRunsTwoRefreshesAtOnce() async throws {
        let gate = DispatchSemaphore(value: 0)
        cli.respond { _ in gate.wait(); return page([row(1)]) }
        let store = makeStore()
        store.start()
        clock.advance(600)
        store.refreshIfStale()
        store.refreshIfStale()
        gate.signal()
        try await settle(store)
        #expect(cli.calls.count == 1)
    }

    @Test func publishesOnlyWhenTicketsChange() async throws {
        let store = makeStore()
        store.start()
        try await settle(store)
        var changes = 0
        let subscription = store.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        try await refreshLater(store)
        #expect(changes == 0)
        cli.respond { _ in page([row(1, status: "Blocked")]) }
        try await refreshLater(store)
        #expect(changes == 1)
    }
}
