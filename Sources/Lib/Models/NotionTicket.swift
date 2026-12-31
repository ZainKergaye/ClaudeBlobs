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
}
