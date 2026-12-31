import Foundation

/// A slash command at the start of a prompt, such as `/verify-ticket-staging ENG-123 --release …`.
struct SlashCommand: Equatable {
    /// Without the slash or the plugin prefix.
    let name: String
    let arguments: [String]

    init?(prompt: String?) {
        // The command and its ids come first; prompts can be very long.
        guard let start = prompt?.prefix(400).drop(while: \.isWhitespace), start.first == "/" else { return nil }
        let words = start.split(whereSeparator: \.isWhitespace).map(String.init)
        let first = words[0]
        let name = first.dropFirst().split(separator: ":").last.map(String.init) ?? ""
        // A prompt can also start with a file path.
        guard !name.isEmpty, !name.contains("/") else { return nil }
        self.name = name
        self.arguments = Array(words.dropFirst())
    }

    /// The tickets the command was started for: the ids right after its name.
    var ticketIds: [String] {
        var ids: [String] = []
        for argument in arguments {
            let found = argument.uppercased().hasPrefix("ENG") ? TicketID.all(in: argument) : []
            if found.isEmpty { break }
            ids += found.filter { !ids.contains($0) }
        }
        return ids
    }
}

/// A job that starts its own session each time it runs. The board folds its runs into one card.
struct Automation: Equatable, Identifiable {
    let name: String
    let symbol: String
    let commands: Set<String>
    /// A resumed run's first prompt is "Continue where you left off.", so only its folder identifies it.
    let folderPrefix: String

    var id: String { folderPrefix }

    static let all: [Automation] = [
        Automation(name: "Release sign-off", symbol: "checkmark.seal.fill", commands: ["watch-release-signoff"], folderPrefix: "release-signoff-"),
        Automation(name: "Watch verification", symbol: "binoculars.fill", commands: ["watch-verification"], folderPrefix: "watch-verification-"),
        Automation(name: "Morning brief", symbol: "sun.max.fill", commands: ["start-my-day", "morning"], folderPrefix: "start-my-day-"),
    ]

    static func running(in agent: Agent) -> Automation? {
        let command = SlashCommand(prompt: agent.firstPrompt)?.name
        let folder = agent.cwd.map { ($0 as NSString).lastPathComponent } ?? ""
        return all.first { automation in
            command.map(automation.commands.contains) == true || folder.hasPrefix(automation.folderPrefix)
        }
    }
}
