#if DEBUG
import UIKit

public enum QAKitHaptic: Sendable {
    case lifted
    case dropped
    case selectionChanged
    case added
    case saved
    case captured
    case cleared
    case presented
    case failed
}

@MainActor
public protocol QAKitOverlayBarModel: AnyObject {
    var barWidth: CGFloat { get }
    var restsOnRight: Bool { get set }
    var isStashed: Bool { get set }
    var canStashNow: Bool { get }
}

public struct QAKitOverlayStyle {
    public var positionKey: String
    public var margin: CGFloat
    public var stripHeight: CGFloat
    public var stashCornerRadius: CGFloat
    public var ringWidth: CGFloat
    public var ringGap: CGFloat
    public var ringCornerRadius: CGFloat
    public var ringColor: UIColor
    public var quickDuration: TimeInterval
    public var standardDuration: TimeInterval
    public var attentionHold: TimeInterval
    public var bottomBars: @MainActor (UIView) -> [UIView]
    public var keyboardAccessoryBars: @MainActor (UIView) -> [UIView]
    public var onHaptic: @MainActor (QAKitHaptic) -> Void

    public init(
        positionKey: String = "qakit.bar.position",
        margin: CGFloat = 16,
        stripHeight: CGFloat = 44,
        stashCornerRadius: CGFloat = 22,
        ringWidth: CGFloat = 2.5,
        ringGap: CGFloat = 4,
        ringCornerRadius: CGFloat = 12,
        ringColor: UIColor = .systemOrange,
        quickDuration: TimeInterval = 0.18,
        standardDuration: TimeInterval = 0.28,
        attentionHold: TimeInterval = 5.5,
        bottomBars: @escaping @MainActor (UIView) -> [UIView] = QAKitOverlayStyle.defaultBottomBars(in:),
        keyboardAccessoryBars: @escaping @MainActor (UIView) -> [UIView] = { _ in [] },
        onHaptic: @escaping @MainActor (QAKitHaptic) -> Void = QAKitOverlayStyle.defaultHaptic(_:)
    ) {
        self.positionKey = positionKey
        self.margin = margin
        self.stripHeight = stripHeight
        self.stashCornerRadius = stashCornerRadius
        self.ringWidth = ringWidth
        self.ringGap = ringGap
        self.ringCornerRadius = ringCornerRadius
        self.ringColor = ringColor
        self.quickDuration = quickDuration
        self.standardDuration = standardDuration
        self.attentionHold = attentionHold
        self.bottomBars = bottomBars
        self.keyboardAccessoryBars = keyboardAccessoryBars
        self.onHaptic = onHaptic
    }

    public static let standard = QAKitOverlayStyle()

    @MainActor
    public static func defaultBottomBars(in view: UIView) -> [UIView] {
        if view.isHidden || view.alpha == 0 { return [] }
        if view is UITabBar { return [view] }
        return view.subviews.flatMap(defaultBottomBars(in:))
    }

    @MainActor
    public static func defaultHaptic(_ haptic: QAKitHaptic) {
        switch haptic {
        case .lifted, .dropped, .added, .captured, .presented:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .selectionChanged, .cleared:
            UISelectionFeedbackGenerator().selectionChanged()
        case .saved:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .failed:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

/// Holds what floats over everything in a QA build: the bar and, while a
/// screen is being marked up, the canvas with its frozen picture.
@MainActor
public final class QAKitFloatingHost: UIView {
    public let canvas: UIView
    private let onBarMoved: (() -> Void)?
    private let style: QAKitOverlayStyle
    private var bar: UIView?
    private weak var model: (any QAKitOverlayBarModel)?
    private func barWidth() -> CGFloat { model?.barWidth ?? 0 }
    private func restsOnRight() -> Bool { model?.restsOnRight ?? true }
    private let highlightLayer = CAShapeLayer()
    private var isDragging = false
    private var keyboardOverlap: CGFloat = 0
    private var barsClearance: CGFloat = 0
    private var keyboardBarsLift: CGFloat = 0

    public init(
        canvas: UIView,
        onBarMoved: (() -> Void)? = nil,
        style: QAKitOverlayStyle = .standard
    ) {
        self.canvas = canvas
        self.onBarMoved = onBarMoved
        self.style = style
        super.init(frame: .zero)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundColor = .clear
        addSubview(canvas)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardDidChangeFrame(_:)),
            name: UIResponder.keyboardDidChangeFrameNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Puts the bar's strip above the canvas; `model` gives its width,
    /// its resting side and whether it is stashed.
    public func install(bar: UIView, model: any QAKitOverlayBarModel) {
        self.bar = bar
        self.model = model
        model.restsOnRight = stored.onRight
        placedStash = model.isStashed
        bar.backgroundColor = .clear
        bar.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
        addSubview(bar)
        setNeedsLayout()
    }

    /// The bar inside its strip, in the strip's own space.
    private var barInStrip: CGRect {
        guard let bar else { return .zero }
        let width = min(barWidth(), bar.bounds.width)
        let x = restsOnRight() ? bar.bounds.width - width : 0
        return CGRect(x: x, y: 0, width: width, height: bar.bounds.height)
    }

    /// The bar where it stands now, drag included.
    public var barOnScreen: CGRect {
        guard let bar else { return .zero }
        return bar.convert(barInStrip, to: self)
    }

    /// Touches outside the bar (the rest of its strip included) belong to the
    /// app below, unless a screen is frozen.
    override public func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self { return nil }
        if let bar, let hit, hit.isDescendant(of: bar), !barOnScreen.contains(point) {
            let below = canvas.hitTest(convert(point, to: canvas), with: event)
            return below === self ? nil : below
        }
        return hit
    }

    /// Circles a frame (a QA item's Go target), then fades. Touches pass through it.
    public func showHighlight(_ frame: CGRect) {
        highlightLayer.removeAllAnimations()
        let gap = style.ringGap
        highlightLayer.path = UIBezierPath(
            roundedRect: frame.insetBy(dx: -gap, dy: -gap),
            cornerRadius: style.ringCornerRadius
        ).cgPath
        highlightLayer.fillColor = UIColor.clear.cgColor
        highlightLayer.strokeColor = style.ringColor.cgColor
        highlightLayer.lineWidth = style.ringWidth
        highlightLayer.opacity = 0
        layer.addSublayer(highlightLayer)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        let total = style.quickDuration + style.attentionHold + style.standardDuration
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, style.quickDuration / total, (style.quickDuration + style.attentionHold) / total, 1]
            .map { NSNumber(value: $0) }
        fade.duration = total
        highlightLayer.add(fade, forKey: "attention")
    }

    /// Measures the bottom bars again and moves the default spot when they reach higher.
    public func measureBars() {
        guard keyboardOverlap == 0, let scene = window?.windowScene else { return }
        var top = bounds.maxY
        for appWindow in scene.windows where appWindow.windowLevel == .normal && !appWindow.isHidden {
            style.bottomBars(appWindow).forEach { bar in
                let frame = convert(bar.convert(bar.bounds, to: nil), from: appWindow)
                if frame.midY > bounds.midY { top = min(top, frame.minY) }
            }
        }
        let clearance = bounds.maxY - top
        guard clearance > barsClearance else { return }
        barsClearance = clearance
        setNeedsLayout()
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = bounds
        guard let bar, !isDragging else { return }
        if UserDefaults.standard.array(forKey: style.positionKey) == nil {
            DispatchQueue.main.async { [weak self] in self?.measureBars() }
        }
        place(bar, restingFrame())
    }

    private var placedStash = false

    public func stashChanged() {
        guard let model, !isDragging, model.isStashed != placedStash else { return }
        settle(from: barOnScreen, onRight: restsOnRight())
    }

    private func settle(from anchor: CGRect, onRight: Bool) {
        guard let bar else { return }
        placedStash = model?.isStashed ?? false
        UIView.performWithoutAnimation {
            bar.layer.removeAllAnimations()
            bar.transform = .identity
            place(bar, restingFrame())
            let rest = bar.frame
            let dx = onRight ? anchor.maxX - rest.maxX : anchor.minX - rest.minX
            bar.transform = CGAffineTransform(translationX: dx, y: anchor.minY - rest.minY)
        }
        UIView.animate(withDuration: style.standardDuration, delay: 0, options: [.curveEaseOut]) {
            bar.transform = .identity
        } completion: { _ in
            self.onBarMoved?()
        }
    }

    private var stashShift: CGFloat {
        let side = restsOnRight() ? safeAreaInsets.right : safeAreaInsets.left
        return style.margin + side + style.stashCornerRadius
    }

    private func place(_ view: UIView, _ frame: CGRect) {
        view.bounds = CGRect(origin: .zero, size: frame.size)
        view.center = CGPoint(x: frame.midX, y: frame.midY)
    }

    private var stored: (onRight: Bool, centerY: CGFloat) {
        if let values = UserDefaults.standard.array(forKey: style.positionKey) as? [Double], values.count == 2 {
            return (values[0] > 0, CGFloat(values[1]) * bounds.height)
        }
        let bottom = max(barsClearance, safeAreaInsets.bottom)
        return (true, bounds.height - bottom - style.margin - style.stripHeight / 2)
    }

    private func restingFrame() -> CGRect {
        let frame = CGRect(
            x: safeAreaInsets.left + style.margin,
            y: stored.centerY - style.stripHeight / 2,
            width: max(0, bounds.width - safeAreaInsets.left - safeAreaInsets.right - style.margin * 2),
            height: style.stripHeight
        )
        var resting = clamped(frame)
        if model?.isStashed == true, model?.canStashNow == true {
            resting.origin.x += restsOnRight() ? stashShift : -stashShift
        }
        return resting
    }

    private func barOnScreenAt(_ transform: CGAffineTransform) -> CGRect {
        guard let bar else { return .zero }
        let inStrip = barInStrip
        let origin = CGPoint(x: bar.center.x - bar.bounds.width / 2, y: bar.center.y - bar.bounds.height / 2)
        return inStrip.offsetBy(dx: origin.x + transform.tx, dy: origin.y + transform.ty)
    }

    private func clamped(_ frame: CGRect) -> CGRect {
        let minX = safeAreaInsets.left + style.margin
        let maxX = bounds.width - safeAreaInsets.right - style.margin - frame.width
        let minY = safeAreaInsets.top + style.margin
        let keyboardTop = keyboardOverlap > 0 ? keyboardOverlap + keyboardBarsLift : 0
        let maxY = bounds.height - max(safeAreaInsets.bottom, keyboardTop) - style.margin - frame.height
        var result = frame
        result.origin.x = min(max(frame.minX, minX), max(minX, maxX))
        result.origin.y = min(max(frame.minY, minY), max(minY, maxY))
        return result
    }

    override public func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    @objc private func keyboardWillChangeFrame(_ note: Notification) {
        guard let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
              let window else { return }
        let frame = convert(end, from: window.screen.coordinateSpace)
        keyboardOverlap = max(0, bounds.maxY - frame.minY)
        measureBars()
        keyboardBarsLift = keyboardOverlap > 0 ? accessoryBarsAboveKeyboard(estimated: true) : 0
        guard !isDragging, let bar else { return }
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? style.standardDuration
        let curve = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? UInt(UIView.AnimationCurve.easeInOut.rawValue)
        UIView.animate(withDuration: duration, delay: 0, options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState]) {
            self.place(bar, self.restingFrame())
        }
    }

    @objc private func keyboardDidChangeFrame(_ note: Notification) {
        guard keyboardOverlap > 0 else { return }
        let lift = accessoryBarsAboveKeyboard(estimated: false)
        guard lift != keyboardBarsLift else { return }
        keyboardBarsLift = lift
        guard !isDragging, let bar else { return }
        UIView.animate(withDuration: style.standardDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.place(bar, self.restingFrame())
        }
    }

    private func accessoryBarsAboveKeyboard(estimated: Bool) -> CGFloat {
        guard let window, !window.isKeyWindow, let scene = window.windowScene else { return 0 }
        let keyboardTop = bounds.maxY - keyboardOverlap
        var lift: CGFloat = 0
        for appWindow in scene.windows where appWindow.windowLevel == .normal && !appWindow.isHidden {
            style.keyboardAccessoryBars(appWindow).forEach { bar in
                let frame = convert(bar.convert(bar.bounds, to: nil), from: appWindow)
                guard frame.midY > bounds.midY || estimated else { return }
                lift = max(lift, estimated ? frame.height : keyboardTop - frame.minY)
            }
        }
        return max(0, lift)
    }

    /// Hidden while the list is open, back as it starts to close.
    public func setListPresented(_ isPresented: Bool) {
        bar?.isUserInteractionEnabled = !isPresented
        UIView.animate(withDuration: style.quickDuration) {
            self.bar?.alpha = isPresented ? 0 : 1
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let bar else { return }
        switch gesture.state {
        case .began:
            isDragging = true
            style.onHaptic(.lifted)
        case .changed:
            let translation = gesture.translation(in: self)
            let resting = barOnScreenAt(.identity)
            let wanted = resting.offsetBy(dx: translation.x, dy: translation.y)
            var kept = clamped(wanted)
            kept.origin.x = min(max(wanted.minX, -wanted.width / 2), bounds.width - wanted.width / 2)
            bar.transform = CGAffineTransform(translationX: kept.minX - resting.minX, y: kept.minY - resting.minY)
            onBarMoved?()
        case .ended, .cancelled, .failed:
            isDragging = false
            if gesture.state == .ended { style.onHaptic(.dropped) }
            let dropped = barOnScreen
            let onRight = dropped.midX > bounds.midX
            let rate = UIScrollView.DecelerationRate.normal.rawValue
            let coast = gesture.velocity(in: self).x / 1000 * rate / (1 - rate)
            let coastX = dropped.midX + coast
            let pushed = onRight ? dropped.maxX > bounds.width : dropped.minX < 0
            let flungOut = onRight ? coastX > bounds.width - safeAreaInsets.right : coastX < safeAreaInsets.left
            let canStash = model?.canStashNow ?? false
            var stash = gesture.state == .ended && canStash && (pushed || flungOut)
            if model?.isStashed == true {
                let tab = style.stashCornerRadius * 2
                let pull = gesture.translation(in: self).x + coast
                let inward = onRight ? -pull : pull
                stash = gesture.state != .ended || inward <= tab
            }
            if bounds.width > 0, bounds.height > 0 {
                UserDefaults.standard.set(
                    [onRight ? 1.0 : 0.0, Double(dropped.midY / bounds.height)],
                    forKey: style.positionKey
                )
            }
            model?.restsOnRight = onRight
            model?.isStashed = stash && canStash
            settle(from: dropped, onRight: onRight)
        default:
            break
        }
    }
}

@MainActor
public final class QAKitOverlayViewController: UIViewController {
    public let host: QAKitFloatingHost

    public init(host: QAKitFloatingHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override public func loadView() { view = host }
    override public var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
}

public final class QAKitPassthroughWindow: UIWindow {
    override public func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === rootViewController?.view ? nil : hit
    }
}
#endif
