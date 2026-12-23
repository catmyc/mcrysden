import Foundation
import AVFoundation
import ImageIO
import Compression
import simd
import UniformTypeIdentifiers

enum AnimationExportFormat: String {
    case gif, apng, mp4
}

enum AnimationExportError: LocalizedError {
    case noFrames, invalidSize, renderFailed(Error?), encodeFailed, avFoundationFailed(Error?)

    var errorDescription: String? {
        switch self {
        case .noFrames:
            return "There are no frames to export."
        case .invalidSize:
            return "The animation is too large. It can have up to \(AnimationExporter.maxFrameCount) frames, "
                + "\(AnimationExporter.maxTotalPixels / 1_000_000) million pixels in each frame, "
                + "and 1 to 600 frames per second."
        case .renderFailed(let cause):
            return cause?.localizedDescription ?? "A frame could not be drawn."
        case .encodeFailed:
            return "The animation could not be written."
        case .avFoundationFailed(let cause):
            return cause?.localizedDescription ?? "The movie could not be written."
        }
    }
}

enum AnimationExporter {
    static let maxFrameCount = 1000
    static let maxDimension = 16_384
    static let maxTotalPixels = 16_000_000

    /// Temporary output path in the destination's directory so replacement is
    /// on the same filesystem (and therefore atomic). Writing the temp file in
    /// `NSTemporaryDirectory()` and then moving/deleting across volumes turned
    /// the previous "atomic" overwrite into a delete-then-move data-loss window.
    fileprivate static func temporarySibling(of url: URL, tag: String) -> URL {
        url.deletingLastPathComponent()
            .appendingPathComponent("mcrysden-\(tag)-\(UUID().uuidString).\(url.pathExtension)")
    }

    /// Install a completed temporary file at `url`, preserving any existing
    /// destination until replacement is guaranteed.
    fileprivate static func installTemporaryFile(_ tempURL: URL, at url: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try fm.replaceItem(at: url, withItemAt: tempURL, backupItemName: nil,
                               options: [], resultingItemURL: nil)
        } else {
            try fm.moveItem(at: tempURL, to: url)
        }
    }

    static func export(frames: [Scene], camera: Camera?, size: CGSize, fps: Int,
                       format: AnimationExportFormat, to url: URL) throws {
        try export(frameCount: frames.count, camera: camera, size: size, fps: fps, format: format, to: url) {
            frames[$0]
        }
    }

    /// Writes an animation. `scene` is asked for one frame at a time, in order, so that a long
    /// trajectory never has to be in memory as a whole.
    static func export(frameCount: Int, camera: Camera?, size: CGSize, fps: Int,
                       format: AnimationExportFormat, to url: URL,
                       scene: @escaping (Int) throws -> Scene) throws {
        guard frameCount > 0 else { throw AnimationExportError.noFrames }
        guard fps >= 1, fps <= 600 else { throw AnimationExportError.invalidSize }
        guard frameCount <= maxFrameCount else { throw AnimationExportError.invalidSize }
        let rw = size.width.rounded(), rh = size.height.rounded()
        guard rw.isFinite, rh.isFinite, rw >= 1, rh >= 1,
              rw <= CGFloat(maxDimension), rh <= CGFloat(maxDimension),
              rw <= CGFloat(Int.max), rh <= CGFloat(Int.max) else {
            throw AnimationExportError.invalidSize
        }
        let width = Int(rw), height = Int(rh)
        let pixels = width.multipliedReportingOverflow(by: height)
        guard !pixels.overflow, pixels.partialValue <= maxTotalPixels else {
            throw AnimationExportError.invalidSize
        }
        var renderer: Renderer?
        var fixedCamera = camera
        let image: (Int) throws -> CGImage = { index in
            let frame = try scene(index)
            // The first frame decides for all, or the picture would jump when the structure changes its size.
            let camera = fixedCamera ?? frame.defaultCamera()
            fixedCamera = camera
            let picture = try PngExporter.render(scene: frame, camera: camera, size: size, reusing: &renderer)
            let labels = SceneLabels.forPicture(of: frame, camera: camera, size: size)
            return try PngExporter.composite(labels: labels, onto: picture)
        }
        switch format {
        case .gif: try exportGIF(frameCount: frameCount, fps: fps, to: url, image: image)
        case .apng: try ApngWriter.write(frameCount: frameCount, width: width, height: height, fps: fps,
                                         to: url, render: image)
        case .mp4: try exportMP4(frameCount: frameCount, width: width, height: height, fps: fps, to: url, image: image)
        }
    }

    // MARK: - GIF (ImageIO)

    private static func exportGIF(frameCount: Int, fps: Int, to url: URL,
                                  image: (Int) throws -> CGImage) throws {
        // Write to a temp file first; only on successful finalize do we atomically
        // move temp→final so a failed encode leaves any pre-existing file intact.
        let tempURL = temporarySibling(of: url, tag: "gif")
        var moved = false
        defer { if moved == false { try? FileManager.default.removeItem(at: tempURL) } }
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, UTType.gif.identifier as CFString,
                                                         frameCount, nil) else {
            throw AnimationExportError.encodeFailed
        }
        // GIF-specific properties MUST be nested under kCGImagePropertyGIFDictionary
        // (top-level keys are ignored by ImageIO). Setting loop count here forces
        // the animated GIF89a header rather than the static GIF87a one.
        let gifProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
        CGImageDestinationSetProperties(dest, gifProps as CFDictionary)
        let delay = Double(fps > 0 ? fps : 10)
        let frameProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / delay]]
        for index in 0..<frameCount {
            CGImageDestinationAddImage(dest, try image(index), frameProps as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { throw AnimationExportError.encodeFailed }
        try installTemporaryFile(tempURL, at: url)
        moved = true
    }

    // MARK: - MP4 (AVFoundation)

    private static func exportMP4(frameCount: Int, width w: Int, height h: Int, fps: Int, to url: URL,
                                  image: @escaping (Int) throws -> CGImage) throws {
        // Write to a temp file first; only on successful finishWriting do we
        // atomically move temp→final so a failed encode leaves any pre-existing
        // file intact. (Previously the final URL was deleted BEFORE encoding,
        // which destroyed the original on mid-stream failure.)
        let tempURL = temporarySibling(of: url, tag: "mp4")
        var moved = false
        defer { if moved == false { try? FileManager.default.removeItem(at: tempURL) } }
        let writer = try AVAssetWriter(outputURL: tempURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
            ])
        guard writer.canAdd(input) else { throw AnimationExportError.encodeFailed }
        writer.add(input)
        guard writer.startWriting() else { throw AnimationExportError.encodeFailed }
        writer.startSession(atSourceTime: .zero)
        do {
            try append(frameCount: frameCount, width: w, height: h, fps: fps,
                       to: input, adaptor: adaptor, writer: writer, image: image)
        } catch {
            writer.cancelWriting()
            throw error
        }
        let done = DispatchSemaphore(value: 0)
        var finishError: Error?
        writer.finishWriting {
            if writer.status == .failed, let error = writer.error { finishError = error }
            done.signal()
        }
        done.wait()
        if let finishError { throw AnimationExportError.avFoundationFailed(finishError) }
        guard writer.status == .completed else { throw AnimationExportError.encodeFailed }
        try installTemporaryFile(tempURL, at: url)
        moved = true
    }

    /// Draws the frames and hands them to the encoder as fast as it takes them. Stops at the first
    /// frame that fails.
    private static func append(frameCount: Int, width: Int, height: Int, fps: Int, to input: AVAssetWriterInput,
                               adaptor: AVAssetWriterInputPixelBufferAdaptor, writer: AVAssetWriter,
                               image: @escaping (Int) throws -> CGImage) throws {
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        var index = 0
        var failure: Error?
        let finished = DispatchSemaphore(value: 0)
        // AVFoundation calls the block again whenever it can take more, until the input is
        // marked as finished.
        input.requestMediaDataWhenReady(on: DispatchQueue(label: "mcrysden.movie-export")) {
            while input.isReadyForMoreMediaData {
                guard index < frameCount, failure == nil else {
                    input.markAsFinished()
                    finished.signal()
                    return
                }
                do {
                    let time = CMTimeMultiply(frameDuration, multiplier: Int32(index))
                    guard let buffer = MP4PixelBuffer.from(cg: try image(index), width: width, height: height),
                          adaptor.append(buffer, withPresentationTime: time) else {
                        throw AnimationExportError.avFoundationFailed(writer.error)
                    }
                } catch {
                    failure = error
                }
                index += 1
            }
        }
        finished.wait()
        if let failure { throw failure }
    }
}

enum MP4PixelBuffer {
    static func from(cg: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return nil
        }
        // Both a bitmap context and a pixel buffer start with the top row, so nothing is flipped.
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}

// MARK: - APNG writer

enum ApngWriter {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    static func write(frameCount: Int, width: Int, height: Int, fps: Int,
                      to url: URL, render: (Int) throws -> CGImage) throws {
        guard width > 0, height > 0, frameCount > 0,
              fps >= 1, fps <= 600,
              frameCount <= AnimationExporter.maxFrameCount,
              width <= AnimationExporter.maxDimension, height <= AnimationExporter.maxDimension else {
            throw AnimationExportError.invalidSize
        }
        let pixels = width.multipliedReportingOverflow(by: height)
        guard pixels.overflow == false, pixels.partialValue <= AnimationExporter.maxTotalPixels else {
            throw AnimationExportError.invalidSize
        }
        // Stream directly to a sibling temp file. The previous NSMutableData
        // implementation accumulated the entire encoded animation in memory
        // even though it rendered one frame at a time.
        let tempURL = AnimationExporter.temporarySibling(of: url, tag: "apng")
        var moved = false
        defer { if moved == false { try? FileManager.default.removeItem(at: tempURL) } }
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
            throw AnimationExportError.encodeFailed
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: tempURL)
        } catch {
            throw AnimationExportError.encodeFailed
        }
        do {
            try handle.write(contentsOf: Data(ApngWriter.signature))
            // IHDR: 13-byte payload, serialized as big-endian bytes to avoid struct
            // alignment padding corrupting the wire format.
            try writeChunk(to: handle, type: "IHDR",
                           data: Data(ihdrBytes(width: width, height: height)))
            // acTL: num_frames, num_plays
            try writeChunk(to: handle, type: "acTL",
                           data: Data(actlBytes(numFrames: UInt32(frameCount), numPlays: 0)))
            // APNG spec: fcTL and fdAT chunks share one sequence-number space.
            // Frame 0: fcTL seq=0, then for frame i>=1: fcTL seq=2i-1, fdAT seq=2i.
            // IDAT (first frame) carries no sequence number. Delay = 1/fps seconds.
            let delayNum: UInt16 = 1
            let delayDen = fps > 0 ? UInt16(fps) : 1
            var seq = 0
            for i in 0..<frameCount {
                let isFirst = i == 0
                let cg = try render(i)
                let frameData = try frameRowData(cg: cg, width: width, height: height)
                let deflated = try deflate(frameData)
                try writeChunk(to: handle, type: "fcTL", data: Data(fcTLBytes(
                    sequenceNumber: UInt32(seq),
                    width: UInt32(width), height: UInt32(height),
                    xOffset: 0, yOffset: 0,
                    delayNum: delayNum, delayDen: delayDen,
                    disposeOp: 0, blendOp: 0)))
                seq += 1
                // IDAT for first frame (carries no sequence number), fdAT for rest.
                if isFirst {
                    try writeChunk(to: handle, type: "IDAT", data: deflated)
                } else {
                    let fdat = fdATData(sequenceNumber: UInt32(seq), frameData: deflated)
                    try writeChunk(to: handle, type: "fdAT", data: fdat)
                    seq += 1
                }
            }
            try writeChunk(to: handle, type: "IEND", data: Data())
            try handle.close()
            try AnimationExporter.installTemporaryFile(tempURL, at: url)
            moved = true
        } catch {
            try? handle.close()
            throw error
        }
    }

    private static func frameRowData(cg: CGImage, width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            throw AnimationExportError.encodeFailed
        }
        // Prepend a 0 filter byte per scanline; CGImage is top-left origin so rows are in order.
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var result = Data(capacity: (width * 4 + 1) * height)
        for y in 0..<height {
            result.append(0) // filter type: none
            let rowStart = y * width * 4
            result.append(contentsOf: bytes[rowStart..<rowStart + width * 4])
        }
        return result
    }

    private static func writeChunk(to handle: FileHandle, type: String, data: Data) throws {
        let typeBytes = Data(type.utf8)
        var length = UInt32(data.count).bigEndian
        try handle.write(contentsOf: Data(bytes: &length, count: 4))
        try handle.write(contentsOf: typeBytes)
        if data.isEmpty == false {
            try handle.write(contentsOf: data)
        }
        // CRC over type + data, updated incrementally so large payloads are
        // never copied into a second NSMutableData/Data buffer.
        var crc = crc32Continue(0xFFFFFFFF, typeBytes)
        crc = crc32Continue(crc, data)
        crc ^= 0xFFFFFFFF
        var crcBE = crc.bigEndian
        try handle.write(contentsOf: Data(bytes: &crcBE, count: 4))
    }

    // MARK: - Chunk payload serializers (big-endian wire bytes)

    private static func ihdrBytes(width: Int, height: Int) -> [UInt8] {
        [
            UInt8((width >> 24) & 0xFF), UInt8((width >> 16) & 0xFF),
            UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF),
            UInt8((height >> 24) & 0xFF), UInt8((height >> 16) & 0xFF),
            UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF),
            8, 6, 0, 0, 0, // bit depth 8, color type 6 (RGBA), compression/filter/interlace 0
        ]
    }

    private static func actlBytes(numFrames: UInt32, numPlays: UInt32) -> [UInt8] {
        be32(numFrames) + be32(numPlays)
    }

    private static func fcTLBytes(sequenceNumber: UInt32, width: UInt32, height: UInt32,
                                  xOffset: UInt32, yOffset: UInt32,
                                  delayNum: UInt16, delayDen: UInt16,
                                  disposeOp: UInt8, blendOp: UInt8) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(26)
        bytes.append(contentsOf: be32(sequenceNumber))
        bytes.append(contentsOf: be32(width))
        bytes.append(contentsOf: be32(height))
        bytes.append(contentsOf: be32(xOffset))
        bytes.append(contentsOf: be32(yOffset))
        bytes.append(contentsOf: be16(delayNum))
        bytes.append(contentsOf: be16(delayDen))
        bytes.append(disposeOp)
        bytes.append(blendOp)
        return bytes
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
    private static func be16(_ v: UInt16) -> [UInt8] {
        [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func fdATData(sequenceNumber: UInt32, frameData: Data) -> Data {
        var result = Data()
        var seq = sequenceNumber.bigEndian
        result.append(Data(bytes: &seq, count: 4))
        result.append(frameData)
        return result
    }

    // MARK: - Compression

    /// Compresses to the zlib format that PNG requires. Apple's encoder writes only the compressed
    /// blocks, without the header and the checksum around them.
    private static func deflate(_ input: Data) throws -> Data {
        // Data that cannot be compressed is stored in blocks of up to 64 kB with 5 bytes added to each.
        let capacity = input.count + input.count / 4096 + 1024
        var blocks = [UInt8](repeating: 0, count: capacity)
        let written = input.withUnsafeBytes { source -> Int in
            guard let base = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(&blocks, capacity, base, input.count, nil, COMPRESSION_ZLIB)
        }
        guard written > 0 else { throw AnimationExportError.encodeFailed }
        var result = Data([0x78, 0x9C])
        result.append(contentsOf: blocks[0..<written])
        result.append(contentsOf: be32(adler32(input)))
        return result
    }

    private static func adler32(_ data: Data) -> UInt32 {
        var low: UInt32 = 1
        var high: UInt32 = 0
        data.withUnsafeBytes { bytes in
            for byte in bytes {
                low = (low + UInt32(byte)) % 65521
                high = (high + low) % 65521
            }
        }
        return (high << 16) | low
    }

    // MARK: - CRC32 (table-based)

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32Continue(_ seed: UInt32, _ data: Data) -> UInt32 {
        var crc = seed
        data.withUnsafeBytes { bytes in
            for byte in bytes {
                let idx = Int((crc ^ UInt32(byte)) & 0xFF)
                crc = crcTable[idx] ^ (crc >> 8)
            }
        }
        return crc
    }
}
