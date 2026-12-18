#if DEBUG
import QAKitCore
import SwiftUI

public struct QAKitFloatingBarView: View {
    @ObservedObject var session: QAKitMarkupSession
    @ObservedObject var feedback: QAKitFeedbackStore
    let appearance: QAKitAppearance
    let onOpenList: () -> Void

    @State private var picksColor = false
    @State private var openShot: QAKitPendingShot?
    @State private var zoomShot: UUID?
    @Namespace private var shotZoom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment

    private enum Face: Equatable {
        case stashed, folded, idle, drawing, recording, reviewing, cropping, shots
    }

    private var face: Face {
        switch session.mode {
        case .idle:
            return !session.shots.isEmpty ? .shots : session.isStashed ? .stashed : session.isCollapsed ? .folded : .idle
        case .drawing: return .drawing
        case .recording: return .recording
        case .reviewing: return .reviewing
        case .cropping: return .cropping
        }
    }

    private let barHeight: CGFloat = 44
    private let buttonDiameter: CGFloat = 34

    public init(
        session: QAKitMarkupSession,
        feedback: QAKitFeedbackStore,
        accentColor: Color = .accentColor,
        onOpenList: @escaping () -> Void
    ) {
        self.init(
            session: session,
            feedback: feedback,
            appearance: QAKitAppearance(accent: accentColor),
            onOpenList: onOpenList
        )
    }

    public init(
        session: QAKitMarkupSession,
        feedback: QAKitFeedbackStore,
        appearance: QAKitAppearance,
        onOpenList: @escaping () -> Void
    ) {
        self.session = session
        self.feedback = feedback
        self.appearance = appearance
        self.onOpenList = onOpenList
    }

    public var body: some View {
        HStack(spacing: 4) {
            switch face {
            case .stashed: tab
            case .folded: count(unfolds: true)
            case .idle: idle
            case .drawing: drawing
            case .recording: recording
            case .reviewing: reviewing
            case .cropping: cropping
            case .shots: shotsTray
            }
        }
        .padding(face == .stashed ? 0 : 5)
        .frame(height: barHeight)
        .clipShape(Capsule())
        .modifier(QAKitFloatingCapsuleModifier())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { session.barWidth = $0 }
        .fullScreenCover(item: $openShot) { shot in
            QAKitPictureViewer(
                pictures: session.shots.map {
                    QAKitPictureItem(id: $0.id, title: $0.area == nil ? "Screen" : "Area", image: $0.preview)
                },
                start: shot.id,
                onPage: { zoomShot = $0 }
            ) { id in
                session.onHaptic(.cleared)
                session.removeShot(id)
                if session.shots.isEmpty { openShot = nil }
            }
            .navigationTransition(.zoom(sourceID: zoomShot ?? shot.id, in: shotZoom))
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.28, bounce: 0.15), value: face)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.22), value: session.notice)
        .frame(maxWidth: .infinity, alignment: session.restsOnRight ? .trailing : .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("qaMarkup.bar")
    }

    @ViewBuilder
    private var idle: some View {
        iconButton("paintbrush.pointed", label: "Mark up this screen", haptic: .presented) { session.startDrawing() }
        if session.hasVoiceCapability {
            iconButton(session.microphoneRefused ? "mic.slash" : "mic", label: "Record a voice note") { session.startRecording() }
        }
        iconButton("camera.viewfinder", label: "Take a screenshot", haptic: nil) { session.takeScreenshot() }
        count(unfolds: false)
        iconButton("chevron.right", label: "Hide the tools") { session.isCollapsed = true }
            .accessibilityIdentifier("qaMarkup.fold")
    }

    @ViewBuilder
    private var drawing: some View {
        if session.shapes.isEmpty {
            iconButton("xmark", label: "Close", haptic: .cleared) { session.cancelDrawing() }
                .accessibilityIdentifier("qaMarkup.cancel")
        } else {
            Menu {
                Button(role: .destructive) {
                    session.onHaptic(.cleared)
                    session.cancelDrawing()
                } label: {
                    Label { Text(verbatim: "Discard Markup") } icon: { Image(systemName: "trash") }
                }
            } label: {
                glyph("xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "Close"))
            .accessibilityIdentifier("qaMarkup.cancel")
        }
        tool(.arrow, "line.diagonal.arrow", "Arrow")
        tool(.pen, "scribble", "Pen")
        tool(.highlight, "highlighter", "Highlighter")
        tool(.box, "rectangle", "Box")
        tool(.ellipse, "circle", "Circle")
        tool(.text, "textformat", "Text")

        Button {
            picksColor = true
        } label: {
            glyph("circle.fill")
                .foregroundStyle(Color(uiColor: QAKitPalette.uiColor(for: session.colorName)))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $picksColor, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            HStack(spacing: 12) {
                ForEach(QAKitPalette.names, id: \.self) { name in
                    let isSelected = session.colorName == name
                    Button {
                        session.onHaptic(.selectionChanged)
                        session.colorName = name
                        picksColor = false
                    } label: {
                        Circle()
                            .fill(Color(uiColor: QAKitPalette.uiColor(for: name)))
                            .frame(width: 28, height: 28)
                            .overlay {
                                if isSelected {
                                    Circle().strokeBorder(.white, lineWidth: 2).padding(2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: name.capitalized))
                }
            }
            .padding(14)
            .presentationCompactAdaptation(.popover)
            .accessibilityIdentifier("qaMarkup.colors")
        }
        .accessibilityLabel(Text(verbatim: "Color"))

        iconButton("arrow.uturn.backward", label: "Undo", haptic: .cleared) { session.undo() }
            .disabled(session.shapes.isEmpty)
        accentButton("checkmark", label: "Done", haptic: nil) { session.finishDrawing() }
            .accessibilityIdentifier("qaMarkup.done")
    }

    @ViewBuilder
    private var recording: some View {
        let isPaused = session.voiceRecorder?.isPaused ?? false
        iconButton(isPaused ? "mic.fill" : "pause.fill", label: isPaused ? "Resume recording" : "Pause recording") {
            if isPaused { session.voiceRecorder?.resume() } else { session.voiceRecorder?.pause() }
        }
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            Text(verbatim: formatTime(session.voiceRecorder?.currentTime ?? 0))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
        }
        accentButton("stop.fill", label: "Stop recording", haptic: nil) { session.finishRecording() }
    }

    @ViewBuilder
    private var reviewing: some View {
        let isPlaying = session.voiceRecorder?.isPlaying ?? false
        iconButton(isPlaying ? "stop.fill" : "play.fill", label: isPlaying ? "Stop playing" : "Play the note") {
            session.toggleReviewPlayback()
        }
        iconButton("trash", label: "Delete the note", haptic: nil) { session.discardVoice() }
            .accessibilityIdentifier("qaMarkup.discardVoice")
        accentButton("checkmark", label: "Keep the note", haptic: nil) { session.keepVoice() }
            .accessibilityIdentifier("qaMarkup.keepVoice")
    }

    private var tab: some View {
        Button {
            session.onHaptic(.selectionChanged)
            session.isStashed = false
        } label: {
            Image(systemName: session.restsOnRight ? "chevron.compact.left" : "chevron.compact.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: barHeight / 2, alignment: session.restsOnRight ? .leading : .trailing)
                .frame(width: barHeight, height: barHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "QA tools"))
        .accessibilityIdentifier("qaMarkup.unstash")
    }

    @ViewBuilder
    private var cropping: some View {
        iconButton("xmark", label: "Discard Screenshot", haptic: .cleared) { session.cancelScreenshot() }
            .accessibilityIdentifier("qaMarkup.cancelScreenshot")
        HStack(spacing: 6) {
            Image(systemName: "crop")
                .font(.subheadline.weight(.medium))
            Text(verbatim: "Drag an area")
                .font(.subheadline)
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        accentButton("checkmark", label: "Add Full Screen", haptic: .added) { session.addShot(area: nil) }
            .accessibilityIdentifier("qaMarkup.saveScreenshot")
    }

    @ViewBuilder
    private var shotsTray: some View {
        iconButton("xmark", label: "Discard Screenshots", haptic: .cleared) { session.discardShots() }
            .accessibilityIdentifier("qaMarkup.discardShots")
        ForEach(session.shots) { shot in
            Button {
                session.onHaptic(.presented)
                zoomShot = shot.id
                openShot = shot
            } label: {
                Image(uiImage: shot.preview)
                    .resizable()
                    .scaledToFill()
                    .frame(width: buttonDiameter, height: buttonDiameter)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .matchedTransitionSource(id: shot.id, in: shotZoom)
            .accessibilityIdentifier("qaMarkup.shot")
        }
        iconButton("camera.viewfinder", label: "Take Another Screenshot", haptic: nil) { session.takeScreenshot() }
            .accessibilityIdentifier("qaMarkup.anotherShot")
        accentButton("checkmark", label: "Keep the Screenshots", haptic: nil) { session.saveShots() }
            .accessibilityIdentifier("qaMarkup.keepShots")
    }

    private func count(unfolds: Bool) -> some View {
        Button {
            if unfolds {
                session.onHaptic(.selectionChanged)
                session.isCollapsed = false
            } else {
                session.onHaptic(.presented)
                onOpenList()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "checklist")
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: session.notice ?? "\(feedback.reviewedCount)/\(feedback.entries.count)")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(minWidth: buttonDiameter, minHeight: buttonDiameter)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: unfolds ? "QA tools" : "What's in QA \(feedback.notes.qa)"))
        .accessibilityIdentifier(unfolds ? "qaMarkup.unfold" : "qaMarkup.list")
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.subheadline.weight(.medium))
            .frame(width: buttonDiameter, height: buttonDiameter)
            .contentShape(Circle())
    }

    private func iconButton(
        _ symbol: String,
        label: String,
        haptic: QAKitHaptic? = .selectionChanged,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if let haptic { session.onHaptic(haptic) }
            action()
        } label: {
            glyph(symbol)
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
    }

    private func accentButton(
        _ symbol: String,
        label: String,
        haptic: QAKitHaptic?,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if let haptic { session.onHaptic(haptic) }
            action()
        } label: {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.contrastGlyphInk(in: environment))
                .frame(width: buttonDiameter, height: buttonDiameter)
                .background(appearance.fillAccent, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
    }

    private func tool(_ kind: QAKitShapeKind, _ symbol: String, _ label: String) -> some View {
        let isChosen = session.tool == kind
        return Button {
            session.onHaptic(.selectionChanged)
            session.tool = kind
        } label: {
            glyph(symbol)
                .foregroundStyle(isChosen ? appearance.accent : .primary)
                .background(isChosen ? appearance.accent.opacity(0.16) : Color.clear, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct QAKitFloatingCapsuleModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        }
    }
}
#endif
