import Foundation

struct PullRequest: Equatable, Hashable {
    /// `owner/name`
    let repo: String
    let number: Int

    /// Without the owner, e.g. `rails-api#12993`.
    var label: String { "\(repo.split(separator: "/").last ?? "")#\(number)" }
    var fullLabel: String { "\(repo)#\(number)" }
    var url: URL { URL(string: "https://github.com/\(repo)/pull/\(number)")! }

    private static let regex = try! NSRegularExpression(
        pattern: "https://github\\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/(\\d{1,9})(?!\\d)"
    )

    /// Distinct pull requests linked in `text`, in the order they appear.
    static func all(in text: String) -> [PullRequest] {
        var found: [PullRequest] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let repo = Range(match.range(at: 1), in: text),
                  let digits = Range(match.range(at: 2), in: text),
                  let number = Int(text[digits]) else { continue }
            let pr = PullRequest(repo: String(text[repo]), number: number)
            if !found.contains(pr) { found.append(pr) }
        }
        return found
    }
}
