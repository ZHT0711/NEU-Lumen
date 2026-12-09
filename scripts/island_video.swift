// Decode complete native display frames. No filters, resize, crop, overlay, or synthetic image.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct IslandMovie {
    struct Frame: Codable {
        let index: Int
        let timeValue: Int64
        let timeScale: Int32
    }

    static func fail(_ message: String) -> NSError {
        NSError(domain: "IslandMovie", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard (2...3).contains(args.count) else { throw fail("Expected MOVIE OUTPUT_DIRECTORY [FRAME_INDEX]") }
        let source = AVURLAsset(url: URL(fileURLWithPath: args[0]))
        let duration = try await source.load(.duration).seconds
        let tracks = try await source.loadTracks(withMediaType: .video)
        guard duration.isFinite, duration >= 2, duration <= 45, tracks.count == 1 else {
            throw fail("Missing or out-of-bounds original simulator video")
        }
        let size = try await tracks[0].load(.naturalSize)
        let generator = AVAssetImageGenerator(asset: source)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // Exactly the encoded display pixels; do not transform the track or set maximumSize.
        let count = min(30, Int(ceil(duration * 2)))
        let interval = max(0.5, duration / 30)
        var indices = Array(0..<count)
        if args.count == 3 {
            guard let i = Int(args[2]), indices.contains(i) else { throw fail("Invalid original frame index") }
            indices = [i]
        }
        var frames: [Frame] = []
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        for i in indices {
            let (image, pts) = try await generator.image(at: CMTime(seconds: Double(i) * interval, preferredTimescale: 60_000))
            let url = root.appendingPathComponent(String(format: "frame-%02d.png", i))
            guard image.width == Int(size.width), image.height == Int(size.height), pts.isNumeric,
                  !FileManager.default.fileExists(atPath: url.path),
                  let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw fail("Refusing resized image, invalid timestamp or existing output")
            }
            CGImageDestinationAddImage(dst, image, nil)
            guard CGImageDestinationFinalize(dst) else { throw fail("Could not encode original display frame") }
            frames.append(Frame(index: i, timeValue: pts.value, timeScale: pts.timescale))
        }
        print(String(decoding: try JSONEncoder().encode(frames), as: UTF8.self))
    }
}
