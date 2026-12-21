// SnapCap 앱 아이콘 생성 — 1024px PNG 렌더
// 실행: swift scripts/make-icon.swift <출력.png>
import AppKit

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size = 1024

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0) else { fatalError("rep") }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)

// 그림자용 배경 (macOS 아이콘은 라운드 사각형이 시스템이 자르지 않으므로 직접 그림)
let bg = NSBezierPath(roundedRect: full.insetBy(dx: 96, dy: 96), xRadius: 210, yRadius: 210)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 44,
              color: NSColor(white: 0, alpha: 0.35).cgColor)
ctx.addPath(bg.cgPath)
ctx.setFillColor(NSColor.white.cgColor)
ctx.fillPath()
ctx.restoreGState()

// 그라데이션 배경
bg.addClip()
let colors = [
    NSColor(calibratedRed: 0.11, green: 0.14, blue: 0.32, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.42, green: 0.22, blue: 0.72, alpha: 1).cgColor,
]
if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])
}

// 뷰파인더 브래킷 (4 모서리, 흰색)
let inset: CGFloat = 300
let bracket: CGFloat = 130
let lw: CGFloat = 46
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
ctx.setLineWidth(lw)
ctx.setLineCap(.round)
for (cx, cy, dx, dy) in [(inset, inset, 1.0, 1.0),
                         (1024 - inset, inset, -1.0, 1.0),
                         (inset, 1024 - inset, 1.0, -1.0),
                         (1024 - inset, 1024 - inset, -1.0, -1.0)] {
    ctx.beginPath()
    ctx.move(to: CGPoint(x: CGFloat(cx) + CGFloat(dx) * bracket, y: CGFloat(cy)))
    ctx.addLine(to: CGPoint(x: CGFloat(cx), y: CGFloat(cy)))
    ctx.addLine(to: CGPoint(x: CGFloat(cx), y: CGFloat(cy) + CGFloat(dy) * bracket))
    ctx.strokePath()
}

// 중앙 캡처 도트 (레드 원) + 흰 링
let center = CGPoint(x: 512, y: 512)
ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.33, blue: 0.35, alpha: 1).cgColor)
ctx.fillEllipse(in: CGRect(x: center.x - 175, y: center.y - 175, width: 350, height: 350))
ctx.setStrokeColor(NSColor.white.cgColor)
ctx.setLineWidth(30)
ctx.strokeEllipse(in: CGRect(x: center.x - 175 - 15, y: center.y - 175 - 15, width: 380, height: 380))

// 도트 하이라이트
ctx.setFillColor(NSColor.white.withAlphaComponent(0.35).cgColor)
ctx.fillEllipse(in: CGRect(x: center.x - 90, y: center.y - 20, width: 150, height: 150))

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("png") }
try! png.write(to: URL(fileURLWithPath: outPath))
print("아이콘 생성 완료: \(outPath)")
