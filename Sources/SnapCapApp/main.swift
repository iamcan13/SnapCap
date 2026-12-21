import AppKit
import Carbon.HIToolbox
import SnapCapCore

// MARK: - AppDelegate (메뉴바 앱)

final class AppDelegate: NSObject, NSApplicationDelegate {

    var statusItem: NSStatusItem?
    var lastCapture: (image: CGImage, pixelScale: CGFloat)?
    var editors: [EditorWindowController] = []
    var settingsWindow: SettingsWindowController?
    var setupWindow: SetupWindowController?
    /// 진행 중 오버레이 참조 — 중복 트리거 방지용 (수명 자체는 오버레이의 live 레지스트리가 관리)
    var regionOverlay: RegionOverlay?
    var windowPicker: WindowPickerOverlay?

    private let scrollHUD = ScrollHUD()
    private let scrollCapture = ScrollCapture()

    /// 캡처 메뉴 항목 정의 (hotKey id → 메뉴 제목)
    private let captureDefs: [(String, String)] = [
        ("full", "전체 화면 캡처"),
        ("region", "영역 캡처"),
        ("window", "창 캡처"),
        ("scroll", "스크롤 캡처"),
        ("editLast", "마지막 캡처 편집"),
    ]
    private var captureMenuItems: [String: NSMenuItem] = [:]
    /// 핫키 등록에 실패한 기능 id — 메뉴 타이틀에 '(실패)' 접미로 노출
    private var hotKeyFailures: Set<String> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        registerHotKeys()
        setupStatusItem()
        // 권한이 없으면 초기 셋업 마법사
        if !Permissions.hasScreen {
            showSetupAction()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotKeyManager.shared.unregisterAll()
    }

    // MARK: 메뉴바

    private func setupStatusItem() {
        // 설정 변경 때마다 재구성 — 이전 아이템을 제거하지 않으면 메뉴바 카메라 아이콘이 누적된다
        if let old = statusItem {
            NSStatusBar.system.removeStatusItem(old)
            statusItem = nil
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let button = item.button
        button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "SnapCap")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        button?.toolTip = "SnapCap — 스크린캡처"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        // 캡처 항목은 데이터 주도 — 타이틀·단축키 표기는 menuWillOpen에서 설정값과 항상 동기화
        for (id, title) in captureDefs {
            let action: Selector
            switch id {
            case "full": action = #selector(captureFullScreenAction)
            case "region": action = #selector(captureRegionAction)
            case "window": action = #selector(captureWindowAction)
            case "scroll": action = #selector(captureScrollAction)
            default: action = #selector(editLastAction)
            }
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
            mi.target = self
            captureMenuItems[id] = mi
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "설정… (단축키·기본값)", action: #selector(showSettingsAction), keyEquivalent: ",")
        menu.addItem(withTitle: "권한 초기 설정", action: #selector(showSetupAction), keyEquivalent: "")
        menu.addItem(withTitle: "CLI 도움말 보기", action: #selector(showHelpAction), keyEquivalent: "")
        for m in menu.items where m.target == nil { m.target = self }
        menu.addItem(.separator())
        // 종료는 target을 비워 응답자 체인(NSApp.terminate:)으로 보낸다
        let quit = NSMenuItem(title: "SnapCap 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
        refreshMenuTitles()
    }

    /// 메뉴 타이틀을 설정 단축키와 동기화 + 등록 실패 표기 + '마지막 캡처 편집' 활성화 판정
    private func refreshMenuTitles() {
        let s = SettingsManager.shared.settings
        for (id, title) in captureDefs {
            guard let mi = captureMenuItems[id] else { continue }
            let display = s.globalHotKeys[id]?.display ?? ""
            var t = "\(title)  \(display)"
            if hotKeyFailures.contains(id) { t += " (실패)" }
            mi.title = t
            if id == "editLast" {
                mi.isEnabled = lastCapture != nil   // 없을 때 클릭해도 alert만 뜨게 두지 않는다
            }
        }
    }

    // MARK: 핫키 — 설정에서 읽어 등록

    private func registerHotKeys() {
        HotKeyManager.shared.unregisterAll()
        hotKeyFailures.removeAll()
        let s = SettingsManager.shared.settings
        let defs = SnapCapSettings.default().globalHotKeys
        for (id, _) in [("full", "전체"), ("region", "영역"), ("window", "창"), ("scroll", "스크롤"), ("editLast", "편집")] {
            // isActive 검사 필수: 해제 상태(keyCode 0)는 keyCode 0 = 'A' 단일키 핫키로 등록되어
            // 시스템 전역 알파벳 A 입력을 삼켜버린다
            guard let b = s.globalHotKeys[id] ?? defs[id], b.isActive else { continue }
            let action: () -> Void
            switch id {
            case "full": action = { [weak self] in self?.captureFullScreenAction() }
            case "region": action = { [weak self] in self?.captureRegionAction() }
            case "window": action = { [weak self] in self?.captureWindowAction() }
            case "scroll": action = { [weak self] in self?.captureScrollAction() }
            default: action = { [weak self] in self?.editLastAction() }
            }
            // 등록 실패(예: -9878 중복, 시스템 충돌)를 조용히 무시하지 않게 실패 기록 → 메뉴에 표기
            if HotKeyManager.shared.register(keyCode: UInt32(b.keyCode), modifiers: UInt32(b.modifiers), handler: action) < 0 {
                hotKeyFailures.insert(id)
            }
        }
        refreshMenuTitles()
    }

    // MARK: 액션

    @objc func captureFullScreenAction() {
        guard Permissions.requestScreen() else { permissionAlert(); return }
        // 동기 래퍼는 메인 스레드를 세마포어로 블록하므로 GUI에선 async 캡처 사용
        Task { @MainActor in
            do {
                let img = try await CaptureEngine.captureFullScreenAsync(screenIndex: nil)
                let rect = CaptureEngine.unionDisplayBounds
                self.openEditor(image: img, logicalWidth: rect.width)
            } catch {
                self.alert("전체 화면 캡처 실패: \(error.localizedDescription)")
            }
        }
    }

    @objc func captureRegionAction() {
        guard Permissions.requestScreen() else { permissionAlert(); return }
        guard regionOverlay?.isShowing != true else { return }   // 오버레이 중복 트리거 방지
        let overlay = RegionOverlay()
        regionOverlay = overlay
        overlay.onFinish = { [weak self] rect in
            guard let self, let rect else { return }
            Task { @MainActor in
                do {
                    let img = try await CaptureEngine.captureRegionAsync(rect)
                    self.openEditor(image: img, logicalWidth: rect.width)
                } catch {
                    self.alert("영역 캡처 실패: \(error.localizedDescription)")
                }
            }
        }
        overlay.show()
    }

    @objc func captureWindowAction() {
        guard Permissions.requestScreen() else { permissionAlert(); return }
        guard windowPicker?.isShowing != true else { return }    // 오버레이 중복 트리거 방지
        CaptureEngine.invalidateContentCache()
        let picker = WindowPickerOverlay()
        windowPicker = picker
        picker.onPick = { [weak self] info in
            guard let self, let info else { return }
            Task { @MainActor in
                do {
                    let img = try await CaptureEngine.captureWindowAsync(info.id)
                    self.openEditor(image: img, logicalWidth: info.bounds.width)
                } catch {
                    self.alert("창 캡처 실패: \(error.localizedDescription)")
                }
            }
        }
        picker.show()
    }

    @objc func captureScrollAction() {
        guard Permissions.ensureForScrollCapture() else { return }
        guard regionOverlay?.isShowing != true else { return }   // 오버레이 중복 트리거 방지
        let overlay = RegionOverlay()
        regionOverlay = overlay
        overlay.onFinish = { [weak self] rect in
            guard let self, let rect else { return }
            self.scrollCapture.requestCancel()
            scrollHUD.show(near: rect)
            scrollHUD.onRequestCancel = { [weak self] in self?.scrollCapture.requestCancel() }
            scrollCapture.run(ScrollCapture.Options(
                rect: rect,
                onFinish: { [weak self] result in
                    guard let self else { return }
                    scrollHUD.close()
                    switch result {
                    case .success(let img):
                        self.openEditor(image: img, logicalWidth: rect.width)
                    case .failure(let e):
                        self.alert("스크롤 캡처 실패: \(e.localizedDescription)")
                    }
                },
                onProgress: { step, height in
                    self.scrollHUD.update(progress: step, height: height)
                }
            ))
        }
        overlay.show()
    }

    @objc func editLastAction() {
        guard let last = lastCapture else {
            alert("편집할 마지막 캡처가 없습니다.")
            return
        }
        let controller = EditorWindowController(image: last.image, pixelScale: last.pixelScale)
        controller.showWindow(nil)
        bringToFront(controller)
    }

    @objc func showSettingsAction() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController()
            settingsWindow?.onSettingsChanged = { [weak self] in
                self?.registerHotKeys()
                self?.setupStatusItem()   // 메뉴 단축키 표시 갱신
                self?.editors.forEach { $0.syncSettings() }   // 열린 편집기에도 반영
            }
        }
        settingsWindow?.present()
    }

    @objc func showSetupAction() {
        if setupWindow == nil {
            setupWindow = SetupWindowController()
        }
        setupWindow?.present()
    }

    @objc func showHelpAction() {
        let a = NSAlert()
        a.messageText = "SnapCap CLI"
        a.informativeText = """
        터미널에서 사용할 수 있는 CLI도 함께 제공됩니다:

        snapcap-cli full                       전체 화면
        snapcap-cli region --pick              영역 드래그 캡처
        snapcap-cli window --pick              창 캡처
        snapcap-cli scroll --pick              스크롤 캡처
        snapcap-cli windows                    창 목록
        snapcap-cli editor <파일>              이미지 편집

        에디터 단축키: 도구 전환(V/A/L/R/O/T/S/B/M/G/X/N),
        ⌘Z 되돌리기, ⌘C 복사, Esc/⌘W 닫기(자동 클립보드 복사)

        설정 파일: ~/Library/Application Support/SnapCap/settings.json
        """
        a.runModal()
    }

    // MARK: 편집기

    private func openEditor(image: CGImage, logicalWidth: CGFloat) {
        let ps = CaptureEngine.estimatePixelScale(image: image, logicalWidth: logicalWidth)
        lastCapture = (image, ps)
        let controller = EditorWindowController(image: image, pixelScale: ps)
        controller.showWindow(nil)
        bringToFront(controller)
    }

    private func bringToFront(_ controller: EditorWindowController) {
        editors.append(controller)
        // 닫힌 편집기 컨트롤러(전체 해상도 이미지 보유)가 앱 종료까지 누적되지 않게 정리
        controller.onClose = { [weak self, weak controller] in
            self?.editors.removeAll { $0 === controller }
        }
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
        verifyKeyWindow(controller, attempt: 0)
    }

    /// accessory 앱의 cooperative activation이 거부되면 key window가 없어 에디터가 뒤에 가려지고
    /// 키 입력이 앞 앱으로 간다 — 0.2s 간격 ×3 재시도하고, 최종 실패 시에도 창은 앞에 보이게 한다.
    private func verifyKeyWindow(_ controller: EditorWindowController, attempt: Int) {
        guard let win = controller.window, win.isVisible else { return }
        if NSApp.keyWindow === win { return }
        if attempt >= 3 {
            win.orderFrontRegardless()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self, weak controller] in
            guard let self, let controller else { return }
            guard let w = controller.window, w.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            self.verifyKeyWindow(controller, attempt: attempt + 1)
        }
    }

    private func alert(_ message: String) {
        DispatchQueue.main.async {
            let a = NSAlert()
            a.messageText = message
            a.alertStyle = .warning
            a.runModal()
        }
    }

    private func permissionAlert() {
        DispatchQueue.main.async {
            let a = NSAlert()
            a.messageText = "화면 녹화 권한이 필요합니다"
            a.informativeText = "시스템 설정 > 개인정보 보호 및 보안 > 화면 녹화에서 SnapCap을 허용한 뒤 다시 시도하세요."
            a.runModal()
        }
    }
}

// MARK: - 메뉴 열림 동기화

extension AppDelegate: NSMenuDelegate {
    /// 메뉴를 열 때마다 단축키 표기·편집 항목 활성화를 설정값과 동기화 (autoenablesItems=false)
    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuTitles()
    }
}

// MARK: - 앱 실행

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
