import AppKit

final class StatusIcon {
  private enum State { case idle, checking, updates }

  private weak var button: NSStatusBarButton?
  private var state: State?
  private var timer: Timer?
  private static let frames = (0..<12).map { image(.checking, angle: Double($0) * .pi / 6) }

  init(button: NSStatusBarButton) { self.button = button }

  deinit { timer?.invalidate() }

  func update(checking: Bool, updates: Bool) {
    let next: State = checking ? .checking : (updates ? .updates : .idle)
    guard state != next else { return }
    state = next
    timer?.invalidate()
    timer = nil

    guard next == .checking else {
      button?.image = Self.image(next)
      return
    }

    // Template frames keep the badge legible on both light and dark menu bars.
    let frames = Self.frames
    var index = 0
    button?.image = frames[index]
    let animation = Timer(timeInterval: 1.0 / Double(frames.count), repeats: true) { [weak button] _ in
      index = (index + 1) % frames.count
      button?.image = frames[index]
    }
    RunLoop.main.add(animation, forMode: .common)
    timer = animation
  }

  private static func image(_ state: State, angle: CGFloat = 0) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
      NSColor.black.setFill()
      let mark = monogram()
      var scale = CGAffineTransform(scaleX: 18.0 / 28, y: 18.0 / 28)
      if let path = mark.copy(using: &scale), let context = NSGraphicsContext.current?.cgContext {
        context.addPath(path)
        context.fillPath(using: .evenOdd)
      }

      if state != .idle {
        let badge = NSRect(x: 13, y: 0, width: 5, height: 5)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setBlendMode(.clear)
        NSBezierPath(ovalIn: badge.insetBy(dx: -1.5, dy: -1.5)).fill()
        NSGraphicsContext.restoreGraphicsState()

        if state == .checking, let context = NSGraphicsContext.current?.cgContext {
          let lineWidth: CGFloat = 1.3
          context.setStrokeColor(NSColor.black.cgColor)
          context.setLineWidth(lineWidth)
          context.setLineCap(.round)
          context.addArc(center: CGPoint(x: badge.midX, y: badge.midY), radius: (badge.width - lineWidth) / 2,
            startAngle: angle, endAngle: angle + 4.2, clockwise: false)
          context.strokePath()
        } else {
          NSBezierPath(ovalIn: badge).fill()
        }
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  // Use the inventory header’s 28-point grid for all menu bar states.
  private static func monogram() -> CGPath {
    let path = CGMutablePath()
    func curve(_ cx: CGFloat, _ cy: CGFloat, _ x: CGFloat, _ y: CGFloat) {
      path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
    }

    path.move(to: CGPoint(x: 1, y: 4))
    path.addLine(to: CGPoint(x: 8, y: 4))
    curve(16, 4, 16, 10)
    curve(16, 13, 13, 14)
    curve(16.5, 15, 16.5, 19)
    curve(16.5, 25, 9, 25)
    path.addLine(to: CGPoint(x: 1, y: 25))
    path.closeSubpath()

    path.move(to: CGPoint(x: 5, y: 8))
    path.addLine(to: CGPoint(x: 5, y: 12.5))
    path.addLine(to: CGPoint(x: 8, y: 12.5))
    curve(12, 12.5, 12, 10.2)
    curve(12, 8, 8, 8)
    path.closeSubpath()

    path.move(to: CGPoint(x: 5, y: 16))
    path.addLine(to: CGPoint(x: 5, y: 21))
    path.addLine(to: CGPoint(x: 9, y: 21))
    curve(12.5, 21, 12.5, 18.5)
    curve(12.5, 16, 9, 16)
    path.closeSubpath()

    path.move(to: CGPoint(x: 15, y: 4))
    path.addLine(to: CGPoint(x: 20, y: 4))
    curve(27.5, 4, 27.5, 11)
    curve(27.5, 18, 20, 18)
    path.addLine(to: CGPoint(x: 21.5, y: 18))
    path.addLine(to: CGPoint(x: 21.5, y: 25))
    path.addLine(to: CGPoint(x: 18, y: 25))
    path.addLine(to: CGPoint(x: 18, y: 14))
    path.addLine(to: CGPoint(x: 20, y: 14))
    curve(23.5, 14, 23.5, 11)
    curve(23.5, 8, 20, 8)
    path.addLine(to: CGPoint(x: 17.5, y: 8))
    curve(17, 5.5, 15, 4)
    path.closeSubpath()
    return path
  }
}
