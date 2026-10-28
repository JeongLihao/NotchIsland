// 生成刘海岛的应用图标（只有图形，没有文字）：
//   swift Icon/make-icon.swift Icon/AppIcon-1024.png
// 夜色海面背景 + 顶部垂下的黑色刘海（里面是封面和音柱）+ 下方的光晕和水波纹
import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// 坐标翻转成「y 向下」，和设计稿一致
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

let space = CGColorSpaceCreateDeviceRGB()

// macOS 图标网格：1024 画布里 824 的圆角方块
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// 投影
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.35))
ctx.addPath(bodyPath)
ctx.setFillColor(color(0x101634))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()

// 背景：上面是夜空的深靛蓝，往下渐渐变成海面的青蓝
let sky = CGGradient(colorsSpace: space, colors: [
    color(0x0E1236), color(0x1B2A6B), color(0x1A6A9A), color(0x23A3B8),
] as CFArray, locations: [0, 0.38, 0.78, 1])!
ctx.drawLinearGradient(sky, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

// 刘海下方的光晕：像岛上透出来的光
let glow = CGGradient(colorsSpace: space, colors: [
    color(0x8FD8FF, 0.55), color(0x5AA8FF, 0.18), color(0x5AA8FF, 0),
] as CFArray, locations: [0, 0.45, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 300), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 300), endRadius: 420, options: [])

// 水波纹：三道起伏的波浪线，越往下越宽、越淡，彼此错开半个波
for (i, alpha) in [0.40, 0.26, 0.15].enumerated() {
    let y = 570 + CGFloat(i) * 92
    let half = 150 + CGFloat(i) * 70
    let wavelength: CGFloat = 150
    let amplitude: CGFloat = 13 - CGFloat(i) * 2
    let phase = CGFloat(i) * .pi
    let wave = CGMutablePath()
    var x = 512 - half
    wave.move(to: CGPoint(x: x, y: y + sin(phase + (x - 512) / wavelength * 2 * .pi) * amplitude))
    while x < 512 + half {
        x += 4
        wave.addLine(to: CGPoint(x: x, y: y + sin(phase + (x - 512) / wavelength * 2 * .pi) * amplitude))
    }
    ctx.addPath(wave)
    ctx.setStrokeColor(color(0xCFF3FF, alpha))
    ctx.setLineWidth(14 - CGFloat(i) * 3)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
}

// 左上角一层柔和的反光，像玻璃表面（画在刘海下面，刘海保持纯黑）
let sheen = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.14), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 560, y: 620), options: [])

// 刘海：和应用里的 NotchShape 一样，顶部两侧向外弯，底部大圆角
let notch = CGRect(x: 512 - 250, y: 100, width: 500, height: 250)
let t: CGFloat = 44, b: CGFloat = 92
let n = CGMutablePath()
n.move(to: CGPoint(x: notch.minX, y: notch.minY))
n.addQuadCurve(to: CGPoint(x: notch.minX + t, y: notch.minY + t), control: CGPoint(x: notch.minX + t, y: notch.minY))
n.addLine(to: CGPoint(x: notch.minX + t, y: notch.maxY - b))
n.addQuadCurve(to: CGPoint(x: notch.minX + t + b, y: notch.maxY), control: CGPoint(x: notch.minX + t, y: notch.maxY))
n.addLine(to: CGPoint(x: notch.maxX - t - b, y: notch.maxY))
n.addQuadCurve(to: CGPoint(x: notch.maxX - t, y: notch.maxY - b), control: CGPoint(x: notch.maxX - t, y: notch.maxY))
n.addLine(to: CGPoint(x: notch.maxX - t, y: notch.minY + t))
n.addQuadCurve(to: CGPoint(x: notch.maxX, y: notch.minY), control: CGPoint(x: notch.maxX - t, y: notch.minY))
n.closeSubpath()

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 40, color: color(0x000000, 0.45))
ctx.addPath(n)
ctx.setFillColor(color(0x050608))
ctx.fillPath()
ctx.restoreGState()

// 刘海底边一道很细的高光，让它有点立体感
ctx.saveGState()
ctx.addPath(n)
ctx.clip()
let rim = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0), color(0xFFFFFF, 0.06)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(rim, start: CGPoint(x: 512, y: 250), end: CGPoint(x: 512, y: 350), options: [])
ctx.restoreGState()

// 左边的封面：粉紫渐变的小圆角方块
let art = CGRect(x: notch.minX + t + 52, y: 196, width: 104, height: 104)
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: art, cornerWidth: 28, cornerHeight: 28, transform: nil))
ctx.clip()
let artGradient = CGGradient(colorsSpace: space, colors: [color(0xFF6FA8), color(0x9A5BFF)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(artGradient, start: CGPoint(x: art.minX, y: art.minY), end: CGPoint(x: art.maxX, y: art.maxY), options: [])
ctx.restoreGState()

// 右边的音柱：四根高低交错的白色圆头竖条，上下居中（和应用里跳动的音柱一样）
let barHeights: [CGFloat] = [62, 104, 48, 84]
let barWidth: CGFloat = 18, barGap: CGFloat = 16
let barsRight = notch.maxX - t - 58
let barsLeft = barsRight - CGFloat(barHeights.count) * barWidth - CGFloat(barHeights.count - 1) * barGap
let barCenter = art.midY
for (i, h) in barHeights.enumerated() {
    let x = barsLeft + CGFloat(i) * (barWidth + barGap)
    let bar = CGRect(x: x, y: barCenter - h / 2, width: barWidth, height: h)
    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
    ctx.setFillColor(color(0xFFFFFF, 0.92))
    ctx.fillPath()
}
ctx.restoreGState()

// 一圈很细的内描边，和深色背景区分开
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(color(0xFFFFFF, 0.12))
ctx.setLineWidth(3)
ctx.strokePath()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
print("已生成 \(output)")
