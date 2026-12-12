#!/usr/bin/env swift
// Build the macOS icon from the supplied artwork using native image tooling.
import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    fputs("\(message)\n", stderr)
    exit(1)
}

let arguments = CommandLine.arguments
if arguments.count < 3 || arguments.count > 4 {
    fail("Usage: make-app-icon.swift <source-image> <output-directory> [preview.png]")
}
let sourceURL = URL(fileURLWithPath: arguments[1])
let outputURL = URL(fileURLWithPath: arguments[2], isDirectory: true)
let previewURL = arguments.count == 4 ? URL(fileURLWithPath: arguments[3]) : nil
let fileManager = FileManager.default
try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: true)

guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
    fail("Cannot decode source artwork")
}

func context(_ width: Int, _ height: Int) -> CGContext {
    guard let result = CGContext(data: nil, width: width, height: height,
                                 bitsPerComponent: 8, bytesPerRow: width * 4,
                                 space: colorSpace,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fail("Cannot allocate image context")
    }
    result.interpolationQuality = .high
    return result
}

func png(_ image: CGImage, _ url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fail("Cannot write \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    if !CGImageDestinationFinalize(destination) { fail("Cannot finish \(url.path)") }
}

// Detect the opaque tile bounding box on a dark background and inset slightly
// so no dark background pixels bleed into the anti-aliased edge.
let w = image.width
let h = image.height
var pixels = [UInt8](repeating: 0, count: w * h * 4)
let probe = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
probe.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

func brightness(_ x: Int, _ y: Int) -> Int {
    let i = (y * w + x) * 4
    return (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
}

var minX = w, maxX = 0, minY = h, maxY = 0
for y in 0..<h {
    for x in 0..<w {
        if brightness(x, y) > 50 {
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
    }
}
guard maxX > minX + 100 && maxY > minY + 100 else {
    fail("Could not detect artwork bounds")
}

let inset: CGFloat = 4
let sourceBounds = CGRect(
    x: CGFloat(minX) + inset,
    y: CGFloat(minY) + inset,
    width: CGFloat(maxX - minX + 1) - inset * 2,
    height: CGFloat(maxY - minY + 1) - inset * 2
)

// Apple HIG macOS icon optical body: 824x824 centered on a 1024x1024 canvas
// with a standard ~22.37% rounded-square corner radius and subtle drop shadow.
let master = context(1024, 1024)
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let cornerRadius: CGFloat = 185
let bodyPath = CGPath(roundedRect: body, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

let scaleX = body.width / sourceBounds.width
let scaleY = body.height / sourceBounds.height
let scale = max(scaleX, scaleY)
let drawW = CGFloat(w) * scale
let drawH = CGFloat(h) * scale
let drawX = body.midX - sourceBounds.midX * scale
let drawY = body.midY - (CGFloat(h) - sourceBounds.midY) * scale

master.saveGState()
master.addPath(bodyPath)
master.clip()
master.draw(image, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
master.restoreGState()
guard let cutout = master.makeImage() else { fail("Cannot render icon cutout") }

let ciContext = CIContext(options: [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace])
let silhouette = CIImage(cgImage: cutout)
let shadow = silhouette.applyingFilter("CIColorMatrix", parameters: [
    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
    "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.24),
]).applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 10])
    .transformed(by: CGAffineTransform(translationX: 0, y: -8))
guard let icon = ciContext.createCGImage(silhouette.composited(over: shadow),
                                         from: CGRect(x: 0, y: 0, width: 1024, height: 1024),
                                         format: .RGBA8, colorSpace: colorSpace) else {
    fail("Cannot render icon shadow")
}
png(icon, outputURL.appendingPathComponent("AppIcon.png"))

let iconset = outputURL.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? fileManager.removeItem(at: iconset)
try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: iconset) }

var sizes: [Int: CGImage] = [:]
for points in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let pixels = points * density
        let resized: CGImage
        if let cached = sizes[pixels] {
            resized = cached
        } else {
            let filter = CIFilter(name: "CILanczosScaleTransform")!
            filter.setValue(CIImage(cgImage: icon), forKey: kCIInputImageKey)
            filter.setValue(Double(pixels) / 1024, forKey: kCIInputScaleKey)
            filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
            guard let output = filter.outputImage,
                  let result = ciContext.createCGImage(output,
                    from: CGRect(x: 0, y: 0, width: pixels, height: pixels),
                    format: .RGBA8, colorSpace: colorSpace) else { fail("Cannot resize icon") }
            resized = result
            sizes[pixels] = resized
        }
        let suffix = density == 2 ? "@2x" : ""
        png(resized, iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", "-o", outputURL.appendingPathComponent("AppIcon.icns").path, iconset.path]
try iconutil.run()
iconutil.waitUntilExit()
if iconutil.terminationStatus != 0 { fail("iconutil failed") }

if let previewURL {
    let preview = context(1400, 820)
    for (index, background) in [NSColor(srgbRed: 0.94, green: 0.94, blue: 0.96, alpha: 1),
                                 NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1)].enumerated() {
        let x = CGFloat(index * 700)
        preview.setFillColor(background.cgColor)
        preview.fill(CGRect(x: x, y: 0, width: 700, height: 820))
        preview.draw(icon, in: CGRect(x: x + 94, y: 240, width: 512, height: 512))
        var cursor = x + 80
        for pixels in [128, 64, 32, 16] {
            preview.draw(sizes[pixels]!, in: CGRect(x: cursor, y: 90, width: CGFloat(pixels), height: CGFloat(pixels)))
            cursor += CGFloat(pixels + 42)
        }
    }
    png(preview.makeImage()!, previewURL)
}
print("Generated AppIcon.png and AppIcon.icns in \(outputURL.path)")
