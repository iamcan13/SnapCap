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

    private let scrollHUD = ScrollHUD()
    private let scrollCapture = ScrollCapture()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        registerHotKeys()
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
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let button = item.button
        button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "SnapCap")
        button?.toolTip = "SnapCap — 스크린캡처"
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(withTitle: "전체 화면 캡처  ⌥⌘3", action: #selector(captureFullScreenAction), keyEquivalent: "")
        menu.addItem(withTitle: "영역 캡처  ⌥⌘4", action: #selector(captureRegionAction), keyEquivalent: "")
        menu.addItem(withTitle: "창 캡처  ⌥⌘5", action: #selector(captureWindowAction), keyEquivalent: "")
        menu.addItem(withTitle: "스크롤 캡처  ⌥⌘6", action: #selector(captureScrollAction), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "마지막 캡처 편집  ⌥⌘E", action: #selector(editLastAction), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "설정… (단축키·기본값)", action: #selector(showSettingsAction), keyEquivalent: ",")
        menu.addItem(withTitle: "권한 초기 설정", action: #selector(showSetupAction), keyEquivalent: "")
        menu.addItem(withTitle: "CLI 도움말 보기", action: #selector(showHelpAction), keyEquivalent: "")
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "SnapCap 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        // 단축키 표시를 설정값으로 갱신
        let s = SettingsManager.shared.settings
        if menu.items.indices.contains(0) { menu.items[0].title = "전체 화면 캡처  \(s.globalHotKeys["full"]?.display ?? "")" }
        if menu.items.indices.contains(1) { menu.items[1].title = "영역 캡처  \(s.globalHotKeys["region"]?.display ?? "")" }
        if menu.items.indices.contains(2) { menu.items[2].title = "창 캡처  \(s.globalHotKeys["window"]?.display ?? "")" }
        if menu.items.indices.contains(3) { menu.items[3].title = "스크롤 캡처  \(s.globalHotKeys["scroll"]?.display ?? "")" }
        if menu.items.indices.contains(5) { menu.items[5].title = "마지막 캡처 편집  \(s.globalHotKeys["editLast"]?.display ?? "")" }

        for m in menu.items { m.target = self }
        item.menu = menu
        statusItem = item
    }

    // MARK: 핫키 — 설정에서 읽어 등록

    private func registerHotKeys() {
        HotKeyManager.shared.unregisterAll()
        let s = SettingsManager.shared.settings
        let defs = SnapCapSettings.default().globalHotKeys
        for (id, title) in [("full", "전체"), ("region", "영역"), ("window", "창"), ("scroll", "스크롤"), ("editLast", "편집")] {
            guard let b = s.globalHotKeys[id] ?? defs[id] else { continue }
            let action: () -> Void
            switch id {
            case "full": action = { [weak self] in self?.captureFullScreenAction() }
            case "region": action = { [weak self] in self?.captureRegionAction() }
            case "window": action = { [weak self] in self?.captureWindowAction() }
            case "scroll": action = { [weak self] in self?.captureScrollAction() }
            default: action = { [weak self] in self?.editLastAction() }
            }
            _ = HotKeyManager.shared.register(keyCode: UInt32(b.keyCode), modifiers: UInt32(b.modifiers), handler: action)
        }
    }

    // MARK: 액션

    @objc func captureFullScreenAction() {
        guard Permissions.requestScreen() else { permissionAlert(); return }
        guard let img = CaptureEngine.captureFullScreen(screenIndex: nil) else {
            alert("전체 화면 캡처 실패")
            return
        }
        let rect = CaptureEngine.unionDisplayBounds
        openEditor(image: img, logicalWidth: rect.width)
    }

    @objc func captureRegionAction() {
        guard Permissions.requestScreen() else { permissionAlert(); return }
        let overlay = RegionOverlay()
        overlay.onFinish = { [weak self] rect in
            guard let self, let rect else { return }
            guard let img = CaptureEngine.captureRegion(rect) else {
                self.alert("영역 캡처 실패")
                return
            }
            self.openEditor(image: img, logicalWidth: rect.width)
        }
        overlay.show()
    }

    @objc func captureWindowAction() {
        guard Permissions.requestScreen() else { permissionAlert(); return }
        CaptureEngine.invalidateContentCache()
        let picker = WindowPickerOverlay()
        picker.onPick = { [weak self] info in
            guard let self, let info else { return }
            DispatchQueue.main.async {
                guard let img = CaptureEngine.captureWindow(info.id) else {
                    self.alert("창 캡처 실패")
                    return
                }
                self.openEditor(image: img, logicalWidth: info.bounds.width)
            }
        }
        picker.show()
    }

    @objc func captureScrollAction() {
        guard Permissions.ensureForScrollCapture() else { return }
        let overlay = RegionOverlay()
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

        에디터 단축키: 도구 전환(V/A/L/R/O/T/S/B/M/P/G/X/N),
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
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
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

// MARK: - 앱 실행

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
