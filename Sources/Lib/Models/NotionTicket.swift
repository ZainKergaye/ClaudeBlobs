import Foundation

/// An open ticket assigned to the user, read from Notion.
struct NotionTicket: Codable, Equatable, Identifiable {
    /// `ENG-<number>`, the same form `TicketID` returns.
    let id: String
    let title: String
    /// The Notion status name, such as `In review`.
    let status: String
    let url: URL
    var dueDate: Date? = nil
    var lastEditedAt: Date? = nil
    /// Notion's own name for the status colour, such as `purple`.
    var statusColor: String? = nil

    /// A ticket is still on time during the whole of its due day.
    func isOverdue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let dueDate else { return false }
        return calendar.compare(dueDate, to: now, toGranularity: .day) == .orderedAscending
    }
}
