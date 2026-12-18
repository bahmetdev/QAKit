#if DEBUG
import Combine
import UIKit

/// Draws shapes and voice lead lines over a frozen screen using QAKitShapeDrawing.
private final class QAKitInkView: UIView {
    var shapes: [QAKitShape] = []
    var chosen: QAKitShape?
    var style: QAKitInkStyle?
    var lead: (from: CGRect, to: CGRect, color: String)?

    override func draw(_ rect: CGRect) {
        guard let style else { return }
        if let lead, !lead.from.isNull {
            let target = CGPoint(x: lead.to.midX, y: lead.to.midY)
            let start = CGPoint(
                x: min(max(target.x, lead.from.minX), lead.from.maxX),
                y: min(max(target.y, lead.from.minY), lead.from.maxY)
            )
            let line = UIBezierPath()
            line.move(to: start)
            line.addLine(to: target)
            line.lineWidth = style.lineWidth
            line.lineCapStyle = .round
            line.setLineDash([style.lineWidth * 2, style.lineWidth * 2], count: 2, phase: 0)
            style.color(lead.color).setStroke()
            line.stroke()
        }
        for shape in shapes { QAKitShapeDrawing.draw(shape, style: style) }
        if let chosen { QAKitShapeDrawing.drawNodes(for: chosen, style: style) }
    }
}

/// The frozen screen with the shapes on it. A drag draws the chosen tool's
/// shape, or moves a shape it starts on; a tap with the Text tool types a label.
@MainActor
public final class QAKitCanvasView: UIView, UITextFieldDelegate {
    private let picture = UIImageView()
    private let ink = QAKitInkView()
    private var textField: UITextField?
    private weak var session: QAKitMarkupSession?
    private var cancellables = Set<AnyCancellable>()
    private var draft: QAKitShape?
    private var movingIndex: Int?
    private var selectedID: UUID?
    private var grabbed: QAKitNode?
    private var fieldOrigin: CGPoint?

    public var barFrame: () -> CGRect = { .null }
    public var touchSlop: CGFloat = 10
    public var contentMargin: CGFloat = 16

    public override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isHidden = true
        picture.contentMode = .scaleToFill
        ink.backgroundColor = .clear
        ink.isUserInteractionEnabled = false
        [picture, ink].forEach(addSubview)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func bind(_ session: QAKitMarkupSession) {
        self.session = session
        cancellables.removeAll()
        session.commitPendingText = { [weak self] in self?.commitText() }
        session.$shapes
            .sink { [weak self] shapes in self?.redraw(shapes) }
            .store(in: &cancellables)
    }

    public func barMoved() {
        guard !isHidden, let session, session.mode == .recording else { return }
        redraw(session.shapes)
    }

    public func setFrozen(_ image: UIImage?) {
        commitText()
        picture.image = image
        isHidden = image == nil
        draft = nil
        movingIndex = nil
        grabbed = nil
        selectedID = nil
        redraw(session?.shapes ?? [])
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = bounds
        ink.frame = bounds
    }

    private func redraw(_ shapes: [QAKitShape]) {
        guard let session else { return }
        ink.style = session.inkStyle
        ink.shapes = shapes + (draft.map { [$0] } ?? [])
        ink.chosen = shapes.first { $0.id == selectedID }
        let pin = session.mode == .recording ? shapes.last(where: { $0.kind == .pin }) : nil
        ink.lead = pin.flatMap { pin in
            QAKitShapeDrawing.pinOutline(for: pin, style: session.inkStyle)
                .map { (from: barFrame(), to: $0.label, color: pin.color) }
        }
        ink.setNeedsDisplay()
    }

    private var selectedIndex: Int? {
        guard let session, let selectedID else { return nil }
        return session.shapes.firstIndex { $0.id == selectedID }
    }

    private func select(_ id: UUID?) {
        guard id != selectedID else { return }
        selectedID = id
        if id != nil { session?.onHaptic(.selectionChanged) }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let session else { return }
        if session.mode == .cropping {
            pickArea(gesture)
            return
        }
        guard session.mode == .drawing else { return }
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            commitText()
            let start = CGPoint(
                x: point.x - gesture.translation(in: self).x,
                y: point.y - gesture.translation(in: self).y
            )
            if let node = node(at: start) {
                grabbed = node
                session.onHaptic(.lifted)
            } else if let index = shapeIndex(at: start) {
                selectedID = session.shapes[index].id
                movingIndex = index
                session.onHaptic(.lifted)
            } else if session.tool != .text {
                selectedID = nil
                draft = QAKitShape(kind: session.tool, color: session.colorName, points: [start, point])
            }
            gesture.setTranslation(.zero, in: self)
        case .changed:
            if let node = grabbed, let index = selectedIndex {
                let shape = session.shapes[index]
                let isHead = shape.kind == .arrow && node == .point(shape.points.count - 1)
                let target = isHead ? QAKitShapeDrawing.tip(forHeadNodeAt: point, of: shape, style: session.inkStyle) : point
                session.shapes[index] = shape.setting(node, to: target)
            } else if let index = movingIndex, session.shapes.indices.contains(index) {
                let step = gesture.translation(in: self)
                session.shapes[index] = session.shapes[index].moved(by: CGSize(width: step.x, height: step.y))
                gesture.setTranslation(.zero, in: self)
            } else if var shape = draft {
                if shape.kind == .pen || shape.kind == .highlight {
                    shape.points.append(point)
                } else {
                    shape.points = [shape.points[0], point]
                }
                draft = shape
                redraw(session.shapes)
            }
        case .ended, .cancelled, .failed:
            if let index = grabbed != nil ? selectedIndex : movingIndex, session.shapes.indices.contains(index) {
                session.shapes[index] = session.resolved(session.shapes[index])
                if gesture.state == .ended { session.onHaptic(.dropped) }
            } else if var shape = draft, gesture.state == .ended {
                draft = nil
                if shape.kind == .pen || shape.kind == .highlight {
                    shape.points = QAKitShapeDrawing.simplified(shape.points, tolerance: session.inkStyle.lineWidth)
                }
                let size = shape.bounds
                if max(size.width, size.height) >= touchSlop {
                    session.onHaptic(.added)
                    selectedID = shape.id
                    session.shapes.append(session.resolved(shape))
                }
            }
            draft = nil
            movingIndex = nil
            grabbed = nil
            redraw(session.shapes)
        default:
            break
        }
    }

    private func pickArea(_ gesture: UIPanGestureRecognizer) {
        guard let session else { return }
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let start = CGPoint(x: point.x - gesture.translation(in: self).x, y: point.y - gesture.translation(in: self).y)
            draft = QAKitShape(kind: .box, color: session.colorName, points: [start, point])
            redraw(session.shapes)
        case .changed:
            guard var shape = draft else { return }
            shape.points = [shape.points[0], point]
            draft = shape
            redraw(session.shapes)
        case .ended, .cancelled, .failed:
            let area = draft?.bounds
            draft = nil
            redraw(session.shapes)
            guard gesture.state == .ended, let area, min(area.width, area.height) >= touchSlop else { return }
            session.onHaptic(.added)
            session.addShot(area: area)
        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let session, gesture.state == .ended, session.mode != .cropping else { return }
        if session.mode == .recording {
            session.addPin(at: gesture.location(in: self))
            return
        }
        if textField != nil {
            commitText()
            return
        }
        let point = gesture.location(in: self)
        if let index = shapeIndex(at: point) {
            select(session.shapes[index].id)
        } else if session.tool == .text {
            selectedID = nil
            beginText(at: point)
        } else {
            selectedID = nil
        }
        redraw(session.shapes)
    }

    private func node(at point: CGPoint) -> QAKitNode? {
        guard let session, let index = selectedIndex else { return nil }
        let style = session.inkStyle
        return QAKitShapeDrawing.nodes(for: session.shapes[index], style: style).first { node in
            QAKitShapeDrawing.nodeFrame(at: node.at, style: style)
                .insetBy(dx: -touchSlop, dy: -touchSlop).contains(point)
        }?.node
    }

    private func shapeIndex(at point: CGPoint) -> Int? {
        guard let session else { return nil }
        let style = session.inkStyle
        return session.shapes.indices.reversed().first { index in
            QAKitShapeDrawing.hitArea(for: session.shapes[index], style: style, reach: touchSlop)?
                .contains(point) ?? false
        }
    }

    // MARK: Text Label

    private func beginText(at point: CGPoint) {
        guard let session else { return }
        let field = UITextField()
        field.font = session.inkStyle.font
        field.textColor = .white
        field.tintColor = .white
        field.backgroundColor = session.inkStyle.color(session.colorName)
        field.layer.cornerRadius = session.inkStyle.labelHeight / 2
        field.layer.masksToBounds = true
        field.attributedPlaceholder = NSAttributedString(
            string: "Text",
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.75)]
        )
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.leftViewMode = .always
        field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.rightViewMode = .always
        field.returnKeyType = .done
        field.autocorrectionType = .no
        field.delegate = self
        field.accessibilityLabel = "Label"
        field.accessibilityIdentifier = "qaMarkup.label"
        field.addTarget(self, action: #selector(sizeField), for: .editingChanged)
        addSubview(field)
        textField = field
        fieldOrigin = point
        sizeField()
        field.becomeFirstResponder()
        session.onHaptic(.selectionChanged)
    }

    @objc private func sizeField() {
        guard let textField, let origin = fieldOrigin, let session else { return }
        let maxWidth = max(60, bounds.width - origin.x - contentMargin)
        let measured = textField.sizeThatFits(CGSize(width: maxWidth, height: session.inkStyle.labelHeight))
        let width = min(maxWidth, max(64, measured.width))
        textField.frame = CGRect(x: origin.x, y: origin.y, width: width, height: session.inkStyle.labelHeight)
    }

    @objc private func keyboardWillChangeFrame(_ note: Notification) {
        guard let textField, let origin = fieldOrigin, let window,
              let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let top = convert(end, from: window.screen.coordinateSpace).minY - 12 - textField.frame.height
        guard origin.y > top else { return }
        fieldOrigin = CGPoint(x: origin.x, y: top)
        sizeField()
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        commitText()
        return true
    }

    private func commitText() {
        guard let textField, let session, let origin = fieldOrigin else { return }
        let words = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let color = session.colorName
        textField.resignFirstResponder()
        textField.removeFromSuperview()
        self.textField = nil
        fieldOrigin = nil
        guard !words.isEmpty else { return }
        session.onHaptic(.added)
        session.shapes.append(QAKitShape(kind: .text, color: color, points: [origin], text: words))
    }
}
#endif
