#!/usr/bin/env swift
// LAena 로고 → 앱 아이콘·앱 안 로고 생성기.   실행: swift Tools/make-icons.swift
//
// 원본: Branding/laena-logo-source.png (흰 바탕 위 어두운 로고)
// 1. 밝기로 투명도를 만들어 흰 바탕을 지움 (가장자리 안티앨리어싱 유지)
// 2. 독수리 마크와 'LAena' 글자를 위아래 빈 줄 기준으로 나눔
// 3. 아이콘(iPad 라이트/다크/틴트, Mac), 앱 안 로고(템플릿), 메뉴 막대 아이콘을 만듦

import AppKit
import CoreGraphics
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let gray = CGColorSpaceCreateDeviceGray()

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// MARK: - 원본 읽기 → 투명도 마스크

let sourceURL = root.appendingPathComponent("Branding/laena-logo-source.png")
guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let source = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fatalError("원본 로고를 읽을 수 없음: \(sourceURL.path)") }
let W = source.width, H = source.height
var pixels = [UInt8](repeating: 0, count: W * H * 4)
let readCtx = CGContext(data: &pixels, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
readCtx.draw(source, in: CGRect(x: 0, y: 0, width: W, height: H))   // 버퍼 행 0 = 이미지 맨 위

func luma(_ i: Int) -> Double {
    0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])
}

// 바탕 밝기: 네 모서리 근처 평균 / 잉크 밝기: 가장 어두운 쪽 평균
var corner: [Double] = []
for (cx, cy) in [(8, 8), (W - 9, 8), (8, H - 9), (W - 9, H - 9)] {
    for dy in -4...4 { for dx in -4...4 { corner.append(luma(((cy + dy) * W + cx + dx) * 4)) } }
}
let paper = corner.reduce(0, +) / Double(corner.count)
var darkSum = 0.0, darkCount = 0.0, inkR = 0.0, inkG = 0.0, inkB = 0.0
for p in stride(from: 0, to: pixels.count, by: 4) where luma(p) < 70 {
    darkSum += luma(p); darkCount += 1
    inkR += Double(pixels[p]); inkG += Double(pixels[p + 1]); inkB += Double(pixels[p + 2])
}
let ink = darkSum / max(darkCount, 1)
let inkHex = (UInt32(inkR / darkCount) << 16) | (UInt32(inkG / darkCount) << 8) | UInt32(inkB / darkCount)
print(String(format: "바탕 밝기 %.1f, 잉크 밝기 %.1f, 잉크 색 #%06X", paper, ink, inkHex))

// alpha: 바탕 근처 잡티는 0, 잉크는 1, 사이는 선형
var alpha = [UInt8](repeating: 0, count: W * H)
let low = paper - 12, high = ink + 18
for i in 0..<(W * H) {
    let l = luma(i * 4)
    let a = max(0, min(1, (low - l) / (low - high)))
    alpha[i] = UInt8((a * 255).rounded())
}

// MARK: - 마크 / 글자 나누기

func rowHasInk(_ y: Int) -> Bool {
    for x in 0..<W where alpha[y * W + x] > 60 { return true }
    return false
}
let inkRows = (0..<H).filter(rowHasInk)          // 위(0)에서 아래로
guard let top = inkRows.first, let bottom = inkRows.last else { fatalError("로고를 찾지 못함") }
// 가장 큰 빈 줄 구간 = 마크(위)와 글자(아래) 사이
var bestGap = (start: 0, length: 0)
var run = 0
for y in top...bottom {
    if rowHasInk(y) { run = 0 } else {
        run += 1
        if run > bestGap.length { bestGap = (y - run + 1, run) }
    }
}
let markRows = top...(bestGap.start - 1)
let wordRows = (bestGap.start + bestGap.length)...bottom

func columns(in rows: some Sequence<Int>) -> ClosedRange<Int> {
    var minX = W, maxX = 0
    for y in rows { for x in 0..<W where alpha[y * W + x] > 60 { minX = min(minX, x); maxX = max(maxX, x) } }
    return minX...maxX
}
func cropRect(_ rows: ClosedRange<Int>, pad: Int = 4) -> CGRect {
    let cols = columns(in: rows)
    return CGRect(x: cols.lowerBound - pad, y: rows.lowerBound - pad,
                  width: cols.count + pad * 2, height: rows.count + pad * 2)
}
let markRect = cropRect(markRows)
let wordRect = cropRect(wordRows)
print("마크 \(markRect), 글자 \(wordRect)")

// 전체 마스크 이미지 (행 0 = 맨 위)
let maskProvider = CGDataProvider(data: Data(alpha) as CFData)!
let fullMask = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: W, space: gray,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: maskProvider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!

/// 위 원점 사각형으로 잘라냄
func crop(_ r: CGRect) -> CGImage {
    fullMask.cropping(to: r)!
}
let markMask = crop(markRect)
let wordMask = crop(wordRect)
let lockupMask = crop(cropRect(markRows.lowerBound...wordRows.upperBound, pad: 24))

// MARK: - 그리기 도구

func bitmap(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
    draw(ctx)
    return rep.representation(using: .png, properties: [:])!
}

/// 마스크 모양대로 color를 칠함
func fill(_ mask: CGImage, in rect: CGRect, color: CGColor, ctx: CGContext) {
    ctx.saveGState()
    ctx.clip(to: rect, mask: mask)
    ctx.setFillColor(color)
    ctx.fill(rect)
    ctx.restoreGState()
}

/// 마스크를 비율 유지해서 box 가운데에 width 기준으로 배치
func fitted(_ mask: CGImage, width: CGFloat, center: CGPoint) -> CGRect {
    let height = width * CGFloat(mask.height) / CGFloat(mask.width)
    return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
}

func write(_ data: Data, _ path: String) {
    let url = root.appendingPathComponent(path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
    print("wrote", path)
}

/// 원본 크기 그대로 단색 PNG (템플릿 이미지·투명 로고용)
func solid(_ mask: CGImage, color: CGColor) -> Data {
    bitmap(mask.width, mask.height) { ctx in
        fill(mask, in: CGRect(x: 0, y: 0, width: mask.width, height: mask.height), color: color, ctx: ctx)
    }
}

let inkColor = rgb(inkHex)

// MARK: - 투명 로고 (Branding)

write(solid(lockupMask, color: inkColor), "Branding/laena-logo.png")
write(solid(lockupMask, color: rgb(0xFFFFFF)), "Branding/laena-logo-white.png")
write(solid(markMask, color: inkColor), "Branding/laena-mark.png")

// MARK: - 앱 안 로고 (템플릿: 색은 코드에서 정함)

for target in ["LAena", "LAenaHost"] {
    write(solid(markMask, color: rgb(0x000000)), "\(target)/Assets.xcassets/LAenaMark.imageset/mark.png")
    write(solid(wordMask, color: rgb(0x000000)), "\(target)/Assets.xcassets/LAenaWordmark.imageset/wordmark.png")
}

// MARK: - iPad 앱 아이콘 (라이트 / 다크 / 틴트)

func iosIcon(background: UInt32, foreground: UInt32) -> Data {
    bitmap(1024, 1024) { ctx in
        ctx.setFillColor(rgb(background))
        ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
        let rect = fitted(markMask, width: 800, center: CGPoint(x: 512, y: 516))
        fill(markMask, in: rect, color: rgb(foreground), ctx: ctx)
    }
}
write(iosIcon(background: 0xFFFFFF, foreground: inkHex), "LAena/Assets.xcassets/AppIcon.appiconset/icon-light.png")
write(iosIcon(background: 0x0B0B0C, foreground: 0xF2F2F2), "LAena/Assets.xcassets/AppIcon.appiconset/icon-dark.png")
write(iosIcon(background: 0x000000, foreground: 0xFFFFFF), "LAena/Assets.xcassets/AppIcon.appiconset/icon-tinted.png")

// MARK: - Mac 앱 아이콘 (macOS 격자: 1024 안에 824 둥근 사각형)

func macIcon(size: Int) -> Data {
    bitmap(size, size) { ctx in
        let s = CGFloat(size) / 1024
        let body = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
        let shape = CGPath(roundedRect: body, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 28 * s, color: rgb(0x000000, 0.28))
        ctx.addPath(shape)
        ctx.setFillColor(rgb(0xFFFFFF))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.setStrokeColor(rgb(0x000000, 0.08))
        ctx.setLineWidth(max(1, 2 * s))
        ctx.strokePath()
        let rect = fitted(markMask, width: 650 * s, center: CGPoint(x: 512 * s, y: 516 * s))
        fill(markMask, in: rect, color: inkColor, ctx: ctx)
    }
}
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        write(macIcon(size: points * scale), "LAenaHost/Assets.xcassets/AppIcon.appiconset/mac-\(points)@\(scale)x.png")
    }
}

// MARK: - 메뉴 막대 아이콘 (템플릿, 높이 16pt) — 연결 중이면 오른쪽 아래 점

func menuBarIcon(scale: Int, active: Bool) -> Data {
    let height = 16 * scale
    let markWidth = Int((CGFloat(height) * CGFloat(markMask.width) / CGFloat(markMask.height)).rounded())
    let dot = active ? 6 * scale : 0
    return bitmap(markWidth + dot, height) { ctx in
        fill(markMask, in: CGRect(x: 0, y: 0, width: markWidth, height: height), color: rgb(0x000000), ctx: ctx)
        if active {
            ctx.setFillColor(rgb(0x000000))
            ctx.fillEllipse(in: CGRect(x: markWidth + 1 * scale, y: 0, width: 5 * scale, height: 5 * scale))
        }
    }
}
for scale in [1, 2] {
    write(menuBarIcon(scale: scale, active: false), "LAenaHost/Assets.xcassets/MenuBarIcon.imageset/menubar@\(scale)x.png")
    write(menuBarIcon(scale: scale, active: true), "LAenaHost/Assets.xcassets/MenuBarIconActive.imageset/menubar-active@\(scale)x.png")
}
