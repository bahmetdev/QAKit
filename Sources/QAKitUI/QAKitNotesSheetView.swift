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
    let appearance: QAKitAppearance
    let onContinue: () -> Void
    let onOpenLink: (QAKitFeedbackItem) -> Void

    @State private var isSending = false
    @State private var sendMessage: String?
    @State private var openPictures: QAKitRecordPicturePresentation?
    @State private var deletedRecord: QAKitDeletedRecord?
    @State private var playingRecordID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment

    public init(
        store: QAKitFeedbackStore,
        session: QAKitMarkupSession,
        accentColor: Color = .accentColor,
        onContinue: @escaping () -> Void,
        onOpenLink: @escaping (QAKitFeedbackItem) -> Void
    ) {
        self.init(
            store: store,
            session: session,
            appearance: QAKitAppearance(accent: accentColor),
            onContinue: onContinue,
            onOpenLink: onOpenLink
        )
    }

    public init(
        store: QAKitFeedbackStore,
        session: QAKitMarkupSession,
        appearance: QAKitAppearance,
        onContinue: @escaping () -> Void,
        onOpenLink: @escaping (QAKitFeedbackItem) -> Void
    ) {
        self.store = store
        self.session = session
        self.records = session.records
        self.appearance = appearance
        self.onContinue = onContinue
        self.onOpenLink = onOpenLink
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if let sendMessage {
                        Text(verbatim: sendMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: appearance.cardCornerRadius, style: .continuous)
                                    .fill(appearance.cardBackground)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: appearance.cardCornerRadius, style: .continuous)
                                    .strokeBorder(appearance.cardOutline, lineWidth: 0.5)
                            )
                    }

                    if !records.records.isEmpty {
                        qaSectionCard(title: "Captured (\(records.records.count))") {
                            ForEach(records.records) { record in
                                recordRow(record)
                            }
                        }
                    }

                    ForEach(groups, id: \.qa) { group in
                        qaSectionCard(title: group.qa == store.notes.qa ? "QA \(group.qa)" : "From QA \(group.qa)") {
                            ForEach(group.indices, id: \.self) { index in
                                itemRow(index)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, deletedRecord == nil ? 28 : 84)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(appearance.screenBackground.ignoresSafeArea())
            .containerBackground(appearance.screenBackground, for: .navigation)
            .accessibilityIdentifier("qaNotes.scene")
            .overlay(alignment: .bottom) {
                if let deletedRecord {
                    HStack(spacing: 12) {
                        Image(systemName: "trash")
                            .foregroundStyle(appearance.secondaryInk)
                        Text(verbatim: "Record deleted")
                            .font(.subheadline)
                            .foregroundStyle(appearance.primaryInk)
                        Spacer()
                        Button {
                            session.records.restore(deletedRecord.record, at: deletedRecord.index)
                            self.deletedRecord = nil
                            session.onHaptic(.selectionChanged)
                        } label: {
                            Text(verbatim: "Undo")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .modifier(QAKitFloatingBannerCapsuleModifier())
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        session.voiceRecorder?.stop()
                        onContinue()
                    } label: {
                        Image(systemName: "xmark")
                            .fontWeight(.medium)
                    }
                    .accessibilityLabel(Text(verbatim: "Close"))
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(verbatim: store.notes.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.primaryInk)
                            .lineLimit(1)
                        Text(verbatim: subtitle)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(appearance.secondaryInk)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        send()
                    } label: {
                        Group {
                            if isSending {
                                ProgressView()
                            } else {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                            }
                        }
                        .foregroundStyle(isSending ? appearance.secondaryInk : confirmGlyphColor)
                    }
                    .modifier(QAKitConfirmButtonStyle(tint: appearance.fillAccent, isSending: isSending))
                    .disabled(isSending)
                    .accessibilityLabel(Text(verbatim: "Save Feedback"))
                    .accessibilityIdentifier("qaNotes.continue")
                }
            }
        }
        .tint(appearance.accent)
        .onDisappear {
            discardDeletedRecord()
            session.voiceRecorder?.stop()
        }
        .task {
            await store.recoverParts()
            await store.transcribeMissing()
        }
    }

    // MARK: - Section Card

    private func qaSectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title)
                .font(.footnote.weight(.bold))
                .foregroundStyle(appearance.sectionTitleInk)
                .padding(.top, 16)
                .padding(.horizontal, 18)
                .padding(.bottom, 10)

            VStack(alignment: .leading, spacing: 18) {
                content()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: appearance.cardCornerRadius, style: .continuous)
                .fill(appearance.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: appearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.cardOutline, lineWidth: 0.5)
        )
    }

    // MARK: - Checklist Row

    private func itemRow(_ index: Int) -> some View {
        let item = store.entries[index]
        return HStack(alignment: .top, spacing: 10) {
            Button {
                let next = item.state.stepped
                session.onHaptic(next == .done ? .saved : .selectionChanged)
                store.update(index) { $0.state = next }
            } label: {
                QAKitStatusMarkView(
                    mark: item.state,
                    appearance: appearance,
                    checkmarkInk: confirmGlyphColor
                )
                .frame(width: 28, height: 24, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: item.state.words))
            .accessibilityIdentifier("qaNotes.mark")

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: item.title)
                        .font(.body)
                        .foregroundStyle(appearance.primaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if item.linkURL != nil || item.highlight != nil {
                        Button {
                            session.onHaptic(.presented)
                            onOpenLink(item)
                        } label: {
                            QAKitChip(
                                symbol: "arrow.turn.up.right",
                                text: "Go",
                                background: appearance.chipBackground,
                                foreground: appearance.chipForeground
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("qaNotes.go")
                    }
                }

                Text(verbatim: item.check)
                    .font(.subheadline)
                    .foregroundStyle(appearance.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                QAKitChipWrapLayout(spacing: 6) {
                    if let pr = item.pr {
                        prBadge(pr, state: item.prState)
                            .fixedSize()
                    }
                    QAKitNoteChip(
                        text: Binding(
                            get: { store.entries[index].note },
                            set: { value in store.update(index) { $0.note = value } }
                        ),
                        appearance: appearance
                    )
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Record Row

    private func recordRow(_ record: QAKitRecord) -> some View {
        let title = record.note.isEmpty ? defaultRecordTitle(record) : record.note
        return HStack(alignment: .top, spacing: 10) {
            Button {
                let next = record.state.qaMark.stepped
                session.onHaptic(next == .done ? .saved : .selectionChanged)
                session.records.edit(record.id) { $0.state = QAKitRecordState(next) }
            } label: {
                QAKitStatusMarkView(
                    mark: record.state.qaMark,
                    appearance: appearance,
                    checkmarkInk: confirmGlyphColor
                )
                .frame(width: 28, height: 24, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: record.state.qaMark.words))

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: title)
                        .font(.body)
                        .foregroundStyle(appearance.primaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Menu {
                        Button(role: .destructive) {
                            deleteRecord(record)
                        } label: {
                            Label { Text(verbatim: "Delete") } icon: { Image(systemName: "trash") }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.secondaryInk)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text(verbatim: "Record actions"))
                }

                if let contextLine = recordContextLine(record) {
                    Text(verbatim: contextLine)
                        .font(.caption)
                        .foregroundStyle(appearance.secondaryInk)
                }

                QAKitChipWrapLayout(spacing: 6) {
                    linkMenu(record)
                        .fixedSize()

                    if !record.pictures.isEmpty {
                        Button {
                            session.onHaptic(.presented)
                            openPictures = QAKitRecordPicturePresentation(record: record)
                        } label: {
                            QAKitChip(
                                symbol: "photo",
                                text: record.pictures.count == 1 ? "Screen" : "\(record.pictures.count) Pictures",
                                background: appearance.chipBackground,
                                foreground: appearance.chipForeground
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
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
                            QAKitChip(
                                symbol: isPlaying ? "stop.fill" : "play.fill",
                                text: formatTime(record.duration ?? 0),
                                background: appearance.chipBackground,
                                foreground: appearance.chipForeground,
                                monospacedDigit: true
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                    }

                    QAKitNoteChip(
                        text: Binding(
                            get: { session.records.record(record.id)?.note ?? "" },
                            set: { value in session.records.edit(record.id) { $0.note = value } }
                        ),
                        appearance: appearance
                    )
                }
                .padding(.top, 2)
            }
        }
        .contextMenu {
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
            QAKitChip(
                symbol: "link",
                text: record.item.map { $0.pr.map { "#\($0)" } ?? $0.title } ?? "New",
                background: appearance.chipBackground,
                foreground: appearance.chipForeground
            )
        }
        .accessibilityIdentifier("qaNotes.record.link")
    }

    // MARK: - Helpers

    private func prBadge(_ pr: Int, state: String?) -> some View {
        let slate = Color(red: 0.36, green: 0.44, blue: 0.55)
        let (symbol, color): (String, Color) = switch state ?? "" {
        case "open": ("arrow.triangle.pull", .green)
        case "draft": ("circle.dashed", slate)
        case "merged": ("arrow.triangle.merge", .purple)
        case "closed": ("xmark.circle", slate)
        default: ("arrow.triangle.branch", appearance.accent)
        }
        return QAKitChip(
            symbol: symbol,
            text: "#\(pr)",
            background: color.opacity(0.14),
            foreground: color,
            monospacedDigit: true
        )
        .accessibilityIdentifier("qaNotes.pr")
    }

    private var confirmGlyphColor: Color {
        let resolved = UIColor(cgColor: appearance.fillAccent.resolve(in: environment).cgColor)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return .white }
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return luminance > 0.5 ? .black : .white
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

// MARK: - Components

private struct QAKitStatusMarkView: View {
    let mark: QAKitMark
    let appearance: QAKitAppearance
    let checkmarkInk: Color

    private let size: CGFloat = 20

    var body: some View {
        ZStack {
            switch mark {
            case .untested:
                Circle()
                    .strokeBorder(appearance.primaryInk, lineWidth: 1.8)
            case .partial:
                GeometryReader { proxy in
                    Circle()
                        .fill(appearance.accent)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .mask(
                            HStack(spacing: 0) {
                                Rectangle()
                                Color.clear
                            }
                        )
                }
                Circle()
                    .strokeBorder(appearance.accent, lineWidth: 1.8)
            case .done:
                Circle()
                    .fill(appearance.fillAccent)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(checkmarkInk)
            case .notWorking:
                Circle()
                    .fill(Color.orange)
                Image(systemName: "exclamationmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct QAKitChip: View {
    let symbol: String
    let text: String
    let background: Color
    let foreground: Color
    var monospacedDigit = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
            Text(verbatim: text)
                .font(monospacedDigit ? .footnote.weight(.medium).monospacedDigit() : .footnote.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .frame(minHeight: 26)
        .background(background, in: Capsule())
    }
}

private struct QAKitNoteChip: View {
    @Binding var text: String
    let appearance: QAKitAppearance

    @State private var isEditing = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if isEditing {
                HStack(spacing: 5) {
                    Image(systemName: "text.alignleft")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.chipForeground)

                    TextField("Text", text: $text, axis: .vertical)
                        .font(.footnote)
                        .foregroundStyle(appearance.primaryInk)
                        .tint(appearance.accent)
                        .focused($isFocused)
                        .submitLabel(.done)
                        .onSubmit {
                            isFocused = false
                            isEditing = false
                        }
                        .frame(minWidth: 96)

                    if !text.isEmpty {
                        Button {
                            text = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(appearance.secondaryInk)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: "Clear note"))
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .frame(minHeight: 26)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(appearance.chipBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(appearance.accent.opacity(0.35), lineWidth: 1)
                )
            } else {
                Button {
                    isEditing = true
                    isFocused = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.alignleft")
                            .font(.caption.weight(.semibold))
                        Text(verbatim: text.isEmpty ? "Text" : text)
                            .font(.footnote.weight(.medium))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .foregroundStyle(text.isEmpty ? appearance.chipForeground : appearance.primaryInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .frame(minHeight: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(appearance.chipBackground)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: isFocused) { _, focused in
            if !focused {
                isEditing = false
            }
        }
    }
}

private struct QAKitChipWrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = subviews.map { subview in
            let fit = subview.sizeThatFits(.unspecified)
            if maxWidth.isFinite, fit.width > maxWidth {
                return subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            }
            return fit
        }

        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for size in sizes {
            if currentX > 0 && currentX + spacing + size.width > maxWidth {
                usedWidth = max(usedWidth, currentX)
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            if currentX > 0 { currentX += spacing }
            currentX += size.width
            rowHeight = max(rowHeight, size.height)
        }
        usedWidth = max(usedWidth, currentX)
        let totalHeight = sizes.isEmpty ? 0 : currentY + rowHeight
        return CGSize(width: maxWidth.isFinite ? maxWidth : usedWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var currentX: CGFloat = bounds.minX
        var currentY: CGFloat = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > maxWidth {
                size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            }
            if currentX > bounds.minX && currentX + spacing + size.width > bounds.maxX + 0.5 {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, maxWidth), height: size.height)
            )
            currentX += min(size.width, maxWidth) + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct QAKitConfirmButtonStyle: ViewModifier {
    let tint: Color
    let isSending: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(isSending ? .clear : tint)
        } else {
            content
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .tint(tint)
        }
    }
}

private struct QAKitFloatingBannerCapsuleModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        }
    }
}
#endif
