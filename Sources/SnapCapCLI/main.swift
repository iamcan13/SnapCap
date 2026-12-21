import AppKit
import SnapCapCore

// MARK: - CLI 진입

let args = Array(CommandLine.arguments.dropFirst())

func usage() {
    print("""
    SnapCap — 스크린캡처 + 편집 도구

    USAGE: snapcap <command> [options]

    COMMANDS:
      full                     전체 화면 캡처 [--screen <n>]
      window                   창 캡처 [--pick | --id <n> | --name <문자열> | --front] [--list]
      region                   영역 캡처 [--pick | --rect x,y,w,h]
      scroll                   스크롤 캡처(자동 스크롤 + 이어붙이기) [--pick | --rect x,y,w,h]
                               [--steps <n>] [--interval <초>] [--scroll <픽셀>]
      windows                  캡처 가능한 창 목록 보기
      editor <파일...>         이미지 파일을 편집기로 열기
      help                     이 도움말

    OPTIONS:
      -o, --output <경로>      저장 경로 (기본: ~/Downloads/SnapCap-*.png)
      --format png|jpeg        저장 포맷 (기본: png, 경로 확장자 우선)
      --clipboard              클립보드에만 복사 (파일 저장 안 함)
      --no-clipboard           파일만 저장 (클립보드 복사 안 함)
      --delay <초>             캡처 전 대기 (셀프타이머)
      --quiet                  출력 최소화

    예:
      snapcap region --pick
      snapcap scroll --rect 100,200,1200,800
      snapcap window --name Safari -o shot.png
      snapcap full --clipboard

    화면 녹화 권한이 필요하고, scroll은 추가로 접근성 권한이 필요합니다.
    """)
}

// MARK: 옵션 파서

struct Opts {
    var output: String?
    var format: ImageFormat?
    var clipboardOnly = false
    var noClipboard = false
    var delay: TimeInterval = 0
    var quiet = false
    var pick = false
    var rect: CGRect?
    var id: CGWindowID?
    var name: String?
    var front = false
    var list = false
    var screen: Int?
    var steps = 30
    var interval: TimeInterval = 0.35
    var scrollPixels: Int?
}

func optValue(_ flags: [String]) -> String? {
    for f in flags {
        if let i = args.firstIndex(of: f), args.indices.contains(i + 1) {
            return args[i + 1]
        }
        let prefixed = f + "="
        if let i = args.firstIndex(where: { $0.hasPrefix(prefixed) }) {
            return String(args[i].dropFirst(prefixed.count))
        }
    }
    return nil
}

func hasFlag(_ flags: [String]) -> Bool {
    args.contains { flags.contains($0) }
}

func parseRect(_ s: String) -> CGRect? {
    let parts = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 4, parts[2] > 0, parts[3] > 0 else { return nil }
    return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
}

let opts = Opts(
    output: optValue(["-o", "--output"]),
    format: optValue(["--format"]).flatMap { ImageFormat(rawValue: $0) },
    clipboardOnly: hasFlag(["--clipboard"]),
    noClipboard: hasFlag(["--no-clipboard"]),
    delay: Double(optValue(["--delay"]) ?? "0") ?? 0,
    quiet: hasFlag(["--quiet"]),
    pick: hasFlag(["--pick"]),
    rect: optValue(["--rect"]).flatMap { parseRect($0) },
    id: optValue(["--id"]).flatMap { UInt32($0) },
    name: optValue(["--name"]),
    front: hasFlag(["--front"]),
    list: hasFlag(["--list"]),
    screen: optValue(["--screen"]).flatMap { Int($0) },
    steps: Int(optValue(["--steps"]) ?? "30") ?? 30,
    interval: Double(optValue(["--interval"]) ?? "0.35") ?? 0.35,
    scrollPixels: optValue(["--scroll"]).flatMap { Int($0) }
)

// MARK: 출력 공통

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write("오류: \(msg)\n".data(using: .utf8)!)
    exit(1)
}

func deliver(_ image: CGImage) {
    if opts.clipboardOnly {
        ImageOutput.copyToClipboard(image)
        if !opts.quiet { print("클립보드에 복사됨 (\(image.width)×\(image.height))") }
        return
    }
    let url: URL
    if let o = opts.output {
        url = URL(fileURLWithPath: (o as NSString).expandingTildeInPath)
    } else {
        url = ImageOutput.defaultOutputURL(format: opts.format ?? .png)
    }
    do {
        try ImageOutput.save(image, to: url, format: opts.format)
    } catch {
        fail("저장 실패: \(error.localizedDescription)")
    }
    if !opts.noClipboard {
        ImageOutput.copyToClipboard(image)
    }
    if !opts.quiet {
        print("\(url.path)  (\(image.width)×\(image.height))\(opts.noClipboard ? "" : " — 클립보드에도 복사됨")")
    }
}

func prepareScreenPermission() {
    if !Permissions.requestScreen() {
        fail("화면 녹화 권한이 없습니다. 시스템 설정 > 개인정보 보호 및 보안 > 화면 녹화에서 터미널(또는 이 앱)을 허용하세요.")
    }
}

/// 오버레이(--pick)가 필요한 명령을 위한 AppKit 세팅 + 런루프 진입
func runInteractiveOverlay(_ setup: () -> Void) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    setup()
    app.run()
    exit(0)   // 콜백에서 exit 호출 전까지 대기
}

// MARK: 커맨드 처리

guard let cmd = args.first else { usage(); exit(1) }

switch cmd {
case "help", "-h", "--help":
    usage()
    exit(0)

case "windows":
    prepareScreenPermission()
    let windows = CaptureEngine.onScreenWindows()
    if windows.isEmpty {
        print("보이는 창이 없습니다. (화면 녹화 권한 확인)")
    } else {
        print("캡처 가능한 창 (앞쪽이 위):")
        for w in windows { print("  \(w.listLabel)") }
    }
    exit(0)

case "full":
    prepareScreenPermission()
    if opts.delay > 0 { Thread.sleep(forTimeInterval: opts.delay) }
    guard let img = CaptureEngine.captureFullScreen(screenIndex: opts.screen) else {
        fail("전체 화면 캡처 실패")
    }
    deliver(img)
    exit(0)

case "window":
    if opts.list {
        let windows = CaptureEngine.onScreenWindows()
        for w in windows { print("\(w.id)\t\(w.ownerName)\t\(w.title)") }
        exit(0)
    }
    prepareScreenPermission()

    if let id = opts.id {
        guard let img = CaptureEngine.captureWindow(id) else { fail("창(id=\(id)) 캡처 실패") }
        deliver(img)
        exit(0)
    }

    if opts.pick {
        runInteractiveOverlay {
            let picker = WindowPickerOverlay()
            picker.onPick = { info in
                guard let info else { exit(1) }
                DispatchQueue.main.async {
                    guard let img = CaptureEngine.captureWindow(info.id) else {
                        FileHandle.standardError.write("창 캡처 실패\n".data(using: .utf8)!)
                        exit(1)
                    }
                    deliver(img)
                    exit(0)
                }
            }
            picker.show()
        }
    }

    let windows = CaptureEngine.onScreenWindows()
    let target: WindowInfo?
    if let n = opts.name {
        target = windows.first { $0.ownerName.localizedCaseInsensitiveContains(n) || ($0.name ?? "").localizedCaseInsensitiveContains(n) }
        if target == nil { fail("'\(n)'과 일치하는 창이 없습니다. `snapcap windows`로 목록을 확인하세요.") }
    } else if opts.front {
        target = windows.first
        if target == nil { fail("캡처 가능한 창이 없습니다.") }
    } else {
        fail("window 명령은 --pick, --id, --name, --front 중 하나가 필요합니다.")
    }
    if opts.delay > 0 { Thread.sleep(forTimeInterval: opts.delay) }
    guard let img = CaptureEngine.captureWindow(target!.id) else { fail("창 캡처 실패") }
    deliver(img)
    exit(0)

case "region":
    prepareScreenPermission()
    if opts.pick {
        runInteractiveOverlay {
            let overlay = RegionOverlay()
            overlay.onFinish = { rect in
                guard let rect else { exit(1) }
                DispatchQueue.main.async {
                    guard let img = CaptureEngine.captureRegion(rect) else {
                        FileHandle.standardError.write("영역 캡처 실패\n".data(using: .utf8)!)
                        exit(1)
                    }
                    deliver(img)
                    exit(0)
                }
            }
            overlay.show()
        }
    }
    guard let rect = opts.rect else {
        fail("region 명령은 --pick 또는 --rect x,y,w,h가 필요합니다.")
    }
    if opts.delay > 0 { Thread.sleep(forTimeInterval: opts.delay) }
    guard let img = CaptureEngine.captureRegion(rect) else { fail("영역 캡처 실패") }
    deliver(img)
    exit(0)

case "scroll":
    Permissions.ensureForScrollCapture()

    func runScroll(rect: CGRect) {
        if !opts.quiet {
            print("스크롤 캡처 시작… (캡처될 영역을 건드리지 마세요)")
        }
        let sc = ScrollCapture()
        let hud = ScrollHUD()
        hud.show(near: rect)
        hud.onRequestCancel = { sc.requestCancel() }
        sc.run(ScrollCapture.Options(
            rect: rect,
            maxSteps: opts.steps,
            pause: opts.interval,
            scrollPixels: opts.scrollPixels,
            onFinish: { result in
                print("")
                hud.close()
                switch result {
                case .success(let img):
                    deliver(img)
                    exit(0)
                case .failure(let e):
                    fail(e.localizedDescription)
                }
            },
            onProgress: { step, height in
                if !opts.quiet { print("  스텝 \(step) — 누적 높이 \(height)px") }
            }
        ))
    }

    if opts.pick {
        runInteractiveOverlay {
            let overlay = RegionOverlay()
            overlay.onFinish = { rect in
                guard let rect else { exit(1) }
                DispatchQueue.main.async { runScroll(rect: rect) }
            }
            overlay.show()
        }
    }
    guard let rect = opts.rect else {
        fail("scroll 명령은 --pick 또는 --rect x,y,w,h가 필요합니다.")
    }
    runScroll(rect: rect)
    // 백그라운드 캡처가 끝날 때까지 대기 (onFinish에서 exit)
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
    exit(0)

case "editor":
    let files = args.dropFirst()
    guard !files.isEmpty else { fail("editor 명령에는 이미지 파일 경로가 필요합니다.") }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    var opened = 0
    for f in files {
        let path = (f as NSString).expandingTildeInPath
        guard let nsimg = NSImage(contentsOfFile: path),
              let cg = nsimg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            FileHandle.standardError.write("이미지 로드 실패: \(path)\n".data(using: .utf8)!)
            continue
        }
        let ps = CaptureEngine.estimatePixelScale(
            image: cg,
            logicalWidth: nsimg.size.width > 0 ? nsimg.size.width : CGFloat(cg.width))
        let controller = EditorWindowController(image: cg, pixelScale: ps)
        controller.showWindow(nil)
        opened += 1
    }
    guard opened > 0 else { fail("열 수 있는 이미지가 없습니다.") }
    NSApp.activate(ignoringOtherApps: true)
    app.run()
    exit(0)

default:
    FileHandle.standardError.write("알 수 없는 명령: \(cmd)\n\n".data(using: .utf8)!)
    usage()
    exit(1)
}
