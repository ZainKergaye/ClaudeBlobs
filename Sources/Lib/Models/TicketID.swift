import Foundation

/// Finds engineering ticket ids such as `ENG-21708` in session names, branches, and folders.
enum TicketID {
    // The lookarounds reject ids inside longer words or numbers, such as `strENG-123`.
    private static let regex = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9])ENG[-_ ](\\d{3,6})(?![A-Za-z0-9])", options: .caseInsensitive
    )

    /// Distinct ids in the order they appear, as `ENG-<number>`.
    static func all(in text: String) -> [String] {
        var ids: [String] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            let id = "ENG-\(text[range])"
            if !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    /// Notion redirects a prefixed unique id to its page.
    static func url(for id: String) -> URL { URL(string: "https://www.notion.so/\(id)")! }

    /// Ids from the first source that has any. Put folder paths last: generated
    /// session folders are cut to a fixed length, which can shorten a number.
    static func resolve(from sources: [String?]) -> [String] {
        sources.lazy.compactMap { $0 }.map(all(in:)).first { !$0.isEmpty } ?? []
    }
}
