import AppKit
import ApplicationServices

/// 화면 녹화 / 접근성 권한 확인 및 요청
public enum Permissions {

    /// 화면 녹화(스크린 캡처) 권한 보유 여부
    public static var hasScreen: Bool { CGPreflightScreenCaptureAccess() }

    /// 화면 녹화 권한을 요청한다(시스템 프롬프트 표시). 이미 있으면 즉시 true.
    @discardableResult
    public static func requestScreen() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        _ = CGRequestScreenCaptureAccess()
        return CGPreflightScreenCaptureAccess()
    }

    /// 접근성(보조기능) 권한 보유 여부 — 스크롤 캡처의 입력 이벤트 전송에 필요
    public static var hasAccessibility: Bool { AXIsProcessTrusted() }

    /// 접근성 권한을 요청한다. `prompt`가 true면 시스템 설정으로 안내 프롬프트를 띄운다.
    @discardableResult
    public static func requestAccessibility(prompt: Bool = true) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    /// 스크롤 캡처 등에 필요한 권한을 모두 확인하고, 부족하면 안내 다이얼로그를 띄운다.
    /// - Returns: 준비되었는지 여부
    @discardableResult
    public static func ensureForScrollCapture() -> Bool {
        let ok = requestScreen()
        if !ok { alert(message: "화면 녹화 권한이 필요합니다",
                       info: "시스템 설정 > 개인정보 보호 및 보안 > 화면 녹화에서 이 앱을 허용한 뒤 다시 시도하세요.") }
        let ax = requestAccessibility()
        if ok && !ax {
            alert(message: "접근성(보조기능) 권한이 필요합니다",
                  info: "스크롤 캡처는 자동으로 스크롤 이벤트를 보내기 위해 접근성 권한이 필요합니다.\n시스템 설정 > 개인정보 보호 및 보안 > 송출 및 접근성에서 이 앱을 허용하세요.")
        }
        return ok && ax
    }

    static func alert(message: String, info: String) {
        DispatchQueue.main.async {
            let a = NSAlert()
            a.messageText = message
            a.informativeText = info
            a.alertStyle = .warning
            a.runModal()
        }
    }
}
