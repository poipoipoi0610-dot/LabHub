import Foundation
import ImageIO
import UniformTypeIdentifiers

// From the repository root:
// swift macos/Artwork/DrawIcon.swift macos/LabHub.icns
struct IconError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct Artwork {
    let filename: String
    let variant: String
    // The optical bounds of each approved 1254 px painting, inset beyond its old rim.
    let crop: CGRect
    let base: CGColor
}

func normalizedPNG(_ artwork: Artwork, in directory: URL) throws -> Data {
    let master = directory.appendingPathComponent(artwork.filename)
    guard let source = CGImageSourceCreateWithURL(master as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width == 1254, image.height == 1254,
          let crop = image.cropping(to: artwork.crop),
          let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw IconError(message: "Cannot read the approved 1254 × 1254 artwork at \(master.path).")
    }
    // The standard macOS grid leaves 100 transparent pixels around an opaque tile.
    // Keeping this outline clean prevents Finder from adding another rounded plate.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    context.addPath(CGPath(roundedRect: tile, cornerWidth: 185.4, cornerHeight: 185.4, transform: nil))
    context.clip()
    context.setFillColor(artwork.base)
    context.fill(tile)
    context.interpolationQuality = .high
    context.draw(crop, in: tile)

    let data = NSMutableData()
    guard let icon = context.makeImage(),
          let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
        throw IconError(message: "Cannot encode \(artwork.filename).")
    }
    CGImageDestinationAddImage(writer, icon, nil)
    guard CGImageDestinationFinalize(writer) else { throw IconError(message: "Cannot write \(artwork.filename).") }
    return data as Data
}

func writeSizes(from png: Data, variant: String, to iconset: URL) throws {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil) else {
        throw IconError(message: "Cannot read the prepared \(variant) artwork.")
    }
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let suffix = scale == 1 ? "" : "@2x"
            let url = iconset.appendingPathComponent("\(variant)_\(points)x\(points)\(suffix).png")
            if pixels == 1024 {
                try png.write(to: url)
                continue
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  image.width == pixels, image.height == pixels,
                  let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw IconError(message: "Cannot render \(url.lastPathComponent).")
            }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { throw IconError(message: "Cannot write \(url.lastPathComponent).") }
        }
    }
}

do {
    let args = CommandLine.arguments
    guard (2...3).contains(args.count) else {
        throw IconError(message: "Usage: swift DrawIcon.swift <destination.icns> [runtime-png-directory]")
    }
    let artwork = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let files = FileManager.default
    let temporary = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let iconset = temporary.appendingPathComponent("LabHub.iconset")
    try files.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: temporary) }
    let destination = URL(fileURLWithPath: args[1])
    let output = args.count == 3 ? URL(fileURLWithPath: args[2], isDirectory: true)
                                 : destination.deletingLastPathComponent().appendingPathComponent("LabHubIcon.icon/Assets", isDirectory: true)
    try files.createDirectory(at: output, withIntermediateDirectories: true)

    let variants = [
        Artwork(filename: "LabHub.png", variant: "icon", crop: CGRect(x: 105, y: 135, width: 1032, height: 1038),
                base: CGColor(red: 0.94, green: 0.94, blue: 0.95, alpha: 1)),
        Artwork(filename: "LabHub-Dark.png", variant: "dark", crop: CGRect(x: 121, y: 135, width: 998, height: 1010),
                base: CGColor(red: 0.105, green: 0.105, blue: 0.12, alpha: 1))
    ]
    for variant in variants {
        let png = try normalizedPNG(variant, in: artwork)
        try writeSizes(from: png, variant: variant.variant, to: iconset)
        try png.write(to: output.appendingPathComponent(variant.filename), options: .atomic)
    }

    // iconutil recognizes icon_ and dark_ families inside the same iconset.
    let archive = temporary.appendingPathComponent("LabHub.icns")
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", iconset.path, "-o", archive.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw IconError(message: "iconutil failed.") }
    try Data(contentsOf: archive).write(to: destination, options: .atomic)
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
