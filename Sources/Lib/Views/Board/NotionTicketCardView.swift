import SwiftUI

/// Board card for a ticket that no live session is working on.
struct NotionTicketCardView: View {
    @Environment(\.palette) private var palette
    let ticket: NotionTicket
    let isSelected: Bool
    let onOpen: () -> Void
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    ticketChip
                    Spacer(minLength: 0)
                    statusLabel
                }
                VStack(alignment: .leading, spacing: 5) {
                    ticketChip
                    statusLabel
                }
            }
            Text(ticket.title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(ticket.title)
            if let dueDate = ticket.dueDate { dueLabel(dueDate) }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(isHovering ? palette.surfaceHover : palette.surface)
                RoundedRectangle(cornerRadius: 10)
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: statusColor.opacity(0.22), location: 0),
                                .init(color: statusColor.opacity(0.0), location: 0.45),
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isSelected ? palette.selection : statusColor.opacity(0.25),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering in
            isHovering = hovering
            if hovering { onSelect() }
        }
        .animation(.easeInOut(duration: 0.12), value: isSelected)
    }

    private func open() {
        onSelect()
        onOpen()
    }

    private var ticketChip: some View {
        CardLinksView(ticketIds: [ticket.id], pullRequests: [], watches: []) { _ in open() }
            .fixedSize()
    }

    @ViewBuilder
    private var statusLabel: some View {
        if !ticket.status.isEmpty {
            HStack(spacing: 5) {
                Circle().fill(statusColor).frame(width: 6, height: 6)
                Text(ticket.status)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(statusColor)
                    .lineLimit(1)
            }
            .help("Notion status: \(ticket.status)")
        }
    }

    private func dueLabel(_ date: Date) -> some View {
        let isOverdue = ticket.isOverdue()
        let isThisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        let day = Calendar.current.isDateInToday(date) ? "today"
            : date.formatted(isThisYear ? .dateTime.month().day() : .dateTime.month().day().year())
        return HStack(spacing: 4) {
            Image(systemName: isOverdue ? "exclamationmark.triangle.fill" : "calendar")
                .font(.system(size: 9))
            Text(isOverdue ? "Overdue · \(day)" : "Due \(day)")
                .font(.system(size: 10, weight: isOverdue ? .semibold : .regular))
                .lineLimit(1)
        }
        .foregroundColor(isOverdue ? palette.red : .secondary)
    }

    private var statusColor: Color {
        switch ticket.statusColor {
        case "blue": return palette.blue
        case "green": return palette.green
        case "orange": return palette.orange
        case "purple": return palette.purple
        case "red": return palette.red
        case "yellow": return palette.isDark ? .yellow : Color(hex: 0x9A7400)
        case "pink": return .pink
        case "brown": return .brown
        default: return palette.muted
        }
    }
}
