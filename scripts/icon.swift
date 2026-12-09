import AppKit
// Renders the app iconset from assets/brok-bot-icon.svg (the Brok Bot logo) in the macOS icon
// grid: an 824-point rounded-square plate with a 185-point corner in a 1024 canvas, and a soft
// shadow under it. usage: swift scripts/icon.swift <iconset folder>
let path = CommandLine.arguments[1]
let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("assets")
guard let logo = NSImage(contentsOf: assets.appendingPathComponent("brok-bot-icon.svg")) else {
  fatalError("missing assets/brok-bot-icon.svg")
}
try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
let slots = [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"), (256, "128x128@2x"),
             (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")]
for (pixels, label) in slots {
  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  NSGraphicsContext.current?.imageInterpolation = .high
  let canvas = CGFloat(pixels)
  let inset = canvas * 100 / 1024
  let plate = NSRect(x: inset, y: inset, width: canvas - inset * 2, height: canvas - inset * 2)
  let corner = plate.width * 185 / 824
  if pixels >= 64 {
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowBlurRadius = canvas * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -canvas * 0.01)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.black.setFill()
    NSBezierPath(roundedRect: plate, xRadius: corner, yRadius: corner).fill()
    NSGraphicsContext.restoreGraphicsState()
  }
  NSBezierPath(roundedRect: plate, xRadius: corner, yRadius: corner).addClip()
  logo.draw(in: plate)
  NSGraphicsContext.restoreGraphicsState()
  try bitmap.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: path).appendingPathComponent("icon_\(label).png"))
}
