#!/usr/bin/env swift

import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate-icon.swift <AppIcon.appiconset>\n", stderr)
    exit(2)
}

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let menuBarDirectory = outputDirectory.deletingLastPathComponent()
    .appendingPathComponent("MenuBarIcon.imageset", isDirectory: true)
let outputs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

// Both sources are original artwork for typeshit. The app icon SVG already
// holds its rounded tile; the menu bar mark is black on transparent, so macOS
// can tint it as a template image for either menu bar appearance.
let sourceDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("icon-source", isDirectory: true)
guard let appIcon = NSImage(contentsOf: sourceDirectory.appendingPathComponent("typeshit-icon.svg")),
      let menuBarMark = NSImage(contentsOf: sourceDirectory.appendingPathComponent("typeshit-menubar.svg")) else {
    fputs("Missing icon sources in \(sourceDirectory.path)\n", stderr)
    exit(1)
}

func drawIcon(size: Int, menuBar: Bool = false) throws -> Data {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bitmapFormat: [],
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "typeshitIcon", code: 1)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    defer { NSGraphicsContext.restoreGraphicsState() }

    let canvasRect = NSRect(x: 0, y: 0, width: size, height: size)
    (menuBar ? menuBarMark : appIcon).draw(in: canvasRect)

    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "typeshitIcon", code: 2)
    }
    return png
}

try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
for (name, size) in outputs {
    try drawIcon(size: size).write(to: outputDirectory.appendingPathComponent(name), options: .atomic)
}

try FileManager.default.createDirectory(at: menuBarDirectory, withIntermediateDirectories: true)
for (name, size) in [("menu-bar.png", 22), ("menu-bar@2x.png", 44)] {
    try drawIcon(size: size, menuBar: true).write(to: menuBarDirectory.appendingPathComponent(name), options: .atomic)
}
