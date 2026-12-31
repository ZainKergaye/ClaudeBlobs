import Foundation

/// One `/watch-pr` poller and the session it reports to.
struct PullRequestWatch: Equatable, Sendable {
    /// Raw values are part of the Conductor's saved fingerprints.
    enum State: String, Sendable {
        /// The poller process is running.
        case watching
        /// The poller stopped by design: the pull request was approved and its checks passed.
        case readyToMerge
        /// The poller is gone, the pull request is open, and nothing recorded why.
        case stopped
    }

    let pullRequest: PullRequest
    /// The Superset terminal the poller sends events to; matches `Agent.supersetTerminal`.
    let terminalId: String
    let state: State
}

/// Reads the files `/watch-pr` keeps for each watch: `<watch>.poller.json`, owned
/// by the poller, and its sibling `<watch>`, where the skill records the outcome.
enum PullRequestWatchLoader {
    static let fileSuffix = ".poller.json"
    /// The skill requires its state files to live here.
    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("SourceCode/.artifacts")
    }
    /// Finished watches stay on disk forever, so older files are not read.
    static let maxAge: TimeInterval = 14 * 86400

    private struct PollerFile: Decodable {
        struct Relay: Decodable { let terminalId: String? }
        let owner: String
        let repo: String
        let prNumber: Int
        let lastReadyToMerge: Bool?
        let terminal: String?
        let relay: Relay?
    }

    /// Watches for `terminalIds`, keyed by terminal. `isOpen` asks GitHub about a
    /// pull request whose poller stopped, and returns nil when it cannot tell.
    static func load(
        directory: URL = defaultDirectory,
        runningStatePaths: Set<String>,
        terminalIds: Set<String>,
        now: Date = Date(),
        isOpen: (PullRequest) -> Bool?
    ) -> [String: [PullRequestWatch]] {
        let listed = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        let running = Set(runningStatePaths.map { URL(fileURLWithPath: $0).standardizedFileURL })
        let files = Set(listed.map(\.standardizedFileURL)).union(running)
            .filter { $0.lastPathComponent.hasSuffix(fileSuffix) }
            .map { url in (url: url, modified: modificationDate(url), isRunning: running.contains(url)) }
            .filter { $0.isRunning || now.timeIntervalSince($0.modified) < maxAge }
            // A pull request can be watched again later. A running poller wins, then the newest file.
            .sorted { $0.isRunning != $1.isRunning ? $0.isRunning : $0.modified > $1.modified }

        var seen: Set<String> = []
        var result: [String: [PullRequestWatch]] = [:]
        for file in files {
            guard let data = try? Data(contentsOf: file.url),
                  let poller = try? JSONDecoder().decode(PollerFile.self, from: data),
                  let terminalId = poller.relay?.terminalId, terminalIds.contains(terminalId) else { continue }
            let pr = PullRequest(repo: "\(poller.owner)/\(poller.repo)", number: poller.prNumber)
            guard seen.insert("\(terminalId) \(pr.fullLabel)").inserted else { continue }

            let state: PullRequestWatch.State
            if file.isRunning {
                state = .watching
            } else {
                let outcome = poller.terminal ?? recordedOutcome(for: file.url)
                // The developer stopped this one, or the pull request is finished.
                if ["merged", "closed", "cancelled"].contains(outcome) { continue }
                guard isOpen(pr) == true else { continue }
                let ready = outcome == "surfaced_approval" || (outcome == nil && poller.lastReadyToMerge == true)
                state = ready ? .readyToMerge : .stopped
            }
            result[terminalId, default: []].append(PullRequestWatch(pullRequest: pr, terminalId: terminalId, state: state))
        }
        return result.mapValues { $0.sorted { $0.pullRequest.fullLabel < $1.pullRequest.fullLabel } }
    }

    /// The `Terminal state:` line of the skill's own state file, or nil for `none`.
    private static func recordedOutcome(for pollerFile: URL) -> String? {
        let path = String(pollerFile.path.dropLast(fileSuffix.count))
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let key = "Terminal state:"
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(key) }) else { return nil }
        let value = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
        return value.isEmpty || value == "none" ? nil : value
    }

    private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
