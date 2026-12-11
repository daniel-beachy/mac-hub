import Foundation
import Testing
@testable import AlertKit

private func json(_ text: String) -> Data { Data(text.utf8) }

private func tempInbox() throws -> AlertInbox {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "machub-alerts-\(UUID().uuidString)", directoryHint: .isDirectory)
    let inbox = AlertInbox(folder: folder)
    try inbox.ensureFolders()
    return inbox
}

private func setDates(_ url: URL, _ date: Date) throws {
    try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
}

@Suite struct FormatTests {
    @Test func parsesTheDocumentedExample() throws {
        let alert = try AlertFormat.parse(json("""
        { "title": "Brain follow-up", "summary": "2 reminders due",
          "link": "claude://claude.ai/epitaxy/abc", "source": "brain-follow-up" }
        """))
        #expect(alert.title == "Brain follow-up")
        #expect(alert.summary == "2 reminders due")
        #expect(alert.link?.absoluteString == "claude://claude.ai/epitaxy/abc")
        #expect(alert.source == "brain-follow-up")
        #expect(alert.id == nil)
    }

    @Test func onlyTitleIsRequired() throws {
        let alert = try AlertFormat.parse(json(#"{"title": "  Backup done  ", "summary": "", "extra": 5}"#))
        #expect(alert == Alert(title: "Backup done"))
    }

    @Test func rejectsMissingOrBadFields() {
        #expect(throws: AlertError.missingTitle) { try AlertFormat.parse(json(#"{"summary": "x"}"#)) }
        #expect(throws: AlertError.missingTitle) { try AlertFormat.parse(json(#"{"title": "   "}"#)) }
        #expect(throws: AlertError.notText(field: "title")) { try AlertFormat.parse(json(#"{"title": 3}"#)) }
        #expect(throws: AlertError.notAnObject) { try AlertFormat.parse(json(#"["title"]"#)) }
        #expect(throws: AlertError.notJSON) { try AlertFormat.parse(json(#"{"title": "half"#)) }
        #expect(throws: AlertError.notJSON) { try AlertFormat.parse(Data()) }
    }

    @Test func anyRealLinkPasses() throws {
        #expect(try AlertFormat.validateLink("https://example.com/x").host == "example.com")
        #expect(try AlertFormat.validateLink("http://localhost:8080/review").port == 8080)
        #expect(try AlertFormat.validateLink("obsidian://open?vault=v&file=f").scheme == "obsidian")
        #expect(try AlertFormat.validateLink("claude://claude.ai/x").scheme == "claude")
        #expect(try AlertFormat.validateLink("file:///tmp/report.txt").isFileURL)
        #expect(try AlertFormat.validateLink("financehub://alerts").scheme == "financehub")
        #expect(throws: AlertError.badLink("https:nothing")) { try AlertFormat.validateLink("https:nothing") }
        #expect(throws: AlertError.badLink("not a link")) { try AlertFormat.validateLink("not a link") }
        #expect(throws: AlertError.badLink("/just/a/path")) {
            try AlertFormat.parse(json(#"{"title": "x", "link": "/just/a/path"}"#))
        }
    }

    @Test func slugSourcesReadNicely() {
        #expect(AlertFormat.displaySource("brain-follow-up") == "Brain follow up")
        #expect(AlertFormat.displaySource("finance_hub") == "Finance hub")
        #expect(AlertFormat.displaySource("Finance Hub") == "Finance Hub")
    }

    @Test func longTextIsClippedNotRejected() throws {
        let long = String(repeating: "a", count: 1000)
        let alert = try AlertFormat.parse(json(#"{"title": "\#(long)", "summary": "\#(long)"}"#))
        #expect(alert.title.count == AlertFormat.maxTitle)
        #expect(alert.title.hasSuffix("…"))
        #expect(alert.summary?.count == AlertFormat.maxSummary)
    }

    @Test func rejectsHugeFiles() {
        let huge = Data(count: AlertFormat.maxFileSize + 1)
        #expect(throws: AlertError.tooLarge(bytes: huge.count)) { try AlertFormat.parse(huge) }
    }

    @Test func encodeRoundTrips() throws {
        let alert = Alert(title: "T", summary: "S", link: URL(string: "https://example.com/a/b"), source: "job", id: "daily")
        #expect(try AlertFormat.parse(AlertFormat.encode(alert)) == alert)
        #expect(String(decoding: AlertFormat.encode(alert), as: UTF8.self).contains("https://example.com/a/b"))
    }
}

@Suite struct InboxTests {
    @Test func writeIsReadBackAndPendingSkipsTheRest() throws {
        let inbox = try tempInbox()
        let written = try inbox.write(Alert(title: "Hello", source: "Brain Follow-up!"))
        #expect(written.pathExtension == "json")
        #expect(written.lastPathComponent.contains("brain-follow-up"))
        try Data("x".utf8).write(to: inbox.folder.appending(path: ".hidden.json"))
        try Data("x".utf8).write(to: inbox.folder.appending(path: "still-writing.tmp"))
        #expect(inbox.pending().map(\.lastPathComponent) == [written.lastPathComponent])
        guard case .ready(let alert, _) = inbox.read(written) else { Issue.record("not ready"); return }
        #expect(alert.title == "Hello")
    }

    @Test func pendingIsOldestFirst() throws {
        let inbox = try tempInbox()
        let newer = inbox.folder.appending(path: "b.json")
        let older = inbox.folder.appending(path: "a-but-newer-name.json")
        try json(#"{"title": "1"}"#).write(to: newer)
        try json(#"{"title": "2"}"#).write(to: older)
        try setDates(newer, Date(timeIntervalSince1970: 2_000))
        try setDates(older, Date(timeIntervalSince1970: 1_000))
        #expect(inbox.pending().map(\.lastPathComponent) == ["a-but-newer-name.json", "b.json"])
    }

    @Test func halfWrittenFilesWaitThenGetRejected() throws {
        let inbox = try tempInbox()
        let url = inbox.folder.appending(path: "partial.json")
        try json(#"{"title": "par"#).write(to: url)
        let written = Date()
        try setDates(url, written)
        #expect(inbox.read(url, now: written.addingTimeInterval(1)) == .wait)
        guard case .reject(let reason) = inbox.read(url, now: written.addingTimeInterval(10)) else {
            Issue.record("expected a rejection"); return
        }
        #expect(reason.contains("JSON"))
    }

    @Test func completeButWrongFilesAreRejectedAtOnce() throws {
        let inbox = try tempInbox()
        let url = inbox.folder.appending(path: "bad.json")
        try json(#"{"title": "x", "link": "not a link"}"#).write(to: url)
        guard case .reject(let reason) = inbox.read(url) else { Issue.record("expected a rejection"); return }
        #expect(reason.contains("not a link"))
        let txt = inbox.folder.appending(path: "note.txt")
        try json(#"{"title": "x"}"#).write(to: txt)
        #expect(inbox.read(txt) == .reject("Only .json files are read from the alerts folder."))
    }

    @Test func archiveMovesWithoutOverwriting() throws {
        let inbox = try tempInbox()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var moved: [URL] = []
        for _ in 0..<2 {
            let url = inbox.folder.appending(path: "same.json")
            try json(#"{"title": "x"}"#).write(to: url)
            moved.append(try inbox.archive(url, to: .sent, now: now))
        }
        #expect(Set(moved).count == 2)
        #expect(moved.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == "sent" })
        #expect(moved[1].lastPathComponent.hasSuffix(" same 2.json"))
        #expect(inbox.pending().isEmpty)
    }

    @Test func rejectedFilesKeepTheirReason() throws {
        let inbox = try tempInbox()
        let url = inbox.folder.appending(path: "oops.json")
        try json("[]").write(to: url)
        let dest = try inbox.archive(url, to: .rejected, reason: "Not an object")
        let note = dest.deletingPathExtension().appendingPathExtension("reason.txt")
        #expect(try String(contentsOf: note, encoding: .utf8) == "Not an object\n")
        #expect(FileManager.default.fileExists(atPath: dest.path))
    }

    @Test func slugs() {
        #expect(AlertInbox.slug("Brain Follow-up!") == "brain-follow-up")
        #expect(AlertInbox.slug("???") == "alert")
    }
}
