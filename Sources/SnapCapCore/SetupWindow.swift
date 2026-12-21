import AppKit
import ApplicationServices

/// 첫 실행 권한 셋업 마법사 — 화면 녹화 / 접근성 권한 상태 표시 + 시스템 설정 바로가기
public final class SetupWindowController: NSWindowController {

    private var screenStatus: NSTextField?
    private var axStatus: NSTextField?
    private var screenCheckmark: NSTextField?
    private var axCheckmark: NSTextField?
    private var doneButton: NSButton?
    private var timer: Timer?

    public var onCompleted: (() -> Void)?

    public init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "SnapCap 초기 설정"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildContent(in: win)
        win.delegate = self   // X로 닫아도 권한 폴링 타이머가 정리되게 한다
        win.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildContent(in win: NSWindow) {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 380))
        win.contentView = content

        let intro = NSTextField(wrappingLabelWithString: "SnapCap이 동작하려면 두 가지 권한이 필요합니다.\n각 항목의 버튼으로 권한을 허용해 주세요 — 이 창은 상태를 자동으로 갱신합니다.")
        intro.frame = NSRect(x: 24, y: 320, width: 512, height: 44)
        intro.font = NSFont.systemFont(ofSize: 13)
        content.addSubview(intro)

        // 화면 녹화
        let sTitle = NSTextField(labelWithString: "① 화면 녹화 (스크린 캡처)")
        sTitle.font = NSFont.boldSystemFont(ofSize: 14)
        sTitle.frame = NSRect(x: 24, y: 284, width: 400, height: 22)
        content.addSubview(sTitle)

        let sDesc = NSTextField(wrappingLabelWithString: "전체·영역·창·스크롤 캡처에 필요합니다.")
        sDesc.frame = NSRect(x: 24, y: 248, width: 400, height: 36)
        sDesc.font = NSFont.systemFont(ofSize: 12)
        sDesc.textColor = .secondaryLabelColor
        content.addSubview(sDesc)

        let sCheck = NSTextField(labelWithString: "○")
        sCheck.frame = NSRect(x: 24, y: 226, width: 24, height: 20)
        content.addSubview(sCheck)
        screenCheckmark = sCheck

        let sStatus = NSTextField(labelWithString: "확인 중…")
        sStatus.frame = NSRect(x: 52, y: 226, width: 280, height: 20)
        sStatus.font = NSFont.systemFont(ofSize: 12)
        content.addSubview(sStatus)
        screenStatus = sStatus

        let sBtn = NSButton(title: "권한 설정 열기", target: self, action: #selector(openScreenSettings))
        sBtn.bezelStyle = .rounded
        sBtn.frame = NSRect(x: 390, y: 222, width: 146, height: 28)
        content.addSubview(sBtn)

        // 접근성
        let aTitle = NSTextField(labelWithString: "② 접근성 (보조기능)")
        aTitle.font = NSFont.boldSystemFont(ofSize: 14)
        aTitle.frame = NSRect(x: 24, y: 190, width: 400, height: 22)
        content.addSubview(aTitle)

        let aDesc = NSTextField(wrappingLabelWithString: "스크롤 캡처의 자동 스크롤 입력에만 필요합니다. (다른 기능은 불필요)")
        aDesc.frame = NSRect(x: 24, y: 154, width: 400, height: 36)
        aDesc.font = NSFont.systemFont(ofSize: 12)
        aDesc.textColor = .secondaryLabelColor
        content.addSubview(aDesc)

        let aCheck = NSTextField(labelWithString: "○")
        aCheck.frame = NSRect(x: 24, y: 132, width: 24, height: 20)
        content.addSubview(aCheck)
        axCheckmark = aCheck

        let aStatus = NSTextField(labelWithString: "확인 중…")
        aStatus.frame = NSRect(x: 52, y: 132, width: 280, height: 20)
        aStatus.font = NSFont.systemFont(ofSize: 12)
        content.addSubview(aStatus)
        axStatus = aStatus

        let aBtn = NSButton(title: "권한 설정 열기", target: self, action: #selector(openAccessibilitySettings))
        aBtn.bezelStyle = .rounded
        aBtn.frame = NSRect(x: 390, y: 128, width: 146, height: 28)
        content.addSubview(aBtn)

        // 안내
        let tip = NSTextField(wrappingLabelWithString: "팁: 시스템 설정에서 권한을 켠 뒤에도 이 창이 미허용으로 보이면 ① SnapCap을 완전히 종료하고 다시 실행해 보세요. ② 목록에 SnapCap이 이미 켜져 있으면 꺼었다 다시 켜주세요. ③ 목록에 없으면 + 버튼으로 SnapCap.app을 직접 추가해 켜주세요. (앱을 갱신/재빌드하면 macOS가 다른 앱으로 인식해 권한을 다시 허용해야 할 수 있습니다)")
        tip.frame = NSRect(x: 24, y: 76, width: 512, height: 46)
        tip.font = NSFont.systemFont(ofSize: 11)
        tip.textColor = .tertiaryLabelColor
        content.addSubview(tip)

        // 완료
        let done = NSButton(title: "완료", target: self, action: #selector(doneTapped))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        done.frame = NSRect(x: 448, y: 16, width: 88, height: 32)
        content.addSubview(done)
        doneButton = done

        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    private func refreshStatus() {
        let screen = Permissions.hasScreen
        let ax = Permissions.hasAccessibility
        screenStatus?.stringValue = screen ? "허용됨 ✓" : "미허용 — 캡처 기능이 동작하지 않습니다"
        screenStatus?.textColor = screen ? .systemGreen : .systemOrange
        screenCheckmark?.stringValue = screen ? "✓" : "○"
        screenCheckmark?.textColor = screen ? .systemGreen : .secondaryLabelColor
        axStatus?.stringValue = ax ? "허용됨 ✓" : "미허용 — 스크롤 캡처만 제한됩니다"
        axStatus?.textColor = ax ? .systemGreen : .secondaryLabelColor
        axCheckmark?.stringValue = ax ? "✓" : "○"
        axCheckmark?.textColor = ax ? .systemGreen : .secondaryLabelColor
        doneButton?.title = (screen && ax) ? "완료 ✓" : "나중에"
    }

    @objc private func openScreenSettings() {
        _ = Permissions.requestScreen()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    @objc private func openAccessibilitySettings() {
        _ = Permissions.requestAccessibility()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func doneTapped() {
        timer?.invalidate()
        timer = nil
        window?.close()
        onCompleted?()
    }

    public func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

extension SetupWindowController: NSWindowDelegate {
    /// 완료 버튼뿐 아니라 X 닫기 경로에서도 폴링 타이머를 정리 — 앱 종료까지
    /// 권한 폴링(AXIsProcessTrusted + CGPreflightScreenCaptureAccess)이 도는 것을 막는다.
    public func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
}
