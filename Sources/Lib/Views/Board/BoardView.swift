import SwiftUI

struct BoardView: View {
    @ObservedObject var viewModel: BoardViewModel
    @ObservedObject var store: AgentStore
    @ObservedObject var tagStore: TagStore
    @ObservedObject var pullRequestStore: PullRequestStore
    @ObservedObject var ticketStore: NotionTicketStore
    @ObservedObject var themeConfig: ThemeConfig
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = themeConfig.appTheme.palette(for: colorScheme)
        let columns = viewModel.itemColumns
        let selectedItemId = viewModel.selectedItem(in: columns)?.id
        ZStack {
            LinearGradient(
                colors: [palette.bgTop, palette.bgBottom],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            if viewModel.mode == .conductor, let focused = viewModel.focusedConductorItem {
                let accent = AgentSpriteView.blobColor(
                    status: focused.card.effectiveStatus, isDone: focused.agent.isDone, isSnoozed: false,
                    isPlanApproval: focused.agent.isPlanApproval, isAskingQuestion: focused.agent.isAskingQuestion,
                    staleness: focused.agent.staleness, theme: themeConfig.selectedTheme
                )
                RadialGradient(colors: [accent.opacity(0.16), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                BoardHeaderView(viewModel: viewModel, tagStore: tagStore, ticketError: ticketStore.lastError)
                    .padding(.horizontal, 20)
                    .padding(.top, 34)
                    .padding(.bottom, 10)

                switch viewModel.mode {
                case .stats:
                    StatsModeView(viewModel: viewModel, tagStore: tagStore)
                        .padding(.horizontal, 20)
                case .conductor:
                    ConductorView(viewModel: viewModel, conductor: viewModel.conductor, tagStore: tagStore, store: store, theme: themeConfig.selectedTheme)
                        .padding(.horizontal, 20)
                case .board:
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(columns.filter { !viewModel.isCollapsed($0.column) }) { data in
                            BoardColumnView(
                                data: data,
                                viewModel: viewModel,
                                tagStore: tagStore,
                                pullRequestStore: pullRequestStore,
                                theme: themeConfig.selectedTheme,
                                hostAppIcons: store.hostAppIcons,
                                customNames: store.customNames,
                                supersetWorkspaceNames: store.supersetWorkspaceNames,
                                selectedItemId: selectedItemId
                            )
                        }
                        let collapsed = columns.filter { viewModel.isCollapsed($0.column) }
                        if !collapsed.isEmpty {
                            VStack(spacing: 8) {
                                ForEach(collapsed) { data in
                                    CollapsedColumnTile(data: data, theme: themeConfig.selectedTheme) {
                                        viewModel.toggleCollapsed(data.column)
                                    }
                                }
                                Spacer()
                            }
                            .frame(width: 64)
                        }
                    }
                    .padding(.horizontal, 20)
                    .animation(.easeInOut(duration: 0.18), value: viewModel.collapsedColumns)
                }

                BoardFooterView()
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }

            if viewModel.isHelpShown {
                BoardHelpOverlay { viewModel.isHelpShown = false }
                    .transition(.opacity)
            }
        }
        .themedChrome(themeConfig.appTheme)
        .sheet(isPresented: $viewModel.isTagManagerShown) {
            TagManagerView(tagStore: tagStore) { viewModel.isTagManagerShown = false }
                .themedChrome(themeConfig.appTheme)
        }
        .sheet(isPresented: $viewModel.isInstructionsShown) {
            ConductorInstructionsView(conductor: viewModel.conductor) { viewModel.isInstructionsShown = false }
                .themedChrome(themeConfig.appTheme)
        }
        .onChange(of: columns.map { $0.items.map(\.id) }) { _ in
            viewModel.clampSelection()
        }
    }
}

// MARK: - Header (title + filter chips)

private struct BoardHeaderView: View {
    @Environment(\.palette) private var palette
    @ObservedObject var viewModel: BoardViewModel
    @ObservedObject var tagStore: TagStore
    let ticketError: String?

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            HStack(spacing: 8) {
                Image(nsImage: MenuBarIcon.create(size: 18))
                Text("Blob Board")
                    .font(.system(size: 17, weight: .semibold))
            }

            Divider().frame(height: 18)

            if viewModel.mode == .board {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .foregroundColor(.secondary)
                        .font(.system(size: 12))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(tagStore.tags.enumerated()), id: \.element.id) { index, tag in
                                FilterChip(
                                    title: tag.name,
                                    color: tag.color,
                                    shortcut: index < 9 ? "\(index + 1)" : nil,
                                    isOn: tagStore.activeFilterTagIds.contains(tag.id)
                                ) {
                                    tagStore.toggleFilter(tagId: tag.id)
                                    viewModel.clampSelection()
                                }
                            }
                            FilterChip(
                                title: "Untagged",
                                color: palette.muted,
                                shortcut: "N",
                                isOn: tagStore.filterUntagged
                            ) {
                                tagStore.toggleUntaggedFilter()
                                viewModel.clampSelection()
                            }
                            if tagStore.isFilterActive {
                                Button {
                                    tagStore.clearFilter()
                                    viewModel.clampSelection()
                                } label: {
                                    Label("Clear", systemImage: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Clear filter (0)")
                            }
                        }
                    }
                }
            }

            Spacer()

            if viewModel.mode == .board {
                let isOn = viewModel.groupsByTicket
                if isOn, let ticketError {
                    Label("Notion", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .fixedSize()
                        .foregroundColor(palette.orange)
                        .help("Tickets may be out of date. \(ticketError)")
                }
                Button { viewModel.toggleGrouping() } label: {
                    Label("Group by ticket", systemImage: "rectangle.stack")
                        .font(.system(size: 11, weight: isOn ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(isOn ? palette.accent.opacity(0.25) : palette.ink(0.06)))
                        .overlay(Capsule().strokeBorder(isOn ? palette.accent : palette.ink(0.12), lineWidth: 1))
                        .foregroundColor(isOn ? .primary : .secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("One card per ticket and per automation, plus your open tickets. Off: one card per session (G)")
            }

            ModeSwitcher(mode: $viewModel.mode)
                .fixedSize()
                .help("Board ⌘1 · Conductor ⌘2 · Stats ⌘3")

            Button {
                viewModel.isTagManagerShown = true
            } label: {
                Label("Manage Tags", systemImage: "tag")
                    .font(.system(size: 11))
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(palette.ink(0.06)))
                    .overlay(Capsule().strokeBorder(palette.ink(0.12), lineWidth: 1))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Add, edit, and describe tags (M)")

            Button {
                viewModel.isHelpShown = true
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help("Keyboard shortcuts (?)")
        }
    }
}

/// Custom because the native segmented picker flattens custom labels to plain text.
private struct ModeSwitcher: View {
    @Environment(\.palette) private var palette
    @Binding var mode: BoardViewModel.BoardMode

    var body: some View {
        HStack(spacing: 2) {
            ForEach(BoardViewModel.BoardMode.allCases) { item in
                let selected = item == mode
                Button {
                    mode = item
                } label: {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        HStack(spacing: 0) {
                            Image(systemName: "command").font(.system(size: 8, weight: .semibold))
                            Text("\(item.number)").font(.system(size: 9, weight: .semibold, design: .rounded))
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(selected ? Color.white.opacity(0.22) : palette.ink(0.1)))
                        .foregroundColor(selected ? .white.opacity(0.9) : .secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(selected ? palette.accent : Color.clear))
                    .foregroundColor(selected ? .white : .primary.opacity(0.85))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9).fill(palette.ink(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(palette.ink(0.08), lineWidth: 1))
        .animation(.easeInOut(duration: 0.12), value: mode)
    }
}

struct FilterChip: View {
    @Environment(\.palette) private var palette
    let title: String
    let color: Color
    var shortcut: String?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title)
                    .font(.system(size: 11, weight: isOn ? .semibold : .regular))
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 3)
                        .background(RoundedRectangle(cornerRadius: 3).fill(palette.ink(0.08)))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(isOn ? color.opacity(0.25) : palette.ink(0.05))
            )
            .overlay(
                Capsule().strokeBorder(isOn ? color : palette.ink(0.12), lineWidth: 1)
            )
            .foregroundColor(isOn ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Column

private struct BoardColumnView: View {
    let data: BoardItemColumn
    @ObservedObject var viewModel: BoardViewModel
    @ObservedObject var tagStore: TagStore
    @ObservedObject var pullRequestStore: PullRequestStore
    let theme: ColorTheme
    let hostAppIcons: [Int: NSImage]
    let customNames: [String: String]
    let supersetWorkspaceNames: [String: String]
    let selectedItemId: String?

    private var accent: Color { data.column.color(theme: theme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: data.column.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(accent)
                Text(data.column.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("\(data.items.count)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(accent.opacity(0.25)))
                    .foregroundColor(accent)
                if data.hiddenCount > 0 {
                    Text("+\(data.hiddenCount) filtered")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    viewModel.toggleCollapsed(data.column)
                } label: {
                    Image(systemName: "chevron.right.2")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Collapse column (C)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(accent.opacity(viewModel.selectedColumn == data.column ? 0.18 : 0.10))
            )
            .overlay(alignment: .bottom) {
                Rectangle().fill(accent.opacity(0.5)).frame(height: 2).padding(.horizontal, 8).offset(y: 1)
            }
            .padding(.bottom, 2)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(data.items) { item in
                            itemView(item)
                                .id(item.id)
                                .popover(isPresented: Binding(
                                    get: { taggedCard(in: item) != nil },
                                    set: { if !$0 { viewModel.tagEditorAgentId = nil } }
                                ), arrowEdge: .trailing) {
                                    if let card = taggedCard(in: item) { tagEditor(for: card) }
                                }
                                .popover(isPresented: Binding(
                                    get: { viewModel.snoozePickerAgentId == item.id },
                                    set: { if !$0 { viewModel.snoozePickerAgentId = nil } }
                                ), arrowEdge: .trailing) {
                                    SnoozeDurationPopover(highlightedIndex: viewModel.snoozeIndex) { duration in
                                        viewModel.snooze(item, for: duration)
                                    }
                                }
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 8)
                }
                .onChange(of: viewModel.selectedRow) { _ in scrollToSelection(proxy) }
                .onChange(of: viewModel.selectedColumn) { _ in scrollToSelection(proxy) }
            }

            if data.items.isEmpty {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(accent.opacity(viewModel.selectedColumn == data.column ? 0.05 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(accent.opacity(viewModel.selectedColumn == data.column ? 0.14 : 0.07), lineWidth: 1)
        )
        .overlay(alignment: .center) {
            if data.items.isEmpty {
                Text(data.hiddenCount > 0 ? "All filtered out" : "Nothing here")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary.opacity(0.6))
            }
        }
    }

    @ViewBuilder
    private func itemView(_ item: BoardItem) -> some View {
        let isSelected = item.id == selectedItemId
        switch item {
        case .session(let card):
            BoardCardView(
                card: card,
                isSelected: isSelected,
                theme: theme,
                displayName: displayName(of: card),
                hostAppIcon: hostAppIcons[card.agent.pid],
                tags: tagStore.resolvedTags(for: card.agent.sessionId),
                pullRequests: pullRequestStore.pullRequests(for: card.agent),
                isInferring: tagStore.inferringSessionIds.contains(card.agent.sessionId),
                inferenceError: tagStore.inferenceErrors[card.agent.sessionId],
                onOpen: { viewModel.open(card) },
                onOpenLink: viewModel.onOpenLink,
                onSelect: { viewModel.select(item) },
                onTagButton: { editTags(of: item) },
                onSnoozeButton: { toggleSnooze(item) },
                onSnoozeMenu: { openSnoozeMenu(item) },
                onOrchestrateButton: { toggleOrchestrated(item) },
                onDismiss: { viewModel.dismiss(item) }
            )
        case .ticket(let group):
            TicketCardView(
                group: group,
                isSelected: isSelected,
                isExpanded: viewModel.isExpanded(item),
                theme: theme,
                displayName: displayName,
                tags: tagStore.resolvedTags(for: group.lead.agent.sessionId),
                pullRequests: pullRequestStore.pullRequests(for: group.sessions.map(\.agent)),
                actions: actions(for: item)
            )
        case .automation(let group):
            AutomationCardView(
                group: group,
                isSelected: isSelected,
                isExpanded: viewModel.isExpanded(item),
                theme: theme,
                tags: tagStore.resolvedTags(for: (item.lead ?? group.latestResult).agent.sessionId),
                pullRequests: pullRequestStore.pullRequests(for: group.latestResult.agent),
                actions: actions(for: item)
            )
        case .notionTicket(let ticket):
            NotionTicketCardView(
                ticket: ticket, isSelected: isSelected,
                onOpen: { viewModel.open(item) }, onSelect: { viewModel.select(item) }
            )
        }
    }

    private func actions(for item: BoardItem) -> GroupCardActions {
        GroupCardActions(
            open: { viewModel.open(item) },
            openSession: { viewModel.open($0) },
            openLink: viewModel.onOpenLink,
            select: { viewModel.select(item) },
            toggleExpanded: { viewModel.toggleExpanded(item) },
            editTags: { editTags(of: item) },
            toggleSnooze: { toggleSnooze(item) },
            openSnoozeMenu: { openSnoozeMenu(item) },
            toggleOrchestrated: { toggleOrchestrated(item) },
            dismiss: { viewModel.dismiss(item) }
        )
    }

    private func displayName(of card: BoardCard) -> String {
        card.agent.displayLabel(customName: customNames[card.agent.sessionId], workspaceNames: supersetWorkspaceNames)
    }

    private func editTags(of item: BoardItem) {
        viewModel.select(item)
        if let card = item.lead { viewModel.toggleTagEditor(for: card) }
    }

    private func toggleSnooze(_ item: BoardItem) {
        viewModel.select(item)
        if item.column == .snoozed {
            viewModel.unsnooze(item)
        } else {
            viewModel.snooze(item, for: .untilNextMessage)
        }
    }

    private func openSnoozeMenu(_ item: BoardItem) {
        viewModel.select(item)
        viewModel.toggleSnoozePicker(for: item)
    }

    private func toggleOrchestrated(_ item: BoardItem) {
        viewModel.select(item)
        viewModel.toggleOrchestrated(item)
    }

    private func taggedCard(in item: BoardItem) -> BoardCard? {
        item.sessions.first { $0.id == viewModel.tagEditorAgentId }
    }

    private func tagEditor(for card: BoardCard) -> some View {
        TagEditorPopover(
            tagStore: tagStore,
            viewModel: viewModel,
            sessionId: card.agent.sessionId,
            onToggle: { viewModel.toggleTag($0, on: card) },
            onConfirmAll: {
                viewModel.confirmInferredTags(on: card)
                viewModel.tagEditorAgentId = nil
            },
            onReinfer: { viewModel.reinfer(card) },
            onManage: {
                viewModel.tagEditorAgentId = nil
                viewModel.isTagManagerShown = true
            }
        )
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        guard viewModel.selectedColumn == data.column, let item = viewModel.selectedItem else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            proxy.scrollTo(item.id, anchor: nil)
        }
    }
}

// MARK: - Collapsed column tile

private struct CollapsedColumnTile: View {
    let data: BoardItemColumn
    let theme: ColorTheme
    let onExpand: () -> Void

    private var accent: Color { data.column.color(theme: theme) }

    var body: some View {
        Button(action: onExpand) {
            VStack(spacing: 6) {
                Image(systemName: data.column.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(accent)
                Text("\(data.items.count)")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(accent)
                Text(data.column.title)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Image(systemName: "chevron.left.2")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(accent.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(0.15), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Expand \(data.column.title)")
    }
}

// MARK: - Footer legend

private struct BoardFooterView: View {
    @Environment(\.palette) private var palette
    private let keys: [(String, String)] = [
        ("↑↓←→", "move"), ("↵", "open"), ("E", "expand"), ("T", "tags"), ("S", "snooze (⇧ timed)"),
        ("⌫", "snooze/dismiss"), ("C", "collapse"), ("G", "group"), ("1–9", "filter"), ("0", "clear"), ("⌘1-3", "mode"), ("M", "manage"), ("?", "help"), ("esc", "close"),
    ]

    var body: some View {
        // Scrolls in a narrow window, where the labels would otherwise wrap.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(keys, id: \.0) { key, label in
                    HStack(spacing: 4) {
                        Text(key)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(palette.ink(0.08)))
                        Text(label)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Help overlay

private struct BoardHelpOverlay: View {
    @Environment(\.palette) private var palette
    let onDismiss: () -> Void

    private let rows: [(String, String)] = [
        ("↑ ↓ / J K", "Move between cards in a column"),
        ("← → / H L / Tab", "Move between columns (skips empty ones)"),
        ("Return", "Deep-link to the selected session and close the board (a group opens the session that needs you; To Do opens Notion)"),
        ("G", "Group by ticket and automation, or show one card per session"),
        ("E", "Show more or less of the selected ticket or automation"),
        ("T", "Open the tag editor for the selected card (on a group, for the session Return opens)"),
        ("  ↑ ↓ / Return", "…move the highlight and toggle (starts on the inferred tag)"),
        ("  1–9", "…toggle the nth tag (adds or confirms; removes when confirmed)"),
        ("  C", "…confirm every inferred tag on the card"),
        ("  R", "…run tag inference again"),
        ("S", "Snooze the selected card until its next message, with every session in it; unsnooze when snoozed"),
        ("Delete", "Snooze until the next message; when already snoozed, dismiss the session"),
        ("⇧S / ⇧Delete", "Snooze for a chosen duration (or right-click the moon button)"),
        ("  ↑ ↓ / 1–7", "…move the highlight (Return picks it), or pick a duration directly"),
        ("U", "Unsnooze the selected card"),
        ("O", "Take an orchestrated worker back; hand it back again"),
        ("1–9", "Toggle the nth tag in the filter bar"),
        ("N", "Toggle the Untagged filter"),
        ("0", "Clear the filter"),
        ("C", "Collapse the selected column into the right-hand strip (click a tile to expand)"),
        ("⌘1 / ⌘2 / ⌘3", "Switch to Board / Conductor / Stats (Esc returns to the board)"),
        ("Conductor", "↑ ↓ focus · Return open · ⌘Return send · 1–9 pick option · ⌥1–9 pick and send · S skip · Z snooze (⇧Z for a duration) · I instructions · R re-analyze"),
        ("Stats", "1 / 2 set the stats window; 3 / 4 / 5 set the history range"),
        ("M", "Manage tags (add, edit descriptions, delete)"),
        ("Esc", "Close popover, then close the board"),
    ]

    var body: some View {
        ZStack {
            palette.scrim.ignoresSafeArea()
                .onTapGesture { onDismiss() }
            VStack(alignment: .leading, spacing: 10) {
                Text("Keyboard")
                    .font(.system(size: 15, weight: .semibold))
                ForEach(rows, id: \.0) { key, text in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(key)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .frame(width: 130, alignment: .leading)
                        Text(text)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                Text("Press ? or Esc to close")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .padding(.top, 6)
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 12).fill(palette.elevated))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.ink(0.1)))
        }
    }
}

