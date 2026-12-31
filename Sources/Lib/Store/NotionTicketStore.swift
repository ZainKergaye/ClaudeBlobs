import Combine
import Foundation

/// The user's open Notion tickets, keyed by ticket id.
final class NotionTicketStore: ObservableObject {
    @Published var tickets: [String: NotionTicket] = [:]
    /// Why the last refresh failed, in words for the user. Nil after a success.
    @Published private(set) var lastError: String?
    @Published private(set) var lastRefreshedAt: Date?

    init(tickets: [String: NotionTicket] = [:]) {
        self.tickets = tickets
    }
}
