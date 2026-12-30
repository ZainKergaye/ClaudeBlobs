import Foundation

/// Finds the `/watch-pr` pollers that report to live sessions and joins them onto `AgentStore`.
final class PullRequestWatchStore {
    static let refreshInterval: TimeInterval = 15
    /// How long an "open" answer from GitHub is reused. Merged and closed are kept for good.
    static let openStateTTL: TimeInterval = 5 * 60

    private weak var agentStore: AgentStore?
    private let queue = DispatchQueue(label: "claudeblobs.pr-watches", qos: .utility)
    private var timer: Timer?
    private var isRefreshing = false
    /// Only touched on `queue`.
    private var openStates: [PullRequest: (isOpen: Bool?, at: Date)] = [:]

    func start(agentStore: AgentStore) {
        self.agentStore = agentStore
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    deinit { timer?.invalidate() }

    private func refresh() {
        guard !isRefreshing, let agentStore else { return }
        let terminalIds = Set(agentStore.agents.compactMap(\.supersetTerminal))
        guard !terminalIds.isEmpty else {
            agentStore.pullRequestWatches = [:]
            return
        }
        isRefreshing = true
        queue.async { [weak self] in
            guard let self else { return }
            let watches = PullRequestWatchLoader.load(
                runningStatePaths: Self.runningStatePaths(), terminalIds: terminalIds, isOpen: self.isOpen
            )
            DispatchQueue.main.async {
                self.isRefreshing = false
                self.agentStore?.pullRequestWatches = watches
            }
        }
    }

    /// The `--state` argument of every running `/watch-pr` poller.
    static func runningStatePaths() -> Set<String> {
        Set(ProcessTree.pids(named: "node").compactMap { ProcessTree.argv(of: $0).flatMap(statePath(inArguments:)) })
    }

    static func statePath(inArguments arguments: [String]) -> String? {
        guard arguments.contains(where: { $0.hasSuffix("/watch-pr/poller.js") }),
              let flag = arguments.firstIndex(of: "--state"), flag + 1 < arguments.count else { return nil }
        return arguments[flag + 1]
    }

    private func isOpen(_ pr: PullRequest) -> Bool? {
        if let known = openStates[pr], known.isOpen == false || Date().timeIntervalSince(known.at) < Self.openStateTTL {
            return known.isOpen
        }
        let isOpen = Self.fetchIsOpen(pr)
        openStates[pr] = (isOpen, Date())
        return isOpen
    }

    private static func fetchIsOpen(_ pr: PullRequest) -> Bool? {
        guard let gh = ExecutablePathResolver.resolve("gh") else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh)
        process.arguments = ["pr", "view", String(pr.number), "--repo", pr.repo, "--json", "state", "--jq", ".state"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ExecutablePathResolver.enrichedPath(base: env["PATH"] ?? "/usr/bin:/bin")
        process.environment = env
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // A stalled network call must not block later refreshes.
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationStatus == 0 else {
            DebugLog.shared.log("PullRequestWatchStore: gh could not read \(pr.fullLabel)")
            return nil
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "OPEN"
    }
}
