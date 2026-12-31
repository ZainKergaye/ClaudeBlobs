import Combine
import Foundation

/// The user's open Notion tickets, keyed by ticket id. Call it on the main thread.
///
/// The feature is off, with no process and no error, until `notion.json` names a data source and a user.
final class NotionTicketStore: ObservableObject {
    /// Runs `ntn` with these arguments and returns its output, or throws `NotionCLI.Failure`.
    typealias Runner = (_ arguments: [String]) throws -> Data

    struct Settings: Codable, Equatable {
        let dataSourceId: String
        let userId: String
    }

    static let refreshInterval: TimeInterval = 5 * 60
    static let staleAfter: TimeInterval = 60
    static let openStatuses = ["In progress", "In review", "In verification", "Ready", "Blocked", "Inbound"]
    static let pageLimit = 10

    @Published var tickets: [String: NotionTicket] = [:]
    /// Why the last refresh failed, in words for the user. Nil after a success.
    @Published private(set) var lastError: String?
    /// Not published: it moves on every refresh, and the board should redraw only when tickets change.
    private(set) var lastRefreshedAt: Date?

    private let settingsURL: URL
    private let cacheURL: URL
    private let now: () -> Date
    private let run: Runner
    private let queue = DispatchQueue(label: "claudeblobs.notion-tickets", qos: .utility)
    private var timer: Timer?
    private(set) var isRefreshing = false
    /// The settings `tickets` were read with, so a changed user or data source never shows the old tickets.
    private var source: Settings?

    private struct Cache: Codable {
        let source: Settings
        let refreshedAt: Date
        let tickets: [String: NotionTicket]
    }

    private enum Outcome {
        case off
        case read(Settings, [String: NotionTicket], at: Date)
        case failed(Settings, message: String)
    }

    private static func defaultURL(_ name: String) -> URL {
        TagStore.defaultFileURL.deletingLastPathComponent().appendingPathComponent(name)
    }

    init(
        tickets: [String: NotionTicket] = [:],
        settingsURL: URL? = nil,
        cacheURL: URL? = nil,
        now: @escaping () -> Date = Date.init,
        run: @escaping Runner = NotionCLI.run
    ) {
        self.tickets = tickets
        self.settingsURL = settingsURL ?? Self.defaultURL("notion.json")
        self.cacheURL = cacheURL ?? Self.defaultURL("notion-tickets.json")
        self.now = now
        self.run = run
    }

    deinit { timer?.invalidate() }

    func start() {
        guard timer == nil else { return }
        loadCache()
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    /// For when the board opens. Does nothing before `start()`.
    func refreshIfStale() {
        guard timer != nil else { return }
        if let lastRefreshedAt, now().timeIntervalSince(lastRefreshedAt) <= Self.staleAfter { return }
        refresh()
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        queue.async { [weak self] in
            guard let self else { return }
            let outcome = self.fetch()
            self.updateCache(outcome)
            DispatchQueue.main.async { self.apply(outcome) }
        }
    }

    private func apply(_ outcome: Outcome) {
        isRefreshing = false
        switch outcome {
        case .off:
            source = nil
            lastRefreshedAt = nil
            publish(tickets: [:], error: nil)
        case let .read(settings, tickets, date):
            source = settings
            lastRefreshedAt = date
            publish(tickets: tickets, error: nil)
        case let .failed(settings, message):
            let keepsTickets = source == nil || source == settings
            if !keepsTickets { lastRefreshedAt = nil }
            source = settings
            publish(tickets: keepsTickets ? tickets : [:], error: message)
        }
    }

    /// `@Published` announces every assignment, even of an equal value.
    private func publish(tickets: [String: NotionTicket], error: String?) {
        if self.tickets != tickets { self.tickets = tickets }
        if lastError != error { lastError = error }
    }

    // MARK: - Reading Notion

    private func fetch() -> Outcome {
        guard let settings = loadSettings() else { return .off }
        do {
            return .read(settings, try fetchTickets(settings), at: now())
        } catch {
            let failure = error as? NotionCLI.Failure ?? .failed
            DebugLog.shared.log("NotionTicketStore: refresh failed: \(failure)")
            return .failed(settings, message: failure.message)
        }
    }

    private func fetchTickets(_ settings: Settings) throws -> [String: NotionTicket] {
        var tickets: [String: NotionTicket] = [:]
        var cursor: String?
        for _ in 0..<Self.pageLimit {
            let page = try NotionTicketPage(data: run(Self.arguments(settings: settings, cursor: cursor)))
            for ticket in page.tickets { tickets[ticket.id] = ticket }
            guard let next = page.nextCursor else { return tickets }
            cursor = next
        }
        DebugLog.shared.log("NotionTicketStore: stopped after \(Self.pageLimit) pages")
        return tickets
    }

    static func arguments(settings: Settings, cursor: String?) -> [String] {
        let filter: [String: Any] = ["and": [
            ["property": "Assignee", "people": ["contains": settings.userId]],
            ["or": openStatuses.map { ["property": "Status", "status": ["equals": $0]] }],
        ]]
        let json = (try? JSONSerialization.data(withJSONObject: filter, options: .sortedKeys)) ?? Data()
        return ["datasources", "query", settings.dataSourceId, "--filter", String(decoding: json, as: UTF8.self),
                "--limit", "100", "--json"] + (cursor.map { ["--start-cursor", $0] } ?? [])
    }

    // MARK: - Files

    private func loadSettings() -> Settings? {
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(Settings.self, from: data),
              !settings.dataSourceId.isEmpty, !settings.userId.isEmpty else { return nil }
        return settings
    }

    private func loadCache() {
        guard let settings = loadSettings() else {
            removeCache()
            return
        }
        guard let data = try? Data(contentsOf: cacheURL) else { return }
        guard let cache = try? JSONDecoder().decode(Cache.self, from: data) else {
            CorruptFile.quarantine(cacheURL, store: "NotionTicketStore")
            return
        }
        guard cache.source == settings else { return }
        source = settings
        lastRefreshedAt = cache.refreshedAt
        publish(tickets: cache.tickets, error: nil)
    }

    private func updateCache(_ outcome: Outcome) {
        switch outcome {
        case .off: removeCache()
        case .failed: break
        case let .read(settings, tickets, date):
            do {
                try JSONEncoder().encode(Cache(source: settings, refreshedAt: date, tickets: tickets))
                    .write(to: cacheURL, options: .atomic)
            } catch {
                DebugLog.shared.log("NotionTicketStore cache save failed: \(error.localizedDescription)")
            }
        }
    }

    private func removeCache() {
        try? FileManager.default.removeItem(at: cacheURL)
    }
}
