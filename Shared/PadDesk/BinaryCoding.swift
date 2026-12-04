import Foundation

/// 빅엔디언 바이너리 쓰기 도우미 (네트워크 메시지 직렬화용)
struct ByteWriter {
    private(set) var data: Data

    init(capacity: Int = 64) {
        data = Data()
        data.reserveCapacity(capacity)
    }

    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func bool(_ v: Bool) { data.append(v ? 1 : 0) }

    mutating func int<T: FixedWidthInteger>(_ v: T) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    mutating func u16(_ v: UInt16) { int(v) }
    mutating func u32(_ v: UInt32) { int(v) }
    mutating func u64(_ v: UInt64) { int(v) }
    mutating func f32(_ v: Float) { int(v.bitPattern) }

    /// 길이(u32) + 바이트
    mutating func blob(_ d: Data) {
        u32(UInt32(d.count))
        data.append(d)
    }

    /// 길이 없이 그대로 붙임 (메시지 마지막 필드용)
    mutating func raw(_ d: Data) { data.append(d) }

    mutating func string(_ s: String) { blob(Data(s.utf8)) }
}

/// 빅엔디언 바이너리 읽기 도우미
struct ByteReader {
    enum ReadError: Error { case outOfBounds, invalidString }

    let data: Data
    private(set) var offset: Int

    init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    var remaining: Int { data.endIndex - offset }

    mutating func int<T: FixedWidthInteger>(_ type: T.Type = T.self) throws -> T {
        let size = MemoryLayout<T>.size
        guard offset + size <= data.endIndex else { throw ReadError.outOfBounds }
        var v: T = 0
        for i in 0..<size {
            v = (v << 8) | T(data[offset + i])
        }
        offset += size
        return v
    }

    mutating func u8() throws -> UInt8 { try int(UInt8.self) }
    mutating func bool() throws -> Bool { try u8() != 0 }
    mutating func u16() throws -> UInt16 { try int(UInt16.self) }
    mutating func u32() throws -> UInt32 { try int(UInt32.self) }
    mutating func u64() throws -> UInt64 { try int(UInt64.self) }
    mutating func f32() throws -> Float { Float(bitPattern: try u32()) }

    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.endIndex else { throw ReadError.outOfBounds }
        let out = Data(data[offset..<(offset + count)])
        offset += count
        return out
    }

    mutating func blob() throws -> Data { try bytes(Int(try u32())) }

    mutating func rest() -> Data {
        let out = Data(data[offset..<data.endIndex])
        offset = data.endIndex
        return out
    }

    mutating func string() throws -> String {
        guard let s = String(data: try blob(), encoding: .utf8) else { throw ReadError.invalidString }
        return s
    }
}
