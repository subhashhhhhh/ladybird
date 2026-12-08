// TESTER-OWNED. Reads pixels from a PNG (a capture of one app window, from `screencapture -o -l<window-id>`).
//
// Usage:
//   ImageProbe <png> size                       prints "width height" in pixels
//   ImageProbe <png> pixel <x> <y>              prints "r g b" of one pixel
//   ImageProbe <png> bbox <r> <g> <b> [tol]     prints "x y width height" of the pixels of that color (exit 1 if none)
//   ImageProbe <png> count <r> <g> <b> [tol]    prints how many pixels have that color
// With IMAGEPROBE_REGION="x y w h" in the environment, bbox and count look only inside that rectangle of the image.

import AppKit

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

let args = CommandLine.arguments
guard args.count >= 3 else { fail("usage: ImageProbe <png> <command> ...", 2) }
guard let image = NSImage(contentsOfFile: args[1]), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fail("cannot read \(args[1])")
}
let width = cg.width
let height = cg.height
// Draw into a known RGBA layout in sRGB, so colors read back as the page set them.
var pixels = [UInt8](repeating: 0, count: width * height * 4)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fail("no context") }
context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
    let i = (y * width + x) * 4
    return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
}

func matches(_ c: (Int, Int, Int), _ r: Int, _ g: Int, _ b: Int, _ tol: Int) -> Bool {
    abs(c.0 - r) <= tol && abs(c.1 - g) <= tol && abs(c.2 - b) <= tol
}

switch args[2] {
case "size":
    print("\(width) \(height)")
case "pixel":
    guard args.count == 5, let x = Int(args[3]), let y = Int(args[4]), x >= 0, y >= 0, x < width, y < height else { fail("pixel <x> <y> inside the image", 2) }
    let c = rgb(x, y)
    print("\(c.0) \(c.1) \(c.2)")
case "bbox", "count":
    guard args.count >= 6, let r = Int(args[3]), let g = Int(args[4]), let b = Int(args[5]) else { fail("\(args[2]) <r> <g> <b> [tol]", 2) }
    let tol = args.count >= 7 ? Int(args[6]) ?? 8 : 8
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, n = 0
    var x0 = 0, y0 = 0, x1 = width, y1 = height
    if let region = ProcessInfo.processInfo.environment["IMAGEPROBE_REGION"], !region.isEmpty {
        let v = region.split(separator: " ").compactMap { Int($0) }
        guard v.count == 4 else { fail("IMAGEPROBE_REGION must be \"x y w h\"", 2) }
        x0 = max(0, v[0]); y0 = max(0, v[1]); x1 = min(width, v[0] + v[2]); y1 = min(height, v[1] + v[3])
    }
    for y in y0..<max(y0, y1) {
        for x in x0..<max(x0, x1) where matches(rgb(x, y), r, g, b, tol) {
            n += 1
            minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
        }
    }
    if args[2] == "count" { print(n); exit(0) }
    if n == 0 { exit(1) }
    print("\(minX) \(minY) \(maxX - minX + 1) \(maxY - minY + 1)")
default:
    fail("unknown command \(args[2])", 2)
}
