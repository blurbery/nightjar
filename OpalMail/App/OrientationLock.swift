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
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.addInteraction(UIHingeInteraction { [weak view] _, update in
            let isClosed = update.hinge?.status == .closed
            guard isClosed != OrientationLock.isClosed else { return }
            OrientationLock.isClosed = isClosed
            view?.window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        })
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
