import SwiftUI
import AppKit

extension View {
    /// Runs `action` on a right-click or Control-click. SwiftUI only offers
    /// `contextMenu` for these, which cannot open a popover.
    func onRightClick(perform action: @escaping () -> Void) -> some View {
        overlay(RightClickCatcher(action: action))
    }
}

private struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView() }

    func updateNSView(_ nsView: CatcherView, context: Context) { nsView.action = action }

    /// Takes the click in an event monitor, not in `rightMouseDown`: SwiftUI also
    /// hands right-clicks to the tap gesture of the card around the button, which
    /// would open the session.
    final class CatcherView: NSView {
        var action: () -> Void = {}
        private var monitor: Any?
        private var isLocating = false

        /// Every event falls through to the button underneath.
        override func hitTest(_ point: NSPoint) -> NSView? {
            isLocating ? super.hitTest(point) : nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self, self.isRightClick(event), self.isFrontmost(at: event) else { return event }
                self.action()
                return nil
            }
        }

        deinit { removeMonitor() }

        private func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func isRightClick(_ event: NSEvent) -> Bool {
            event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        }

        /// A hit test of the whole window, so a button scrolled out of view or
        /// covered by an overlay does not react.
        private func isFrontmost(at event: NSEvent) -> Bool {
            guard let window, event.window === window, let content = window.contentView else { return false }
            isLocating = true
            defer { isLocating = false }
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            return content.hitTest(point) === self
        }
    }
}
