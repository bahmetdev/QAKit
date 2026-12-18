#if DEBUG
import Combine
import Foundation

// QAKit core: keeps records and their files in one folder and hands them to
// a transport.

/// Carries one file of a record to wherever an agent reads it.
public protocol QAKitTransport: Sendable {
    func send(file: URL, named name: String) async throws
}

public enum QAKitTransportError: Error, Sendable {
    case refused(Int)
}

/// `PUT <base>/<name>` with a write-only bearer token.
public struct QAKitHTTPTransport: QAKitTransport {
    public var base: URL
    public var token: String
    public var timeout: TimeInterval

    public init(base: URL, token: String, timeout: TimeInterval = 60) {
        self.base = base
        self.token = token
        self.timeout = timeout
    }

    public func send(file: URL, named name: String) async throws {
        var request = URLRequest(url: base.appendingPathComponent(name))
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.contentType(for: name), forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        let (_, response) = try await URLSession.shared.upload(for: request, fromFile: file)
        guard let http = response as? HTTPURLResponse else { throw QAKitTransportError.refused(0) }
        guard (200..<300).contains(http.statusCode) else { throw QAKitTransportError.refused(http.statusCode) }
    }

    public static func contentType(for name: String) -> String {
        if name.hasSuffix(".json") { return "application/json" }
        if name.hasSuffix(".png") { return "image/png" }
        if name.hasSuffix(".m4a") { return "audio/mp4" }
        return "application/octet-stream"
    }
}

/// Every record of every build, newest first, in `<folder>/records.json`
/// with the records' pictures and voice notes beside it.
@MainActor
public final class QAKitRecordStore: ObservableObject {
    public static let indexName = "records.json"

    public let directory: URL
    @Published public private(set) var records: [QAKitRecord]

    public init(directory: URL) {
        self.directory = directory
        let url = directory.appendingPathComponent(Self.indexName)
        records = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([QAKitRecord].self, from: $0) } ?? []
    }

    public func url(for file: String) -> URL { directory.appendingPathComponent(file) }

    public func record(_ id: String) -> QAKitRecord? { records.first { $0.id == id } }

    /// Saves the record's files first, so the index never names a missing one.
    @discardableResult
    public func add(_ record: QAKitRecord, files: [String: Data] = [:]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (name, data) in files { try data.write(to: url(for: name), options: .atomic) }
        } catch {
            print("[qa-records] could not save \(record.id): \(error)")
            return false
        }
        records.insert(record, at: 0)
        save()
        return true
    }

    public func update(_ id: String, _ change: (inout QAKitRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        save()
    }

    /// The tester's own change: the record has to be sent again.
    public func edit(_ id: String, _ change: (inout QAKitRecord) -> Void) {
        update(id) {
            change(&$0)
            $0.sentAt = nil
        }
    }

    /// Takes a record out of the index and keeps its files, so it can come
    /// back; `discardFiles` ends that chance.
    public func remove(_ id: String) -> (record: QAKitRecord, index: Int)? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        let record = records.remove(at: index)
        save()
        return (record, index)
    }

    /// Puts a removed record back where it stood.
    public func restore(_ record: QAKitRecord, at index: Int) {
        records.insert(record, at: min(index, records.count))
        save()
    }

    public func discardFiles(of record: QAKitRecord) {
        for file in record.files { try? FileManager.default.removeItem(at: url(for: file)) }
    }

    public func delete(_ id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        for file in records[index].files { try? FileManager.default.removeItem(at: url(for: file)) }
        records.remove(at: index)
        save()
    }

    /// Sends a record's files, then the index, and stamps it sent. Throws on
    /// the first failure; the record stays unsent and can be sent again.
    public func send(_ id: String, through transport: QAKitTransport) async throws {
        guard let record = record(id) else { return }
        for file in record.files {
            try await transport.send(file: url(for: file), named: file)
        }
        update(id) { $0.sentAt = ISO8601DateFormatter().string(from: Date()) }
        do {
            try await transport.send(file: url(for: Self.indexName), named: Self.indexName)
        } catch {
            // The agent reads the index: without it the record did not arrive.
            update(id) { $0.sentAt = nil }
            throw error
        }
    }

    /// Records whose files never reached the transport.
    public var unsent: [QAKitRecord] { records.filter { $0.sentAt == nil } }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(records).write(to: url(for: Self.indexName), options: .atomic)
        } catch {
            print("[qa-records] could not save the index: \(error)")
        }
    }
}
#endif
