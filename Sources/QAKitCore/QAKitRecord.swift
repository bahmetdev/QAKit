#if DEBUG
import CoreGraphics
import Foundation

// QAKit core: what a tester captures on a screen (a markup, a voice note, a
// plain screenshot) as one record an agent can read. Nothing here knows about
// the host app: the host hands in the screen's context, the ink style and
// a transport.

public enum QAKitSchema {
    /// Written into every record; raise it when a field changes meaning.
    public static let version = 1
}

public enum QAKitRecordKind: String, Codable, Sendable {
    /// Shapes drawn over a frozen screen.
    case mark
    /// A voice note taken over a screen, with its words when recognised.
    case voice
    /// The screen alone.
    case shot
}

/// A record that is not tied to a checklist item is its own item, so it has
/// the same states an item has.
public enum QAKitRecordState: String, Codable, Sendable {
    case untested, partial, done, notWorking
}

public enum QAKitShapeKind: String, Codable, CaseIterable, Sendable {
    case arrow, pen, highlight, box, ellipse, text
    /// A voice note's pointer: where the tester tapped while talking.
    case pin
}

/// The element a shape points at, as the screen described it when frozen.
public struct QAKitTarget: Codable, Equatable, Sendable {
    /// The accessibility identifier, the surest way back to the code.
    public var identifier: String?
    public var label: String?
    public var value: String?
    /// The view's or element's class.
    public var type: String
    /// In the screen's points, the same space the shapes use.
    public var frame: CGRect
    /// The nearest view controller's class.
    public var controller: String?

    public init(
        identifier: String? = nil,
        label: String? = nil,
        value: String? = nil,
        type: String,
        frame: CGRect,
        controller: String? = nil
    ) {
        self.identifier = identifier
        self.label = label
        self.value = value
        self.type = type
        self.frame = frame
        self.controller = controller
    }
}

/// A point of a shape the tester can take hold of to reshape it.
public enum QAKitNode: Equatable, Sendable {
    /// One of `points`, by its place.
    case point(Int)
    /// An arrow's middle: dragging it bends the arrow.
    case bend
}

public struct QAKitShape: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var kind: QAKitShapeKind
    /// A color name the host's palette knows.
    public var color: String
    /// In the screen's points. Arrow: tail, head. Box and ellipse: two
    /// opposite corners. Pen: the stroke. Text: its leading baseline corner.
    public var points: [CGPoint]
    public var text: String?
    /// An arrow's bend: the point its curve passes through midway. Nil is a
    /// straight arrow.
    public var bend: CGPoint?
    public var target: QAKitTarget?
    /// A pin's moment in its voice note, in seconds from the start.
    public var time: Double?

    public init(
        id: UUID = UUID(),
        kind: QAKitShapeKind,
        color: String,
        points: [CGPoint],
        text: String? = nil,
        bend: CGPoint? = nil,
        target: QAKitTarget? = nil,
        time: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.points = points
        self.text = text
        self.bend = bend
        self.target = target
        self.time = time
    }

    /// Where an arrow's middle node stands: on its bend, else halfway.
    public var middle: CGPoint? {
        guard kind == .arrow, let tail = points.first, let head = points.last, points.count >= 2 else { return nil }
        return bend ?? CGPoint(x: (tail.x + head.x) / 2, y: (tail.y + head.y) / 2)
    }

    /// The control point of the arrow's quadratic curve, so that the curve
    /// passes through `bend` at its middle.
    public var control: CGPoint? {
        guard let bend, let tail = points.first, let head = points.last else { return nil }
        return CGPoint(x: 2 * bend.x - (tail.x + head.x) / 2, y: 2 * bend.y - (tail.y + head.y) / 2)
    }

    /// The area the shape covers, before its line's width.
    public var bounds: CGRect {
        guard let first = points.first else { return .null }
        var rect = CGRect(origin: first, size: .zero)
        for point in points.dropFirst() { rect = rect.union(CGRect(origin: point, size: .zero)) }
        return rect
    }

    /// What can be dragged: an arrow's tail, middle and head; a box's or
    /// ellipse's two corners. A pen stroke and a label only move whole.
    public var nodes: [(node: QAKitNode, at: CGPoint)] {
        guard points.count >= 2 else { return [] }
        switch kind {
        case .arrow:
            guard let middle else { return [] }
            return [(.point(0), points[0]), (.bend, middle), (.point(points.count - 1), points[points.count - 1])]
        case .box, .ellipse:
            return [(.point(0), points[0]), (.point(1), points[1])]
        case .pen, .highlight, .text, .pin:
            return []
        }
    }

    /// The shape with one node put elsewhere; it may mean another element now.
    public func setting(_ node: QAKitNode, to point: CGPoint) -> QAKitShape {
        var copy = self
        switch node {
        case .bend:
            copy.bend = point
        case .point(let index):
            guard copy.points.indices.contains(index) else { return self }
            copy.points[index] = point
        }
        copy.target = nil
        return copy
    }

    public func moved(by offset: CGSize) -> QAKitShape {
        var copy = self
        copy.points = points.map { CGPoint(x: $0.x + offset.width, y: $0.y + offset.height) }
        copy.bend = bend.map { CGPoint(x: $0.x + offset.width, y: $0.y + offset.height) }
        copy.target = nil
        return copy
    }
}

/// Where the record was taken: enough to open the same screen in the same look.
public struct QAKitScreenContext: Codable, Equatable, Sendable {
    /// The host's own link to the screen, when it has one.
    public var route: String?
    /// View controllers from the root to the one on top.
    public var controllers: [String]
    public var title: String?
    public var size: CGSize
    public var scale: CGFloat
    public var appearance: String
    public var locale: String
    public var textSize: String
    public var device: String
    public var system: String

    public init(
        route: String? = nil,
        controllers: [String],
        title: String? = nil,
        size: CGSize,
        scale: CGFloat,
        appearance: String,
        locale: String,
        textSize: String,
        device: String,
        system: String
    ) {
        self.route = route
        self.controllers = controllers
        self.title = title
        self.size = size
        self.scale = scale
        self.appearance = appearance
        self.locale = locale
        self.textSize = textSize
        self.device = device
        self.system = system
    }
}

/// The checklist item a record belongs to.
public struct QAKitItemLink: Codable, Equatable, Sendable {
    public var pr: Int?
    public var title: String

    public init(pr: Int? = nil, title: String) {
        self.pr = pr
        self.title = title
    }
}

/// A line of the conversation about a record: the agent's answer comes back
/// into the app here, so the loop closes where the record was made.
public struct QAKitReply: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// "agent" or "tester".
    public var author: String
    public var text: String
    public var at: String
    /// The build that carries the fix, when the reply announces one.
    public var build: Int?

    public init(
        id: UUID = UUID(),
        author: String,
        text: String,
        at: String,
        build: Int? = nil
    ) {
        self.id = id
        self.author = author
        self.text = text
        self.at = at
        self.build = build
    }
}

public struct QAKitRecord: Codable, Equatable, Identifiable, Sendable {
    public var schema = QAKitSchema.version
    /// Short and file-safe: it prefixes the record's files.
    public var id: String
    public var kind: QAKitRecordKind
    public var created: String
    /// The build number the record was taken in.
    public var build: Int
    public var screen: QAKitScreenContext?
    public var shapes: [QAKitShape] = []
    public var note: String = ""
    /// File names beside records.json.
    public var marked: String?
    public var clean: String?
    /// A screenshot's second picture: the area dragged out on it, cut from
    /// `clean`, and where it lies in the screen's points.
    public var area: String?
    public var areaFrame: CGRect?
    /// A screenshot record's pictures, in the order taken; the first is
    /// also at `clean`, `area` and `areaFrame`. Optional, so records filed
    /// before it still decode.
    public var shots: [QAKitShot]?
    public var audio: String?
    public var duration: Double?
    public var transcript: String?
    public var item: QAKitItemLink?
    public var state: QAKitRecordState = .untested
    public var replies: [QAKitReply] = []
    /// Set once every file of the record reached the transport.
    public var sentAt: String?

    public init(
        schema: Int = QAKitSchema.version,
        id: String,
        kind: QAKitRecordKind,
        created: String,
        build: Int,
        screen: QAKitScreenContext? = nil,
        shapes: [QAKitShape] = [],
        note: String = "",
        marked: String? = nil,
        clean: String? = nil,
        area: String? = nil,
        areaFrame: CGRect? = nil,
        shots: [QAKitShot]? = nil,
        audio: String? = nil,
        duration: Double? = nil,
        transcript: String? = nil,
        item: QAKitItemLink? = nil,
        state: QAKitRecordState = .untested,
        replies: [QAKitReply] = [],
        sentAt: String? = nil
    ) {
        self.schema = schema
        self.id = id
        self.kind = kind
        self.created = created
        self.build = build
        self.screen = screen
        self.shapes = shapes
        self.note = note
        self.marked = marked
        self.clean = clean
        self.area = area
        self.areaFrame = areaFrame
        self.shots = shots
        self.audio = audio
        self.duration = duration
        self.transcript = transcript
        self.item = item
        self.state = state
        self.replies = replies
        self.sentAt = sentAt
    }

    public static func newID() -> String {
        "R-" + String(UUID().uuidString.prefix(8))
    }

    public var files: [String] {
        var names = [marked, clean, area, audio].compactMap { $0 }
        for shot in shots ?? [] {
            for name in [shot.clean, shot.area].compactMap({ $0 }) where !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// Every picture of the record, in order: a markup's, else each
    /// screenshot's screen then its area.
    public var pictures: [String] {
        if let marked { return [marked] }
        guard let shots, !shots.isEmpty else { return [clean, area].compactMap { $0 } }
        return shots.flatMap { [$0.clean, $0.area].compactMap { $0 } }
    }
}

/// One screenshot of a record: its whole screen, the area picked on it
/// (cut from the screen, where it lies, its box) and the screen it was.
public struct QAKitShot: Codable, Equatable, Sendable {
    public var clean: String
    public var area: String?
    public var areaFrame: CGRect?
    public var shapes: [QAKitShape] = []
    public var screen: QAKitScreenContext?

    public init(
        clean: String,
        area: String? = nil,
        areaFrame: CGRect? = nil,
        shapes: [QAKitShape] = [],
        screen: QAKitScreenContext? = nil
    ) {
        self.clean = clean
        self.area = area
        self.areaFrame = areaFrame
        self.shapes = shapes
        self.screen = screen
    }
}

/// Picks the element a shape means. Pure geometry, so it is tested without a screen.
public enum QAKitTargeting {
    /// An arrow means what its head touches; a box, ellipse or pen stroke
    /// means what it surrounds; text names nothing by itself.
    public static func target(for shape: QAKitShape, among elements: [QAKitTarget]) -> QAKitTarget? {
        switch shape.kind {
        case .text:
            return nil
        case .arrow, .pin:
            guard let head = shape.points.last else { return nil }
            return smallest(elements.filter { $0.frame.contains(head) })
        case .box, .ellipse, .pen, .highlight:
            let area = shape.bounds
            guard !area.isNull, area.width > 0, area.height > 0 else {
                return shape.points.first.flatMap { point in smallest(elements.filter { $0.frame.contains(point) }) }
            }
            // The element the shape fits best: the largest share of both
            // areas in common. A stroke around a chip picks the chip, not
            // the row behind it.
            let scored = elements.compactMap { element -> (QAKitTarget, CGFloat)? in
                let common = element.frame.intersection(area)
                guard !common.isNull, common.width > 0, common.height > 0 else { return nil }
                let shared = common.width * common.height
                let union = element.frame.width * element.frame.height + area.width * area.height - shared
                return union > 0 ? (element, shared / union) : nil
            }
            if let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= minimumOverlap { return best.0 }
            let center = CGPoint(x: area.midX, y: area.midY)
            return smallest(elements.filter { $0.frame.contains(center) })
        }
    }

    /// Below this share a surrounding shape is taken to mean what lies under its middle.
    public static let minimumOverlap: CGFloat = 0.2

    private static func smallest(_ elements: [QAKitTarget]) -> QAKitTarget? {
        elements.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }
}
#endif
