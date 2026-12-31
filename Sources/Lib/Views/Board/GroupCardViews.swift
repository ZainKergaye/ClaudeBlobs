import SwiftUI

struct GroupCardActions {
    let open: () -> Void
    let openSession: (BoardCard) -> Void
    let openLink: (URL) -> Void
    let select: () -> Void
    let toggleExpanded: () -> Void
    let editTags: () -> Void
    let toggleSnooze: () -> Void
    let openSnoozeMenu: () -> Void
    let toggleOrchestrated: () -> Void
    let dismiss: () -> Void
}

/// One ticket with every session that works on it.
struct TicketCardView: View {
    @Environment(\.palette) private var palette
    let group: TicketGroup
    let isSelected: Bool
    let isExpanded: Bool
    let theme: ColorTheme
    let displayName: (BoardCard) -> String
    let tags: [(tag: AgentTag, source: TagSource)]
    let pullRequests: [PullRequest]
    let actions: GroupCardActions

    private static let collapsedRowLimit = 4

    private var rows: [BoardCard] {
        guard !isExpanded, group.sessions.count > Self.collapsedRowLimit else { return group.sessions }
        return Array(group.sessions.prefix(Self.collapsedRowLimit))
    }

    private var isSnoozed: Bool { group.column == .snoozed }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupCardHeader(column: group.column, enteredAt: group.enteredAt, actions: actions) {
                BoardCardSprite(card: group.lead, theme: theme)
            } info: {
                CardLinksView(ticketIds: [group.ticketId], pullRequests: [], watches: [], onOpen: actions.openLink)
                    .fixedSize()
                GroupCardSubtitle(text: subtitle)
            }
            // Below the header, not in it: ticket titles are long and cards narrow.
            Text(group.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(isExpanded ? 6 : 3)
                .fixedSize(horizontal: false, vertical: true)
                .help(group.title)
            if !group.otherTicketIds.isEmpty || !pullRequests.isEmpty {
                CardLinksView(
                    ticketIds: group.otherTicketIds, pullRequests: pullRequests,
                    watches: group.watches, onOpen: actions.openLink
                )
            }
            nextStep
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { card in
                    TicketSessionRow(
                        card: card, ticketId: group.ticketId, displayName: displayName(card),
                        isExpanded: isExpanded, theme: theme
                    ) { actions.openSession(card) }
                }
                ExpandButton(
                    text: isExpanded ? "Less" : rows.count < group.sessions.count ? "\(group.sessions.count - rows.count) more" : "Messages",
                    isExpanded: isExpanded, action: actions.toggleExpanded
                )
            }
            GroupTagRow(tags: tags, onEdit: actions.editTags)
        }
        .boardCardChrome(color: stepColor, isSelected: isSelected, actions: actions)
    }

    private var subtitle: String {
        if isSnoozed { return BoardCardView.statusLabel(for: group.lead) }
        let count = "\(group.sessions.count) session\(group.sessions.count == 1 ? "" : "s")"
        guard let status = group.notion?.status, !status.isEmpty else { return count }
        return "\(status) · \(count)"
    }

    private var nextStep: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: group.nextStep.symbol)
                .font(.system(size: 10, weight: .semibold))
            Text(group.nextStep.text)
                .font(.system(size: 11, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(stepColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(stepColor.opacity(0.14)))
    }

    private var stepColor: Color {
        if isSnoozed { return BoardColumn.snoozed.color(theme: theme) }
        switch group.nextStep {
        case .attention: return theme.color(for: .permission)
        case .merge: return palette.green
        case .watcherStopped: return palette.orange
        case .working: return theme.color(for: .working)
        case .waitingOnPullRequest, .scheduled: return theme.color(for: .compacting)
        case .orchestrated: return BoardColumn.orchestrated.color(theme: theme)
        case .waitingOnReview, .waitingForVerification, .blocked: return palette.muted
        case .finished: return theme.color(for: .waiting)
        }
    }
}

/// All runs of one automation, with the latest result in front.
struct AutomationCardView: View {
    @Environment(\.palette) private var palette
    let group: AutomationGroup
    let isSelected: Bool
    let isExpanded: Bool
    let theme: ColorTheme
    let tags: [(tag: AgentTag, source: TagSource)]
    let pullRequests: [PullRequest]
    let actions: GroupCardActions

    private var color: Color { group.column.color(theme: theme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupCardHeader(column: group.column, enteredAt: group.enteredAt, actions: actions) {
                Image(systemName: group.automation.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(color)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.18)))
                    .frame(width: 34, height: 32)
            } info: {
                ForEach(subtitle, id: \.self) { GroupCardSubtitle(text: $0) }
            }
            Text(group.automation.name)
                .font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if group.isWorking {
                HStack(spacing: 5) {
                    Circle().fill(theme.color(for: .working)).frame(width: 6, height: 6)
                    Text("Running now, last result below")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(theme.color(for: .working))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button { actions.openSession(group.latestResult) } label: {
                Text(group.latestResult.resultText ?? "No result yet")
                    .font(.system(size: 12))
                    .foregroundColor(.primary.opacity(0.95))
                    .multilineTextAlignment(.leading)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(palette.well(0.25)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Open this run")
            if !pullRequests.isEmpty {
                CardLinksView(
                    ticketIds: [], pullRequests: pullRequests,
                    watches: group.latestResult.agent.pullRequestWatches, onOpen: actions.openLink
                )
            }
            if group.runs.count > 1 {
                VStack(alignment: .leading, spacing: 2) {
                    ExpandButton(
                        text: "\(group.otherRuns.count) \(group.isWorking ? "other" : "older") run\(group.otherRuns.count == 1 ? "" : "s")",
                        isExpanded: isExpanded, action: actions.toggleExpanded
                    )
                    if isExpanded {
                        ForEach(group.otherRuns) { run in
                            AutomationRunRow(card: run, theme: theme) { actions.openSession(run) }
                        }
                    }
                }
            }
            if !tags.isEmpty { GroupTagRow(tags: tags, onEdit: actions.editTags) }
        }
        .boardCardChrome(color: color, isSelected: isSelected, actions: actions)
    }

    private var subtitle: [String] {
        let count = "\(group.runs.count) run\(group.runs.count == 1 ? "" : "s")"
        let latest = group.latestResult
        return latest.column == .working ? [count] : [count, "Finished \(RunTime.text(latest.changedAt))"]
    }
}

private enum RunTime {
    /// The time today, with the day in front for older runs.
    static func text(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return time }
        if Calendar.current.isDateInYesterday(date) { return "yesterday \(time)" }
        return "\(date.formatted(.dateTime.month().day())) \(time)"
    }
}

// MARK: - Rows

private struct TicketSessionRow: View {
    let card: BoardCard
    let ticketId: String
    let displayName: String
    let isExpanded: Bool
    let theme: ColorTheme
    let onOpen: () -> Void

    var body: some View {
        SessionRowButton(card: card, theme: theme, help: "Open \(displayName)", onOpen: onOpen) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(BoardModel.formatElapsed(context.date.timeIntervalSince(card.changedAt)))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .fixedSize()
                }
                Text(detail)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                if isExpanded, let message = card.resultText {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundColor(.primary.opacity(0.85))
                        .multilineTextAlignment(.leading)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
    }

    private var repo: String? {
        card.agent.cwd.flatMap { RepoInfo.resolve(cwd: $0) }?.name.split(separator: "/").last.map(String.init)
    }

    /// Names made from the ticket repeat its title, so the repository tells the sessions apart.
    private var name: String {
        if let role = SessionRole(card.agent).label { return role }
        let repeatsTicket = TicketID.all(in: displayName).contains(ticketId)
        return repeatsTicket ? repo ?? displayName : displayName
    }

    private var detail: String {
        [BoardCardView.statusLabel(for: card), repo == name ? nil : repo].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct AutomationRunRow: View {
    let card: BoardCard
    let theme: ColorTheme
    let onOpen: () -> Void

    var body: some View {
        SessionRowButton(card: card, theme: theme, help: message, onOpen: onOpen) {
            VStack(alignment: .leading, spacing: 1) {
                Text(card.column == .working ? "Running now" : RunTime.text(card.changedAt))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(message)
                    .font(.system(size: 10))
                    .lineLimit(1)
            }
        }
    }

    private var message: String { card.resultText?.replacingOccurrences(of: "\n", with: " ") ?? "No result" }
}

private struct SessionRowButton<Content: View>: View {
    @Environment(\.palette) private var palette
    let card: BoardCard
    let theme: ColorTheme
    let help: String
    let onOpen: () -> Void
    @ViewBuilder let content: Content

    @State private var isHovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 6) {
                Circle()
                    .fill(BoardCardView.statusColor(for: card, theme: theme))
                    .frame(width: 6, height: 6)
                    .padding(.top, 4)
                content.frame(maxWidth: .infinity, alignment: .leading)
                if card.isSnoozed {
                    Image(systemName: "moon.fill")
                        .font(.system(size: 8))
                        .foregroundColor(.secondary)
                        .padding(.top, 3)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(palette.ink(isHovering ? 0.10 : 0.04)))
            .contentShape(Rectangle())
            .opacity(card.isSnoozed ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovering = $0 }
        .help(help)
    }
}

private struct ExpandButton: View {
    let text: String
    let isExpanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text(text).font(.system(size: 10, weight: .medium))
            }
            .foregroundColor(.secondary)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Show more or less (E)")
    }
}

// MARK: - Shared parts

/// Icon, facts, and buttons in one row. In a narrow card the facts move below, so the ticket id stays whole.
private struct GroupCardHeader<Icon: View, Info: View>: View {
    let column: BoardColumn
    let enteredAt: Date
    let actions: GroupCardActions
    @ViewBuilder let icon: Icon
    @ViewBuilder let info: Info

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                icon
                VStack(alignment: .leading, spacing: 4) { info }
                Spacer(minLength: 4)
                corner
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 8) {
                    icon
                    Spacer(minLength: 0)
                    corner
                }
                info
            }
        }
    }

    private var corner: some View { GroupCardCorner(column: column, enteredAt: enteredAt, actions: actions) }
}

private struct GroupCardSubtitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            // Wrapping is fine, so a long text must not count as too wide for the header.
            .frame(minWidth: 0, idealWidth: 76, maxWidth: .infinity, alignment: .leading)
    }
}

/// The time in the column and the card's buttons.
private struct GroupCardCorner: View {
    @Environment(\.palette) private var palette
    let column: BoardColumn
    let enteredAt: Date
    let actions: GroupCardActions

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(BoardModel.formatElapsed(context.date.timeIntervalSince(enteredAt)))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            .help("Time in this column")
            HStack(spacing: 4) {
                if column == .snoozed {
                    button("bell.fill", help: "Unsnooze every session (S)", action: actions.toggleSnooze)
                    button("xmark", help: "Dismiss every session (⌫)", action: actions.dismiss)
                } else {
                    if column == .orchestrated {
                        button("bell.fill", help: "Take back from the orchestrator (O)", action: actions.toggleOrchestrated)
                    }
                    button("moon.fill", help: "Snooze every session until its next message (S). Right-click for a duration (⇧S)", action: actions.toggleSnooze)
                        .onRightClick(perform: actions.openSnoozeMenu)
                }
            }
        }
        .fixedSize()
    }

    private func button(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .bold))
                .foregroundColor(.secondary)
                .padding(4)
                .background(Circle().fill(palette.ink(0.08)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct GroupTagRow: View {
    @Environment(\.palette) private var palette
    let tags: [(tag: AgentTag, source: TagSource)]
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            ForEach(tags, id: \.tag.id) { TagChip(tag: $0.tag, source: $0.source).lineLimit(1) }
            Spacer(minLength: 0)
            Button(action: onEdit) {
                Image(systemName: "tag")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(4)
                    .background(Circle().fill(palette.ink(0.08)))
            }
            .buttonStyle(.plain)
            .help("Edit tags (T)")
        }
    }
}

private extension NextStep {
    var symbol: String {
        switch self {
        case .attention(.permission): return "lock.shield.fill"
        case .attention(.answer): return "questionmark.bubble.fill"
        case .attention: return "exclamationmark.triangle.fill"
        case .merge: return "checkmark.circle.fill"
        case .watcherStopped: return "eye.slash.fill"
        case .working: return "hammer.fill"
        case .waitingOnPullRequest: return "eye.fill"
        case .waitingOnReview: return "person.2.fill"
        case .waitingForVerification: return "checkmark.shield"
        case .blocked: return "nosign"
        case .scheduled: return "clock.fill"
        case .orchestrated: return BoardColumn.orchestratedSymbol
        case .finished: return "flag.checkered"
        }
    }
}

private struct BoardCardChrome: ViewModifier {
    @Environment(\.palette) private var palette
    let color: Color
    let isSelected: Bool
    let actions: GroupCardActions

    @State private var isHovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        content
            .padding(10)
            .background(
                ZStack {
                    shape.fill(isHovering ? palette.surfaceHover : palette.surface)
                    shape.fill(LinearGradient(
                        stops: [.init(color: color.opacity(0.22), location: 0), .init(color: color.opacity(0), location: 0.45)],
                        startPoint: .top, endPoint: .bottom
                    ))
                }
            )
            .overlay(shape.strokeBorder(isSelected ? palette.selection : color.opacity(0.25), lineWidth: isSelected ? 1.5 : 1))
            .contentShape(Rectangle())
            .onTapGesture(perform: actions.open)
            .onHover { hovering in
                isHovering = hovering
                if hovering { actions.select() }
            }
            .animation(.easeInOut(duration: 0.12), value: isSelected)
    }
}

private extension View {
    func boardCardChrome(color: Color, isSelected: Bool, actions: GroupCardActions) -> some View {
        modifier(BoardCardChrome(color: color, isSelected: isSelected, actions: actions))
    }
}
