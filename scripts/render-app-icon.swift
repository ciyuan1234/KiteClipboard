import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 3 else {
    fatalError("Usage: swift render-app-icon.swift Artwork.png AppIcon.icns")
}
let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
    fatalError("Could not load the app icon artwork.")
}

func renderPNG(size: Int) -> Data {
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("Could not allocate the icon canvas.")
    }
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)
    let bounds = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: bounds, cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.addPath(shape)
    context.clip()
    context.setFillColor(red: 0.604, green: 0.555, blue: 0.744, alpha: 1)
    context.fill(bounds)
    context.interpolationQuality = .high
    context.draw(artwork, in: CGRect(x: 12, y: 12, width: 1000, height: 1000))

    let data = NSMutableData()
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Could not create the icon image.")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Could not encode the icon image.") }
    return data as Data
}

func integerData(_ value: Int) -> Data {
    var integer = UInt32(value).bigEndian
    return withUnsafeBytes(of: &integer) { Data($0) }
}

let representations = [
    ("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256),
    ("ic09", 512), ("ic10", 1024), ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)
]
let pngs = Dictionary(uniqueKeysWithValues: Set(representations.map(\.1)).map { ($0, renderPNG(size: $0)) })
var payload = Data()
for (code, size) in representations {
    guard let png = pngs[size] else { fatalError("Missing icon representation.") }
    payload.append(Data(code.utf8))
    payload.append(integerData(png.count + 8))
    payload.append(png)
}
var icon = Data("icns".utf8)
icon.append(integerData(payload.count + 8))
icon.append(payload)
try icon.write(to: output, options: .atomic)
