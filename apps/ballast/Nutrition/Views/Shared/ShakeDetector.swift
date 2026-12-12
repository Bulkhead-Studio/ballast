// ShakeDetector — Zero-overlay SwiftUI shake-to-undo responder.
// INVARIANT: Never create a competing UIWindow; keep responder view non-hit-testing (isUserInteractionEnabled = false).
// WHY: Legacy SceneDelegate's second UIWindow swallowed all touches; a passive responder detects shake with zero UI interference.

import SwiftUI
import UIKit

private final class ShakeResponderController: UIViewController {
    var onShake: (() -> Void)?

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake {
            onShake?()
        }
    }
}

private struct ShakeDetectorRepresentable: UIViewControllerRepresentable {
    let onShake: () -> Void

    func makeUIViewController(context: Context) -> ShakeResponderController {
        let controller = ShakeResponderController()
        controller.onShake = onShake
        return controller
    }

    func updateUIViewController(_ uiViewController: ShakeResponderController, context: Context) {
        uiViewController.onShake = onShake
    }
}

extension View {
    func onShake(perform action: @escaping () -> Void) -> some View {
        background(
            ShakeDetectorRepresentable(onShake: action)
                .allowsHitTesting(false)
                .frame(width: 0, height: 0)
        )
    }
}
