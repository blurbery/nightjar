import SwiftUI

/// Keeps a closed iPhone Duo upright, where its dock and menu are made to fit. Open, and on anything else, the app turns freely.
final class OrientationLock: NSObject, UIApplicationDelegate {
    static func allowed(whenClosed isClosed: Bool, on idiom: UIUserInterfaceIdiom) -> UIInterfaceOrientationMask {
        isClosed ? .portrait : idiom == .pad ? .all : .allButUpsideDown
    }

    fileprivate(set) static var isClosed = false

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.allowed(whenClosed: Self.isClosed, on: UIDevice.current.userInterfaceIdiom)
    }
}

/// Hears when the Duo is folded. A device without a hinge never says.
struct HingeReader: UIViewRepresentable {
    func makeUIView(context: Context) -> Reader { Reader() }
    func updateUIView(_ view: Reader, context: Context) {}

    final class Reader: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            addInteraction(UIHingeInteraction { [weak self] _, update in
                let isClosed = update.hinge?.status == .closed
                guard isClosed != OrientationLock.isClosed else { return }
                OrientationLock.isClosed = isClosed
                self?.apply()
            })
        }
        required init?(coder: NSCoder) { nil }

        /// It can hear before it is on screen.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        /// Whatever is in front decides which way up the screen is, such as a sheet or the camera.
        private func apply() {
            var controller = window?.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
    }
}
