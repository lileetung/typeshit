import AppKit
import CoreGraphics

private func mouseButtonTapCallback(
    _ proxy: CGEventTapProxy,
    _ type: CGEventType,
    _ event: CGEvent,
    _ userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let trigger = Unmanaged<MouseButtonTrigger>.fromOpaque(userInfo).takeUnretainedValue()
    return trigger.handle(type, event)
}

/// Turns one mouse button, such as the middle or a side button, into a
/// dictation trigger. The button's clicks are taken out of the event stream,
/// so the app under the pointer does not act on them as well, the way a side
/// button goes back a page in a browser. Only an active event tap can take
/// events, and macOS creates one only for an app with Accessibility access.
final class MouseButtonTrigger {
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var buttonNumber: Int64 = -1
    private var isDown = false
    private var onPress: (() -> Void)?
    private var onRelease: (() -> Void)?

    /// `buttonNumber` counts as CGEvent does: 2 is the middle button. Returns
    /// false when macOS refuses the event tap, as it does until typeshit has
    /// Accessibility access.
    func register(
        buttonNumber: Int64,
        onPress: @escaping () -> Void,
        onRelease: @escaping () -> Void
    ) -> Bool {
        unregister()
        // Only these events wait on the tap; left and right clicks never do.
        let mask = [CGEventType.otherMouseDown, .otherMouseUp, .otherMouseDragged]
            .reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: mouseButtonTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        self.tap = tap
        self.buttonNumber = buttonNumber
        self.onPress = onPress
        self.onRelease = onRelease
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a tap off when it answers too slowly. Turn it back
            // on, and end a hold whose button came up while it was off.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if isDown, NSEvent.pressedMouseButtons & (1 << Int(buttonNumber)) == 0 {
                isDown = false
                onRelease?()
            }
            return Unmanaged.passUnretained(event)
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            guard event.getIntegerValueField(.mouseEventButtonNumber) == buttonNumber else {
                return Unmanaged.passUnretained(event)
            }
            switch type {
            case .otherMouseDown:
                if !isDown {
                    isDown = true
                    onPress?()
                }
                return nil
            case .otherMouseUp:
                if isDown {
                    isDown = false
                    onRelease?()
                }
                return nil
            default:
                // Moving the mouse with the button held still moves the
                // pointer, so apps see a plain move without the button.
                event.type = .mouseMoved
                return Unmanaged.passUnretained(event)
            }
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    func unregister() {
        // End a hold that is cut short, so the next one can start.
        if isDown { onRelease?() }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        runLoopSource = nil
        buttonNumber = -1
        isDown = false
        onPress = nil
        onRelease = nil
    }

    deinit { unregister() }
}
