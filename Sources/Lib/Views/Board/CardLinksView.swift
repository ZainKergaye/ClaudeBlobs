import SwiftUI

/// Ticket and pull request links on a board card. They wrap when a card has several.
struct CardLinksView: View {
    let ticketIds: [String]
    let pullRequests: [PullRequest]
    let onOpen: (URL) -> Void

    var body: some View {
        WrapLayout(spacing: 5) {
            ForEach(ticketIds, id: \.self) { id in
                LinkChip(text: id, symbol: "ticket", help: "Open \(id) in Notion") { onOpen(TicketID.url(for: id)) }
            }
            ForEach(pullRequests, id: \.self) { pr in
                LinkChip(text: pr.label, symbol: "arrow.triangle.pull", help: "Open \(pr.fullLabel) on GitHub") { onOpen(pr.url) }
            }
        }
    }
}

private struct LinkChip: View {
    @Environment(\.palette) private var palette
    let text: String
    let symbol: String
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 8, weight: .semibold))
                Text(text)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .underline(isHovering)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(palette.ink(isHovering ? 0.22 : 0.12)))
            .foregroundColor(.primary.opacity(0.9))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovering = $0 }
        .help(help)
    }
}

/// Lays views out left to right and starts a new row when one does not fit.
private struct WrapLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        return subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            let size = CGSize(width: min(ideal.width, width), height: ideal.height)
            // The half point absorbs rounding between the measure and place passes.
            if x > 0, x + size.width > width + 0.5 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            defer {
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
