import AppKit

// While a Space swipe is held halfway with a still finger, macOS does not refresh the screen, even if the windows that
// slide get new frames. An invisible window that does not slide (above, on all Spaces, also over full screen apps) and
// changes with every frame should make it refresh. It changes during a swipe only.
@MainActor
final class Pulse {
    enum Mode: Int { case small, full, off }  // full: the whole screen changes, not only one corner
    static var mode = Mode.small { didSet { NotificationCenter.default.post(name: .pulseMode, object: nil) } }

    private let window: NSWindow
    private let screenFrame: CGRect
    private var odd = false

    init(screenFrame: CGRect) {
        self.screenFrame = screenFrame
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.hasShadow = false
        window.backgroundColor = .clear
        window.animationBehavior = .none
        let view = NSView()
        view.wantsLayer = true
        window.contentView = view
        NotificationCenter.default.addObserver(self, selector: #selector(show), name: .pulseMode, object: nil)
        show()
    }

    @objc private func show() {
        let f = screenFrame
        window.setFrame(Self.mode == .full ? f : CGRect(x: f.minX, y: f.maxY - 2, width: 2, height: 2), display: true)
        if Self.mode == .off { window.orderOut(nil) } else { window.orderFrontRegardless() }
    }

    // One frame. Call it inside a transaction without actions. The color is too weak to change a pixel.
    func beat() {
        odd.toggle()
        window.contentView?.layer?.backgroundColor = CGColor(gray: 0, alpha: odd ? 0.001 : 0.0015)
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        window.close()
    }
}

extension Notification.Name { static let pulseMode = Notification.Name("ShanShuiPulseMode") }
