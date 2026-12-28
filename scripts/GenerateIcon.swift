import AppKit

// Usage: swift scripts/GenerateIcon.swift /path/to/output
// Draws the ten macOS icon PNGs; Contents.json remains in the asset catalog.
// The 256x256 image is also the source for Resources/AppIcon.png used by the READMEs.
// This is a manual asset-authoring tool, not part of the app build.
guard CommandLine.arguments.count == 2 else {
  FileHandle.standardError.write(Data("Usage: swift scripts/GenerateIcon.swift <output-directory>\n".utf8))
  exit(64)
}
let folder = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

func icon(compact: Bool) -> NSImage {
  // At Finder sizes, fill the canvas and simplify the panel and list.
  let bounds = compact ? "7 7 86 86" : "0 0 100 100"
  // Fill the entire small canvas to prevent Finder from adding a second frame.
  let origin = compact ? "7" : "7.4"
  let side = compact ? "86" : "85.2"
  let radius = compact ? "14" : "18.6"
  let dashboard = compact ? """
    <path fill="#eff0ea" d="M18 19H41V24H18Z"/>
    <path fill="#c9dfa4" d="M75 18.5H81V24.5H75Z"/>
    <path fill="#1c1f1c" d="M17 30H83V66H17Z"/>
    <path stroke="#5d625b" stroke-width="2" d="M57 30V66"/>
    <path stroke="#eff0ea" stroke-width="4.8" fill="none" d="M24 39L33 48 24 57M36 57H49"/>
    <path fill="#eff0ea" d="M63 40H78V45H63Z"/>
    <path fill="#c9dfa4" d="M63 52H75V57H63Z"/>
    <path fill="#939990" d="M18 73H46V77H18ZM63 73H81V77H63Z"/>
    """ : """
    <path fill="#eff0ea" d="M19 20H38V23.5H19Z"/>
    <path fill="#858981" d="M41 20.5H55V23H41Z"/>
    <path fill="#c9dfa4" d="M76 19.5H80.5V24H76Z"/>
    <rect x="19" y="30" width="62" height="32" rx="1.5" fill="#181a18" stroke="#454943"/>
    <path d="M57 30V62M57 46H81" fill="none" stroke="#454943"/>
    <path d="M27 39L34.5 46 27 53M37 53H48" stroke="#eff0ea" stroke-width="3.4" fill="none"/>
    <path fill="#848780" d="M62 35H70V37H62ZM62 51H69V53H62Z"/>
    <path fill="#eff0ea" d="M62 39H76V42H62Z"/>
    <path fill="#c9dfa4" d="M62 55H73V58H62Z"/>
    <path fill="#959991" d="M19 68H44V70.5H19ZM19 76H39V78.5H19ZM63 68H81V70.5H63ZM67 76H81V78.5H67Z"/>
    <path stroke="#3c403b" stroke-width=".8" d="M19 73.2H81"/>
    """
  let svg = """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="\(bounds)">
      <defs>
        <linearGradient id="surface" x2="0" y2="1">
          <stop stop-color="#232522"/>
          <stop offset=".45" stop-color="#101110"/>
          <stop offset="1" stop-color="#0a0b0a"/>
        </linearGradient>
      </defs>
      <rect x="\(origin)" y="\(origin)" width="\(side)" height="\(side)" rx="\(radius)" fill="url(#surface)"
        stroke="#555951" stroke-width=".8"/>
      \(dashboard)
    </svg>
    """
  guard let image = NSImage(data: Data(svg.utf8)) else { fatalError("Cannot render icon SVG") }
  return image
}

let regular = icon(compact: false)
let small = icon(compact: true)
for (name, size) in [
  ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
  ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
  ("icon_512x512", 512), ("icon_512x512@2x", 1024),
] {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  let image = name.hasPrefix("icon_16x16") || name.hasPrefix("icon_32x32") ? small : regular
  image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
  NSGraphicsContext.restoreGraphicsState()
  try bitmap.representation(using: .png, properties: [:])!.write(
    to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}
