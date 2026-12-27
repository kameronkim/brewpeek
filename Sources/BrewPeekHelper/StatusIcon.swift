import AppKit

enum StatusIcon {
  static func image(updates: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
      NSColor.black.setFill()
      // The same three layers as the inventory header, aligned to the menu bar grid.
      func layer(_ points: [(CGFloat, CGFloat)]) {
        let path = NSBezierPath()
        for (index, point) in points.enumerated() {
          let p = NSPoint(x: point.0, y: point.1)
          if index == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        path.close()
        path.fill()
      }
      layer([(1, 5.5), (9, 1), (17, 5.5), (9, 10)])
      for y: CGFloat in [9, 12.5] {
        layer([(1, y), (3, y - 1), (9, y + 2.3), (15, y - 1), (17, y), (9, y + 4.5)])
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
}
