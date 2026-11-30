import Compression
import Foundation

/// Streams a .gz file to a plain file (guides can be 100+ MB unpacked, so never in memory)
enum Gzip {
    static func isGzip(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let b = (try? h.read(upToCount: 2)) ?? Data()
        return b.count == 2 && b[b.startIndex] == 0x1f && b[b.startIndex + 1] == 0x8b
    }

    static func decompress(_ src: URL, to dst: URL) throws {
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let output = try FileHandle(forWritingTo: dst)
        defer { try? output.close() }

        // gzip header (RFC 1952), then raw DEFLATE
        let head = [UInt8]((try input.read(upToCount: 10)) ?? Data())
        guard head.count == 10, head[0] == 0x1f, head[1] == 0x8b, head[2] == 8 else { throw AppError("The guide file isn't a valid .gz file") }
        let flags = head[3]
        var offset: UInt64 = 10
        if flags & 4 != 0 {
            try input.seek(toOffset: offset)
            let x = [UInt8]((try input.read(upToCount: 2)) ?? Data())
            guard x.count == 2 else { throw AppError("The guide file is damaged") }
            offset += 2 + (UInt64(x[0]) | UInt64(x[1]) << 8)
        }
        func skipZeroTerminated() throws {
            try input.seek(toOffset: offset)
            while let b = try input.read(upToCount: 1), b.count == 1 {
                offset += 1
                if b[b.startIndex] == 0 { break }
            }
        }
        if flags & 8 != 0 { try skipZeroTerminated() }
        if flags & 16 != 0 { try skipZeroTerminated() }
        if flags & 2 != 0 { offset += 2 }
        try input.seek(toOffset: offset)

        let size = 1 << 16
        let srcBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { srcBuf.deallocate(); dstBuf.deallocate(); stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw AppError("Couldn't unpack the guide file")
        }
        defer { compression_stream_destroy(stream) }
        stream.pointee.src_ptr = UnsafePointer(srcBuf)
        stream.pointee.src_size = 0
        stream.pointee.dst_ptr = dstBuf
        stream.pointee.dst_size = size

        var eof = false
        while true {
            if stream.pointee.src_size == 0 && !eof {
                let chunk = (try input.read(upToCount: size)) ?? Data()
                if chunk.isEmpty { eof = true }
                chunk.copyBytes(to: srcBuf, count: chunk.count)
                stream.pointee.src_ptr = UnsafePointer(srcBuf)
                stream.pointee.src_size = chunk.count
            }
            let status = compression_stream_process(stream, eof ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
            let produced = size - stream.pointee.dst_size
            if produced > 0 {
                output.write(Data(bytes: dstBuf, count: produced))
                stream.pointee.dst_ptr = dstBuf
                stream.pointee.dst_size = size
            }
            if status == COMPRESSION_STATUS_END { break }
            if status == COMPRESSION_STATUS_ERROR { throw AppError("The guide file is damaged") }
            if eof && produced == 0 && stream.pointee.src_size == 0 { break }   // truncated file: keep what we have
        }
    }
}
