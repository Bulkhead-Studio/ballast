// PairingPanel — Show the same permission steps as the menu on first launch.
// INVARIANT: Closing this window never cancels an invitation or an existing link.
// WHY: A menu-bar-only app can be hard to find during installation.
import SwiftUI

@MainActor
enum PairingPanel {
    static func make(_ model: RippleModel) -> NSPanel {
        let panel = NSPanel(contentRect: .zero,
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let content = NSHostingView(rootView: RippleView(model: model, firstLaunch: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak panel] size in
                guard let panel, panel.contentView?.frame.size != size else { return }
                panel.setContentSize(size)
            })
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.title = "Ballast"
        panel.setContentSize(content.fittingSize)
        panel.contentView = content
        panel.center()
        return panel
    }
}
