// Draws the system symbols that the app uses, white on clear and eight times their size, for laptop.html.
//   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift symbols.swift OUT_DIR
import AppKit
let out = CommandLine.arguments[1], S: CGFloat = 8
let list: [(String, String, CGFloat, NSFont.Weight)] =
  ["square.grid.2x2", "list.bullet.rectangle", "person.3", "list.bullet.indent", "rectangle.split.3x1", "shippingbox", "arrow.triangle.merge", "book.closed", "paperclip", "gauge", "tray", "key", "doc.text",
   "slider.horizontal.3", "externaldrive", "checkmark.shield", "magnifyingglass", "bubble.left", "play.circle", "flag.checkered", "wrench.and.screwdriver", "arrow.triangle.swap", "checklist", "checkmark.seal", "play.rectangle",
   "questionmark.circle.fill", "exclamationmark.triangle"].map { ($0, $0, 10, .regular) }
  + [("pause.fill", "pause.fill", 9, .bold), ("stop.fill", "stop.fill", 9, .bold), ("folder", "folder", 11, .medium), ("safari", "safari", 11, .medium), ("arrow.clockwise", "arrow.clockwise", 11, .medium),
     ("square.and.arrow.up", "square.and.arrow.up", 9, .bold), ("exclamationmark.triangle.fill", "exclamationmark.triangle.fill", 9, .bold), ("plus", "plus", 10, .bold), ("plus.rail", "plus", 12, .semibold), ("chevron.down", "chevron.down", 12, .semibold),
     ("chevron.up.chevron.down", "chevron.up.chevron.down", 8, .bold)]
var sizes: [String: [CGFloat]] = [:]
for (file, name, size, weight) in list {
  guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size * S, weight: weight)) else { fatalError("no symbol \(name)") }
  let w = Int(img.size.width.rounded(.up)), h = Int(img.size.height.rounded(.up)), r = NSRect(x: 0, y: 0, width: w, height: h)
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep); img.draw(in: r); NSColor.white.set(); r.fill(using: .sourceAtop); NSGraphicsContext.restoreGraphicsState()
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(file).png")); sizes[file] = [CGFloat(w) / S, CGFloat(h) / S, size]
}
try! JSONSerialization.data(withJSONObject: sizes, options: [.sortedKeys]).write(to: URL(fileURLWithPath: "\(out)/symbols.json")); print(sizes.count, "symbols")
