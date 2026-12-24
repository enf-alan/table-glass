import Compression
import Foundation
import zlib

/// The checksum of ZIP and GZIP files.
struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { start in
        (0..<8).reduce(UInt32(start)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    private var state: UInt32 = 0xFFFF_FFFF
    var value: UInt32 { ~state }

    mutating func add(_ data: Data) {
        Self.table.withUnsafeBufferPointer { table in
            var now = state
            for byte in data { now = table[Int((now ^ UInt32(byte)) & 0xFF)] ^ (now >> 8) }
            state = now
        }
    }
}

private extension Data {
    mutating func put(_ value: UInt16) { append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8)]) }
    mutating func put(_ value: UInt32) { put(UInt16(value & 0xFFFF)); put(UInt16(value >> 16)) }
}

/// One stream of packed bytes, written as it comes: the part ZIP and GZIP have in common.
private final class Deflater {
    private(set) var crc = CRC32()
    private(set) var plainSize = 0
    private(set) var packedSize = 0
    private var filter: OutputFilter?

    init(to write: @escaping (Data) throws -> Void) throws {
        filter = try OutputFilter(.compress, using: .zlib) { [weak self] data in
            guard let data else { return }
            self?.packedSize += data.count
            try write(data)
        }
    }

    func add(_ data: Data) throws {
        guard !data.isEmpty else { return }
        crc.add(data)
        plainSize += data.count
        try filter?.write(data)
    }

    func end() throws { try filter?.finalize() }
}

/// A file packed with gzip, written piece by piece.
final class GzipFile {
    private let handle: FileHandle
    private let packed: Deflater

    init(_ handle: FileHandle) throws {
        self.handle = handle
        try handle.write(contentsOf: Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF]))
        packed = try Deflater { try handle.write(contentsOf: $0) }
    }

    /// The bytes in a gzip file, all its parts; `nil` when it is damaged or not whole.
    static func unpacked(_ file: Data) -> Data? {
        let size = 1 << 18
        let room = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { room.deallocate() }
        // The size of a chunk of input is a 32-bit number.
        let most = 1 << 30
        return file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data? in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return nil }
            var stream = z_stream()
            // 16 more than the largest window: the header and the checksum of gzip.
            guard inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
            defer { inflateEnd(&stream) }
            var out = Data()
            var at = 0
            while true {
                let given = min(most, bytes.count - at)
                stream.next_in = UnsafeMutablePointer(mutating: base + at)
                stream.avail_in = UInt32(given)
                stream.next_out = room
                stream.avail_out = UInt32(size)
                let status = inflate(&stream, Z_NO_FLUSH)
                let used = given - Int(stream.avail_in)
                let made = size - Int(stream.avail_out)
                at += used
                out.append(room, count: made)
                if status == Z_STREAM_END {
                    if at == bytes.count { return out }
                    guard inflateReset(&stream) == Z_OK else { return nil }
                } else if status != Z_OK || (used == 0 && made == 0) {
                    return nil
                }
            }
        }
    }

    func write(_ data: Data) throws { try packed.add(data) }

    func end() throws {
        try packed.end()
        var tail = Data()
        tail.put(packed.crc.value)
        tail.put(UInt32(truncatingIfNeeded: packed.plainSize))
        try handle.write(contentsOf: tail)
    }
}

/// A ZIP archive, one entry after another; each entry is packed while it is written.
final class ZipFile {
    private struct Entry {
        let name: String
        let offset: UInt64
        var crc: UInt32 = 0
        var packed = 0
        var plain = 0
    }

    struct TooLarge: LocalizedError {
        var errorDescription: String? { "The file would be larger than 4 GB, which this format cannot hold. Export as CSV instead." }
    }

    private let handle: FileHandle
    private var entries: [Entry] = []
    private var packed: Deflater?
    private static let limit = Int(UInt32.max)

    init(_ handle: FileHandle) { self.handle = handle }

    private func head(_ entry: Entry, central: Bool) -> Data {
        let name = Data(entry.name.utf8)
        var out = Data()
        out.put(central ? UInt32(0x0201_4B50) : 0x0403_4B50)
        if central { out.put(UInt16(20)) }
        out.put(UInt16(20))
        out.put(UInt16(0x0800)) // Names are UTF-8.
        out.put(UInt16(8)) // Deflate.
        out.put(UInt16(0))
        out.put(UInt16(0x0021)) // 1 January 1980: the archive's own times say nothing here.
        out.put(entry.crc)
        out.put(UInt32(entry.packed))
        out.put(UInt32(entry.plain))
        out.put(UInt16(name.count))
        out.put(UInt16(0))
        if central {
            for _ in 0..<3 { out.put(UInt16(0)) }
            out.put(UInt32(0))
            out.put(UInt32(entry.offset))
        }
        return out + name
    }

    func begin(_ name: String) throws {
        let entry = Entry(name: name, offset: try handle.offset())
        guard entry.offset <= UInt64(Self.limit) else { throw TooLarge() }
        entries.append(entry)
        try handle.write(contentsOf: head(entry, central: false))
        let handle = handle
        packed = try Deflater { try handle.write(contentsOf: $0) }
    }

    func write(_ data: Data) throws { try packed?.add(data) }

    /// Closes the entry: its sizes are known now and go into the place left for them.
    func endEntry() throws {
        guard let packed, var entry = entries.popLast() else { return }
        try packed.end()
        guard packed.plainSize <= Self.limit, packed.packedSize <= Self.limit else { throw TooLarge() }
        entry.crc = packed.crc.value
        entry.packed = packed.packedSize
        entry.plain = packed.plainSize
        entries.append(entry)
        self.packed = nil
        let end = try handle.offset()
        try handle.seek(toOffset: entry.offset)
        try handle.write(contentsOf: head(entry, central: false))
        try handle.seek(toOffset: end)
    }

    func add(_ name: String, _ text: String) throws {
        try begin(name)
        try write(Data(text.utf8))
        try endEntry()
    }

    func end() throws {
        let start = try handle.offset()
        guard start <= UInt64(Self.limit) else { throw TooLarge() }
        var list = Data()
        for entry in entries { list += head(entry, central: true) }
        let size = list.count
        list.put(UInt32(0x0605_4B50))
        list.put(UInt32(0))
        list.put(UInt16(entries.count))
        list.put(UInt16(entries.count))
        list.put(UInt32(size))
        list.put(UInt32(start))
        list.put(UInt16(0))
        try handle.write(contentsOf: list)
    }
}
