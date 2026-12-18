#if DEBUG
import QAKitCore
import SwiftUI
import UIKit

private struct QAKitDeletedRecord: Equatable {
    let record: QAKitRecord
    let index: Int
    var id: String { record.id }
}

private struct QAKitRecordPicturePresentation: Identifiable {
    let record: QAKitRecord
    var id: String { record.id }
}

public struct QAKitNotesSheetView: View {
    @ObservedObject var store: QAKitFeedbackStore
    @ObservedObject var session: QAKitMarkupSession
    @ObservedObject var records: QAKitRecordStore
    let accentColor: Color
    let onContinue: () -> Void
    let onOpenLink: (QAKitFeedbackItem) -> Void

    @State private var isSending = false
    @State private var sendMessage: String?
    @State private var openPictures: QAKitRecordPicturePresentation?
    @State private var deletedRecord: QAKitDeletedRecord?
    @State private var playingRecordID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        store: QAKitFeedbackStore,
        session: QAKitMarkupSession,
        accentColor: Color = .accentColor,
        onContinue: @escaping () -> Void,
        onOpenLink: @escaping (QAKitFeedbackItem) -> Void
    ) {
        self.store = store
        self.session = session
        self.records = session.records
        self.accentColor = accentColor
        self.onContinue = onContinue
        self.onOpenLink = onOpenLink
    }

    public var body: some View {
        NavigationStack {
            List {
                if let sendMessage {
                    Section {
                        Text(verbatim: sendMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if !records.records.isEmpty {
                    Section {
                        ForEach(records.records) { record in
                            recordRow(record)
                        }
                    } header: {
                        Text(verbatim: "Captured (\(records.records.count))")
                    }
                }

                ForEach(groups, id: \.qa) { group in
                    Section {
                        ForEach(group.indices, id: \.self) { index in
                            itemRow(index)
                        }
                    } header: {
                        Text(verbatim: group.qa == store.notes.qa ? "QA \(group.qa)" : "From QA \(group.qa)")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("qaNotes.scene")
            .overlay(alignment: .bottom) {
                if let deletedRecord {
                    HStack(spacing: 12) {
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                        Text(verbatim: "Record deleted")
                            .font(.subheadline)
                        Spacer()
                        Button {
                            session.records.restore(deletedRecord.record, at: deletedRecord.index)
                            self.deletedRecord = nil
                            session.onHaptic(.selectionChanged)
                        } label: {
                            Text(verbatim: "Undo")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(accentColor)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .accessibilityIdentifier("qaNotes.record.undo")
                    .task(id: deletedRecord.id) {
                        try? await Task.sleep(for: .seconds(6))
                        guard !Task.isCancelled, self.deletedRecord?.id == deletedRecord.id else { return }
                        discardDeletedRecord()
                    }
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.28), value: deletedRecord?.id)
            .sheet(item: $openPictures) { presentation in
                QAKitPictureViewer(pictures: pictures(of: presentation.record))
            }
            .modifier(QAKitNavigationTitleModifier(title: store.notes.title, subtitle: subtitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        session.voiceRecorder?.stop()
                        onContinue()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text(verbatim: "Close"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        send()
                    } label: {
                        if isSending {
                            ProgressView()
                        } else {
                            Image(systemName: "checkmark")
                        }
                    }
                    .disabled(isSending)
                    .accessibilityLabel(Text(verbatim: "Save Feedback"))
                    .accessibilityIdentifier("qaNotes.continue")
                }
            }
        }
        .onDisappear {
            discardDeletedRecord()
            session.voiceRecorder?.stop()
        }
        .task {
            await store.recoverParts()
            await store.transcribeMissing()
        }
    }

    // MARK: - Checklist Row

    private func itemRow(_ index: Int) -> some View {
        let item = store.entries[index]
        return HStack(alignment: .top, spacing: 12) {
            Button {
                let next = item.state.stepped
                session.onHaptic(next == .done ? .saved : .selectionChanged)
                store.update(index) { $0.state = next }
            } label: {
                markIcon(item.state)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: item.state.words))

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: item.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if item.linkURL != nil || item.highlight != nil {
                        Button {
                            session.onHaptic(.presented)
                            onOpenLink(item)
                        } label: {
                            Label {
                                Text(verbatim: "Go")
                            } icon: {
                                Image(systemName: "arrow.turn.up.right")
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(accentColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("qaNotes.go")
                    }
                }

                Text(verbatim: item.check)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    if let pr = item.pr {
                        prBadge(pr, state: item.prState)
                    }
                    TextField(
                        "Add note…",
                        text: Binding(
                            get: { store.entries[index].note },
                            set: { value in store.update(index) { $0.note = value } }
                        ),
                        axis: .vertical
                    )
                    .font(.subheadline)
                    .textFieldStyle(.roundedBorder)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Record Row

    private func recordRow(_ record: QAKitRecord) -> some View {
        let title = record.note.isEmpty ? defaultRecordTitle(record) : record.note
        return HStack(alignment: .top, spacing: 12) {
            Button {
                let next = record.state.qaMark.stepped
                session.onHaptic(next == .done ? .saved : .selectionChanged)
                session.records.edit(record.id) { $0.state = QAKitRecordState(next) }
            } label: {
                markIcon(record.state.qaMark)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title)
                    .font(.body)

                if let contextLine = recordContextLine(record) {
                    Text(verbatim: contextLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    linkMenu(record)

                    if !record.pictures.isEmpty {
                        Button {
                            session.onHaptic(.presented)
                            openPictures = QAKitRecordPicturePresentation(record: record)
                        } label: {
                            Label {
                                Text(verbatim: record.pictures.count == 1 ? "Screen" : "\(record.pictures.count) Pictures")
                            } icon: {
                                Image(systemName: "photo")
                            }
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(accentColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("qaNotes.record.picture")
                    }

                    if let audio = record.audio, let recorder = session.voiceRecorder {
                        let isPlaying = playingRecordID == record.id && recorder.isPlaying
                        Button {
                            session.onHaptic(.selectionChanged)
                            if isPlaying {
                                recorder.stop()
                                playingRecordID = nil
                            } else {
                                playingRecordID = record.id
                                recorder.play(session.records.url(for: audio))
                            }
                        } label: {
                            Label {
                                Text(verbatim: formatTime(record.duration ?? 0))
                            } icon: {
                                Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                            }
                            .font(.caption.weight(.medium).monospacedDigit())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }

                TextField(
                    "Note…",
                    text: Binding(
                        get: { session.records.record(record.id)?.note ?? "" },
                        set: { value in session.records.edit(record.id) { $0.note = value } }
                    ),
                    axis: .vertical
                )
                .font(.subheadline)
                .textFieldStyle(.roundedBorder)
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteRecord(record)
            } label: {
                Label { Text(verbatim: "Delete") } icon: { Image(systemName: "trash") }
            }
        }
    }

    private func linkMenu(_ record: QAKitRecord) -> some View {
        Menu {
            Button {
                session.onHaptic(.selectionChanged)
                session.records.edit(record.id) { $0.item = nil }
            } label: {
                Label { Text(verbatim: "New item") } icon: { Image(systemName: "plus") }
            }
            ForEach(Array(store.entries.enumerated()), id: \.offset) { _, item in
                Button {
                    session.onHaptic(.selectionChanged)
                    session.records.edit(record.id) { $0.item = QAKitItemLink(pr: item.pr, title: item.title) }
                } label: {
                    Text(verbatim: (item.pr.map { "#\($0) " } ?? "") + item.title)
                }
            }
        } label: {
            Label {
                Text(verbatim: record.item.map { $0.pr.map { "#\($0)" } ?? $0.title } ?? "New")
                    .lineLimit(1)
            } icon: {
                Image(systemName: "link")
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.secondary.opacity(0.14), in: Capsule())
            .foregroundStyle(.primary)
        }
        .accessibilityIdentifier("qaNotes.record.link")
    }

    // MARK: - Helpers

    private func markIcon(_ mark: QAKitMark) -> some View {
        let (symbol, color): (String, Color) = switch mark {
        case .untested: ("circle", .secondary)
        case .partial: ("circle.lefthalf.filled", .orange)
        case .done: ("checkmark.circle.fill", .green)
        case .notWorking: ("exclamationmark.circle.fill", .red)
        }
        return Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(color)
    }

    private func prBadge(_ pr: Int, state: String?) -> some View {
        let (symbol, color): (String, Color) = switch state ?? "" {
        case "open": ("arrow.triangle.pull", .green)
        case "draft": ("circle.dashed", .secondary)
        case "merged": ("arrow.triangle.merge", .purple)
        case "closed": ("xmark.circle", .secondary)
        default: ("arrow.triangle.branch", accentColor)
        }
        return Label {
            Text(verbatim: "#\(pr)")
        } icon: {
            Image(systemName: symbol)
        }
        .font(.caption.weight(.semibold).monospacedDigit())
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
        .accessibilityIdentifier("qaNotes.pr")
    }

    private func defaultRecordTitle(_ record: QAKitRecord) -> String {
        switch record.kind {
        case .mark: return "Markup"
        case .voice: return record.transcript ?? "Voice note"
        case .shot: return record.pictures.count > 2 ? "Screenshots" : "Screenshot"
        }
    }

    private func recordContextLine(_ record: QAKitRecord) -> String? {
        var parts: [String] = []
        if let screen = record.screen?.title ?? record.screen?.controllers.last { parts.append(screen) }
        if let target = record.shapes.compactMap(\.target).first {
            parts.append(target.label ?? target.identifier ?? target.type)
        }
        if record.sentAt == nil, store.hasServer { parts.append("not sent") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func pictures(of record: QAKitRecord) -> [QAKitPictureItem] {
        record.pictures.compactMap { name in
            guard let image = UIImage(contentsOfFile: session.records.url(for: name).path) else { return nil }
            let title = record.marked != nil ? "Marked Screen" : name.hasSuffix("-area.png") ? "Area" : "Screen"
            return QAKitPictureItem(title: title, image: image)
        }
    }

    private func deleteRecord(_ record: QAKitRecord) {
        discardDeletedRecord()
        guard let removed = session.records.remove(record.id) else { return }
        deletedRecord = QAKitDeletedRecord(record: removed.record, index: removed.index)
        session.onHaptic(.cleared)
    }

    private func discardDeletedRecord() {
        guard let deletedRecord else { return }
        session.records.discardFiles(of: deletedRecord.record)
        self.deletedRecord = nil
    }

    private func send() {
        isSending = true
        sendMessage = nil
        Task { @MainActor in
            await store.recoverParts()
            await store.transcribeMissing()
            store.markDone()
            var failure = await store.uploadAll()
            if failure == nil { failure = await session.sendUnsent() }
            isSending = false
            if let failure {
                session.onHaptic(.failed)
                sendMessage = failure
            } else {
                session.onHaptic(.saved)
                onContinue()
            }
        }
    }

    private var subtitle: String {
        let checked = "\(store.reviewedCount) of \(store.entries.count) checked"
        guard let date = store.notes.date, !date.isEmpty else { return checked }
        return "\(date) · \(checked)"
    }

    private var groups: [(qa: Int, indices: [Int])] {
        let byQA = Dictionary(grouping: store.entries.indices) { store.entries[$0].since ?? store.notes.qa }
        return byQA.keys.sorted(by: >).map { ($0, byQA[$0] ?? []) }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct QAKitNavigationTitleModifier: ViewModifier {
    let title: String
    let subtitle: String

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .navigationTitle(Text(verbatim: title))
                .navigationSubtitle(subtitle)
        } else {
            content
                .navigationTitle(Text(verbatim: title))
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(verbatim: title)
                                .font(.headline)
                            Text(verbatim: subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
        }
    }
}
#endif
