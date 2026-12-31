import Foundation
import Combine

/// Pull requests each session worked on, from the `pr-link` entries Claude Code
/// writes to the transcript. Other pull requests a transcript mentions are ignored.
final class PullRequestStore: ObservableObject {
    @Published private(set) var bySession: [String: [PullRequest]] = [:]

    private let projectsRoot: URL?
    private let queue = DispatchQueue(label: "claudeblobs.pull-requests", qos: .utility)
    /// Only touched on `queue`.
    private var readers: [String: PullRequestTranscriptReader] = [:]
    private var cancellable: AnyCancellable?

    init(projectsRoot: URL? = nil) {
        self.projectsRoot = projectsRoot
    }

    func start(agentStore: AgentStore) {
        cancellable = agentStore.$agents
            .throttle(for: .seconds(5), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in self?.refresh($0) }
    }

    func refresh(_ agents: [Agent]) {
        let sessions = agents.filter { $0.parentSessionId == nil && $0.pid != 0 && $0.provider == .claudeCode }
        queue.async { [weak self] in
            guard let self else { return }
            var result: [String: [PullRequest]] = [:]
            var live: [String: PullRequestTranscriptReader] = [:]
            for agent in sessions {
                guard let cwd = agent.cwd else { continue }
                let url = TranscriptReader.transcriptURL(sessionId: agent.sessionId, cwd: cwd, projectsRoot: self.projectsRoot)
                let reader = self.readers[agent.sessionId] ?? PullRequestTranscriptReader()
                reader.read(url)
                live[agent.sessionId] = reader
                if !reader.pullRequests.isEmpty { result[agent.sessionId] = reader.pullRequests }
            }
            self.readers = live
            DispatchQueue.main.async {
                if self.bySession != result { self.bySession = result }
            }
        }
    }

    /// Adds watched pull requests, and any linked in the first prompt, such as the target of a review.
    func pullRequests(for agent: Agent) -> [PullRequest] {
        var all = bySession[agent.sessionId] ?? []
        let others = agent.pullRequestWatches.map(\.pullRequest) + PullRequest.all(in: agent.firstPrompt ?? "")
        for pr in others where !all.contains(pr) { all.append(pr) }
        return all
    }

    /// Distinct pull requests of a group of sessions.
    func pullRequests(for agents: [Agent]) -> [PullRequest] {
        var all: [PullRequest] = []
        for pr in agents.flatMap(pullRequests(for:)) where !all.contains(pr) { all.append(pr) }
        return all
    }
}

/// Reads only what was appended since the last call; transcripts can pass 20 MB.
final class PullRequestTranscriptReader {
    private(set) var pullRequests: [PullRequest] = []
    private var offset: UInt64 = 0
    private static let marker = Data("\"type\":\"pr-link\"".utf8)
    private static let chunkSize = 4 << 20

    private struct Entry: Decodable {
        let type: String
        let prUrl: String
    }

    func read(_ url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        if size < offset {
            offset = 0
            pullRequests = []
        }
        guard size > offset, (try? handle.seek(toOffset: offset)) != nil else { return }

        var pending = Data()
        while let chunk = try? handle.read(upToCount: Self.chunkSize), !chunk.isEmpty {
            pending.append(chunk)
            // The last line can still be mid-write, so leave it for the next read.
            guard let newline = pending.lastIndex(of: 0x0A) else { continue }
            let complete = pending[pending.startIndex...newline]
            scan(complete)
            offset += UInt64(complete.count)
            pending = Data(pending[(newline + 1)...])
        }
    }

    private func scan(_ data: Data) {
        var searchStart = data.startIndex
        while let hit = data.range(of: Self.marker, in: searchStart..<data.endIndex) {
            let start = data[data.startIndex..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let end = data[hit.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
            // Decoding rejects lines that only quote the marker inside other text.
            if let entry = try? JSONDecoder().decode(Entry.self, from: data[start..<end]), entry.type == "pr-link",
               let pr = PullRequest.all(in: entry.prUrl).first, !pullRequests.contains(pr) {
                pullRequests.append(pr)
            }
            searchStart = end
        }
    }
}
