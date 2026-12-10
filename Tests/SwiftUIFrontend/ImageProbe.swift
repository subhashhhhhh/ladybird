// TESTER-OWNED. Reads pixels from a PNG (a capture of one app window, from `screencapture -o -l<window-id>`).
//
// Usage:
//   ImageProbe <png> size                       prints "width height" in pixels
//   ImageProbe <png> pixel <x> <y>              prints "r g b" of one pixel
//   ImageProbe <png> bbox <r> <g> <b> [tol]     prints "x y width height" of the pixels of that color (exit 1 if none)
//   ImageProbe <png> count <r> <g> <b> [tol]    prints how many pixels have that color
//   ImageProbe <png> luma                       prints the median luminance (0 black to 255 white) of the pixels
//   ImageProbe <png> common                     prints "r g b percent" of the commonest color (within 6 per channel)
// With IMAGEPROBE_REGION="x y w h" in the environment, bbox, count, luma and common look only inside that rectangle of
// the image. With IMAGEPROBE_REGION_PERCENT="x y w h", the rectangle is given in hundredths of the image's size.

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

// The rectangle to look in: the whole image, or what the environment names.
func region() -> (Int, Int, Int, Int) {
    var x0 = 0, y0 = 0, x1 = width, y1 = height
    let environment = ProcessInfo.processInfo.environment
    if let region = environment["IMAGEPROBE_REGION"], !region.isEmpty {
        let v = region.split(separator: " ").compactMap { Int($0) }
        guard v.count == 4 else { fail("IMAGEPROBE_REGION must be \"x y w h\"", 2) }
        x0 = max(0, v[0]); y0 = max(0, v[1]); x1 = min(width, v[0] + v[2]); y1 = min(height, v[1] + v[3])
    } else if let region = environment["IMAGEPROBE_REGION_PERCENT"], !region.isEmpty {
        let v = region.split(separator: " ").compactMap { Int($0) }
        guard v.count == 4 else { fail("IMAGEPROBE_REGION_PERCENT must be \"x y w h\"", 2) }
        x0 = max(0, width * v[0] / 100); y0 = max(0, height * v[1] / 100)
        x1 = min(width, width * (v[0] + v[2]) / 100); y1 = min(height, height * (v[1] + v[3]) / 100)
    }
    return (x0, y0, max(x0, x1), max(y0, y1))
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
    let (x0, y0, x1, y1) = region()
    for y in y0..<y1 {
        for x in x0..<x1 where matches(rgb(x, y), r, g, b, tol) {
            n += 1
            minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
        }
    }
    if args[2] == "count" { print(n); exit(0) }
    if n == 0 { exit(1) }
    print("\(minX) \(minY) \(maxX - minX + 1) \(maxY - minY + 1)")
case "luma":
    let (x0, y0, x1, y1) = region()
    var histogram = [Int](repeating: 0, count: 256)
    var n = 0
    for y in y0..<y1 {
        for x in x0..<x1 {
            let c = rgb(x, y)
            histogram[(c.0 * 2126 + c.1 * 7152 + c.2 * 722) / 10000] += 1
            n += 1
        }
    }
    guard n > 0 else { fail("empty region") }
    var seen = 0
    for (value, count) in histogram.enumerated() {
        seen += count
        if seen * 2 >= n { print(value); break }
    }
case "common":
    let (x0, y0, x1, y1) = region()
    var counts: [Int: Int] = [:]
    var n = 0
    for y in y0..<y1 {
        for x in x0..<x1 {
            let c = rgb(x, y)
            counts[(c.0 / 6) << 16 | (c.1 / 6) << 8 | (c.2 / 6), default: 0] += 1
            n += 1
        }
    }
    guard n > 0, let best = counts.max(by: { $0.value < $1.value }) else { fail("empty region") }
    // The middle of the commonest cell.
    print("\((best.key >> 16) * 6 + 3) \(((best.key >> 8) & 0xFF) * 6 + 3) \((best.key & 0xFF) * 6 + 3) \(best.value * 100 / n)")
default:
    fail("unknown command \(args[2])", 2)
}
