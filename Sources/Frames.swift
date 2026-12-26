import AppKit
import QuartzCore

// The clock of all screens: one display link moves every landscape in one transaction, so the app wakes up once for each
// frame, not once for each screen. It stops when no landscape can be seen.
// Not CA animations: the window server ignores their frame rate and draws 60 frames a second, whatever the speed (measured
// on macOS 27.2: 2.5 times the GPU power of 20 frames).
@MainActor
final class Frames: NSObject {
    static let shared = Frames()
    private var shown: [Landscape] = []  // running, with a window that can be seen
    private var link: CADisplayLink?  // it also looks for swipes
    private var lastLook = 0.0, lastRest = 0.0  // of a look, and of a moment without one

    // gesture (29) and swipe of the Dock (30) have no name in the SDK. (The question for one type costs nothing, for "any" 60 µs.)
    private static let hands = [29, 30, CGEventType.flagsChanged.rawValue, CGEventType.leftMouseDown.rawValue].compactMap { CGEventType(rawValue: $0) }

    // Called by Landscape.updateDrive.
    func set(_ l: Landscape, shown on: Bool) {
        if on != shown.contains(where: { $0 === l }) {
            if on { shown.append(l) } else { shown.removeAll { $0 === l } }
            link?.invalidate()  // it belongs to one screen, which may be gone
            link = shown.first.flatMap { $0.panes[0].window.screen ?? NSScreen.main }?.displayLink(target: self, selector: #selector(step))
            link?.add(to: .main, forMode: .common)
        }
        guard let link, let speed = shown.map(\.speed).max() else { return }
        let fps = Float(K.fps(ProcessInfo.processInfo.isLowPowerModeEnabled ? speed / 2 : speed))
        // The open maximum: with a fixed rate a 120 Hz screen left out a frame now and then.
        if link.preferredFrameRateRange.preferred != fps { link.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: 120, preferred: fps) }
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        // A swipe starts with the hands of the user: a gesture, a click (Mission Control), or a key with Ctrl or Cmd. Without
        // that, and with all at rest, one look in 5 seconds is enough.
        if now - max(lastLook, lastRest) > K.swipeCheckSeconds {
            if now - lastLook > 5 || shown.contains(where: \.held) || Frames.hands.contains(where: { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < 1 }) {
                shown.forEach { $0.updateDrive() }
            } else {
                lastRest = now
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in shown where !l.held {
            let u = l.currentU(link.targetTimestamp)
            // The windows on other Spaces follow once a second (Landscape.tick), and at once when a swipe shows them.
            for p in l.panes where p.visible { l.move(p, to: u) }
        }
        CATransaction.commit()
    }

    // Finds the landscapes with a window that is not at its place: a Space swipe is going on, or is held halfway. There is no
    // notification for the start of a swipe, so the place is read from the window server (own windows, no permission needed).
    // One question for all screens. `extra` is not in `shown` yet.
    func look(_ extra: Landscape) {
        let now = CACurrentMediaTime()
        if now - lastLook < 0.01 && shown.contains(where: { $0 === extra }) { return }  // the answer is fresh
        lastLook = now
        let all = shown.contains { $0 === extra } ? shown : shown + [extra]
        var ids = all.flatMap(\.panes).map { UnsafeRawPointer(bitPattern: $0.window.windowNumber) }
        guard let list = CFArrayCreate(nil, &ids, ids.count, nil),
              let infos = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]] else { return }
        for i in infos {
            guard i[kCGWindowIsOnscreen as String] as? Bool == true, let b = i[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), let n = i[kCGWindowNumber as String] as? Int,
                  let l = all.first(where: { $0.panes.contains { $0.window.windowNumber == n } }) else { continue }
            if abs(r.minX - l.screenFrame.minX) > 0.5 { l.lastMoving = now }
        }
    }
}
