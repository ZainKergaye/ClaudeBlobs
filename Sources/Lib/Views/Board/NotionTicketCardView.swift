import SwiftUI

/// Board card for a ticket that no live session is working on.
struct NotionTicketCardView: View {
    @Environment(\.palette) private var palette
    let ticket: NotionTicket
    let isSelected: Bool
    let onOpen: () -> Void
    let onSelect: () -> Void

    var body: some View {
        Text("\(ticket.id) \(ticket.title)")
    }
}
