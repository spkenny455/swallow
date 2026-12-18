import AppKit
import Carbon
import IOKit.hidsystem

enum RailKey {
    case slot(Int), selectLeft(Int), split(Int), alongside, move(Int), confirm, cancel, back, canvas, guide, tab
}

/// Consume only the key pairs the rail handles. All other shortcuts pass through.
final class RailShortcuts {
    static var doubleTapInterval: TimeInterval {
        let configured = NSEvent.doubleClickInterval
        return configured > 0 ? configured : 0.4
    }
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var firstDigit: (number: Int, modifiers: CGEventFlags)?
    private var commandPress: (code: Int, time: UInt64)?
    private var lastLeftTap: UInt64?
    private var prefixUntil: UInt64 = 0
    private let onTap: (Int) -> Void

    private let route: (RailKey,Bool) -> Bool
    var onNewInput: () -> Void = {}
    private let outsideClick: () -> Void
    private var consumed = Set<Int>()
    private static let digits = [kVK_ANSI_0,kVK_ANSI_1,kVK_ANSI_2,kVK_ANSI_3,kVK_ANSI_4,kVK_ANSI_5,kVK_ANSI_6,kVK_ANSI_7,kVK_ANSI_8,kVK_ANSI_9]
    private static let keypad = [kVK_ANSI_Keypad0,kVK_ANSI_Keypad1,kVK_ANSI_Keypad2,kVK_ANSI_Keypad3,kVK_ANSI_Keypad4,kVK_ANSI_Keypad5,kVK_ANSI_Keypad6,kVK_ANSI_Keypad7,kVK_ANSI_Keypad8,kVK_ANSI_Keypad9]

    init(onTap:@escaping (Int) -> Void, route:@escaping (RailKey,Bool) -> Bool, outsideClick:@escaping () -> Void) {
        self.onTap = onTap
        self.route = route
        self.outsideClick = outsideClick
    }

    var listening: Bool {
        guard let port else { return false }
        return CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port)
    }

    func start() {
        guard AXIsProcessTrusted() else {
            if port != nil { stop() }
            return
        }
        if listening { return }
        if port != nil { stop() }
        let types: [CGEventType] = [.flagsChanged,.keyDown,.keyUp,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,
            eventsOfInterest:mask,callback:{ _,type,event,context in
                if let context {
                    let shortcut = Unmanaged<RailShortcuts>.fromOpaque(context).takeUnretainedValue()
                    if shortcut.handle(type,event) { return nil }
                }
                return Unmanaged.passUnretained(event)
            },userInfo:Unmanaged.passUnretained(self).toOpaque()) else { return }
        port = tap
        source = CFMachPortCreateRunLoopSource(nil,tap,0)
        CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes)
        CGEvent.tapEnable(tap:tap,enable:true)
    }

    func handle(_ type:CGEventType,_ event:CGEvent) -> Bool {
        // Inertial scroll events belong to an earlier gesture. Let them pass
        // through without cancelling a Command tap or its pending shortcut.
        if type == .scrollWheel && event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 {
            return false
        }
        // A key already down when Command was pressed can come up during
        // the tap. Only a new key-down makes this an app shortcut.
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyUp { return consumed.remove(code) != nil }
        // Shift is part of ? on most layouts. Only preserve the prefix through Shift.
        let armed = prefixUntil != 0 && prefixUntil > DispatchTime.now().uptimeNanoseconds
        if type != .flagsChanged || (code != kVK_Shift && code != kVK_RightShift) { prefixUntil = 0 }
        let press = commandPress
        commandPress = nil
        let previousTap = lastLeftTap
        lastLeftTap = nil
        let click = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
        if click || type == .keyDown { onNewInput() }
        if click { outsideClick() }
        if type == .keyDown {
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if repeated {
                guard consumed.contains(code) else { return false }
                if code == kVK_UpArrow || code == kVK_DownArrow { _ = route(.move(code == kVK_UpArrow ? -1 : 1),false) }
                return true
            }
            consumed.remove(code)
            let flags = event.flags
            let mods = flags.intersection([.maskCommand,.maskShift,.maskAlternate,.maskControl])
            let rightOnly = mods == .maskCommand && flags.rawValue & UInt64(NX_DEVICERCMDKEYMASK) != 0 && flags.rawValue & UInt64(NX_DEVICELCMDKEYMASK) == 0
            let first = firstDigit
            firstDigit = nil
            let key: RailKey
            if armed, mods.isEmpty || mods == .maskShift,
               NSEvent(cgEvent:event)?.characters == "?" || (code == kVK_ANSI_Slash && mods == .maskShift) {
                guard route(.guide,false) else { return false }
            } else if let digit = Self.digits.firstIndex(of:code) ?? Self.keypad.firstIndex(of:code) {
                guard !flags.contains(.maskSecondaryFn) else { return false }
                guard mods.isEmpty || rightOnly || mods == .maskShift else { return false }
                if let first, first.modifiers == mods, first.number != digit,
                   route(.split(digit),rightOnly) {
                    consumed.insert(code)
                    return true
                }
                key = mods == .maskShift ? .selectLeft(digit) : .slot(digit)
                guard route(key,rightOnly) else { return false }
                if !mods.isEmpty { firstDigit = (digit,mods) }
            } else if code == kVK_Escape && mods == .maskShift {
                guard first != nil, route(.cancel,false) else { return false }
            } else {
                guard mods.isEmpty else { return false }
                switch code {
                case kVK_Tab where !flags.contains(.maskSecondaryFn): key = .tab
                case kVK_ANSI_C where armed: key = .canvas
                case kVK_UpArrow: key = .move(-1)
                case kVK_DownArrow: key = .move(1)
                case kVK_Return,kVK_ANSI_KeypadEnter: key = .confirm
                case kVK_Escape: key = .cancel
                default: return false
                }
                guard route(key,false) else { return false }
            }
            consumed.insert(code)
            return true
        }
        let pendingShift = firstDigit?.modifiers == .maskShift
        firstDigit = nil
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            consumed.removeAll()
            if let port { CGEvent.tapEnable(tap:port,enable:true) }
            return false
        }
        guard type == .flagsChanged else { return false }
        let flags = event.flags
        let modifiers = flags.intersection([.maskCommand,.maskAlternate,.maskShift,.maskControl,.maskSecondaryFn])
        if pendingShift, (code == kVK_Shift || code == kVK_RightShift), modifiers.isEmpty {
            _ = route(.alongside,false)
            return false
        }
        guard code == kVK_Command || code == kVK_RightCommand else { return false }
        let time = event.timestamp == 0 ? DispatchTime.now().uptimeNanoseconds : event.timestamp
        let opposite = code == kVK_Command ? NX_DEVICERCMDKEYMASK : NX_DEVICELCMDKEYMASK
        if modifiers == .maskCommand && flags.rawValue & UInt64(opposite) == 0 {
            commandPress = (code,time)
            if code == kVK_Command { lastLeftTap = previousTap }
        } else if modifiers.isEmpty, let press, press.code == code,
                  time >= press.time, time - press.time <= 400_000_000 {
            if code == kVK_Command {
                if let previousTap, time >= previousTap,
                   Double(time - previousTap) <= Self.doubleTapInterval * 1_000_000_000,
                   route(.back,true) { return false }
                lastLeftTap = time
                prefixUntil = DispatchTime.now().uptimeNanoseconds + UInt64((Self.doubleTapInterval + 0.45)*1_000_000_000)
            }
            onTap(code)
        }
        return false
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
        firstDigit = nil
        consumed.removeAll()
        commandPress = nil
        lastLeftTap = nil
        prefixUntil = 0
    }
}
