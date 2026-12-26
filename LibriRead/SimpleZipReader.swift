import Foundation
import Compression

/// Lightweight pure-Swift ZIP archive reader using Apple's built-in `Compression` framework (zero external deps).
/// Supports Stored (method 0) and Deflate (method 8) entries — covers EPUB, DOCX, and CBZ files.
final class SimpleZipReader {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
    }

    private let data: Data
    let entries: [Entry]
    private let entryMap: [String: Entry]

    init?(url: URL) {
        guard let fileData = try? Data(contentsOf: url, options: .mappedIfSafe), fileData.count >= 22 else {
            return nil
        }
        self.data = fileData
        let parsed = SimpleZipReader.parseCentralDirectory(in: fileData)
        self.entries = parsed
        var map: [String: Entry] = [:]
        for e in parsed {
            map[e.name] = e
        }
        self.entryMap = map
    }

    func entry(named name: String) -> Entry? {
        if let direct = entryMap[name] { return direct }
        if let decoded = name.removingPercentEncoding, let match = entryMap[decoded] { return match }
        return entries.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func readData(for entry: Entry) -> Data? {
        let lh = Int(entry.localHeaderOffset)
        guard lh + 30 <= data.count else { return nil }
        guard readUInt32(at: lh) == 0x04034B50 else { return nil }

        let nameLen = Int(readUInt16(at: lh + 26))
        let extraLen = Int(readUInt16(at: lh + 28))
        let dataStart = lh + 30 + nameLen + extraLen
        let compSize = Int(entry.compressedSize)
        guard dataStart >= 0, dataStart + compSize <= data.count else { return nil }

        if entry.method == 0 {
            return data.subdata(in: dataStart..<(dataStart + compSize))
        } else if entry.method == 8 {
            let compressed = data.subdata(in: dataStart..<(dataStart + compSize))
            return inflateRawDeflate(compressed, expectedSize: Int(entry.uncompressedSize))
        }
        return nil
    }

    private func inflateRawDeflate(_ compressed: Data, expectedSize: Int) -> Data? {
        guard !compressed.isEmpty else { return Data() }
        var bufferSize = max(expectedSize + 64, compressed.count * 4, 4096)
        // Limit insane allocations from corrupt headers
        if bufferSize > 64 * 1024 * 1024 { bufferSize = 64 * 1024 * 1024 }

        for _ in 0..<4 {
            var dst = Data(count: bufferSize)
            let decodedSize = dst.withUnsafeMutableBytes { dstBuf -> Int in
                compressed.withUnsafeBytes { srcBuf -> Int in
                    guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                          let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstPtr, bufferSize,
                        srcPtr, compressed.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decodedSize > 0 && decodedSize < bufferSize {
                dst.count = decodedSize
                return dst
            } else if decodedSize == bufferSize {
                bufferSize *= 2
                if bufferSize > 64 * 1024 * 1024 {
                    dst.count = decodedSize
                    return dst
                }
            } else {
                return nil
            }
        }
        return nil
    }

    private func readUInt16(at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32(at offset: Int) -> UInt32 {
        UInt32(data[offset]) |
            (UInt32(data[offset + 1]) << 8) |
            (UInt32(data[offset + 2]) << 16) |
            (UInt32(data[offset + 3]) << 24)
    }

    private static func parseCentralDirectory(in data: Data) -> [Entry] {
        let count = data.count
        let searchStart = max(0, count - 65558)
        var eocdOffset = -1
        var i = count - 22
        while i >= searchStart {
            if data[i] == 0x50 && data[i + 1] == 0x4B && data[i + 2] == 0x05 && data[i + 3] == 0x06 {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard eocdOffset >= 0, eocdOffset + 20 <= count else { return [] }

        func u16(_ o: Int) -> UInt16 {
            UInt16(data[o]) | (UInt16(data[o + 1]) << 8)
        }
        func u32(_ o: Int) -> UInt32 {
            UInt32(data[o]) | (UInt32(data[o + 1]) << 8) | (UInt32(data[o + 2]) << 16) | (UInt32(data[o + 3]) << 24)
        }

        let totalEntries = Int(u16(eocdOffset + 10))
        let cdOffset = Int(u32(eocdOffset + 16))
        guard cdOffset >= 0, cdOffset < count else { return [] }

        var result: [Entry] = []
        result.reserveCapacity(min(totalEntries, 4096))
        var pos = cdOffset

        for _ in 0..<totalEntries {
            guard pos + 46 <= count, u32(pos) == 0x02014B50 else { break }
            let method = u16(pos + 10)
            let compSize = u32(pos + 20)
            let uncompSize = u32(pos + 24)
            let nameLen = Int(u16(pos + 28))
            let extraLen = Int(u16(pos + 30))
            let commentLen = Int(u16(pos + 32))
            let localOffset = u32(pos + 42)
            let nameStart = pos + 46
            guard nameStart + nameLen <= count else { break }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            if !name.isEmpty && !name.hasSuffix("/") {
                result.append(
                    Entry(
                        name: name,
                        method: method,
                        compressedSize: compSize,
                        uncompressedSize: uncompSize,
                        localHeaderOffset: localOffset
                    )
                )
            }
            pos = nameStart + nameLen + extraLen + commentLen
        }
        return result
    }
}
