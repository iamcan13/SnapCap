import AppKit

/// 캡처 이미지 + 주석을 표시하고 편집하는 캔버스 뷰.
/// 좌표: 모델은 논리 단위(이미지 픽셀 ÷ pixelScale), 원점 좌상단. 뷰는 fit 스케일로 중앙 배치.
/// 키: 도구 전환(설정 가능), ⌘Z/⇧⌘Z, Delete, ⌘C, Esc/⌘W (닫기 → 자동 복사)
public final class EditorCanvas: NSView {

    public let baseImage: CGImage
    public let pixelScale: CGFloat

    public var logicalSize: NSSize {
        NSSize(width: CGFloat(baseImage.width) / pixelScale,
               height: CGFloat(baseImage.height) / pixelScale)
    }

    /// 세션 전역 — 다음 편집기가 마지막 상태를 재사용 (동선 최소화)
    public static var lastTool: EditorTool?
    public static var lastColorIndex: Int?
    public static var lastStrokeWidth: CGFloat?
    public static var lastBlurRadius: Int?
    public static var lastPixelateCell: Int?
    public static var lastFontSize: CGFloat?

    // 편집 상태
    public var state = EditorState() {
        didSet { needsDisplay = true; onStateChange?() }
    }
    public var tool: EditorTool = .arrow {
        didSet {
            syncCursor()
            if oldValue != .select && tool != .select { selection = nil }
            Self.lastTool = tool
            onToolChange?(tool)
        }
    }
    public var color: NSColor = .systemRed
    public var colorIndex: Int = 0
    public var strokeWidth: CGFloat = 3
    /// 가우시안 블러 반경 (px 단위 기본값 × pixelScale로 적용)
    public var blurRadius: Int = 14
    /// 모자이크 셀 크기
    public var pixelateCell: Int = 14
    /// 현재 도구에 해당하는 블러 파라미터
    public var intensity: Int {
        get { tool == .blurPixel ? pixelateCell : blurRadius }
        set { if tool == .blurPixel { pixelateCell = newValue } else { blurRadius = newValue } }
    }
    public var fontSize: CGFloat = 18

    public var onStateChange: (() -> Void)?
    public var onToolChange: ((EditorTool) -> Void)?
    /// Esc/⌘W — 기본 동작(클립보드 복사 + 닫기)을 윈도우 쪽에서 실행
    public var onCloseRequested: (() -> Void)?
    public var onCopyRequested: (() -> Void)?
    /// 캔버스 드래그 시작/종료 (true = 드래그 시작) — 팔레트 커서 회피 토글용
    public var onDragChange: ((Bool) -> Void)?

    let blurCache: [UUID: CGImage] = [:]
    var blurCacheMutable: [UUID: CGImage] = [:]
    var selection: UUID? {
        didSet { needsDisplay = true }
    }
    var selectedAnnotation: Annotation? {
        state.annotations.first { $0.id == selection }
    }

    // undo
    var undoStack: [EditorState] = []
    var redoStack: [EditorState] = []
    private var snapshotBeforeEdit: EditorState?

    // 드래그
    private enum Mode { case none, drawing, moving, draggingTail }
    private var mode: Mode = .none
    private var dragStart: CGPoint = .zero
    private var pendingAnnotationId: UUID?
    private var lastLogical: CGPoint?

    // 텍스트 편집
    private var editingId: UUID?
    private var editingField: NSTextField?
    private var editingOriginal: String?

    /// 도구 전환 단축키 (설정 가능)
    public var toolKeyMap: [String: EditorTool]

    public init(image: CGImage, pixelScale: CGFloat) {
        self.baseImage = image
        self.pixelScale = max(1, pixelScale)
        let s = SettingsManager.shared.settings
        self.toolKeyMap = EditorTool.keyMap(from: s.editorKeys)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        // 다이내믹 창 배경색 — 어두운 고정색 대신 시스템 배경을 따라가 레터박스와 이미지가 구분된다
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        // 마지막 상태 → 설정 기본값 → 기본값
        let d = s.editorDefaults
        tool = Self.lastTool ?? EditorTool(rawValue: d.tool) ?? .arrow
        colorIndex = Self.lastColorIndex ?? d.colorIndex
        strokeWidth = Self.lastStrokeWidth ?? CGFloat(d.strokeWidth)
        blurRadius = Self.lastBlurRadius ?? d.blurRadius
        pixelateCell = Self.lastPixelateCell ?? d.pixelateCell
        fontSize = Self.lastFontSize ?? d.fontSize
        // 팔레트 색상 적용
        if colorIndex >= 0 && colorIndex < EditorWindowController.defaultPalette.count {
            color = EditorWindowController.defaultPalette[colorIndex]
        } else {
            color = NSColor(hex: d.customColor) ?? .systemRed
        }
        syncCursor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 설정창에서 바꾼 편집 기본값을 열려 있는 캔버스에 재적용 (도구/색은 세션 유지)
    public func applyEditorDefaults(_ d: SnapCapSettings.EditorDefaults) {
        strokeWidth = CGFloat(d.strokeWidth)
        fontSize = d.fontSize
        blurRadius = d.blurRadius
        pixelateCell = d.pixelateCell
        needsDisplay = true
    }

    /// 뷰 좌표를 top-down(좌상단 원점)으로 — 마우스 좌표와 렌더 좌표계를 맞춘다.
    /// (false이면 y가 반전돼 블러/모자이크가 대칭 위치의 내용을 가져오는 버그)
    public override var isFlipped: Bool { true }

    // MARK: - 좌표 변환

    /// 이미지가 그려지는 뷰 내부 rect (top-down)
    var imageRect: CGRect {
        let ls = logicalSize
        let s = displayScale
        let w = ls.width * s, h = ls.height * s
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    var displayScale: CGFloat {
        let ls = logicalSize
        guard ls.width > 0, ls.height > 0 else { return 1 }
        return min(bounds.width / ls.width, bounds.height / ls.height, 4)
    }

    private func viewToLogical(_ p: CGPoint) -> CGPoint {
        let ir = imageRect
        let s = displayScale
        return CGPoint(x: (p.x - ir.minX) / s, y: (p.y - ir.minY) / s)
    }

    private func logicalToView(_ p: CGPoint) -> CGPoint {
        let ir = imageRect
        let s = displayScale
        return CGPoint(x: ir.minX + p.x * s, y: ir.minY + p.y * s)
    }

    private func eventLogical(_ e: NSEvent) -> CGPoint {
        viewToLogical(convert(e.locationInWindow, from: nil))
    }

    // MARK: - 그리기

    override public func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let ir = imageRect
        let s = displayScale
        let ls = logicalSize

        // 레터박스 배경 (다이내믹) — appearance 전환에도 따라가도록 draw마다 채운다
        NSColor.windowBackgroundColor.setFill()
        ctx.fill(bounds)

        // 이미지 매트 + 소프트 섀도 — 어두운 스크린샷의 경계 소실 방지 (Preview.app 관례).
        // 뷰 좌표에서 1pt 흰 매트로 어떤 이미지든 캡처 범위가 읽히게 한다.
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 14, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(ir.insetBy(dx: -1, dy: -1))
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: ir.minX, y: ir.minY)
        ctx.scaleBy(x: s, y: s)
        ctx.interpolationQuality = .high
        // flipped 컨텍스트(top-down)에서 이미지 draw는 방향 보정이 필요 — 재반전
        ctx.saveGState()
        ctx.translateBy(x: 0, y: ls.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(baseImage, in: CGRect(origin: .zero, size: ls))
        ctx.restoreGState()

        var cache = blurCacheMutable
        for a in state.annotations {
            AnnotationRenderer.draw(a, in: ctx, base: baseImage,
                                    pixelScale: pixelScale, blurCache: &cache)
        }
        blurCacheMutable = cache

        // 선택 표시 (점선 박스)
        if let sel = selectedAnnotation {
            let b = sel.bounds
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.stroke(b)
            ctx.setLineDash(phase: 0, lengths: [])
            // 말풍선 꼬리 핸들
            if sel.kind == .bubble {
                let tp = sel.tailPoint
                let h = CGRect(x: tp.x - 6, y: tp.y - 6, width: 12, height: 12)
                ctx.setFillColor(NSColor.controlAccentColor.cgColor)
                ctx.fillEllipse(in: h)
                ctx.setStrokeColor(NSColor.white.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: h)
            }
        }
        ctx.restoreGState()
    }

    // MARK: - 이벤트

    override public var acceptsFirstResponder: Bool { true }

    override public func mouseDown(with event: NSEvent) {
        endTextEditingIfNeeded()
        window?.makeFirstResponder(self)
        onDragChange?(true)   // 드래그 중에만 팔레트가 커서를 피해 이동
        let lp = eventLogical(event)
        let inImage = imageRect.contains(convert(event.locationInWindow, from: nil))

        switch tool {
        case .select:
            // 꼬리 핸들 우선
            if let sel = selectedAnnotation, sel.kind == .bubble, sel.hitTestTail(lp) {
                snapshotBeforeEdit = state
                mode = .draggingTail
                return
            }
            if let hit = state.annotations.reversed().first(where: { $0.hitTest(lp) }) {
                selection = hit.id
                snapshotBeforeEdit = state
                mode = .moving
            } else {
                selection = nil
                mode = .none
            }
        case .text:
            // 이미지 영역 밖 주석은 캔버스에만 보이고 저장물에는 없어 혼란을 준다 — 생성 금지
            guard inImage else { return }
            beginTextAnnotation(at: lp)
        case .number:
            guard inImage else { return }
            var st = state
            st.numberCounter += 1
            let a = Annotation(kind: .number, points: [lp], color: color,
                               strokeWidth: strokeWidth, fontSize: fontSize, number: st.numberCounter)
            st.annotations.append(a)
            pushUndo(state)
            state = st
            Self.lastTool = tool
        default:
            guard inImage || mode != .none else { return }
            var st = state
            let a: Annotation
            if tool.isBlur {
                a = Annotation(kind: tool, points: [lp, lp], color: color,
                               strokeWidth: strokeWidth, intensity: intensity)
            } else if tool == .brush || tool == .marker {
                a = Annotation(kind: tool, points: [lp, lp], color: color, strokeWidth: strokeWidth)
            } else {
                a = Annotation(kind: tool, points: [lp, lp], color: color,
                               strokeWidth: strokeWidth, text: tool == .bubble ? "" : nil,
                               fontSize: fontSize)
            }
            pendingAnnotationId = a.id
            st.annotations.append(a)
            pushUndo(state)
            state = st
            mode = .drawing
            dragStart = lp
        }
    }

    override public func mouseDragged(with event: NSEvent) {
        let lp = eventLogical(event)
        switch mode {
        case .drawing:
            guard let id = pendingAnnotationId,
                  let idx = state.annotations.firstIndex(where: { $0.id == id }) else { return }
            if tool == .brush || tool == .marker {
                state.annotations[idx].points.append(lp)
            } else {
                state.annotations[idx].points[1] = lp
                // rect가 바뀌었으므로 블러 캐시를 버린다 — 안 그러면 이전 크기의
                // 캐시 이미지가 새 rect에 늘어나 그려져 내용이 어긋난다
                if tool.isBlur { blurCacheMutable.removeValue(forKey: id) }
            }
        case .moving:
            guard let sel = selection,
                  let idx = state.annotations.firstIndex(where: { $0.id == sel }) else { return }
            let d = CGPoint(x: lp.x - (lastLogical?.x ?? lp.x), y: lp.y - (lastLogical?.y ?? lp.y))
            if state.annotations[idx].kind.isBlur { blurCacheMutable.removeValue(forKey: sel) }
            state.annotations[idx].translate(by: d)
        case .draggingTail:
            guard let sel = selection,
                  let idx = state.annotations.firstIndex(where: { $0.id == sel }) else { return }
            state.annotations[idx].setTail(lp)
        case .none:
            break
        }
        lastLogical = lp
    }

    override public func mouseUp(with event: NSEvent) {
        defer { mode = .none; lastLogical = nil; pendingAnnotationId = nil; onDragChange?(false) }
        // 이동/꼬리 드래그도 undo 가능하게 — 드래그 전 스냅샷을 push (defer가 mode를 .none으로
        // 바꾸기 전에 판정해야 하므로 drawing 분기보다 앞에서 처리)
        if mode == .moving || mode == .draggingTail {
            if let snap = snapshotBeforeEdit, snap != state {
                pushUndo(snap)
            }
            snapshotBeforeEdit = nil
            needsDisplay = true
            return
        }
        snapshotBeforeEdit = nil
        if mode == .drawing {
            guard let id = pendingAnnotationId,
                  let idx = state.annotations.firstIndex(where: { $0.id == id }) else { return }
            let a = state.annotations[idx]
            let tooSmall: Bool
            switch tool {
            case .brush, .marker: tooSmall = a.points.count < 3
            case .arrow, .line: tooSmall = hypot(a.rect.width, a.rect.height) < 8
            default: tooSmall = a.rect.width < 8 || a.rect.height < 8
            }
            if tooSmall {
                if let snap = undoStack.popLast() { state = snap; return }
            }
            needsDisplay = true   // 최종 rect 기준으로 확정 렌더
            if tool == .bubble {
                beginTextEditing(id: id)
            } else {
                selection = id
            }
        }
    }

    // MARK: - Undo / Redo

    public func undo() {
        endTextEditingIfNeeded()
        guard let last = undoStack.popLast() else { return }
        redoStack.append(state)
        state = last
        // 위치가 되돌아간 항목의 옛 위치 크롭 캐시가 남으면 엉뚱 내용이 늘려 그려지므로 전부 버린다.
        // 재렌더는 보이는 항목에만 발생해 비용이 작다.
        blurCacheMutable.removeAll()
    }

    public func redo() {
        endTextEditingIfNeeded()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        state = next
        blurCacheMutable.removeAll()
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    func pushUndo(_ prev: EditorState) {
        undoStack.append(prev)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func deleteSelection() {
        guard let sel = selection,
              let idx = state.annotations.firstIndex(where: { $0.id == sel }) else { return }
        var st = state
        if st.annotations[idx].kind.isBlur { blurCacheMutable.removeValue(forKey: sel) }
        st.annotations.remove(at: idx)
        pushUndo(state)
        state = st
        selection = nil
    }

    public func clearAll() {
        pushUndo(state)
        blurCacheMutable.removeAll()
        var st = state
        st.annotations.removeAll()
        state = st
        selection = nil
    }

    // MARK: - 텍스트 편집

    private func beginTextAnnotation(at lp: CGPoint) {
        let a = Annotation(kind: .text, points: [lp, lp], color: color,
                           strokeWidth: strokeWidth, text: "", fontSize: fontSize)
        var st = state
        st.annotations.append(a)
        pushUndo(state)
        state = st
        beginTextEditing(id: a.id)
    }

    private func beginTextEditing(id: UUID) {
        editingId = id
        editingOriginal = state.annotations.first(where: { $0.id == id })?.text
        let a = state.annotations.first(where: { $0.id == id })
        let fs = (a?.fontSize ?? fontSize) * displayScale
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.white.withAlphaComponent(0.95)
        field.font = NSFont.systemFont(ofSize: max(11, fs))
        field.placeholderString = "텍스트 입력 (Enter 확정, Esc 취소)"
        field.delegate = self
        editingField = field
        addSubview(field)
        positionEditingField()
        field.isEditable = true
        window?.makeFirstResponder(field)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func positionEditingField() {
        guard let field = editingField, let id = editingId,
              let a = state.annotations.first(where: { $0.id == id }) else { return }
        let top = logicalToView(CGPoint(x: a.points[0].x, y: a.points[0].y))
        let fs = max(11, a.fontSize * displayScale)
        let w = max(140, bounds.maxX - top.x - 12)
        field.frame = NSRect(x: top.x, y: top.y - fs - 8, width: w, height: fs + 8)
    }

    /// 편집 중인 텍스트가 있으면 커밋 — 창 닫기/복사 전에 호출해 입력 내용이 복사본에 반영되게 한다
    public func commitPendingText() {
        if editingField != nil { commitText() }
    }

    private func endTextEditingIfNeeded() {
        if editingField != nil { commitText() }
    }

    private func commitText() {
        guard let field = editingField, let id = editingId,
              let idx = state.annotations.firstIndex(where: { $0.id == id }) else {
            removeEditingField(); return
        }
        let value = field.stringValue
        var st = state
        st.annotations[idx].text = value
        let origin = st.annotations[idx].points[0]
        let measured = measureText(value, fontSize: st.annotations[idx].fontSize)
        let oldRect = st.annotations[idx].rect
        let oldTail = st.annotations[idx].tailPoint
        if st.annotations[idx].kind == .bubble {
            let w = max(oldRect.width, measured.width + 28)
            let h = max(oldRect.height + 20, measured.height + 26)
            st.annotations[idx].points = [origin, CGPoint(x: origin.x + w, y: origin.y + h)]
            // 꼬리는 본체 이동량만큼 유지
            let newRect = st.annotations[idx].rect
            let dx = newRect.minX - oldRect.minX, dy = newRect.minY - oldRect.minY
            st.annotations[idx].setTail(CGPoint(x: oldTail.x + dx, y: oldTail.y + dy))
        } else {
            st.annotations[idx].points = [origin,
                                          CGPoint(x: origin.x + measured.width,
                                                  y: origin.y + measured.height)]
        }
        if value.isEmpty {
            if st.annotations[idx].kind.isBlur { blurCacheMutable.removeValue(forKey: id) }
            st.annotations.remove(at: idx)
            // 빈 커밋(입력 없이 확정)은 생성 시 push한 undo 항목과 상쇄 — 그냥 push하면
            // 첫 ⌘Z가 화면 변화 없이 소모된다. 기존 주석을 빈 값으로 지운 경우엔 정상 기록.
            if let snap = undoStack.last, !snap.annotations.contains(where: { $0.id == id }) {
                _ = undoStack.popLast()   // 생성 시 push분 폐기 — 생성-제거 상쇄
                redoStack.removeAll()
            } else {
                pushUndo(state)
            }
        } else {
            pushUndo(state)
        }
        state = st
        selection = value.isEmpty ? nil : id
        removeEditingField()
    }

    private func cancelText() {
        guard let id = editingId else { removeEditingField(); return }
        var st = state
        if let idx = st.annotations.firstIndex(where: { $0.id == id }) {
            st.annotations[idx].text = editingOriginal
            if let snap = undoStack.popLast() { st = snap }
        }
        state = st
        removeEditingField()
    }

    private func removeEditingField() {
        editingField?.removeFromSuperview()
        editingField = nil
        editingId = nil
        editingOriginal = nil
        window?.makeFirstResponder(self)
    }

    private func measureText(_ text: String, fontSize: CGFloat) -> NSSize {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let lineHeight = fontSize * 1.3
        var w: CGFloat = 0
        for line in text.components(separatedBy: "\n") {
            let s = (line as NSString).size(withAttributes: [.font: font])
            w = max(w, s.width)
        }
        return NSSize(width: w + 4, height: lineHeight * CGFloat(max(1, text.components(separatedBy: "\n").count)))
    }

    // MARK: - 키 이벤트

    override public func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let code = event.keyCode

        if flags == [.command] {
            switch code {
            case 6: undo(); return                        // ⌘Z
            case 8: onCopyRequested?(); return            // ⌘C
            case 13: onCloseRequested?(); return          // ⌘W
            default: break
            }
        }
        if flags == [.command, .shift], code == 6 { redo(); return }
        if code == 51 || code == 117 {                    // delete / forward delete
            deleteSelection(); return
        }
        if code == 53 {                                   // Esc → 닫기(자동 복사)
            if editingField != nil { cancelText(); return }
            onCloseRequested?(); return
        }
        // 도구 전환 (모디파이 없는 단일 글자)
        if flags.isEmpty || flags == [.capsLock] {
            if let ch = event.characters?.lowercased(), ch.count == 1,
               let t = toolKeyMap[ch] {
                tool = t
                return
            }
        }
        super.keyDown(with: event)
    }

    // MARK: - 커서

    private func syncCursor() {
        DispatchQueue.main.async {
            if self.tool == .select {
                NSCursor.arrow.set()
            } else {
                NSCursor.crosshair.set()
            }
        }
    }

    // MARK: - 내보내기

    /// 주석이 적용된 최종 이미지를 렌더링한다.
    public func renderFinal() -> CGImage? {
        let ls = logicalSize
        let w = max(1, Int((ls.width * pixelScale).rounded()))
        let h = max(1, Int((ls.height * pixelScale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        // top-down 논리 좌표계로 전환 (y 반전 포함)
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: pixelScale, y: -pixelScale)
        // 배경 이미지는 draw가 CTM을 따르므로 로컬 재반전해 정방향으로 그린다
        ctx.saveGState()
        ctx.translateBy(x: 0, y: ls.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(baseImage, in: CGRect(origin: .zero, size: ls))
        ctx.restoreGState()
        AnnotationRenderer.drawAll(state.annotations, in: ctx,
                                   base: baseImage, pixelScale: pixelScale)
        return ctx.makeImage()
    }
}

// MARK: - 텍스트 필드 델리게이트

extension EditorCanvas: NSTextFieldDelegate {
    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(insertNewline(_:)) {
            commitText()
            return true
        }
        if commandSelector == #selector(cancelOperation(_:)) {
            cancelText()
            return true
        }
        return false
    }

    public func controlTextDidEndEditing(_ notification: Notification) {
        if editingField != nil { commitText() }
    }
}
