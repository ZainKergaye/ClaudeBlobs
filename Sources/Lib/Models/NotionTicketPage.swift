import Foundation

/// One page of `ntn datasources query --json` output.
struct NotionTicketPage {
    let tickets: [NotionTicket]
    /// Nil on the last page.
    let nextCursor: String?

    init(data: Data) throws {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [Any] else { throw NotionCLI.Failure.unreadable }
        tickets = results.compactMap { ($0 as? [String: Any]).flatMap(Self.ticket) }
        nextCursor = root["has_more"] as? Bool == true ? root["next_cursor"] as? String : nil
    }

    private static func ticket(from page: [String: Any]) -> NotionTicket? {
        guard !["archived", "is_archived", "in_trash"].contains(where: { page[$0] as? Bool == true }),
              let properties = page["properties"] as? [String: Any],
              let uniqueId = value(ofType: "unique_id", in: properties) as? [String: Any],
              let prefix = uniqueId["prefix"] as? String, !prefix.isEmpty,
              let number = uniqueId["number"] as? Int else { return nil }
        let id = "\(prefix)-\(number)"
        let title = (value(ofType: "title", in: properties) as? [[String: Any]] ?? [])
            .compactMap { $0["plain_text"] as? String }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let status = value(ofType: "status", preferring: "Status", in: properties) as? [String: Any]
        let due = (properties["Due Date"] as? [String: Any])?["date"] as? [String: Any]
        return NotionTicket(
            id: id,
            title: title.isEmpty ? "Untitled" : title,
            status: status?["name"] as? String ?? "",
            url: (page["url"] as? String).flatMap(URL.init(string:)) ?? TicketID.url(for: id),
            dueDate: (due?["end"] as? String ?? due?["start"] as? String).flatMap(date),
            lastEditedAt: (page["last_edited_time"] as? String).flatMap(date),
            statusColor: status?["color"] as? String
        )
    }

    private static func value(ofType type: String, preferring name: String? = nil, in properties: [String: Any]) -> Any? {
        let matches = properties.compactMapValues { $0 as? [String: Any] }.filter { $0.value["type"] as? String == type }
        let match = name.flatMap { matches[$0] } ?? matches.min { $0.key < $1.key }?.value
        return match?[type]
    }

    /// Notion sends `2026-01-31` for a plain day, which means that day in the user's own time zone.
    private static func date(from text: String) -> Date? {
        if text.count == 10 {
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return Calendar(identifier: .gregorian)
                .date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = .withInternetDateTime
        return formatter.date(from: text)
    }
}
