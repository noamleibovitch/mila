import SwiftUI
import AppKit

/// Attaches each window to the resident controller, which registers only the first.
/// The app delegate owns the controller; this view never does.
@MainActor
struct MenuBarMainWindowBridge: NSViewRepresentable {
    let controller: MenuBarWindowController
    let onMainWindowReady: (@MainActor () -> Void)?

    func makeNSView(context: Context) -> MenuBarWindowAttachmentView {
        let view = MenuBarWindowAttachmentView()
        view.controller = controller
        view.onMainWindowReady = onMainWindowReady
        return view
    }

    func updateNSView(_ nsView: MenuBarWindowAttachmentView, context: Context) {
        nsView.controller = controller
        nsView.onMainWindowReady = onMainWindowReady
        nsView.attachIfPossible()
    }

    static func dismantleNSView(_ nsView: MenuBarWindowAttachmentView, coordinator: ()) {
        nsView.detach()
    }
}

@MainActor
final class MenuBarWindowAttachmentView: NSView {
    weak var controller: MenuBarWindowController?
    var onMainWindowReady: (@MainActor () -> Void)?
    private weak var attachedWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            detach()
        } else {
            attachIfPossible()
        }
    }

    func attachIfPossible() {
        guard let window else { return }
        if let attachedWindow, attachedWindow !== window { detach() }
        attachedWindow = window
        controller?.attach(window: window)
        guard controller?.mainWindow === window, onMainWindowReady != nil else { return }

        // The callback changes SwiftUI selection. Wait until the view update
        // returns, then verify that this attachment still owns the window.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.attachedWindow === window,
                  self.controller?.mainWindow === window else { return }
            self.onMainWindowReady?()
        }
    }

    func detach() {
        guard let attachedWindow else { return }
        controller?.detach(window: attachedWindow)
        self.attachedWindow = nil
    }
}
