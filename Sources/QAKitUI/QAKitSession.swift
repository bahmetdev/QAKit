#if DEBUG
import Combine
import QAKitCore
import SwiftUI
import UIKit

@MainActor
public final class QAKitSession {
    public let store: QAKitFeedbackStore
    public let markup: QAKitMarkupSession
    public let config: QAKitConfiguration

    private var window: QAKitPassthroughWindow?
    private var host: QAKitFloatingHost?
    private var cancellables = Set<AnyCancellable>()
    private weak var appKeyWindow: UIWindow?
    private weak var presenterController: UIViewController?
    private var presenterProvider: (@MainActor () -> UIViewController?)?

    public static func start(
        in scene: UIWindowScene,
        presenter: @escaping @MainActor () -> UIViewController?,
        config: QAKitConfiguration = .init()
    ) -> QAKitSession? {
        guard let notes = QAKitNotes.load(resourceName: config.notesResourceName) else { return nil }
        let session = QAKitSession(notes: notes, config: config)
        session.attach(to: scene, presenter: presenter)
        return session
    }

    public init(notes: QAKitNotes, config: QAKitConfiguration = .init()) {
        self.config = config
        self.store = QAKitFeedbackStore(notes: notes, audioHooks: config.audioHooks)
        let onHaptic = config.onHaptic ?? QAKitOverlayStyle.defaultHaptic(_:)
        self.markup = QAKitMarkupSession(
            feedback: store,
            voiceRecorder: config.voiceRecorder,
            defaultsPrefix: config.defaultsPrefix,
            onHaptic: onHaptic
        )
    }

    public func attach(to scene: UIWindowScene, presenter: @escaping @MainActor () -> UIViewController?) {
        self.presenterProvider = presenter
        guard window == nil else { return }

        let canvas = QAKitCanvasView()
        let style = QAKitOverlayStyle(
            positionKey: config.positionDefaultsKey,
            ringColor: UIColor(config.accentColor),
            bottomBars: config.bottomBars ?? QAKitOverlayStyle.defaultBottomBars(in:),
            keyboardAccessoryBars: config.keyboardAccessoryBars ?? { _ in [] },
            onHaptic: config.onHaptic ?? QAKitOverlayStyle.defaultHaptic(_:)
        )
        let host = QAKitFloatingHost(
            canvas: canvas,
            onBarMoved: { [weak canvas] in canvas?.barMoved() },
            style: style
        )
        let controller = QAKitOverlayViewController(host: host)
        let overlayWindow = QAKitPassthroughWindow(windowScene: scene)
        overlayWindow.windowLevel = .normal + 1
        overlayWindow.backgroundColor = .clear
        overlayWindow.rootViewController = controller
        overlayWindow.isHidden = false

        let barController = UIHostingController(
            rootView: QAKitFloatingBarView(
                session: markup,
                feedback: store,
                accentColor: config.accentColor
            ) { [weak self] in
                self?.presentSheet()
            }
        )
        barController.safeAreaRegions = []
        controller.addChild(barController)
        host.install(bar: barController.view, model: markup)
        barController.didMove(toParent: controller)

        canvas.barFrame = { [weak host] in host?.barOnScreen ?? .null }
        canvas.bind(markup)
        markup.surface = { [weak overlayWindow] in
            guard let overlayWindow, let scene = overlayWindow.windowScene else { return nil }
            return (scene, overlayWindow)
        }
        store.highlightHandler = { [weak host] frame in host?.showHighlight(frame) }
        store.$entries
            .sink { _ in host.measureBars() }
            .store(in: &cancellables)
        markup.$isStashed
            .removeDuplicates()
            .dropFirst()
            .sink { _ in DispatchQueue.main.async { host.stashChanged() } }
            .store(in: &cancellables)
        store.$isListPresented
            .sink { isPresented in host.setListPresented(isPresented) }
            .store(in: &cancellables)
        markup.$mode
            .removeDuplicates()
            .sink { [weak self] mode in
                DispatchQueue.main.async { self?.apply(mode) }
            }
            .store(in: &cancellables)

        self.host = host
        self.window = overlayWindow
    }

    public func presentSheetIfNeeded() {
        guard store.notes.shouldPresent(seenKey: config.seenDefaultsKey),
              let root = presenterProvider?(),
              root.presentedViewController == nil else { return }
        if presentSheet(from: root) {
            store.notes.markSeen(seenKey: config.seenDefaultsKey)
        }
    }

    @discardableResult
    public func presentSheet() -> Bool {
        guard !store.isListPresented, let root = presenterProvider?() else { return false }
        return presentSheet(from: root)
    }

    private func presentSheet(from root: UIViewController) -> Bool {
        guard root.presentedViewController == nil else { return false }
        store.isListPresented = true
        store.focusedItem = nil
        let dismissSheet: @MainActor () -> Void = { [weak self] in
            self?.store.isListPresented = false
            self?.presenterController?.dismiss(animated: true)
        }
        let sheet = QAKitNotesSheetView(
            store: store,
            session: markup,
            accentColor: config.accentColor,
            onContinue: dismissSheet,
            onOpenLink: { [weak self] item in
                guard let self else { return }
                self.store.isListPresented = false
                self.store.focusedItem = item
                self.presenterController?.dismiss(animated: true) { [weak self] in
                    guard let self else { return }
                    if let url = item.linkURL {
                        _ = self.config.onOpenLink?(url)
                    }
                    if let identifier = item.highlight {
                        self.store.highlight(identifier: identifier)
                    }
                }
            }
        )
        let hosting = QAKitSheetHostingController(rootView: sheet) { [weak self] in
            self?.store.isListPresented = false
        }
        presenterController = hosting
        root.present(hosting, animated: true)
        return true
    }

    private func apply(_ mode: QAKitMarkupMode) {
        guard let canvas = host?.canvas as? QAKitCanvasView else { return }
        let frozenImage = (mode == .drawing || mode == .recording || mode == .reviewing || mode == .cropping)
            ? markup.frozen?.image
            : nil
        canvas.setFrozen(frozenImage)
        guard let window else { return }
        if mode == .drawing {
            appKeyWindow = window.windowScene?.keyWindow
            window.makeKey()
        } else if window.isKeyWindow {
            appKeyWindow?.makeKey()
            appKeyWindow = nil
        }
    }
}

private final class QAKitSheetHostingController<Content: View>: UIHostingController<Content> {
    private let onDismissed: @MainActor () -> Void

    init(rootView: Content, onDismissed: @escaping @MainActor () -> Void) {
        self.onDismissed = onDismissed
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            onDismissed()
        }
    }
}
#endif
