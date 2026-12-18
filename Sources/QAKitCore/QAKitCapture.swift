#if DEBUG
import UIKit

// QAKit core: freezes a screen (its picture and its elements), draws shapes
// over it and renders the marked picture.

/// How shapes are drawn, handed in by the host from its own tokens.
public struct QAKitInkStyle {
    public var lineWidth: CGFloat
    /// The arrow head's side, in points.
    public var arrowHead: CGFloat
    /// A box's corner.
    public var boxRadius: CGFloat
    public var font: UIFont
    /// A pin's capsule: its height, the room beside its words and the
    /// words' ink on the pin's color.
    public var labelHeight: CGFloat
    public var textPadding: CGFloat
    public var labelInk: UIColor
    /// A text label is the host's own chip, drawn by the host as a picture
    /// for its words and color name, so the saved label is the very chip it
    /// was typed in. Nil leaves the label out.
    public var label: (_ text: String, _ color: String) -> UIImage?
    /// A node of the chosen shape while it is being drawn: its width.
    public var node: CGFloat
    /// The highlighter's stroke and its ink's strength.
    public var highlightWidth: CGFloat
    public var highlightAlpha: CGFloat
    public var color: (String) -> UIColor

    public init(
        lineWidth: CGFloat,
        arrowHead: CGFloat,
        boxRadius: CGFloat,
        font: UIFont,
        labelHeight: CGFloat,
        textPadding: CGFloat,
        labelInk: UIColor,
        label: @escaping (_ text: String, _ color: String) -> UIImage?,
        node: CGFloat,
        highlightWidth: CGFloat,
        highlightAlpha: CGFloat,
        color: @escaping (String) -> UIColor
    ) {
        self.lineWidth = lineWidth
        self.arrowHead = arrowHead
        self.boxRadius = boxRadius
        self.font = font
        self.labelHeight = labelHeight
        self.textPadding = textPadding
        self.labelInk = labelInk
        self.label = label
        self.node = node
        self.highlightWidth = highlightWidth
        self.highlightAlpha = highlightAlpha
        self.color = color
    }

    public static func standard(
        colorResolver: @escaping (String) -> UIColor = QAKitPalette.uiColor(for:),
        labelRenderer: ((_ text: String, _ color: String) -> UIImage?)? = nil
    ) -> QAKitInkStyle {
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .medium)
        let labelHeight: CGFloat = 24
        let textPadding: CGFloat = 8
        let resolver = labelRenderer ?? { text, colorName in
            Self.defaultLabelImage(text: text, color: colorResolver(colorName), font: font, height: labelHeight, padding: textPadding)
        }
        return QAKitInkStyle(
            lineWidth: 3,
            arrowHead: 14,
            boxRadius: 10,
            font: font,
            labelHeight: labelHeight,
            textPadding: textPadding,
            labelInk: .systemBackground,
            label: resolver,
            node: 14,
            highlightWidth: UIFont.preferredFont(forTextStyle: .body).lineHeight,
            highlightAlpha: 0.35,
            color: colorResolver
        )
    }

    private static func defaultLabelImage(
        text: String,
        color: UIColor,
        font: UIFont,
        height: CGFloat,
        padding: CGFloat
    ) -> UIImage? {
        let display = text.isEmpty ? "Text" : text
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let textSize = (display as NSString).size(withAttributes: attrs)
        let size = CGSize(width: max(height, ceil(textSize.width) + padding * 2), height: height)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: height / 2).fill()
            (display as NSString).draw(
                at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2),
                withAttributes: attrs
            )
        }
    }
}

public enum QAKitPalette {
    public static let names = ["orange", "red", "blue", "green", "purple", "slate"]

    public static func uiColor(for name: String) -> UIColor {
        switch name.lowercased() {
        case "red": return .systemRed
        case "blue": return .systemBlue
        case "green": return .systemGreen
        case "purple": return .systemPurple
        case "slate", "gray": return .systemGray
        default: return .systemOrange
        }
    }
}

/// A screen as it was when the tester froze it.
public struct QAKitFrozenScreen {
    public var image: UIImage
    public var elements: [QAKitTarget]
    public var context: QAKitScreenContext

    public init(image: UIImage, elements: [QAKitTarget], context: QAKitScreenContext) {
        self.image = image
        self.elements = elements
        self.context = context
    }
}

@MainActor
public enum QAKitScreenCapture {
    /// Stops a cyclic accessibility tree; real screens nest far less.
    private static let maxDepth = 60
    /// More elements than any screen shows; guards a runaway tree.
    private static let maxElements = 3000

    /// The scene's windows below `overlay`, back to front. Windows of other
    /// processes (the keyboard, system alerts) are not in the scene's list.
    private static func windows(of scene: UIWindowScene, below overlay: UIWindow?) -> [UIWindow] {
        scene.windows
            .filter { $0 !== overlay && !$0.isHidden && $0.alpha > 0 }
            .sorted { $0.windowLevel.rawValue < $1.windowLevel.rawValue }
    }

    public static func freeze(scene: UIWindowScene, overlay: UIWindow?, route: String?) -> QAKitFrozenScreen {
        let windows = Self.windows(of: scene, below: overlay)
        let bounds = scene.coordinateSpace.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = scene.screen.scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            UIColor.systemBackground.setFill()
            context.fill(bounds)
            for window in windows {
                window.drawHierarchy(in: window.frame, afterScreenUpdates: false)
            }
        }
        var elements: [QAKitTarget] = []
        for window in windows {
            collect(window, window: window, controller: nil, depth: 0, into: &elements)
        }
        let top = windows.last(where: { $0.windowLevel == .normal })?.rootViewController
        let chain = controllerChain(from: top)
        let traits = scene.traitCollection
        let context = QAKitScreenContext(
            route: route,
            controllers: chain.map { String(describing: type(of: $0)) },
            title: chain.reversed().compactMap { $0.navigationItem.title ?? $0.title }.first { !$0.isEmpty },
            size: bounds.size,
            scale: scene.screen.scale,
            appearance: traits.userInterfaceStyle == .dark ? "dark" : "light",
            locale: Locale.current.identifier,
            textSize: traits.preferredContentSizeCategory.rawValue,
            device: UIDevice.current.model,
            system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        )
        return QAKitFrozenScreen(image: image, elements: elements, context: context)
    }

    /// Root to top: through presented controllers and the visible children
    /// of navigation, tab and split containers.
    private static func controllerChain(from root: UIViewController?) -> [UIViewController] {
        var chain: [UIViewController] = []
        var current = root
        while let controller = current, chain.count < maxDepth {
            chain.append(controller)
            if let presented = controller.presentedViewController {
                current = presented
            } else if let navigation = controller as? UINavigationController {
                current = navigation.visibleViewController
            } else if let tabs = controller as? UITabBarController {
                current = tabs.selectedViewController
            } else if let split = controller as? UISplitViewController {
                current = split.viewControllers.last
            } else {
                current = controller.children.last { $0.viewIfLoaded?.window != nil }
            }
        }
        return chain
    }

    /// Every element worth naming, with its frame in the window: views that
    /// carry an identifier or a label, controls, and accessibility elements
    /// (SwiftUI's, when the system has built them).
    private static func collect(
        _ object: Any, window: UIWindow, controller: String?, depth: Int, into elements: inout [QAKitTarget]
    ) {
        guard depth < maxDepth, elements.count < maxElements else { return }
        if let view = object as? UIView {
            guard !view.isHidden, view.alpha > 0 else { return }
            let owner = (view.next as? UIViewController).map { String(describing: type(of: $0)) } ?? controller
            let frame = view.convert(view.bounds, to: window)
            guard frame.intersects(window.bounds) else { return }
            let identifier = view.accessibilityIdentifier
            let label = view.accessibilityLabel ?? (view as? UILabel)?.text
            if identifier?.isEmpty == false || label?.isEmpty == false || view is UIControl {
                elements.append(QAKitTarget(
                    identifier: identifier, label: label, value: view.accessibilityValue,
                    type: String(describing: type(of: view)), frame: frame, controller: owner
                ))
            }
            for element in view.accessibilityElements ?? [] where !(element is UIView) {
                collect(element, window: window, controller: owner, depth: depth + 1, into: &elements)
            }
            for subview in view.subviews {
                collect(subview, window: window, controller: owner, depth: depth + 1, into: &elements)
            }
            return
        }
        guard let element = object as? NSObject else { return }
        let screenFrame = element.accessibilityFrame
        if !screenFrame.isEmpty {
            let frame = window.convert(screenFrame, from: window.screen.coordinateSpace)
            let identifier = (element as? UIAccessibilityIdentification)?.accessibilityIdentifier
            if identifier?.isEmpty == false || element.accessibilityLabel?.isEmpty == false {
                elements.append(QAKitTarget(
                    identifier: identifier, label: element.accessibilityLabel, value: element.accessibilityValue,
                    type: String(describing: type(of: element)), frame: frame, controller: controller
                ))
            }
        }
        for child in element.accessibilityElements ?? [] {
            collect(child, window: window, controller: controller, depth: depth + 1, into: &elements)
        }
    }

    /// The part of a frozen screen inside `rect` (in the screen's points),
    /// at the picture's own scale; nil when nothing of it is on the picture.
    nonisolated public static func crop(_ image: UIImage, to rect: CGRect) -> UIImage? {
        let scale = image.scale
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale))
        guard !pixels.isEmpty, let cut = image.cgImage?.cropping(to: pixels) else { return nil }
        return UIImage(cgImage: cut, scale: scale, orientation: image.imageOrientation)
    }

    /// The frozen picture with the shapes drawn in, at the screen's own scale.
    public static func render(_ shapes: [QAKitShape], over image: UIImage, style: QAKitInkStyle) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(at: .zero)
            for shape in shapes { QAKitShapeDrawing.draw(shape, style: style) }
        }
    }
}

/// One drawing of every shape, shared by the live canvas and the saved picture.
public enum QAKitShapeDrawing {
    /// Half the angle between an arrow head's two wings.
    public static let arrowWing: CGFloat = .pi / 6

    /// The stroked outline of a shape; nil for text, which is a label.
    public static func path(for shape: QAKitShape, style: QAKitInkStyle) -> UIBezierPath? {
        let path = UIBezierPath()
        path.lineWidth = style.lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch shape.kind {
        case .text, .pin:
            return nil
        case .box:
            guard shape.points.count >= 2 else { return nil }
            return styled(UIBezierPath(roundedRect: shape.bounds, cornerRadius: style.boxRadius), style)
        case .ellipse:
            guard shape.points.count >= 2 else { return nil }
            return styled(UIBezierPath(ovalIn: shape.bounds), style)
        case .pen, .highlight:
            guard let first = shape.points.first else { return nil }
            if shape.kind == .highlight { path.lineWidth = style.highlightWidth }
            // A smooth stroke: quadratic curves through the midpoints, each
            // sample a control point, so the finger's steps leave no corners.
            path.move(to: first)
            let points = shape.points
            if points.count > 2 {
                for index in 1..<(points.count - 1) {
                    let next = points[index + 1]
                    let mid = CGPoint(x: (points[index].x + next.x) / 2, y: (points[index].y + next.y) / 2)
                    path.addQuadCurve(to: mid, controlPoint: points[index])
                }
            }
            if let last = points.last, points.count > 1 { path.addLine(to: last) }
            return path
        case .arrow:
            guard shape.points.count >= 2, let tail = shape.points.first, let head = shape.points.last else { return nil }
            path.move(to: tail)
            // The head follows the line's end: the curve's last direction.
            let from = shape.control ?? tail
            if let control = shape.control {
                path.addQuadCurve(to: head, controlPoint: control)
            } else {
                path.addLine(to: head)
            }
            let angle = atan2(head.y - from.y, head.x - from.x)
            let length = min(style.arrowHead, hypot(head.x - tail.x, head.y - tail.y))
            for side in [CGFloat(-1), 1] {
                let wing = angle + .pi + side * arrowWing
                path.move(to: head)
                path.addLine(to: CGPoint(x: head.x + cos(wing) * length, y: head.y + sin(wing) * length))
            }
            return path
        }
    }

    private static func styled(_ path: UIBezierPath, _ style: QAKitInkStyle) -> UIBezierPath {
        path.lineWidth = style.lineWidth
        path.lineJoinStyle = .round
        return path
    }

    /// A text label's chip, from where it was typed.
    public static func textFrame(for shape: QAKitShape, style: QAKitInkStyle) -> CGRect {
        guard let origin = shape.points.first,
              let chip = style.label(shape.text ?? "", shape.color) else { return .null }
        return CGRect(origin: origin, size: chip.size)
    }

    /// A pin: a label of the mic glyph and its number, its pointed corner
    /// on the point. Returns the label's rect and the whole outline.
    public static func pinOutline(for shape: QAKitShape, style: QAKitInkStyle) -> (label: CGRect, outline: UIBezierPath)? {
        guard let point = shape.points.first else { return nil }
        let words = (shape.text ?? "") as NSString
        let size = words.size(withAttributes: [.font: style.font])
        let height = style.labelHeight
        // The pointer: as deep as a quarter of the label, as wide as twice that.
        let tail = height / 4
        let width = max(height, style.textPadding * 3 + style.font.pointSize + ceil(size.width))
        let label = CGRect(x: point.x - width / 2, y: point.y - tail - height, width: width, height: height)
        let outline = UIBezierPath(roundedRect: label, cornerRadius: height / 2)
        let pointer = UIBezierPath()
        pointer.move(to: CGPoint(x: point.x - tail, y: label.maxY - 1))
        pointer.addLine(to: point)
        pointer.addLine(to: CGPoint(x: point.x + tail, y: label.maxY - 1))
        pointer.close()
        outline.append(pointer)
        return (label, outline)
    }

    /// Where a touch may take hold of a shape to move it.
    public static func hitArea(for shape: QAKitShape, style: QAKitInkStyle, reach: CGFloat) -> CGPath? {
        if shape.kind == .pin {
            return pinOutline(for: shape, style: style).map { CGPath(rect: $0.label.insetBy(dx: -reach / 2, dy: -reach / 2), transform: nil) }
        }
        if shape.kind == .text {
            let frame = textFrame(for: shape, style: style)
            guard !frame.isNull else { return nil }
            return CGPath(rect: frame.insetBy(dx: -reach / 2, dy: -reach / 2), transform: nil)
        }
        let width = shape.kind == .highlight ? style.highlightWidth : style.lineWidth
        return path(for: shape, style: style)?.cgPath
            .copy(strokingWithWidth: width + reach, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }

    /// A finished freehand stroke with the jitter taken out (Ramer-Douglas-Peucker).
    public static func simplified(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        let dx = last.x - first.x, dy = last.y - first.y
        let length = hypot(dx, dy)
        var farthest = 0
        var distance: CGFloat = 0
        for index in 1..<(points.count - 1) {
            let point = points[index]
            let gap = length > 0
                ? abs(dy * point.x - dx * point.y + last.x * first.y - last.y * first.x) / length
                : hypot(point.x - first.x, point.y - first.y)
            if gap > distance { distance = gap; farthest = index }
        }
        guard distance > tolerance else { return [first, last] }
        let head = simplified(Array(points[...farthest]), tolerance: tolerance)
        let tail = simplified(Array(points[farthest...]), tolerance: tolerance)
        return Array(head.dropLast()) + tail
    }

    /// A node's disc around its point.
    public static func nodeFrame(at point: CGPoint, style: QAKitInkStyle) -> CGRect {
        CGRect(x: point.x - style.node / 2, y: point.y - style.node / 2, width: style.node, height: style.node)
    }

    /// Where the chosen shape's nodes stand. An arrow's head node sits just
    /// past the tip, so the tip runs into it instead of hiding under it.
    public static func nodes(for shape: QAKitShape, style: QAKitInkStyle) -> [(node: QAKitNode, at: CGPoint)] {
        shape.nodes.map { entry in
            guard shape.kind == .arrow, case .point(let index) = entry.node, index == shape.points.count - 1 else { return entry }
            let step = headStep(toward: entry.at, of: shape, style: style)
            return (entry.node, CGPoint(x: entry.at.x + step.dx, y: entry.at.y + step.dy))
        }
    }

    /// Where the arrow's tip goes for its head node dragged to `point`.
    public static func tip(forHeadNodeAt point: CGPoint, of shape: QAKitShape, style: QAKitInkStyle) -> CGPoint {
        let step = headStep(toward: point, of: shape, style: style)
        return CGPoint(x: point.x - step.dx, y: point.y - step.dy)
    }

    /// From the tip to the head node: along the line's last direction, the
    /// node's half and the line's width (the round tip and the node's ring).
    private static func headStep(toward point: CGPoint, of shape: QAKitShape, style: QAKitInkStyle) -> CGVector {
        guard let from = shape.control ?? shape.points.first else { return .zero }
        let length = hypot(point.x - from.x, point.y - from.y)
        guard length > 0 else { return .zero }
        let distance = style.node / 2 + style.lineWidth
        return CGVector(dx: (point.x - from.x) / length * distance, dy: (point.y - from.y) / length * distance)
    }

    /// The chosen shape's nodes, shown while drawing only: not part of the
    /// saved picture.
    public static func drawNodes(for shape: QAKitShape, style: QAKitInkStyle) {
        for (_, point) in nodes(for: shape, style: style) {
            let node = UIBezierPath(ovalIn: nodeFrame(at: point, style: style))
            style.labelInk.setFill()
            node.fill()
            style.color(shape.color).setStroke()
            node.lineWidth = style.lineWidth
            node.stroke()
        }
    }

    /// Draws into the current graphics context.
    public static func draw(_ shape: QAKitShape, style: QAKitInkStyle) {
        let color = style.color(shape.color)
        if shape.kind == .pin {
            guard let pin = pinOutline(for: shape, style: style) else { return }
            color.setFill()
            pin.outline.fill()
            // The mic glyph, then the number, in the label's ink.
            let glyph = UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(font: style.font))?
                .withTintColor(style.labelInk, renderingMode: .alwaysOriginal)
            let attributes: [NSAttributedString.Key: Any] = [.font: style.font, .foregroundColor: style.labelInk]
            let words = (shape.text ?? "") as NSString
            let wordsSize = words.size(withAttributes: attributes)
            let glyphSize = glyph?.size ?? .zero
            let gap = style.textPadding / 2
            let total = glyphSize.width + (words.length > 0 ? gap + wordsSize.width : 0)
            var x = pin.label.midX - total / 2
            glyph?.draw(at: CGPoint(x: x, y: pin.label.midY - glyphSize.height / 2))
            x += glyphSize.width + gap
            words.draw(at: CGPoint(x: x, y: pin.label.midY - wordsSize.height / 2), withAttributes: attributes)
            return
        }
        if shape.kind == .text {
            guard let origin = shape.points.first,
                  let chip = style.label(shape.text ?? "", shape.color) else { return }
            chip.draw(at: origin)
            return
        }
        // The highlighter's ink is see-through, as a marker over text.
        (shape.kind == .highlight ? color.withAlphaComponent(style.highlightAlpha) : color).setStroke()
        path(for: shape, style: style)?.stroke()
    }
}
#endif
