import AppKit
import Carbon.HIToolbox

/// 시스템 전역 단축키 등록 (Carbon RegisterEventHotKey)
public final class HotKeyManager {

    public static let shared = HotKeyManager()

    public typealias Handler = () -> Void

    private struct Entry {
        let ref: EventHotKeyRef?
        let handler: Handler
    }

    private var entries: [Int: Entry] = [:]
    private var nextRefID = 1
    private var installed = false

    private init() {}

    /// 단축키를 등록한다. `modifiers`는 Carbon modifier(cmdKey, optionKey 등) 조합.
    public func register(keyCode: UInt32, modifiers: UInt32, handler: @escaping Handler) -> Int {
        // 방어책: keyCode 0 + 무모디파이어 등록은 kVK_ANSI_A 단일키 전역 핫키가 되어
        // 시스템 전역 알파벳 A 입력을 삼키는 오염 사고를 일으킨다 — 거부.
        if keyCode == 0 && modifiers == 0 {
            NSLog("SnapCap: 무효한 핫키 등록 거부 (keyCode=0, modifiers=0)")
            return -1
        }
        installIfNeeded()
        let id = nextRefID
        nextRefID += 1
        var ref: EventHotKeyRef?
        let hk = EventHotKeyID(signature: OSType(0x534E4150) /* 'SNAP' */, id: UInt32(id))
        let status = RegisterEventHotKey(keyCode, modifiers, hk, GetApplicationEventTarget()!, 0, &ref)
        guard status == noErr else {
            NSLog("SnapCap: 핫키 등록 실패 keyCode=\(keyCode) status=\(status)")
            return -1
        }
        entries[id] = Entry(ref: ref, handler: handler)
        return id
    }

    public func unregisterAll() {
        for e in entries.values {
            if let r = e.ref { UnregisterEventHotKey(r) }
        }
        entries.removeAll()
    }

    fileprivate func dispatch(id: UInt32) {
        entries[Int(id)]?.handler()
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget()!, { _, event, _ -> OSStatus in
            guard let event = event else { return noErr }
            var hk = EventHotKeyID()
            let st = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard st == noErr else { return st }
            HotKeyManager.shared.dispatch(id: hk.id)
            return noErr
        }, 1, &eventType, nil, nil)
    }
}

// MARK: - Carbon 상수 편의

public enum HotKeyUtil {
    /// NSEvent.ModifierFlags → Carbon modifier
    public static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    /// 사람이 읽는 단축기호, 예: "⌥⌘3"
    public static func displayString(keyCode: UInt32, modifiers: UInt32) -> String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        s += keyCodeName(keyCode)
        return s
    }

    public static func keyCodeName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_X: return "X"
        default: return "key\(code)"
        }
    }
}
