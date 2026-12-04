#!/usr/bin/env swift
// LAena 앱 아이콘 생성기.  실행: swift Tools/make-icons.swift
// iPad 앱 아이콘(1024), 앱 안 로고, Mac 앱 아이콘(16~1024)을 만듭니다.

import AppKit
import CoreText

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// "LA" 글자 모양 경로 (SF Pro Rounded Heavy)
func letterPath(height: CGFloat) -> CGPath {
    let base = NSFont.systemFont(ofSize: 100, weight: .heavy)
    let descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
    let font = CTFontCreateWithFontDescriptor(descriptor as CTFontDescriptor, 100, nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "LA", attributes: [
        .font: font, .kern: -4,
    ]))
    let path = CGMutablePath()
    for run in (CTLineGetGlyphRuns(line) as! [CTRun]) {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
        CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
        for i in 0..<count {
            if let glyph = CTFontCreatePathForGlyph(font, glyphs[i], nil) {
                path.addPath(glyph, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y))
            }
        }
    }
    let box = path.boundingBoxOfPath
    let scale = height / box.height
    var transform = CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -box.minX, y: -box.minY)
    return path.copy(using: &transform)!
}

/// 아이콘 본체를 rect 안에 그림
func drawMark(in ctx: CGContext, rect: CGRect) {
    // 배경: 아주 어두운 남보라
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                        colors: [color(0x1B1636), color(0x07060D)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])

    // 뒤쪽 빛 번짐
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(0x7A5CFF, 0.55), color(0x7A5CFF, 0)] as CFArray, locations: [0, 1])!
    let center = CGPoint(x: rect.midX, y: rect.midY - rect.height * 0.02)
    ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: rect.width * 0.52, options: [])

    // 글자
    let letters = letterPath(height: rect.height * 0.40)
    let box = letters.boundingBoxOfPath
    var move = CGAffineTransform(translationX: rect.midX - box.width / 2, y: rect.midY - box.height / 2 - rect.height * 0.015)
    let placed = letters.copy(using: &move)!

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -rect.height * 0.012), blur: rect.height * 0.05, color: color(0x000000, 0.45))
    ctx.addPath(placed)
    ctx.setFillColor(color(0x000000))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(placed)
    ctx.clip()
    let fill = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(0x6F61FF), color(0xA66BFF), color(0xFF7AC8)] as CFArray, locations: [0, 0.55, 1])!
    let pb = placed.boundingBoxOfPath
    ctx.drawLinearGradient(fill, start: CGPoint(x: pb.minX, y: pb.maxY), end: CGPoint(x: pb.maxX, y: pb.minY), options: [])
    ctx.restoreGState()

    // 오른쪽 위 작은 점 (여러 앱이 모인다는 표시)
    let dot = rect.width * 0.075
    let dotRect = CGRect(x: pb.maxX - dot * 0.2, y: pb.maxY - dot * 0.2, width: dot, height: dot)
    ctx.setFillColor(color(0xFFFFFF, 0.95))
    ctx.fillEllipse(in: dotRect)
}

func render(size: Int, mac: Bool) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let full = CGRect(x: 0, y: 0, width: size, height: size)
    ctx.clear(full)
    if mac {
        // macOS 아이콘 격자: 1024 중 824 크기의 둥근 사각형
        let inset = CGFloat(size) * 100 / 1024
        let body = full.insetBy(dx: inset, dy: inset)
        let radius = CGFloat(size) * 185 / 1024
        let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -CGFloat(size) * 0.01), blur: CGFloat(size) * 0.03, color: color(0x000000, 0.35))
        ctx.addPath(shape)
        ctx.setFillColor(color(0x07060D))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        drawMark(in: ctx, rect: body)
        ctx.restoreGState()
    } else {
        drawMark(in: ctx, rect: full)
    }
    return rep.representation(using: .png, properties: [:])!
}

func write(_ data: Data, _ path: String) {
    let url = root.appendingPathComponent(path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
    print("wrote", path)
}

// iPad
write(render(size: 1024, mac: false), "LAena/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
write(render(size: 512, mac: false), "LAena/Assets.xcassets/LAenaLogo.imageset/logo-512.png")

// Mac
for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        write(render(size: points * scale, mac: true), "LAenaHost/Assets.xcassets/AppIcon.appiconset/mac-\(points)@\(scale)x.png")
    }
}
