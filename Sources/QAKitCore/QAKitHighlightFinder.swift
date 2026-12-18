#if DEBUG
import UIKit

/// Finds an element by accessibility identifier in a window: UIKit views by
/// their identifier, SwiftUI and other accessibility elements through the
/// accessibility tree. Frames are in the window's coordinates.
@MainActor
public enum QAKitHighlightFinder {
    public static func frame(of identifier: String, in window: UIWindow) -> CGRect? {
        search(window, identifier, window, depth: 0)
    }

    /// Stops a cyclic accessibility tree; real screens nest far less.
    private static let maxDepth = 60

    private static func search(_ object: Any, _ identifier: String, _ window: UIWindow, depth: Int) -> CGRect? {
        guard depth < maxDepth else { return nil }
        if let view = object as? UIView {
            if view.accessibilityIdentifier == identifier, !view.isHidden, view.window != nil {
                return view.convert(view.bounds, to: window)
            }
            for element in view.accessibilityElements ?? [] {
                if let found = search(element, identifier, window, depth: depth + 1) { return found }
            }
            for subview in view.subviews {
                if let found = search(subview, identifier, window, depth: depth + 1) { return found }
            }
            return nil
        }
        guard let element = object as? NSObject else { return nil }
        if (element as? UIAccessibilityIdentification)?.accessibilityIdentifier == identifier {
            let frame = element.accessibilityFrame
            if !frame.isEmpty { return window.convert(frame, from: window.screen.coordinateSpace) }
        }
        for child in element.accessibilityElements ?? [] {
            if let found = search(child, identifier, window, depth: depth + 1) { return found }
        }
        let count = element.accessibilityElementCount()
        if count != NSNotFound, count > 0 {
            for index in 0..<count {
                if let child = element.accessibilityElement(at: index),
                   let found = search(child, identifier, window, depth: depth + 1) { return found }
            }
        }
        return nil
    }
}
#endif
