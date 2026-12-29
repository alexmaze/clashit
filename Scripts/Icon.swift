import AppKit

@main
struct IconExporter {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var cache: [Int: Data] = [:]
        for size in [16, 32, 128, 256, 512] {
            for scale in 1...2 {
                let pixels = size * scale
                let data =
                    cache[pixels] ?? NSBitmapImageRep(cgImage: IconArtwork.render(pixels: pixels))
                    .representation(using: .png, properties: [:])!
                cache[pixels] = data
                let suffix = scale == 2 ? "@2x" : ""
                try data.write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
            }
        }
    }
}
