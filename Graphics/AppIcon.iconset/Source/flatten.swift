// Rewrites a PNG in place without an alpha channel (required for iOS, watchOS
// and for the back layer of tvOS / visionOS icons).
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
      let ctx = CGContext(data: nil, width: img.width, height: img.height,
                          bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
else { fatalError("cannot read \(url.path)") }

ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
guard let out = ctx.makeImage(),
      let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
else { fatalError("cannot write \(url.path)") }
CGImageDestinationAddImage(dst, out, nil)
guard CGImageDestinationFinalize(dst) else { fatalError("cannot write \(url.path)") }
