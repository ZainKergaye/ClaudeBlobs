import Testing
@testable import ClaudeBlobsLib

@Suite("TicketID")
struct TicketIDTests {
    @Test(arguments: [
        ("ENG-21822/legal-hold-records", ["ENG-21822"]),
        ("ENG-21708-___Security__check_photo_ownership", ["ENG-21708"]),
        ("ENG-21708_photo_upload", ["ENG-21708"]),
        ("/Users/me/.paradev/sessions/verify-staging-eng-21708", ["ENG-21708"]),
        ("verify-ENG-21483-ENG-21484", ["ENG-21483", "ENG-21484"]),
        ("ENG-21617/eng-21617-retry", ["ENG-21617"]),
        ("strENG-21708", []),
        ("ENG-1234567", []),
        ("watch-verification-20261230-1048", []),
        ("", []),
    ])
    func findsIds(text: String, expected: [String]) {
        #expect(TicketID.all(in: text) == expected)
    }

    @Test func usesTheFirstSourceWithAnId() {
        #expect(TicketID.resolve(from: [nil, "Editor prefill", "ENG-21617/d2-prefill", "/x/eng-99999"]) == ["ENG-21617"])
        // The name wins over a folder whose second number was cut short.
        #expect(TicketID.resolve(from: ["verify-ENG-21483-ENG-21484", "/s/verify-eng-21483-eng-2148"]) == ["ENG-21483", "ENG-21484"])
        #expect(TicketID.resolve(from: [nil, "main", "/tmp/project"]).isEmpty)
    }
}
