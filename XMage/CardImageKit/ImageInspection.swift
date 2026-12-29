import Foundation

public enum ImageInspector {
    public static func inspect(_ data: Data) throws -> ImageInspection {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else {
            throw CardImageError.invalidImage("File is too short to contain an image header.")
        }

        if bytes.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) {
            guard bytes.count >= 24 else { throw CardImageError.invalidImage("Truncated PNG header.") }
            let width = Int(readUInt32BE(bytes, at: 16))
            let height = Int(readUInt32BE(bytes, at: 20))
            return try validated(width: width, height: height, format: .png)
        }

        if bytes[0] == 0xff && bytes[1] == 0xd8 {
            let dimensions = try jpegDimensions(bytes)
            return try validated(width: dimensions.0, height: dimensions.1, format: .jpeg)
        }

        if bytes.count >= 20,
           String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
           String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP" {
            let chunk = String(bytes: bytes[12..<16], encoding: .ascii) ?? ""
            switch chunk {
            case "VP8X":
                guard bytes.count >= 30 else { throw CardImageError.invalidImage("Truncated VP8X header.") }
                let width = 1 + readUInt24LE(bytes, at: 24)
                let height = 1 + readUInt24LE(bytes, at: 27)
                return try validated(width: width, height: height, format: .webp)
            case "VP8 ":
                guard bytes.count >= 30,
                      bytes[23] == 0x9d, bytes[24] == 0x01, bytes[25] == 0x2a else {
                    throw CardImageError.invalidImage("Malformed lossy WebP frame header.")
                }
                let width = (Int(bytes[26]) | (Int(bytes[27]) << 8)) & 0x3fff
                let height = (Int(bytes[28]) | (Int(bytes[29]) << 8)) & 0x3fff
                return try validated(width: width, height: height, format: .webp)
            case "VP8L":
                guard bytes.count >= 25, bytes[20] == 0x2f else {
                    throw CardImageError.invalidImage("Malformed lossless WebP frame header.")
                }
                let b1 = Int(bytes[21])
                let b2 = Int(bytes[22])
                let b3 = Int(bytes[23])
                let b4 = Int(bytes[24])
                let width = 1 + b1 + ((b2 & 0x3f) << 8)
                let height = 1 + ((b2 >> 6) | (b3 << 2) | ((b4 & 0x0f) << 10))
                return try validated(width: width, height: height, format: .webp)
            default:
                throw CardImageError.invalidImage("Unsupported WebP bitstream chunk: \(chunk).")
            }
        }

        if bytes.count >= 10 && (
            bytes[0..<6].elementsEqual(Array("GIF87a".utf8)) ||
            bytes[0..<6].elementsEqual(Array("GIF89a".utf8))
        ) {
            let width = Int(bytes[6]) | (Int(bytes[7]) << 8)
            let height = Int(bytes[8]) | (Int(bytes[9]) << 8)
            return try validated(width: width, height: height, format: .gif)
        }

        throw CardImageError.unsupportedImageFormat
    }

    private static func validated(
        width: Int,
        height: Int,
        format: ImageFormat
    ) throws -> ImageInspection {
        guard width > 0, height > 0 else {
            throw CardImageError.invalidImage("Image dimensions must be positive.")
        }
        guard width <= 100_000, height <= 100_000 else {
            throw CardImageError.invalidImage("Image dimensions are implausibly large.")
        }
        return ImageInspection(width: width, height: height, format: format)
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readUInt24LE(_ bytes: [UInt8], at offset: Int) -> Int {
        Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8) | (Int(bytes[offset + 2]) << 16)
    }

    private static func jpegDimensions(_ bytes: [UInt8]) throws -> (Int, Int) {
        var index = 2
        let startOfFrameMarkers: Set<UInt8> = [
            0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7,
            0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf
        ]

        while index + 3 < bytes.count {
            guard bytes[index] == 0xff else { index += 1; continue }
            while index < bytes.count && bytes[index] == 0xff { index += 1 }
            guard index < bytes.count else { break }
            let marker = bytes[index]
            index += 1

            if marker == 0xd9 || marker == 0xda { break }
            if marker == 0x01 || (0xd0...0xd7).contains(marker) { continue }
            guard index + 1 < bytes.count else { break }

            let segmentLength = Int(bytes[index]) << 8 | Int(bytes[index + 1])
            guard segmentLength >= 2, index + segmentLength <= bytes.count else {
                throw CardImageError.invalidImage("Malformed JPEG segment.")
            }

            if startOfFrameMarkers.contains(marker) {
                guard segmentLength >= 7 else { throw CardImageError.invalidImage("Truncated JPEG frame header.") }
                let height = Int(bytes[index + 3]) << 8 | Int(bytes[index + 4])
                let width = Int(bytes[index + 5]) << 8 | Int(bytes[index + 6])
                return (width, height)
            }
            index += segmentLength
        }

        throw CardImageError.invalidImage("JPEG dimensions were not found.")
    }
}
