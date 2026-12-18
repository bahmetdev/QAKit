#if DEBUG
import Combine
import SwiftUI
import UIKit

/// What the bar is doing; the bar and the overlay follow it.
public enum QAKitMarkupMode: Equatable, Sendable {
    case idle
    /// The screen is frozen and shapes are being drawn on it.
    case drawing
    /// A voice note is being taken while the app stays in use.
    case recording
    /// A stopped voice note waits to be played back, thrown away or kept.
    case reviewing
    /// A screenshot was taken: a diagonal drag picks an area of it to keep
    /// as a second picture; Done keeps the whole screen alone.
    case cropping
}

/// A screenshot waiting in the bar: its frozen screen and the area picked on it.
public struct QAKitPendingShot: Identifiable {
    public let id = UUID()
    public let screen: QAKitFrozenScreen
    public let area: CGRect?
    /// The area's box in the markup's color, with what it surrounds.
    public let box: QAKitShape?

    public init(screen: QAKitFrozenScreen, area: CGRect?, box: QAKitShape?) {
        self.screen = screen
        self.area = area
        self.box = box
    }

    /// What its circle and its full view show: the area, else the screen.
    public var preview: UIImage {
        area.flatMap { QAKitScreenCapture.crop(screen.image, to: $0) } ?? screen.image
    }
}

/// Optional host-supplied voice recorder so QAKit never pulls AVFoundation mic permissions into apps without voice.
@MainActor
public protocol QAKitVoiceRecorder: AnyObject {
    var isRecording: Bool { get }
    var isPaused: Bool { get }
    var isPlaying: Bool { get }
    var currentTime: TimeInterval { get }
    var audioLevel: Float { get }
    var stateDidChange: AnyPublisher<Void, Never> { get }
    func startRecording(to url: URL, continuing existingURL: URL?) async -> Bool
    func stopRecording() -> Task<String?, Never>
    func pause()
    func resume()
    func play(_ url: URL)
    func stop()
}

extension QAKitVoiceRecorder {
    public var stateDidChange: AnyPublisher<Void, Never> { Empty().eraseToAnyPublisher() }
}

extension QAKitVoiceRecorder where Self: ObservableObject {
    public var stateDidChange: AnyPublisher<Void, Never> {
        objectWillChange.map { _ in () }.eraseToAnyPublisher()
    }
}

@MainActor
public final class QAKitMarkupSession: ObservableObject, QAKitOverlayBarModel {
    public let feedback: QAKitFeedbackStore
    public let records: QAKitRecordStore
    public let voiceRecorder: (any QAKitVoiceRecorder)?
    public var onHaptic: @MainActor (QAKitHaptic) -> Void

    @Published public private(set) var mode = QAKitMarkupMode.idle
    @Published public var tool = QAKitShapeKind.arrow
    @Published public var colorName: String {
        didSet { UserDefaults.standard.set(colorName, forKey: colorKey) }
    }
    @Published public var shapes: [QAKitShape] = []
    @Published public private(set) var notice: String?
    @Published public private(set) var microphoneRefused = false
    @Published public var isCollapsed: Bool {
        didSet { UserDefaults.standard.set(isCollapsed, forKey: collapsedKey) }
    }
    @Published public var isStashed: Bool {
        didSet { UserDefaults.standard.set(isStashed, forKey: stashedKey) }
    }
    @Published public var restsOnRight = true
    public var barWidth: CGFloat = 0
    public private(set) var frozen: QAKitFrozenScreen?
    @Published public private(set) var shots: [QAKitPendingShot] = []

    /// The scene and the overlay's own window, which is left out of pictures.
    public var surface: (() -> (scene: UIWindowScene, overlay: UIWindow)?)?
    /// Set by the canvas: a label still being typed becomes a shape.
    public var commitPendingText: (() -> Void)?
    public var inkStyleProvider: () -> QAKitInkStyle

    public var canStashNow: Bool { mode == .idle && shots.isEmpty }
    public var hasVoiceCapability: Bool { voiceRecorder != nil }

    private let colorKey: String
    private let collapsedKey: String
    private let stashedKey: String
    private var recordingID: String?
    private var noticeTask: Task<Void, Never>?
    private var isStarting = false
    private var pendingVoice: (id: String, duration: TimeInterval, words: Task<String?, Never>)?
    private var cancellables = Set<AnyCancellable>()

    public init(
        feedback: QAKitFeedbackStore,
        records: QAKitRecordStore? = nil,
        voiceRecorder: (any QAKitVoiceRecorder)? = nil,
        defaultsPrefix: String = "qakit.markup",
        inkStyleProvider: (() -> QAKitInkStyle)? = nil,
        onHaptic: @escaping @MainActor (QAKitHaptic) -> Void = QAKitOverlayStyle.defaultHaptic(_:)
    ) {
        self.feedback = feedback
        self.records = records ?? QAKitRecordStore(
            directory: feedback.directory.deletingLastPathComponent().appendingPathComponent("records", isDirectory: true)
        )
        self.voiceRecorder = voiceRecorder
        self.colorKey = "\(defaultsPrefix).color"
        self.collapsedKey = "\(defaultsPrefix).collapsed"
        self.stashedKey = "\(defaultsPrefix).stashed"
        self.colorName = UserDefaults.standard.string(forKey: "\(defaultsPrefix).color") ?? "orange"
        self.isCollapsed = UserDefaults.standard.object(forKey: "\(defaultsPrefix).collapsed") as? Bool ?? true
        self.isStashed = UserDefaults.standard.bool(forKey: "\(defaultsPrefix).stashed")
        self.inkStyleProvider = inkStyleProvider ?? { QAKitInkStyle.standard() }
        self.onHaptic = onHaptic
        voiceRecorder?.stateDidChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    public var inkStyle: QAKitInkStyle { inkStyleProvider() }

    // MARK: Drawing

    public func startDrawing() {
        guard mode == .idle, !isStarting, let frozen = freeze() else { return }
        self.frozen = frozen
        shapes = []
        mode = .drawing
    }

    public func undo() {
        commitPendingText?()
        guard !shapes.isEmpty else { return }
        shapes.removeLast()
    }

    public func resolved(_ shape: QAKitShape) -> QAKitShape {
        var copy = shape
        copy.target = QAKitTargeting.target(for: shape, among: frozen?.elements ?? [])
        return copy
    }

    public func cancelDrawing() {
        guard mode == .drawing else { return }
        commitPendingText?()
        frozen = nil
        shapes = []
        mode = .idle
    }

    public func finishDrawing() {
        guard mode == .drawing else { return }
        commitPendingText?()
        let taken = frozen
        let drawn = shapes
        frozen = nil
        shapes = []
        mode = .idle
        guard let screen = taken, !drawn.isEmpty else { return }
        let id = QAKitRecord.newID()
        var record = makeRecord(id, kind: .mark, screen: screen)
        record.shapes = drawn
        record.marked = "\(id)-marked.png"
        var files: [String: Data] = [:]
        files["\(id)-marked.png"] = QAKitScreenCapture.render(drawn, over: screen.image, style: inkStyle).pngData()
        files["\(id)-clean.png"] = screen.image.pngData()
        file(record, files: files)
    }

    // MARK: Screenshot

    public func takeScreenshot() {
        guard mode == .idle, !isStarting, let frozen = freeze() else { return }
        self.frozen = frozen
        shapes = []
        mode = .cropping
    }

    public func addShot(area: CGRect?) {
        guard mode == .cropping, let screen = frozen else { return }
        let box = area.map {
            resolved(QAKitShape(kind: .box, color: colorName, points: [$0.origin, CGPoint(x: $0.maxX, y: $0.maxY)]))
        }
        shots.append(QAKitPendingShot(screen: screen, area: area, box: box))
        frozen = nil
        shapes = []
        mode = .idle
    }

    public func cancelScreenshot() {
        guard mode == .cropping else { return }
        frozen = nil
        shapes = []
        mode = .idle
    }

    public func removeShot(_ id: UUID) {
        shots.removeAll { $0.id == id }
    }

    public func discardShots() {
        shots = []
    }

    public func saveShots() {
        guard let first = shots.first else { return }
        let taken = shots
        shots = []
        let id = QAKitRecord.newID()
        var record = makeRecord(id, kind: .shot, screen: first.screen)
        var files: [String: Data] = [:]
        var pictures: [QAKitShot] = []
        for (index, shot) in taken.enumerated() {
            let name = index == 0 ? id : "\(id)-\(index + 1)"
            var picture = QAKitShot(clean: "\(name)-clean.png", screen: shot.screen.context)
            files[picture.clean] = shot.screen.image.pngData()
            if let area = shot.area, let cut = QAKitScreenCapture.crop(shot.screen.image, to: area)?.pngData() {
                picture.area = "\(name)-area.png"
                picture.areaFrame = area
                picture.shapes = shot.box.map { [$0] } ?? []
                files["\(name)-area.png"] = cut
            }
            pictures.append(picture)
        }
        record.shots = pictures
        record.clean = pictures[0].clean
        record.area = pictures[0].area
        record.areaFrame = pictures[0].areaFrame
        record.shapes = pictures[0].shapes
        file(record, files: files)
    }

    // MARK: Voice

    public func startRecording() {
        guard let voiceRecorder, mode == .idle, !isStarting, let frozen = freeze() else { return }
        isStarting = true
        let id = QAKitRecord.newID()
        try? FileManager.default.createDirectory(at: records.directory, withIntermediateDirectories: true)
        Task { @MainActor in
            let started = await voiceRecorder.startRecording(to: records.url(for: "\(id).m4a"), continuing: nil)
            isStarting = false
            microphoneRefused = !started
            guard started else {
                onHaptic(.failed)
                return
            }
            self.frozen = frozen
            shapes = []
            recordingID = id
            mode = .recording
        }
    }

    public func addPin(at point: CGPoint) {
        guard mode == .recording, let voiceRecorder else { return }
        let number = shapes.filter { $0.kind == .pin }.count + 1
        var pin = QAKitShape(kind: .pin, color: colorName, points: [point], text: "\(number)")
        pin.time = voiceRecorder.currentTime
        onHaptic(.selectionChanged)
        shapes.append(resolved(pin))
    }

    public func finishRecording() {
        guard mode == .recording, let id = recordingID, let voiceRecorder else { return }
        let duration = voiceRecorder.currentTime
        let words = voiceRecorder.stopRecording()
        recordingID = nil
        pendingVoice = (id, duration, words)
        onHaptic(.selectionChanged)
        mode = .reviewing
    }

    public func toggleReviewPlayback() {
        guard mode == .reviewing, let pending = pendingVoice, let voiceRecorder else { return }
        if voiceRecorder.isPlaying {
            voiceRecorder.stop()
        } else {
            voiceRecorder.play(records.url(for: "\(pending.id).m4a"))
        }
    }

    public func discardVoice() {
        guard mode == .reviewing, let pending = pendingVoice else { return }
        voiceRecorder?.stop()
        pending.words.cancel()
        try? FileManager.default.removeItem(at: records.url(for: "\(pending.id).m4a"))
        pendingVoice = nil
        frozen = nil
        shapes = []
        onHaptic(.cleared)
        mode = .idle
    }

    public func keepVoice() {
        guard mode == .reviewing, let pending = pendingVoice, let frozen else { return }
        voiceRecorder?.stop()
        let id = pending.id
        let pins = shapes
        pendingVoice = nil
        self.frozen = nil
        shapes = []
        mode = .idle
        var record = makeRecord(id, kind: .voice, screen: frozen)
        record.audio = "\(id).m4a"
        record.duration = pending.duration
        var files: [String: Data] = [:]
        files["\(id)-clean.png"] = frozen.image.pngData()
        if !pins.isEmpty {
            record.shapes = pins
            record.marked = "\(id)-marked.png"
            files["\(id)-marked.png"] = QAKitScreenCapture.render(pins, over: frozen.image, style: inkStyle).pngData()
        }
        guard save(record, files: files) else { return }
        Task { @MainActor in
            let text = await pending.words.value
            records.update(id) { $0.transcript = text }
            send(record)
        }
    }

    // MARK: Records

    private func freeze() -> QAKitFrozenScreen? {
        guard let surface = surface?() else { return nil }
        return QAKitScreenCapture.freeze(scene: surface.scene, overlay: surface.overlay, route: feedback.focusedItem?.link)
    }

    private func makeRecord(_ id: String, kind: QAKitRecordKind, screen: QAKitFrozenScreen) -> QAKitRecord {
        var record = QAKitRecord(
            id: id, kind: kind,
            created: ISO8601DateFormatter().string(from: Date()),
            build: feedback.notes.qa,
            screen: screen.context
        )
        record.clean = "\(id)-clean.png"
        if let item = feedback.focusedItem {
            record.item = QAKitItemLink(pr: item.pr, title: item.title)
        }
        return record
    }

    private func file(_ record: QAKitRecord, files: [String: Data]) {
        if save(record, files: files) { send(record) }
    }

    private func save(_ record: QAKitRecord, files: [String: Data]) -> Bool {
        guard records.add(record, files: files) else {
            onHaptic(.failed)
            showNotice("Not saved")
            return false
        }
        onHaptic(record.kind == .mark ? .saved : .captured)
        return true
    }

    private func send(_ record: QAKitRecord) {
        let name = record.item?.pr.map { "#\($0)" } ?? "New"
        guard let transport else {
            showNotice("Saved \(name)")
            return
        }
        Task { @MainActor in
            do {
                try await records.send(record.id, through: transport)
                showNotice("Sent \(name)")
            } catch {
                onHaptic(.failed)
                showNotice("Saved, not sent")
            }
        }
    }

    private var transport: QAKitTransport? {
        guard feedback.hasServer, let base = feedback.notes.feedbackURL.flatMap({ URL(string: $0) }),
              let token = feedback.notes.feedbackToken else { return nil }
        return QAKitHTTPTransport(
            base: base.appendingPathComponent("records"), token: token,
            timeout: QAKitFeedbackStore.uploadTimeout
        )
    }

    public func sendUnsent() async -> String? {
        guard let transport else { return nil }
        for record in records.unsent {
            do {
                try await records.send(record.id, through: transport)
            } catch {
                return "Could not send \(record.id): \(error.localizedDescription). Saved on this iPhone, try Done again."
            }
        }
        return nil
    }

    public func showNotice(_ words: String) {
        notice = words
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}
#endif
