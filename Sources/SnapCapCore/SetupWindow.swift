import AppKit
import ApplicationServices

/// accent 원형(또는 라운드 사각) 배경 + 흰색 SF 심볼 — 권한 프롬프트 스타일 아이콘.
/// draw()에서 동적 색을 다시 평가하므로 다크/라이트 전환에 자동 대응한다.
final class AccentBadge: NSView {
    private let symbolName: String
    private let pointSize: CGFloat
    private let cornerRadius: CGFloat

    init(symbolName: String, pointSize: CGFloat, size: CGFloat, cornerRadius: CGFloat) {
        self.symbolName = symbolName
        self.pointSize = pointSize
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor.controlAccentColor.cgColor)
        ctx.addPath(NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).cgPath)
        ctx.fillPath()
        if let icon = tintedSymbol(symbolName, pointSize: pointSize, weight: .medium, tint: .white) {
            let s = icon.size
            icon.draw(in: CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2,
                                 width: s.width, height: s.height))
        }
    }
}

/// 라운드 필 카드 (권한 행 배경) — quaternarySystemFill, 라운드 10
final class RoundedFillCard: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternarySystemFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }
}

/// 첫 실행 권한 셋업 마법사 — Apple 권한 프롬프트 스타일:
/// 상단 앱 아이콘+제목, 권한 2행 카드(아이콘 배지 + 제목/상태 + 버튼), 하단 팁과 "나중에" 버튼.
public final class SetupWindowController: NSWindowController {

    private var screenStatus: NSTextField?
    private var axStatus: NSTextField?
    private var doneButton: NSButton?
    private var timer: Timer?

    public var onCompleted: (() -> Void)?

    public init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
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
        let content = FlippedView()
        win.contentView = content

        // 헤더 — 앱 아이콘 64pt + 제목 bold 17 + 부제 13 secondary (중앙 정렬)
        let appIcon = AccentBadge(symbolName: "camera.viewfinder", pointSize: 34, size: 64, cornerRadius: 14)
        let title = NSTextField(labelWithString: "SnapCap 초기 설정")
        title.font = NSFont.boldSystemFont(ofSize: 17)
        title.alignment = .center
        let subtitle = NSTextField(wrappingLabelWithString: "SnapCap이 동작하려면 두 가지 권한이 필요합니다.")
        subtitle.font = NSFont.systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center
        subtitle.preferredMaxLayoutWidth = 440
        let header = NSStackView(views: [appIcon, title, subtitle])
        header.orientation = .vertical
        header.alignment = .centerX
        header.spacing = 8
        header.setCustomSpacing(4, after: title)

        // 권한 2행 — 카드 스타일
        let screenCard = makePermissionCard(symbolName: "camera.viewfinder",
                                            title: "화면 녹화 (스크린 캡처)",
                                            action: #selector(openScreenSettings))
        let axCard = makePermissionCard(symbolName: "hand.raised",
                                        title: "접근성 (보조기능)",
                                        action: #selector(openAccessibilitySettings))
        screenStatus = screenCard.status
        axStatus = axCard.status

        // 하단 팁
        let tip = NSTextField(wrappingLabelWithString: "이 창은 권한 상태를 자동으로 갱신합니다. 허용 후에도 미허용으로 보이면 SnapCap을 종료했다 다시 실행하거나, 목록에서 껐다 다시 켜세요. 목록에 없으면 + 버튼으로 SnapCap.app을 추가하세요. (재빌드 시 재허용 필요)")
        tip.font = NSFont.systemFont(ofSize: 11)
        tip.textColor = .secondaryLabelColor
        tip.preferredMaxLayoutWidth = 512

        // 하단 버튼 — 우측 정렬. 상태에 따라 "완료"(Return 기본 버튼) / "나중에" 전환.
        let done = NSButton(title: "나중에", target: self, action: #selector(doneTapped))
        done.bezelStyle = .rounded
        done.translatesAutoresizingMaskIntoConstraints = false
        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(done)
        NSLayoutConstraint.activate([
            done.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            done.topAnchor.constraint(equalTo: footer.topAnchor),
            done.bottomAnchor.constraint(equalTo: footer.bottomAnchor),
            footer.widthAnchor.constraint(equalToConstant: 512),
        ])
        doneButton = done

        let column = NSStackView(views: [header, screenCard.card, axCard.card, tip, footer])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 12
        column.setCustomSpacing(8, after: screenCard.card)
        column.setCustomSpacing(12, after: axCard.card)
        column.setCustomSpacing(12, after: tip)
        column.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 16, right: 24)
        column.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            column.topAnchor.constraint(equalTo: content.topAnchor),
            content.bottomAnchor.constraint(equalTo: column.bottomAnchor),
        ])

        // 560×420 고정 — 내용이 그보다 높으면 잘리지 않게 창만 키운다
        let fit = column.fittingSize.height
        let screenH = NSScreen.main?.visibleFrame.height ?? 900
        win.setContentSize(NSSize(width: 560, height: min(max(420, fit), screenH - 120)))

        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    /// 권한 카드 한 행 — [accent 배지 36 | 제목 13 semibold + 상태 12 | "시스템 설정 열기" 버튼]
    private func makePermissionCard(symbolName: String, title: String,
                                    action: Selector) -> (card: NSView, status: NSTextField) {
        let card = RoundedFillCard()
        card.translatesAutoresizingMaskIntoConstraints = false

        let badge = AccentBadge(symbolName: symbolName, pointSize: 24, size: 36, cornerRadius: 18)
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let status = NSTextField(labelWithString: "확인 중…")
        status.font = NSFont.systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor

        let textCol = NSStackView(views: [titleLabel, status])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 2
        // 남는 카드 폭을 흡수해 버튼이 카드 우측 끝에 안착하게 한다
        textCol.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let button = NSButton(title: "시스템 설정 열기", target: self, action: action)
        button.bezelStyle = .rounded

        let row = NSStackView(views: [badge, textCol, button])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill          // 남는 폭을 텍스트 열(hugging low)이 흡수 → 버튼 우측 정렬
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            row.topAnchor.constraint(equalTo: card.topAnchor),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            card.widthAnchor.constraint(equalToConstant: 512),
        ])
        return (card, status)
    }

    private func refreshStatus() {
        let screen = Permissions.hasScreen
        let ax = Permissions.hasAccessibility
        screenStatus?.stringValue = screen ? "허용됨 ✓" : "미허용 — 캡처 기능이 동작하지 않습니다"
        screenStatus?.textColor = screen ? .systemGreen : .systemOrange
        axStatus?.stringValue = ax ? "허용됨 ✓" : "미허용 — 스크롤 캡처만 제한됩니다"
        axStatus?.textColor = ax ? .systemGreen : .systemOrange
        // Return 키는 상태에 따라 — 모두 허용되었을 때만 "완료"가 기본 버튼이 된다
        if let done = doneButton {
            let ok = screen && ax
            done.title = ok ? "완료" : "나중에"
            done.keyEquivalent = ok ? "\r" : ""
        }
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
