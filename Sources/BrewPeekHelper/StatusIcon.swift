import AppKit

enum StatusIcon {
  static func image(updates: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
      NSColor.black.setFill()
      let mark = monogram()
      var scale = CGAffineTransform(scaleX: 18.0 / 28, y: 18.0 / 28)
      if let path = mark.copy(using: &scale), let context = NSGraphicsContext.current?.cgContext {
        context.addPath(path)
        context.fillPath(using: .evenOdd)
      }

      if updates {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setBlendMode(.clear)
        NSBezierPath(ovalIn: NSRect(x: 11.5, y: -1.5, width: 8, height: 8)).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSBezierPath(ovalIn: NSRect(x: 13, y: 0, width: 5, height: 5)).fill()
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  // Use the inventory header’s 28-point grid for both menu bar states.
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
