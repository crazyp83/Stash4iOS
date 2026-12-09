import Foundation
import zlib

/// Gzip for the debug-log attachment. The mail body stays plain text.
enum StashGzip {
    static func compress(_ input: Data) -> Data? {
        var stream = z_stream()
        let status = deflateInit2_(
            &stream,
            Int32(Z_DEFAULT_COMPRESSION),
            Int32(Z_DEFLATED),
            Int32(MAX_WBITS) + 16,
            8,
            Int32(Z_DEFAULT_STRATEGY),
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(input.count))) + 32
        var destination = Data(count: max(bound, 64))
        let result: Int32 = input.withUnsafeBytes { rawIn in
            destination.withUnsafeMutableBytes { rawOut in
                if input.isEmpty {
                    stream.next_in = nil
                    stream.avail_in = 0
                } else {
                    stream.next_in = UnsafeMutablePointer(mutating: rawIn.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = uInt(input.count)
                }
                stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(rawOut.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END else { return nil }
        destination.count = Int(stream.total_out)
        return destination
    }
}
