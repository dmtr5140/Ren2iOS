import Foundation
import zlib

struct RpycInspectionResult {
    enum Format: String {
        case rpc2
        case legacy
        case unknown
    }

    let format: Format
    let pyMajor: Int?
    let scriptVersion: Int?
    let protocolVersion: Int?
    let engineGuess: String
    let error: String?
}

/// Safe Ren'Py .rpyc inspector (RENPY RPC2 + legacy) using bounded zlib inflate and a non-executing pickle opcode scanner.
enum RpycInspector {
    static let rpc2Magic = Data("RENPY RPC2".utf8)
    static let rpc2HeaderSize = 46
    static let maxDecompressedBytes = 64 * 1024 * 1024  // 64 MiB zip-bomb limit

    /// Parses the archive index offset from an RPA-3.0 / RPA-2.0 header line.
    static func parseRpaIndexOffset(headerData: Data) -> UInt64? {
        guard let nlIdx = headerData.firstIndex(of: 0x0A) else { return nil }
        guard let line = String(data: headerData.subdata(in: 0..<nlIdx), encoding: .ascii) else {
            return nil
        }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, (parts[0] == "RPA-3.0" || parts[0] == "RPA-2.0") else {
            return nil
        }
        return UInt64(parts[1], radix: 16)
    }

    /// Inspects a zlib-compressed RPA index buffer to infer Python major version (2 vs 3).
    static func inspectRpaIndex(compressedIndex: Data) -> Int? {
        guard let decompressed = try? safeZlibDecompress(compressedIndex, maxBytes: maxDecompressedBytes) else {
            return nil
        }
        let scan = scanPickleOpcodes(decompressed)
        if let proto = scan.protocolVersion, proto >= 3 {
            return 3
        }
        return scan.pyMajor
    }

    static func inspect(data: Data) -> RpycInspectionResult {
        guard !data.isEmpty else {
            return RpycInspectionResult(
                format: .unknown,
                pyMajor: nil,
                scriptVersion: nil,
                protocolVersion: nil,
                engineGuess: "unknown",
                error: "Empty .rpyc data"
            )
        }

        let format: RpycInspectionResult.Format
        let compressedSlot1: Data

        if data.starts(with: rpc2Magic) {
            format = .rpc2
            guard data.count >= rpc2HeaderSize else {
                return RpycInspectionResult(
                    format: format,
                    pyMajor: nil,
                    scriptVersion: nil,
                    protocolVersion: nil,
                    engineGuess: "unknown",
                    error: "Truncated RENPY RPC2 header"
                )
            }
            var foundSlot1: (start: Int, length: Int)?
            for i in 0..<3 {
                let off = 10 + 12 * i
                let slot = readUInt32LE(data, offset: off)
                let start = readUInt32LE(data, offset: off + 4)
                let length = readUInt32LE(data, offset: off + 8)
                if slot == 1 {
                    foundSlot1 = (Int(start), Int(length))
                    break
                }
            }
            guard let s1 = foundSlot1,
                  s1.start >= rpc2HeaderSize,
                  s1.length > 0,
                  s1.start + s1.length <= data.count
            else {
                return RpycInspectionResult(
                    format: format,
                    pyMajor: nil,
                    scriptVersion: nil,
                    protocolVersion: nil,
                    engineGuess: "unknown",
                    error: "Slot 1 missing or out of bounds"
                )
            }
            compressedSlot1 = data.subdata(in: s1.start..<(s1.start + s1.length))
        } else {
            format = .legacy
            compressedSlot1 = data
        }

        let decompressed: Data
        do {
            decompressed = try safeZlibDecompress(compressedSlot1, maxBytes: maxDecompressedBytes)
        } catch {
            return RpycInspectionResult(
                format: format,
                pyMajor: nil,
                scriptVersion: nil,
                protocolVersion: nil,
                engineGuess: "unknown",
                error: error.localizedDescription
            )
        }

        let scan = scanPickleOpcodes(decompressed)
        let guess: String
        switch scan.pyMajor {
        case 3: guess = "8.x"
        case 2: guess = "7.x"
        default: guess = "unknown"
        }

        return RpycInspectionResult(
            format: format,
            pyMajor: scan.pyMajor,
            scriptVersion: scan.scriptVersion,
            protocolVersion: scan.protocolVersion,
            engineGuess: guess,
            error: nil
        )
    }

    static func safeZlibDecompress(_ compressed: Data, maxBytes: Int = maxDecompressedBytes) throws -> Data {
        guard !compressed.isEmpty else {
            throw NSError(domain: "RpycInspector", code: 1, userInfo: [NSLocalizedDescriptionKey: "Empty compressed stream"])
        }
        var stream = z_stream()
        let initRc = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initRc == Z_OK else {
            throw NSError(domain: "RpycInspector", code: Int(initRc), userInfo: [NSLocalizedDescriptionKey: "inflateInit failed"])
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = compressed.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(compressed.count)

            while true {
                let rc: Int32 = buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxBytes {
                        return Z_MEM_ERROR
                    }
                    output.append(contentsOf: buffer[0..<produced])
                }
                if rc == Z_STREAM_END {
                    return Z_OK
                }
                if rc != Z_OK {
                    return rc
                }
                if stream.avail_in == 0 && produced == 0 {
                    return Z_DATA_ERROR
                }
            }
        }

        if status == Z_MEM_ERROR {
            throw NSError(domain: "RpycInspector", code: 2, userInfo: [NSLocalizedDescriptionKey: "Decompressed stream exceeds 64 MiB limit"])
        }
        guard status == Z_OK else {
            throw NSError(domain: "RpycInspector", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "zlib inflate failed (\(status))"])
        }
        return output
    }

    struct PickleScanSummary {
        var pyMajor: Int?
        var scriptVersion: Int?
        var protocolVersion: Int?
    }

    /// Walks pickle opcodes safely without instantiating objects or importing modules.
    static func scanPickleOpcodes(_ data: Data) -> PickleScanSummary {
        var summary = PickleScanSummary()
        var pos = 0
        let count = data.count
        var py2Hits = 0
        var py3Hits = 0
        var sawVersionKeyRecently = false
        var opLimit = 2_000_000

        func readLine() -> String? {
            guard pos < count else { return nil }
            let start = pos
            while pos < count && data[pos] != 0x0A {
                pos += 1
            }
            let end = pos
            if pos < count { pos += 1 }
            return String(data: data.subdata(in: start..<end), encoding: .utf8)
        }

        while pos < count && opLimit > 0 {
            opLimit -= 1
            let op = data[pos]
            pos += 1

            switch op {
            case 0x80:  // PROTO
                guard pos < count else { break }
                let proto = Int(data[pos])
                pos += 1
                summary.protocolVersion = proto
                if proto >= 3 { py3Hits += 2 }

            case 0x95:  // FRAME (8 bytes)
                guard pos + 8 <= count else { pos = count; break }
                pos += 8
                py3Hits += 1

            case 0x2E:  // STOP '.'
                pos = count

            case 0x8C:  // SHORT_BINUNICODE
                py3Hits += 1
                guard pos < count else { pos = count; break }
                let len = Int(data[pos]); pos += 1
                guard pos + len <= count else { pos = count; break }
                let s = String(data: data.subdata(in: pos..<(pos + len)), encoding: .utf8)
                pos += len
                sawVersionKeyRecently = (s == "version")

            case 0x8D:  // BINUNICODE8
                py3Hits += 1
                guard pos + 8 <= count else { pos = count; break }
                let len = Int(min(UInt64(Int.max), readUInt64LE(data, offset: pos)))
                pos += 8
                guard len >= 0, pos + len <= count else { pos = count; break }
                if len == 7 {
                    let s = String(data: data.subdata(in: pos..<(pos + 7)), encoding: .utf8)
                    sawVersionKeyRecently = (s == "version")
                } else {
                    sawVersionKeyRecently = false
                }
                pos += len

            case 0x58:  // BINUNICODE 'X'
                guard pos + 4 <= count else { pos = count; break }
                let len = Int(readUInt32LE(data, offset: pos))
                pos += 4
                guard len >= 0, pos + len <= count else { pos = count; break }
                if len == 7 {
                    let s = String(data: data.subdata(in: pos..<(pos + 7)), encoding: .utf8)
                    sawVersionKeyRecently = (s == "version")
                } else {
                    sawVersionKeyRecently = false
                }
                pos += len

            case 0x56:  // UNICODE 'V'
                let s = readLine()
                sawVersionKeyRecently = (s == "version")

            case 0x55:  // SHORT_BINSTRING 'U'
                py2Hits += 1
                guard pos < count else { pos = count; break }
                let len = Int(data[pos]); pos += 1
                guard pos + len <= count else { pos = count; break }
                let s = String(data: data.subdata(in: pos..<(pos + len)), encoding: .isoLatin1)
                pos += len
                sawVersionKeyRecently = (s == "version")

            case 0x54:  // BINSTRING 'T'
                py2Hits += 1
                guard pos + 4 <= count else { pos = count; break }
                let len = Int(readUInt32LE(data, offset: pos))
                pos += 4
                guard len >= 0, pos + len <= count else { pos = count; break }
                if len == 7 {
                    let s = String(data: data.subdata(in: pos..<(pos + 7)), encoding: .isoLatin1)
                    sawVersionKeyRecently = (s == "version")
                } else {
                    sawVersionKeyRecently = false
                }
                pos += len

            case 0x53:  // STRING 'S'
                py2Hits += 1
                let s = readLine() ?? ""
                sawVersionKeyRecently = (s == "'version'" || s == "\"version\"")

            case 0x43:  // SHORT_BINBYTES 'C'
                py3Hits += 1
                guard pos < count else { pos = count; break }
                let len = Int(data[pos]); pos += 1
                pos = min(count, pos + len)
                sawVersionKeyRecently = false

            case 0x42:  // BINBYTES 'B'
                py3Hits += 1
                guard pos + 4 <= count else { pos = count; break }
                let len = Int(readUInt32LE(data, offset: pos))
                pos += 4
                guard len >= 0, pos + len <= count else { pos = count; break }
                pos += len
                sawVersionKeyRecently = false

            case 0x8E, 0x96:  // BINBYTES8 / BYTEARRAY8
                py3Hits += 1
                guard pos + 8 <= count else { pos = count; break }
                let len = Int(min(UInt64(Int.max), readUInt64LE(data, offset: pos)))
                pos += 8
                guard len >= 0, pos + len <= count else { pos = count; break }
                pos += len
                sawVersionKeyRecently = false

            case 0x93, 0x94, 0x97, 0x98:  // STACK_GLOBAL, MEMOIZE, NEXT_BUFFER, READONLY_BUFFER
                py3Hits += 1

            case 0x63:  // GLOBAL 'c'
                let mod = readLine() ?? ""
                _ = readLine()
                if mod == "__builtin__" || mod == "copy_reg" || mod == "cPickle" {
                    py2Hits += 2
                } else if mod == "builtins" || mod == "copyreg" {
                    py3Hits += 2
                }
                sawVersionKeyRecently = false

            case 0x69:  // INST 'i' (2 newline args)
                _ = readLine()
                _ = readLine()
                sawVersionKeyRecently = false

            case 0x4A:  // BININT 'J'
                guard pos + 4 <= count else { pos = count; break }
                let val = Int(Int32(bitPattern: readUInt32LE(data, offset: pos)))
                pos += 4
                if sawVersionKeyRecently && summary.scriptVersion == nil {
                    summary.scriptVersion = val
                }
                sawVersionKeyRecently = false

            case 0x4B:  // BININT1 'K'
                guard pos < count else { pos = count; break }
                let val = Int(data[pos]); pos += 1
                if sawVersionKeyRecently && summary.scriptVersion == nil {
                    summary.scriptVersion = val
                }
                sawVersionKeyRecently = false

            case 0x4D:  // BININT2 'M'
                guard pos + 2 <= count else { pos = count; break }
                let val = Int(UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8))
                pos += 2
                if sawVersionKeyRecently && summary.scriptVersion == nil {
                    summary.scriptVersion = val
                }
                sawVersionKeyRecently = false

            case 0x49, 0x4C:  // INT 'I', LONG 'L'
                if let line = readLine(),
                   let val = Int(line.trimmingCharacters(in: CharacterSet(charactersIn: "L \r"))),
                   sawVersionKeyRecently,
                   summary.scriptVersion == nil
                {
                    summary.scriptVersion = val
                }
                sawVersionKeyRecently = false

            case 0x46, 0x50, 0x67, 0x70:  // FLOAT, PERSID, GET, PUT
                _ = readLine()
                sawVersionKeyRecently = false

            case 0x47:  // BINFLOAT 'G'
                guard pos + 8 <= count else { pos = count; break }
                pos += 8
                sawVersionKeyRecently = false

            case 0x8A:  // LONG1
                guard pos < count else { pos = count; break }
                let len = Int(data[pos]); pos += 1
                guard pos + len <= count else { pos = count; break }
                if sawVersionKeyRecently && summary.scriptVersion == nil && len > 0 && len <= 8 {
                    var val: Int64 = 0
                    for i in 0..<len {
                        val |= Int64(data[pos + i]) << (8 * i)
                    }
                    summary.scriptVersion = Int(val)
                }
                pos += len
                sawVersionKeyRecently = false

            case 0x8B:  // LONG4
                guard pos + 4 <= count else { pos = count; break }
                let len = Int(Int32(bitPattern: readUInt32LE(data, offset: pos)))
                pos += 4
                guard len >= 0, pos + len <= count else { pos = count; break }
                pos += len
                sawVersionKeyRecently = false

            case 0x68, 0x71, 0x82:  // BINGET, BINPUT, EXT1
                guard pos < count else { pos = count; break }
                pos += 1

            case 0x83:  // EXT2
                guard pos + 2 <= count else { pos = count; break }
                pos += 2

            case 0x6A, 0x72, 0x84:  // LONG_BINGET, LONG_BINPUT, EXT4
                guard pos + 4 <= count else { pos = count; break }
                pos += 4

            default:
                // 0-arg structural opcodes (MARK, EMPTY_DICT, SETITEM, SETITEMS, TUPLE, etc.)
                break
            }
        }

        if py3Hits > 0 && py2Hits == 0 {
            summary.pyMajor = 3
        } else if py2Hits > 0 && py3Hits == 0 {
            summary.pyMajor = 2
        } else if py3Hits > py2Hits {
            summary.pyMajor = 3
        } else if py2Hits > py3Hits {
            summary.pyMajor = 2
        }

        return summary
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, offset: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 {
            v |= UInt64(data[offset + i]) << (8 * i)
        }
        return v
    }
}
