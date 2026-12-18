#if DEBUG
import Foundation

/// What a QA build asks the tester to check, shown once per QA number.
public struct QAKitNotes: Decodable, Equatable, Sendable {
    public struct Item: Decodable, Equatable, Sendable {
        /// The pull request number, shown as "#825"; omit for a change without one.
        public var pr: Int?
        /// A short plain description of the change.
        public var title: String
        /// What to check on the device.
        public var check: String
        /// A deep link to the screen to check; the row gets a Go control.
        public var link: String?
        /// The accessibility identifier of the element to circle once the screen is open.
        public var highlight: String?
        /// The QA this item first appeared in, when it is carried over from an earlier one.
        public var since: Int?
        /// The pull request's state on GitHub when Builds made this build:
        /// "open", "draft", "merged" or "closed" (closed without merging).
        public var prState: String?

        public init(
            pr: Int? = nil,
            title: String,
            check: String,
            link: String? = nil,
            highlight: String? = nil,
            since: Int? = nil,
            prState: String? = nil
        ) {
            self.pr = pr
            self.title = title
            self.check = check
            self.link = link
            self.highlight = highlight
            self.since = since
            self.prState = prState
        }
    }

    public var qa: Int
    public var date: String?
    public var items: [Item]
    /// Where Done sends the feedback (an https base URL), and the write-only
    /// token for it. Both optional: without them Done only marks the batch
    /// ready on this iPhone.
    public var feedbackURL: String?
    public var feedbackToken: String?

    public init(
        qa: Int,
        date: String? = nil,
        items: [Item],
        feedbackURL: String? = nil,
        feedbackToken: String? = nil
    ) {
        self.qa = qa
        self.date = date
        self.items = items
        self.feedbackURL = feedbackURL
        self.feedbackToken = feedbackToken
    }

    public static func load(resourceName: String = "QANotes", bundle: Bundle = .main) -> QAKitNotes? {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    public static func decode(_ data: Data) -> QAKitNotes? {
        try? JSONDecoder().decode(QAKitNotes.self, from: data)
    }

    /// Once per QA number: a new number shows the sheet again, a relaunch of the same build does not.
    public func shouldPresent(seenKey: String = "qakit.notes.seenQA", using defaults: UserDefaults = .standard) -> Bool {
        !items.isEmpty && defaults.integer(forKey: seenKey) != qa
    }

    public func markSeen(seenKey: String = "qakit.notes.seenQA", using defaults: UserDefaults = .standard) {
        defaults.set(qa, forKey: seenKey)
    }

    public var title: String { "What's in QA \(qa)" }

    /// Reads an optional Debug build label injected into Info.plist (e.g. "QA 2516").
    public static func buildLabel(infoDictionaryKey: String = "QA_BUILD_LABEL", bundle: Bundle = .main) -> String? {
        guard let raw = bundle.infoDictionary?[infoDictionaryKey] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
#endif
