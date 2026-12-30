import Testing
import Foundation
@testable import ClaudeBlobsLib

@Suite("PullRequestStore")
struct PullRequestStoreTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("prs-\(UUID().uuidString)")

    private func link(_ repo: String, _ number: Int) -> String {
        #"{"type":"pr-link","sessionId":"s","prNumber":\#(number),"prUrl":"https://github.com/\#(repo)/pull/\#(number)","prRepository":"\#(repo)"}"#
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func parsesLinksInText() {
        let text = "See https://github.com/neiybor/rails-api/pull/12993/files and https://github.com/neiybor/admin-frontend/pull/1614, https://github.com/neiybor/rails-api/pull/12993 https://github.com/neiybor/rails-api/issues/5"
        let prs = PullRequest.all(in: text)
        #expect(prs.map(\.label) == ["rails-api#12993", "admin-frontend#1614"])
        #expect(prs.first?.url.absoluteString == "https://github.com/neiybor/rails-api/pull/12993")
    }

    @Test func readsAppendedLinksAndIgnoresMentions() throws {
        let url = root.appendingPathComponent("t.jsonl")
        let mention = #"{"type":"user","message":{"content":"{\"type\":\"pr-link\"} https://github.com/a/b/pull/9"}}"#
        // An unescaped marker nested in another entry is still not a link of this session.
        let nested = #"{"type":"user","toolUseResult":{"type":"pr-link","prUrl":"https://github.com/a/b/pull/8"}}"#
        let first = [mention, nested, link("a/api", 1), link("a/api", 1)].joined(separator: "\n") + "\n"
        let second = link("a/web", 2)
        try write(first + second.prefix(40), to: url)

        let reader = PullRequestTranscriptReader()
        reader.read(url)
        #expect(reader.pullRequests.map(\.fullLabel) == ["a/api#1"])

        // The half-written line is picked up once it is complete.
        try write(first + second + "\n", to: url)
        reader.read(url)
        #expect(reader.pullRequests.map(\.fullLabel) == ["a/api#1", "a/web#2"])

        // A shorter file was replaced, so start again.
        try write(link("a/new", 3) + "\n", to: url)
        reader.read(url)
        #expect(reader.pullRequests.map(\.fullLabel) == ["a/new#3"])
    }

    @MainActor @Test func combinesTranscriptAndFirstPrompt() async throws {
        let agent = Agent.fixture(sessionId: "s", pid: 1, cwd: "/w/app", firstPrompt: "review https://github.com/a/web/pull/2 and https://github.com/a/api/pull/1")
        try write(link("a/api", 1) + "\n", to: TranscriptReader.transcriptURL(sessionId: "s", cwd: "/w/app", projectsRoot: root))
        let store = PullRequestStore(projectsRoot: root)
        store.refresh([agent])
        let deadline = Date().addingTimeInterval(20)
        while store.bySession.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.pullRequests(for: agent).map(\.fullLabel) == ["a/api#1", "a/web#2"])
    }

    @Test func ticketLink() {
        #expect(TicketID.url(for: "ENG-21821").absoluteString == "https://www.notion.so/ENG-21821")
    }
}
