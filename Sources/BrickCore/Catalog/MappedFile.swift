import Foundation

/// A read-only memory map of a file. Its pages are clean and file-backed, so the OS can evict them
/// under memory pressure without counting them against the app's footprint.
public final class MappedFile: @unchecked Sendable { // immutable after init
    public let base: UnsafeRawPointer
    public let count: Int

    public init(url: URL) throws {
        let fd = open(url.path(percentEncoded: false), O_RDONLY)
        guard fd >= 0 else { throw BrickLink.CatalogError.cannotOpen(url, errno: errno) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw BrickLink.CatalogError.cannotOpen(url, errno: errno) }
        count = Int(st.st_size)
        guard count > 0, count < Int(UInt32.max) else { throw BrickLink.CatalogError.corrupt("file size \(count) is out of range") }
        guard let ptr = mmap(nil, count, PROT_READ, MAP_PRIVATE, fd, 0), ptr != MAP_FAILED else {
            throw BrickLink.CatalogError.cannotOpen(url, errno: errno)
        }
        base = UnsafeRawPointer(ptr)
    }

    deinit { munmap(UnsafeMutableRawPointer(mutating: base), count) }

    /// Hints how the map will be read (`MADV_SEQUENTIAL`, `MADV_RANDOM`, ...).
    public func advise(_ advice: Int32) {
        madvise(UnsafeMutableRawPointer(mutating: base), count, advice)
    }

    @inline(__always) public func load<T: FixedWidthInteger>(_ offset: Int, as: T.Type = T.self) -> T {
        T(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: T.self))
    }

    /// Decodes a UTF-8 string prefixed by its byte count (u32; `0xffffffff` = empty) at `offset`.
    public func utf8String(at offset: Int) -> String {
        let count = load(offset, as: UInt32.self)
        guard count != .max, count > 0 else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: base + offset + 4, count: Int(count)), as: UTF8.self)
    }
}
