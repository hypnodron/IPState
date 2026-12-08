import AppKit
import ImageIO

enum VolumeIconError: Error {
    case cannotRender
    case cannotWrite
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: volume-icon.swift app.icns output.icns\n", stderr)
    exit(2)
}

let driveIconPath = "/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/Removable.icns"
guard let driveIcon = NSImage(contentsOfFile: driveIconPath),
      let appIcon = NSImage(contentsOfFile: CommandLine.arguments[1]) else {
    fputs("Could not load the macOS drive icon or the app icon.\n", stderr)
    exit(1)
}

func renderDrive(size: Int, driveIcon: NSImage, appIcon: NSImage) throws -> CGImage {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw VolumeIconError.cannotRender }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    let scale = CGFloat(size) / 512
    context.cgContext.scaleBy(x: scale, y: scale)
    context.imageInterpolation = .high

    driveIcon.draw(in: NSRect(x: 0, y: 0, width: 512, height: 512))
    // Center the badge over the arrow on the drive face.
    appIcon.draw(in: NSRect(x: 138, y: 166, width: 236, height: 236))
    guard let image = bitmap.cgImage else { throw VolumeIconError.cannotRender }
    return image
}

let sizes = [1024, 512, 256, 128, 64, 32, 16]
let output = URL(fileURLWithPath: CommandLine.arguments[2])
guard let destination = CGImageDestinationCreateWithURL(output as CFURL, "com.apple.icns" as CFString,
                                                        sizes.count, nil) else { throw VolumeIconError.cannotWrite }
for size in sizes {
    CGImageDestinationAddImage(destination, try renderDrive(size: size, driveIcon: driveIcon, appIcon: appIcon), nil)
}
guard CGImageDestinationFinalize(destination) else { throw VolumeIconError.cannotWrite }
