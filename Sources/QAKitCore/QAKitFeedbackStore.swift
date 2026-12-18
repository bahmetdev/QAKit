#if DEBUG
import AVFoundation
import Combine
import Foundation
import UIKit

public enum QAKitMark: String, Codable, Equatable, Sendable, CaseIterable {
    case untested
    /// Started, not finished: still to do, so it carries over like untested.
    case partial
    case done
    case notWorking

    /// Decided: Done or Not working. Partial still waits.
    public var isChecked: Bool { self == .done || self == .notWorking }

    public var stepped: QAKitMark {
        switch self {
        case .untested: return .partial
        case .partial: return .done
        case .done: return .notWorking
        case .notWorking: return .untested
        }
    }

    public var words: String {
        switch self {
        case .untested: return "Not checked"
        case .partial: return "Partly done"
        case .done: return "Done"
        case .notWorking: return "Not working"
        }
    }
}

extension QAKitRecordState {
    public var qaMark: QAKitMark { QAKitMark(rawValue: rawValue) ?? .untested }

    public init(_ mark: QAKitMark) {
        self = QAKitRecordState(rawValue: mark.rawValue) ?? .untested
    }
}

/// One item's feedback, exactly as written to `feedback.json`.
public struct QAKitFeedbackItem: Codable, Equatable, Sendable {
    public var pr: Int?
    public var title: String
    public var check: String
    public var link: String?
    public var highlight: String?
    /// The QA this item first appeared in, when it was carried over.
    public var since: Int?
    /// The PR's GitHub state from the notes ("open", "draft", "merged", "closed").
    public var prState: String?
    public var state: QAKitMark = .untested
    public var note: String = ""
    /// File name inside the QA folder, for example `item-2.m4a`.
    public var audio: String?
    /// Text recognised from the recording on this device, for readers who cannot play audio.
    public var transcript: String?
    /// Why there is no transcript, so a missing one in feedback.json is explained, not silent.
    public var transcriptError: String?

    public init(
        pr: Int? = nil,
        title: String,
        check: String,
        link: String? = nil,
        highlight: String? = nil,
        since: Int? = nil,
        prState: String? = nil,
        state: QAKitMark = .untested,
        note: String = "",
        audio: String? = nil,
        transcript: String? = nil,
        transcriptError: String? = nil
    ) {
        self.pr = pr
        self.title = title
        self.check = check
        self.link = link
        self.highlight = highlight
        self.since = since
        self.prState = prState
        self.state = state
        self.note = note
        self.audio = audio
        self.transcript = transcript
        self.transcriptError = transcriptError
    }

    public var linkURL: URL? {
        link.flatMap(URL.init(string:))
    }
}

public struct QAKitFeedbackFile: Codable, Sendable {
    public var qa: Int
    public var updated: String
    /// Set when the tester pressed Done: this batch is ready to read.
    public var doneAt: String?
    public var items: [QAKitFeedbackItem]

    public init(qa: Int, updated: String, doneAt: String? = nil, items: [QAKitFeedbackItem]) {
        self.qa = qa
        self.updated = updated
        self.doneAt = doneAt
        self.items = items
    }
}

/// Optional host-supplied audio joining & on-device transcription hooks.
public struct QAKitAudioHooks: Sendable {
    public var appendPart: (@Sendable (_ part: URL, _ base: URL) throws -> Void)?
    public var transcribe: (@Sendable (_ fileURL: URL) async -> (text: String?, error: String?))?
    public var logError: (@Sendable (String) -> Void)?

    public init(
        appendPart: (@Sendable (_ part: URL, _ base: URL) throws -> Void)? = nil,
        transcribe: (@Sendable (_ fileURL: URL) async -> (text: String?, error: String?))? = nil,
        logError: (@Sendable (String) -> Void)? = nil
    ) {
        self.appendPart = appendPart
        self.transcribe = transcribe
        self.logError = logError
    }

    public static let none = QAKitAudioHooks()
}

/// Saves every change at once to `Documents/qa-feedback/QA-<N>/`.
@MainActor
public final class QAKitFeedbackStore: ObservableObject {
    public let notes: QAKitNotes
    public let directory: URL
    @Published public private(set) var entries: [QAKitFeedbackItem]
    public private(set) var doneAt: String?
    /// True while the list is on screen; the floating button hides meanwhile.
    @Published public var isListPresented = false
    /// The item the tester last opened through Go: a record made on the
    /// screen it leads to belongs to it. Cleared when the list opens again.
    public var focusedItem: QAKitFeedbackItem?
    /// Set by the overlay: draws the ring around a window-space frame.
    public var highlightHandler: (@MainActor (CGRect) -> Void)?

    private let audioHooks: QAKitAudioHooks
    private let attentionHold: TimeInterval
    private let pollInterval: TimeInterval
    private var transcribing: Set<String> = []

    public var reviewedCount: Int { entries.filter { $0.state.isChecked }.count }

    /// One file's upload over a slow connection: a long voice note fits.
    public static let uploadTimeout: TimeInterval = 60

    public init(
        notes: QAKitNotes,
        documents: URL? = nil,
        audioHooks: QAKitAudioHooks = .none,
        attentionHold: TimeInterval = 5.5,
        pollInterval: TimeInterval = 0.28
    ) {
        self.notes = notes
        self.audioHooks = audioHooks
        self.attentionHold = attentionHold
        self.pollInterval = pollInterval

        let root = documents ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let directory = root.appendingPathComponent("qa-feedback/QA-\(notes.qa)", isDirectory: true)
        self.directory = directory
        let savedFile = Self.loadSaved(from: directory.appendingPathComponent("feedback.json"), qa: notes.qa)
        let saved = savedFile?.items ?? []
        let previous = Self.previousQA(root: root, before: notes.qa)

        func sameItem(_ a: QAKitFeedbackItem, _ pr: Int?, _ title: String) -> Bool {
            if let pr { return a.pr == pr }
            return a.pr == nil && a.title == title
        }

        // QANotes JSON is the authoritative list of items for this QA build;
        // dropped/merged PRs are never resurrected from older feedback files.
        var copiedAudio: [(from: URL, toIndex: Int)] = []
        let merged: [QAKitFeedbackItem] = notes.items.enumerated().map { idx, item in
            var entry = saved.first { sameItem($0, item.pr, item.title) }
            if entry == nil, item.since != nil,
               let previous,
               let carried = previous.file.items.first(where: { sameItem($0, item.pr, item.title) }) {
                var inherited = QAKitFeedbackItem(
                    pr: item.pr, title: item.title, check: item.check, state: carried.state, note: carried.note
                )
                inherited.transcript = carried.transcript
                inherited.transcriptError = carried.transcriptError
                if let audio = carried.audio {
                    copiedAudio.append((root.appendingPathComponent("qa-feedback/QA-\(previous.qa)/\(audio)"), idx))
                }
                entry = inherited
            }
            var result = entry ?? QAKitFeedbackItem(pr: item.pr, title: item.title, check: item.check)
            result.title = item.title
            result.check = item.check
            result.link = item.link
            result.highlight = item.highlight
            result.since = item.since
            result.prState = item.prState
            return result
        }
        entries = merged
        doneAt = savedFile?.doneAt

        for (source, index) in copiedAudio {
            let name = "item-\(index + 1).m4a"
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if (try? FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(name))) != nil {
                entries[index].audio = name
            }
        }
        if savedFile == nil, !entries.isEmpty { save() }
    }

    private static func loadSaved(from url: URL, qa: Int) -> QAKitFeedbackFile? {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(QAKitFeedbackFile.self, from: data),
              file.qa == qa else { return nil }
        return file
    }

    /// The newest earlier QA with a saved feedback file.
    private static func previousQA(root: URL, before qa: Int) -> (qa: Int, file: QAKitFeedbackFile)? {
        let base = root.appendingPathComponent("qa-feedback")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return nil }
        let earlier = names.compactMap { name -> Int? in
            guard name.hasPrefix("QA-"), let number = Int(name.dropFirst(3)), number < qa else { return nil }
            return number
        }.sorted(by: >)
        for number in earlier {
            let url = base.appendingPathComponent("QA-\(number)/feedback.json")
            if let file = loadSaved(from: url, qa: number) { return (number, file) }
        }
        return nil
    }

    /// Circles the element with this accessibility identifier once its screen
    /// is up: looks for it for a few seconds. Best effort, silent when absent.
    public func highlight(identifier: String) {
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(attentionHold)
            while Date() < deadline {
                try? await Task.sleep(for: .seconds(pollInterval))
                let windows = UIApplication.shared.connectedScenes
                    .compactMap { ($0 as? UIWindowScene)?.windows }
                    .flatMap { $0 }
                    .filter { $0.windowLevel == .normal && !$0.isHidden }
                for window in windows {
                    if let frame = QAKitHighlightFinder.frame(of: identifier, in: window),
                       !frame.isEmpty {
                        highlightHandler?(frame)
                        return
                    }
                }
            }
        }
    }

    public func audioURL(for index: Int) -> URL {
        directory.appendingPathComponent("item-\(index + 1).m4a")
    }

    /// Where a continued recording goes before it is joined to the note.
    public func partURL(for index: Int) -> URL {
        directory.appendingPathComponent("item-\(index + 1)-part.m4a")
    }

    /// Joins a continued recording to the end of the item's voice note.
    /// False when it could not be joined (the note stays as it was).
    public func appendRecording(at index: Int) async -> Bool {
        guard entries.indices.contains(index), entries[index].audio != nil,
              let appendPart = audioHooks.appendPart else { return false }
        let base = audioURL(for: index), part = partURL(for: index)
        do {
            try await Task.detached(priority: .userInitiated) { try appendPart(part, base) }.value
            try? FileManager.default.removeItem(at: part)
            update(index) { $0.transcriptError = nil }
            return true
        } catch {
            print("[qa-feedback] append failed: \(error)")
            try? FileManager.default.removeItem(at: part)
            return false
        }
    }

    /// Part files left by a continued take the app never finished.
    public func recoverParts() async {
        for index in entries.indices {
            let part = partURL(for: index)
            guard FileManager.default.fileExists(atPath: part.path) else { continue }
            var readable = false
            if let file = try? AVAudioFile(forReading: part) { readable = file.length > 0 }
            var joined = false
            if readable && entries[index].audio != nil {
                joined = await appendRecording(at: index) == true
            }
            if joined {
                await appendTranscript(nil, at: index)
            } else {
                try? FileManager.default.removeItem(at: part)
            }
        }
        removeStrayParts()
    }

    private func removeStrayParts() {
        let fileManager = FileManager.default
        let base = directory.deletingLastPathComponent()
        guard let folders = try? fileManager.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return }
        for folder in folders where folder.lastPathComponent.hasPrefix("QA-") {
            guard let files = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for file in files {
                let name = file.lastPathComponent
                guard name.hasSuffix("-part.m4a") || (name.hasPrefix("joining-") && name.hasSuffix(".m4a")) else { continue }
                try? fileManager.removeItem(at: file)
                print("[qa-feedback] removed stray \(folder.lastPathComponent)/\(name)")
            }
        }
    }

    /// The words of a continued recording after the note's own; with no
    /// earlier words the whole note is recognised again.
    public func appendTranscript(_ text: String?, at index: Int) async {
        guard entries.indices.contains(index), let audio = entries[index].audio else { return }
        if let text, let earlier = entries[index].transcript, !earlier.isEmpty {
            writeTranscript(earlier + " " + text, error: nil, at: index, audio: audio)
        } else {
            writeTranscript(nil, error: nil, at: index, audio: audio)
            await transcribeAudio(at: index)
        }
    }

    public func update(_ index: Int, _ change: (inout QAKitFeedbackItem) -> Void) {
        guard entries.indices.contains(index) else { return }
        change(&entries[index])
        doneAt = nil
        save()
    }

    /// Tapping the mark that is already set clears it.
    public func toggle(_ index: Int, _ mark: QAKitMark) {
        update(index) { $0.state = $0.state == mark ? .untested : mark }
    }

    public func setAudio(_ index: Int, recorded: Bool) {
        update(index) {
            $0.audio = recorded ? "item-\(index + 1).m4a" : nil
            $0.transcript = nil
            $0.transcriptError = nil
        }
        if !recorded { try? FileManager.default.removeItem(at: audioURL(for: index)) }
    }

    public func transcribeAudio(at index: Int) async {
        guard entries.indices.contains(index), let name = entries[index].audio,
              let transcribe = audioHooks.transcribe,
              transcribing.insert(name).inserted else { return }
        defer { transcribing.remove(name) }
        let url = directory.appendingPathComponent(name)
        let result = await transcribe(url)
        writeTranscript(result.text, error: result.error, at: index, audio: name)
    }

    /// Recordings with neither text nor a reason yet, transcribed before the batch is marked done.
    public func transcribeMissing() async {
        guard audioHooks.transcribe != nil else { return }
        for index in entries.indices where entries[index].audio != nil
            && entries[index].transcript == nil && entries[index].transcriptError == nil {
            await transcribeAudio(at: index)
        }
    }

    /// The words the live recognizer heard while recording.
    public func setTranscript(_ text: String, at index: Int) {
        guard let audio = entries.indices.contains(index) ? entries[index].audio : nil else { return }
        writeTranscript(text, error: nil, at: index, audio: audio)
    }

    private func writeTranscript(_ text: String?, error: String?, at index: Int, audio: String) {
        guard entries.indices.contains(index), entries[index].audio == audio else { return }
        entries[index].transcript = text
        entries[index].transcriptError = error
        save()
    }

    /// The tester is finished: the batch in the QA folder is ready to read.
    public func markDone() {
        doneAt = ISO8601DateFormatter().string(from: Date())
        save()
    }

    public var hasServer: Bool {
        guard let base = notes.feedbackURL.flatMap({ URL(string: $0) }), base.scheme == "https" else { return false }
        return !(notes.feedbackToken ?? "").isEmpty
    }

    /// Sends feedback.json and the voice notes to the server this build was given.
    public func uploadAll() async -> String? {
        guard hasServer, let base = notes.feedbackURL.flatMap({ URL(string: $0) }),
              let token = notes.feedbackToken else { return nil }
        var names = ["feedback.json"]
        names += entries.compactMap(\.audio)
        for name in names {
            var request = URLRequest(url: base.appendingPathComponent("QA-\(notes.qa)/\(name)"))
            request.httpMethod = "PUT"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(name.hasSuffix(".json") ? "application/json" : "audio/mp4", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = Self.uploadTimeout
            do {
                let (_, response) = try await URLSession.shared.upload(
                    for: request, fromFile: directory.appendingPathComponent(name)
                )
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    return "The server refused \(name). Saved on this iPhone, try Done again."
                }
            } catch {
                return "Could not send \(name): \(error.localizedDescription). Saved on this iPhone, try Done again."
            }
        }
        return nil
    }

    private func save() {
        let file = QAKitFeedbackFile(
            qa: notes.qa,
            updated: ISO8601DateFormatter().string(from: Date()),
            doneAt: doneAt,
            items: entries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(file).write(to: directory.appendingPathComponent("feedback.json"), options: .atomic)
        } catch {
            if let logError = audioHooks.logError {
                logError("qa feedback save failed: \(error.localizedDescription)")
            } else {
                print("[qa-feedback] save failed: \(error.localizedDescription)")
            }
        }
    }
}
#endif
