import ApplicationServices
import Carbon

/// Installed on the main run loop only while full search is visible. The Dock
/// handles Command-Tab before an AppKit window receives keyboard events.
final class ExpandedKeyboard {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var captured = Set<Int64>()
    private let collapse: () -> Void

    init(collapse: @escaping () -> Void) { self.collapse = collapse }

    func start() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let keyboard = Unmanaged<ExpandedKeyboard>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let port = keyboard.tap { CGEvent.tapEnable(tap: port, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                let flags = event.flags.intersection([.maskCommand,.maskAlternate,.maskControl,.maskShift])
                if type == .keyDown {
                    if (code == kVK_Tab && flags.contains(.maskCommand)) || (code == kVK_Space && flags == [.maskAlternate]) {
                        keyboard.captured.insert(code)
                        return nil
                    }
                } else if keyboard.captured.remove(code) != nil {
                    if code == kVK_Space { DispatchQueue.main.async { keyboard.collapse() } }
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = port
        let runSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        source = runSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        captured.removeAll()
    }
}
