import Foundation

/// One alert, as a job writes it:
/// `{ "title": "Brain follow-up", "summary": "2 reminders due", "link": "claude://…", "source": "brain-follow-up" }`
/// Only `title` is required. `id` is optional: a later alert with the same id replaces
/// the earlier notification instead of adding another.
public struct Alert: Equatable, Sendable {
    public var title: String
    public var summary: String?
    public var link: URL?
    public var source: String?
    public var id: String?

    public init(title: String, summary: String? = nil, link: URL? = nil, source: String? = nil, id: String? = nil) {
        self.title = title
        self.summary = summary
        self.link = link
        self.source = source
        self.id = id
    }
}

public enum AlertError: Error, Equatable, CustomStringConvertible {
    case tooLarge(bytes: Int)
    case notJSON
    case notAnObject
    case missingTitle
    case notText(field: String)
    case badLink(String)

    public var description: String {
        switch self {
        case .tooLarge(let bytes): "The file is \(bytes) bytes; alerts must be under \(AlertFormat.maxFileSize)."
        case .notJSON: "The file isn't valid JSON."
        case .notAnObject: "The JSON must be an object, like {\"title\": \"…\"}."
        case .missingTitle: "\"title\" is missing or empty."
        case .notText(let field): "\"\(field)\" must be text."
        case .badLink(let link): "\"\(link)\" isn't a link Mac Hub can open."
        }
    }
}

public enum AlertFormat {
    public static let maxFileSize = 64 * 1024
    public static let maxTitle = 120
    public static let maxSummary = 500
    public static let maxSource = 60

    public static func parse(_ data: Data) throws -> Alert {
        guard data.count <= maxFileSize else { throw AlertError.tooLarge(bytes: data.count) }
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: data) } catch { throw AlertError.notJSON }
        guard let object = json as? [String: Any] else { throw AlertError.notAnObject }

        func text(_ key: String) throws -> String? {
            guard let value = object[key], !(value is NSNull) else { return nil }
            guard let string = value as? String else { throw AlertError.notText(field: key) }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        guard let title = try text("title") else { throw AlertError.missingTitle }
        return Alert(
            title: clip(title, maxTitle),
            summary: try text("summary").map { clip($0, maxSummary) },
            link: try text("link").map(validateLink),
            source: try text("source").map { clip($0, maxSource) },
            id: try text("id").map { clip($0, 200) }
        )
    }

    public static func validateLink(_ string: String) throws -> URL {
        // Any kind of link is fine (claude:, obsidian:, https:, http://localhost, another
        // app's own scheme, a file). The app checks that something on the Mac opens it.
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            throw AlertError.badLink(string)
        }
        if ["http", "https"].contains(scheme), (url.host ?? "").isEmpty { throw AlertError.badLink(string) }
        return url
    }

    /// How a source reads under the title: a slug like "brain-follow-up" becomes
    /// "Brain follow-up"; anything with capitals or spaces is shown as written.
    public static func displaySource(_ source: String) -> String {
        guard source == source.lowercased(), !source.contains(" ") else { return source }
        let words = source.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    public static func encode(_ alert: Alert) -> Data {
        var object: [String: String] = ["title": alert.title]
        object["summary"] = alert.summary
        object["link"] = alert.link?.absoluteString
        object["source"] = alert.source
        object["id"] = alert.id
        // Sorted and pretty, so a file someone opens by hand is easy to read.
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    public static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }
}
