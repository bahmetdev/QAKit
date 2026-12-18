#if DEBUG
import XCTest
@testable import QAKitCore

final class QAKitCoreTests: XCTestCase {
    private let sampleJSON = """
    {"qa": 1936, "date": "2026-11-18", "items": [
      {"pr": 825, "title": "Library covers", "check": "Open Library, switch Fit and Fill."},
      {"title": "No PR item", "check": "Rotate the iPad."}
    ]}
    """

    private func element(_ identifier: String, _ frame: CGRect) -> QAKitTarget {
        QAKitTarget(identifier: identifier, label: nil, value: nil, type: "UIView", frame: frame, controller: nil)
    }

    private var screen: [QAKitTarget] {
        [
            element("row", CGRect(x: 0, y: 100, width: 400, height: 60)),
            element("chip", CGRect(x: 300, y: 110, width: 80, height: 24)),
            element("bar", CGRect(x: 0, y: 800, width: 400, height: 50)),
        ]
    }

    func testArrowMeansSmallestElementUnderHead() {
        let arrow = QAKitShape(kind: .arrow, color: "orange", points: [CGPoint(x: 50, y: 400), CGPoint(x: 340, y: 120)])
        XCTAssertEqual(QAKitTargeting.target(for: arrow, among: screen)?.identifier, "chip")
        let toRow = QAKitShape(kind: .arrow, color: "orange", points: [CGPoint(x: 50, y: 400), CGPoint(x: 100, y: 130)])
        XCTAssertEqual(QAKitTargeting.target(for: toRow, among: screen)?.identifier, "row")
        let toNothing = QAKitShape(kind: .arrow, color: "orange", points: [CGPoint(x: 50, y: 400), CGPoint(x: 100, y: 500)])
        XCTAssertNil(QAKitTargeting.target(for: toNothing, among: screen))
    }

    func testSurroundingShapeMeansElementItFitsBest() {
        let aroundChip = QAKitShape(kind: .ellipse, color: "orange", points: [CGPoint(x: 290, y: 104), CGPoint(x: 390, y: 140)])
        XCTAssertEqual(QAKitTargeting.target(for: aroundChip, among: screen)?.identifier, "chip")
        let aroundRow = QAKitShape(kind: .box, color: "orange", points: [CGPoint(x: 4, y: 96), CGPoint(x: 396, y: 164)])
        XCTAssertEqual(QAKitTargeting.target(for: aroundRow, among: screen)?.identifier, "row")
        let text = QAKitShape(kind: .text, color: "orange", points: [CGPoint(x: 310, y: 120)], text: "here")
        XCTAssertNil(QAKitTargeting.target(for: text, among: screen))
    }

    @MainActor
    func testRecordStorePersistenceAndRemoveRestore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QAKitRecordStore(directory: folder)
        var record = QAKitRecord(id: "R-TEST0001", kind: .mark, created: "2026-11-18T12:00:00Z", build: 1981)
        record.marked = "R-TEST0001-marked.png"
        record.shapes = [QAKitShape(kind: .arrow, color: "orange", points: [.zero, CGPoint(x: 3, y: 4)], target: screen[1])]
        record.item = QAKitItemLink(pr: 839, title: "Highlight")
        XCTAssertTrue(store.add(record, files: ["R-TEST0001-marked.png": Data([1, 2, 3])]))
        XCTAssertEqual(store.unsent.map(\.id), ["R-TEST0001"])

        store.update("R-TEST0001") { $0.sentAt = "2026-11-18T12:01:00Z" }
        XCTAssertTrue(store.unsent.isEmpty)
        store.edit("R-TEST0001") { $0.state = .notWorking }
        XCTAssertEqual(store.unsent.count, 1)

        let removed = try XCTUnwrap(store.remove("R-TEST0001"))
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("R-TEST0001-marked.png").path))
        store.restore(removed.record, at: removed.index)
        XCTAssertEqual(store.records.count, 1)

        store.delete("R-TEST0001")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("R-TEST0001-marked.png").path))
        XCTAssertTrue(QAKitRecordStore(directory: folder).records.isEmpty)
    }

    func testNotesShouldPresentOncePerQA() throws {
        let suiteName = "QAKitCoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let notes = try XCTUnwrap(QAKitNotes.decode(Data(sampleJSON.utf8)))
        XCTAssertTrue(notes.shouldPresent(using: defaults))
        notes.markSeen(using: defaults)
        XCTAssertFalse(notes.shouldPresent(using: defaults))

        var next = notes
        next.qa = 1937
        XCTAssertTrue(next.shouldPresent(using: defaults))

        let empty = try XCTUnwrap(QAKitNotes.decode(Data(#"{"qa": 5, "items": []}"#.utf8)))
        XCTAssertFalse(empty.shouldPresent(using: defaults))
    }

    @MainActor
    func testFeedbackStoreCarryOverAndDoneInvalidation() async throws {
        let documents = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: documents) }
        let first = try XCTUnwrap(QAKitNotes.decode(Data(sampleJSON.utf8)))
        let store = QAKitFeedbackStore(notes: first, documents: documents)
        XCTAssertFalse(store.hasServer)
        let uploadResult = await store.uploadAll()
        XCTAssertNil(uploadResult)

        store.toggle(0, .notWorking)
        store.update(0) { $0.note = "Cover clipped." }
        store.markDone()
        XCTAssertNotNil(QAKitFeedbackStore(notes: first, documents: documents).doneAt)
        store.toggle(1, .done)
        XCTAssertNil(QAKitFeedbackStore(notes: first, documents: documents).doneAt)

        let next = try XCTUnwrap(QAKitNotes.decode(Data(
            #"""
            {"qa": 1937, "items": [
              {"pr": 900, "title": "New thing", "check": "Look."},
              {"pr": 825, "since": 1936, "title": "Library covers (reworded)", "check": "Open Library."}
            ]}
            """#.utf8
        )))
        let carried = QAKitFeedbackStore(notes: next, documents: documents)
        XCTAssertEqual(carried.entries.map(\.title), ["New thing", "Library covers (reworded)"])
        XCTAssertEqual(carried.entries[0].state, .untested)
        XCTAssertEqual(carried.entries[1].state, .notWorking)
        XCTAssertEqual(carried.entries[1].note, "Cover clipped.")
    }
}
#endif
