import SwiftUI
import UIKit

/// Fades the dock's buttons out where iOS would drop them in a single frame: when a glass button changes to one without glass,
/// and when the top and the bottom of the dock empty together. A picture of them takes their place as they go, and fades.
@MainActor enum DockFade {
    static let duration = 0.22

    /// Call this just before the buttons go. Any with these titles are staying.
    static func leave(keeping titles: Set<String> = []) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        fade(shapes(of: frames(in: window, keeping: titles)), in: window)
    }

    static func frames(in window: UIWindow, keeping titles: Set<String> = []) -> [CGRect] {
        pages(under: window.rootViewController).flatMap { page in
            (page.toolbarItems ?? []) + page.navigationItem.trailingItemGroups.flatMap(\.barButtonItems)
        }
        .filter { $0.title?.isEmpty == false && !titles.contains($0.title ?? "") }
        .compactMap { $0.frame(in: window) }
        .filter { !$0.isEmpty }
    }

    /// The glass around the buttons, which reaches a little past each. Buttons that share a shape are close enough to touch.
    static func shapes(of frames: [CGRect]) -> [CGRect] {
        frames.map { $0.insetBy(dx: -8, dy: -8) }.sorted { $0.minY < $1.minY }.reduce(into: []) { shapes, next in
            if let last = shapes.last, last.intersects(next) { shapes[shapes.count - 1] = last.union(next) } else { shapes.append(next) }
        }
    }

    private static func fade(_ shapes: [CGRect], in window: UIWindow) {
        for shape in shapes {
            guard let picture = window.resizableSnapshotView(from: shape, afterScreenUpdates: false, withCapInsets: .zero) else { continue }
            picture.frame = shape
            picture.layer.cornerRadius = min(shape.width, shape.height) / 2
            picture.clipsToBounds = true
            picture.isUserInteractionEnabled = false
            picture.accessibilityElementsHidden = true
            window.addSubview(picture)
            UIView.animate(withDuration: duration, delay: 0, options: .curveEaseOut) { picture.alpha = 0 } completion: { _ in picture.removeFromSuperview() }
        }
    }

    private static func pages(under page: UIViewController?) -> [UIViewController] {
        guard let page else { return [] }
        if let bars = page as? UINavigationController { return [bars.topViewController].compactMap { $0 } }
        return page.children.flatMap(pages)
    }
}
