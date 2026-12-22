import Combine
import Foundation
import UIKit
import zlib

enum GameImportError: LocalizedError {
    case securityScopeDenied
    case unsupported7z
    case invalidArchive(String)
    case zipSlipDetected(String)
    case noGameContentFound
    case noSavesFound

    var errorDescription: String? {
        switch self {
        case .securityScopeDenied:
            return LocalizationManager.translateSync(
                "Нет доступа к выбранному файлу или папке (Security-Scoped access denied).",
                "No access to the selected file or folder (Security-Scoped access denied)."
            )
        case .unsupported7z:
            return LocalizationManager.translateSync(
                "Формат .7z не поддерживается внутри iOS-приложения. Распакуй архив или перепакуй в .zip.",
                ".7z archives are not supported inside the iOS app. Extract it or repackage as .zip."
            )
        case .invalidArchive(let reason):
            return LocalizationManager.translateSync(
                "Не удалось прочитать архив: \(reason)",
                "Failed to read archive: \(reason)"
            )
        case .zipSlipDetected(let path):
            return LocalizationManager.translateSync(
                "Обнаружен небезопасный путь в архиве (Zip Slip): \(path)",
                "Unsafe path detected inside archive (Zip Slip): \(path)"
            )
        case .noGameContentFound:
            return LocalizationManager.translateSync(
                "В выбранном источнике не найдены файлы Ren'Py (.rpyc / .rpa / game/).",
                "No Ren'Py files (.rpyc / .rpa / game/) were found in the selected source."
            )
        case .noSavesFound:
            return LocalizationManager.translateSync(
                "В выбранном файле или папке не найдено сохранений.",
                "No save files were found in the selected file or folder."
            )
        }
    }
}

struct ImportPrecheckResult {
    let sourceURL: URL
    let isDirectory: Bool
    let sourceType: GameSourceType
    let detectedPyMajor: Int?
    let engineHint: String
    let hostPyMajor: Int
    let suggestedTitle: String
    let contentPrefix: String
    let stripXPrefix: Bool

    var isMismatch: Bool {
        guard let detected = detectedPyMajor else { return false }
        return detected != hostPyMajor
    }

    var mismatchAlertTitle: String {
        if detectedPyMajor == 3 && hostPyMajor == 2 {
            return LocalizationManager.translateSync("Игра слишком новая для Legacy", "Game Is Too New for Legacy")
        } else if detectedPyMajor == 2 && hostPyMajor == 3 {
            return LocalizationManager.translateSync("Игра старой версии (Legacy)", "Older Engine Game (Legacy)")
        }
        return LocalizationManager.translateSync("Несовместимая версия Ren'Py", "Incompatible Ren'Py Version")
    }

    var mismatchWarningMessage: String {
        if detectedPyMajor == 3 && hostPyMajor == 2 {
            return LocalizationManager.translateSync(
                "Эта игра собрана под Ren'Py \(engineHint) (Python 3), а это Ren2iOS Legacy (Ren'Py 7.8.7). Здесь она вылетит — импортируй её в обычный Ren2iOS.",
                "This game was built with Ren'Py \(engineHint) (Python 3), while this is Ren2iOS Legacy (Ren'Py 7.8.7). It will crash here — import it into standard Ren2iOS instead."
            )
        } else if detectedPyMajor == 2 && hostPyMajor == 3 {
            return LocalizationManager.translateSync(
                "Эта игра собрана под Ren'Py \(engineHint) (Python 2), а это новый Ren2iOS (Ren'Py 8.6.2). Здесь она не запустится — импортируй её в Ren2iOS Legacy.",
                "This game was built with Ren'Py \(engineHint) (Python 2), while this is modern Ren2iOS (Ren'Py 8.6.2). It will not launch here — import it into Ren2iOS Legacy instead."
            )
        }
        return LocalizationManager.translateSync(
            "Версия движка игры может не совпадать с текущим хостом.",
            "The game's engine version may not match this host."
        )
    }
}

/// Minimal streaming ZIP/ZIP64 reader built directly over system libz (no SPM dependencies).
final class StreamingZipReader {
    struct Entry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
        var isDirectory: Bool { name.hasSuffix("/") }
    }

    private let handle: FileHandle
    private let fileSize: UInt64
    private(set) var entries: [Entry] = []

    init(url: URL) throws {
        self.handle = try FileHandle(forReadingFrom: url)
        let size = try handle.seekToEnd()
        self.fileSize = size
        try parseCentralDirectory()
    }

    deinit {
        try? handle.close()
    }

    func readEntryData(_ entry: Entry, maxBytes: Int = 64 * 1024 * 1024) throws -> Data {
        if entry.uncompressedSize > UInt64(maxBytes) {
            throw GameImportError.invalidArchive("Entry \(entry.name) exceeds memory read limit")
        }
        var out = Data()
        try streamEntry(entry) { chunk in
            if out.count + chunk.count > maxBytes {
                throw GameImportError.invalidArchive("Entry \(entry.name) exceeds decompressed limit")
            }
            out.append(chunk)
        }
        return out
    }

    private struct FoundRpycPythonMajor: Error {
        let pyMajor: Int
    }

    private struct ScanLimitReached: Error {}

    /// Streams an .rpa (or large entry) with O(1) memory to inspect its RPA index or first RENPY RPC2 payload.
    func scanEntryForRpc2(_ entry: Entry, maxScanBytes: Int = 64 * 1024 * 1024) -> Int? {
        // Fast O(1) seek for uncompressed (stored) RPA entries inside ZIP/APK
        let headerBytes = (try? readEntryPrefix(entry, maxBytes: 64)) ?? Data()
        let rpaIndexOffset = RpycInspector.parseRpaIndexOffset(headerData: headerBytes)
        if entry.compressionMethod == 0,
           let idxOff = rpaIndexOffset,
           idxOff < entry.uncompressedSize
        {
            let tailLen = entry.uncompressedSize - idxOff
            if tailLen > 0, tailLen <= 16 * 1024 * 1024,
               let compressedIndex = try? readStoredSlice(entry, offset: idxOff, count: Int(tailLen)),
               let py = RpycInspector.inspectRpaIndex(compressedIndex: compressedIndex)
            {
                return py
            }
        }

        var window = Data()
        var indexTail = Data()
        var scanned: UInt64 = 0
        let windowCap = 1024 * 1024
        let shouldCaptureIndex = (rpaIndexOffset != nil && entry.uncompressedSize <= UInt64(maxScanBytes))

        do {
            try streamEntry(entry) { chunk in
                let chunkStart = scanned
                scanned += UInt64(chunk.count)
                if shouldCaptureIndex, let idxOff = rpaIndexOffset, scanned > idxOff {
                    let sliceStart = idxOff > chunkStart ? Int(idxOff - chunkStart) : 0
                    if sliceStart < chunk.count && indexTail.count < 16 * 1024 * 1024 {
                        indexTail.append(chunk[sliceStart..<chunk.count])
                    }
                }
                window.append(chunk)

                if let range = window.range(of: RpycInspector.rpc2Magic) {
                    let tailAvailable = window.count - range.lowerBound
                    if tailAvailable >= RpycInspector.rpc2HeaderSize {
                        let slice = window.subdata(in: range.lowerBound..<window.count)
                        let info = RpycInspector.inspect(data: slice)
                        if let py = info.pyMajor {
                            throw FoundRpycPythonMajor(pyMajor: py)
                        }
                    }
                    // Keep from magic onward until we accumulate enough bytes for slot 1
                    if range.lowerBound > 0 && window.count > windowCap {
                        window.removeSubrange(0..<range.lowerBound)
                    }
                } else if window.count > 64 {
                    window.removeSubrange(0..<(window.count - 64))
                }

                if scanned >= UInt64(maxScanBytes) {
                    throw ScanLimitReached()
                }
            }
        } catch let found as FoundRpycPythonMajor {
            return found.pyMajor
        } catch {
            // Fall through to RPA index check if we reached limit after capturing or failed
        }
        if !indexTail.isEmpty, let py = RpycInspector.inspectRpaIndex(compressedIndex: indexTail) {
            return py
        }
        return nil
    }

    func extractEntry(_ entry: Entry, to destinationURL: URL) throws {
        let fm = FileManager.default
        let parent = destinationURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        fm.createFile(atPath: destinationURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: destinationURL)
        defer { try? outHandle.close() }

        try streamEntry(entry) { chunk in
            try outHandle.write(contentsOf: chunk)
        }
    }

    private func dataStartOffset(for entry: Entry) throws -> UInt64 {
        try handle.seek(toOffset: entry.localHeaderOffset)
        let lfh = try readExact(30)
        guard lfh.count == 30, readUInt32(lfh, 0) == 0x04034B50 else {
            throw GameImportError.invalidArchive("Bad local file header for \(entry.name)")
        }
        let nameLen = Int(readUInt16(lfh, 26))
        let extraLen = Int(readUInt16(lfh, 28))
        return entry.localHeaderOffset + 30 + UInt64(nameLen) + UInt64(extraLen)
    }

    private func readStoredSlice(_ entry: Entry, offset: UInt64, count: Int) throws -> Data {
        let start = try dataStartOffset(for: entry)
        try handle.seek(toOffset: start + offset)
        return try readExact(count)
    }

    private func readEntryPrefix(_ entry: Entry, maxBytes: Int) throws -> Data {
        var collected = Data()
        struct PrefixDone: Error {}
        do {
            try streamEntry(entry) { chunk in
                let need = maxBytes - collected.count
                if need > 0 {
                    collected.append(chunk.prefix(need))
                }
                if collected.count >= maxBytes {
                    throw PrefixDone()
                }
            }
        } catch is PrefixDone {}
        return collected
    }

    private func streamEntry(_ entry: Entry, onChunk: (Data) throws -> Void) throws {
        let dataStart = try dataStartOffset(for: entry)
        try handle.seek(toOffset: dataStart)

        if entry.compressionMethod == 0 {
            var remaining = entry.compressedSize
            let chunkCap: UInt64 = 256 * 1024
            while remaining > 0 {
                let consumed: UInt64 = try autoreleasepool {
                    let toRead = Int(min(chunkCap, remaining))
                    let data = try handle.read(upToCount: toRead) ?? Data()
                    if data.isEmpty {
                        throw GameImportError.invalidArchive("Unexpected EOF in stored entry \(entry.name)")
                    }
                    try onChunk(data)
                    return UInt64(data.count)
                }
                remaining -= consumed
            }
            return
        }

        guard entry.compressionMethod == 8 else {
            throw GameImportError.invalidArchive("Unsupported ZIP compression method \(entry.compressionMethod) for \(entry.name)")
        }

        var stream = z_stream()
        let initRc = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initRc == Z_OK else {
            throw GameImportError.invalidArchive("zlib inflateInit2 failed (\(initRc))")
        }
        defer { inflateEnd(&stream) }

        var remainingIn = entry.compressedSize
        let inChunkSize = 256 * 1024
        let outChunkSize = 512 * 1024
        var outBuffer = [UInt8](repeating: 0, count: outChunkSize)

        while remainingIn > 0 {
            let streamDone: Bool = try autoreleasepool {
                let toRead = Int(min(UInt64(inChunkSize), remainingIn))
                let inData = try handle.read(upToCount: toRead) ?? Data()
                if inData.isEmpty {
                    throw GameImportError.invalidArchive("Unexpected EOF in deflated entry \(entry.name)")
                }
                remainingIn -= UInt64(inData.count)

                var done = false
                try inData.withUnsafeBytes { rawIn in
                    guard let inPtr = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
                    stream.next_in = UnsafeMutablePointer(mutating: inPtr)
                    stream.avail_in = uInt(inData.count)

                    while stream.avail_in > 0 && !done {
                        let rc: Int32 = outBuffer.withUnsafeMutableBytes { rawOut in
                            stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                            stream.avail_out = uInt(outChunkSize)
                            return inflate(&stream, Z_NO_FLUSH)
                        }
                        let produced = outChunkSize - Int(stream.avail_out)
                        if produced > 0 {
                            try onChunk(Data(outBuffer[0..<produced]))
                        }
                        if rc == Z_STREAM_END {
                            done = true
                            break
                        }
                        if rc != Z_OK && rc != Z_BUF_ERROR {
                            throw GameImportError.invalidArchive("zlib inflate failed (\(rc)) in \(entry.name)")
                        }
                    }
                }
                return done
            }
            if streamDone { break }
        }
    }

    private func parseCentralDirectory() throws {
        let maxSearch = min(fileSize, UInt64(65536 + 22))
        let searchStart = fileSize - maxSearch
        try handle.seek(toOffset: searchStart)
        let tail = try readExact(Int(maxSearch))

        var eocdPos: Int?
        if tail.count >= 22 {
            var i = tail.count - 22
            while i >= 0 {
                if readUInt32(tail, i) == 0x06054B50 {
                    let commentLen = Int(readUInt16(tail, i + 20))
                    if i + 22 + commentLen == tail.count {
                        eocdPos = i
                        break
                    }
                }
                if i == 0 { break }
                i -= 1
            }
        }
        guard let pos = eocdPos else {
            throw GameImportError.invalidArchive("End of Central Directory not found")
        }

        var entryCount = UInt64(readUInt16(tail, pos + 10))
        var cdSize = UInt64(readUInt32(tail, pos + 12))
        var cdOffset = UInt64(readUInt32(tail, pos + 16))

        // Handle ZIP64 EOCD if any sentinel is 0xFFFF / 0xFFFFFFFF
        if entryCount == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF {
            let locPos = pos - 20
            if locPos >= 0 && readUInt32(tail, locPos) == 0x07064B50 {
                let z64Offset = readUInt64(tail, locPos + 8)
                try handle.seek(toOffset: z64Offset)
                let z64 = try readExact(56)
                if z64.count == 56 && readUInt32(z64, 0) == 0x06064B50 {
                    entryCount = readUInt64(z64, 32)
                    cdSize = readUInt64(z64, 40)
                    cdOffset = readUInt64(z64, 48)
                }
            }
        }

        guard cdOffset + cdSize <= fileSize else {
            throw GameImportError.invalidArchive("Central Directory exceeds file size")
        }

        try handle.seek(toOffset: cdOffset)
        let cdData = try readExact(Int(cdSize))
        var cursor = 0
        var parsed: [Entry] = []
        parsed.reserveCapacity(Int(min(entryCount, 65535)))

        while cursor + 46 <= cdData.count {
            guard readUInt32(cdData, cursor) == 0x02014B50 else { break }
            let method = readUInt16(cdData, cursor + 10)
            var compSize = UInt64(readUInt32(cdData, cursor + 20))
            var uncompSize = UInt64(readUInt32(cdData, cursor + 24))
            let nameLen = Int(readUInt16(cdData, cursor + 28))
            let extraLen = Int(readUInt16(cdData, cursor + 30))
            let commentLen = Int(readUInt16(cdData, cursor + 32))
            var localOff = UInt64(readUInt32(cdData, cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextRecord = extraStart + extraLen + commentLen
            guard nextRecord <= cdData.count else { break }

            let nameData = cdData.subdata(in: nameStart..<extraStart)
            let rawName = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            if compSize == 0xFFFFFFFF || uncompSize == 0xFFFFFFFF || localOff == 0xFFFFFFFF {
                let extra = cdData.subdata(in: extraStart..<(extraStart + extraLen))
                parseZip64Extra(extra, compSize: &compSize, uncompSize: &uncompSize, localOff: &localOff)
            }

            parsed.append(
                Entry(
                    name: rawName,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOff
                )
            )
            cursor = nextRecord
        }
        self.entries = parsed
    }

    private func parseZip64Extra(_ extra: Data, compSize: inout UInt64, uncompSize: inout UInt64, localOff: inout UInt64) {
        var idx = 0
        while idx + 4 <= extra.count {
            let headerID = readUInt16(extra, idx)
            let dataSize = Int(readUInt16(extra, idx + 2))
            idx += 4
            guard idx + dataSize <= extra.count else { break }
            if headerID == 0x0001 {
                var f = idx
                if uncompSize == 0xFFFFFFFF && f + 8 <= idx + dataSize {
                    uncompSize = readUInt64(extra, f); f += 8
                }
                if compSize == 0xFFFFFFFF && f + 8 <= idx + dataSize {
                    compSize = readUInt64(extra, f); f += 8
                }
                if localOff == 0xFFFFFFFF && f + 8 <= idx + dataSize {
                    localOff = readUInt64(extra, f); f += 8
                }
                return
            }
            idx += dataSize
        }
    }

    private func readExact(_ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        return try handle.read(upToCount: count) ?? Data()
    }

    private func readUInt16(_ d: Data, _ o: Int) -> UInt16 {
        UInt16(d[o]) | (UInt16(d[o + 1]) << 8)
    }

    private func readUInt32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[o]) | (UInt32(d[o + 1]) << 8) | (UInt32(d[o + 2]) << 16) | (UInt32(d[o + 3]) << 24)
    }

    private func readUInt64(_ d: Data, _ o: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(d[o + i]) << (8 * i) }
        return v
    }
}

/// Handles security-scoped precheck and streaming import of .apk, .zip, .xapk/.apks/.obb, and directories.
final class GameImporter {
    static let shared = GameImporter()
    private init() {}

    var hostPythonMajor: Int {
        (Bundle.main.object(forInfoDictionaryKey: "Ren2iOSPythonMajor") as? Int) ?? 3
    }

    private func coordinateRead<T>(url: URL, _ body: (URL) throws -> T) throws -> T {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { coordinatedURL in
            result = Result { try body(coordinatedURL) }
        }
        if let coordError {
            throw coordError
        }
        if let result {
            return try result.get()
        }
        throw GameImportError.invalidArchive(
            LocalizationManager.translateSync("Не удалось получить доступ к файлу", "Failed to access file")
        )
    }

    func precheck(url: URL) throws -> ImportPrecheckResult {
        let ext = url.pathExtension.lowercased()
        if ext == "7z" {
            throw GameImportError.unsupported7z
        }

        return try coordinateRead(url: url) { coordinatedURL in
            var isDirObj: ObjCBool = false
            guard FileManager.default.fileExists(atPath: coordinatedURL.path, isDirectory: &isDirObj) else {
                throw GameImportError.invalidArchive(
                    LocalizationManager.translateSync("Файл не найден", "File not found")
                )
            }

            if isDirObj.boolValue {
                return try precheckDirectory(coordinatedURL, originalURL: url)
            }

            let reader = try StreamingZipReader(url: coordinatedURL)
            let names = reader.entries.filter { !$0.isDirectory }.map { $0.name.replacingOccurrences(of: "\\", with: "/") }

            // Handle .xapk / .apks wrapper containing base.apk
            if (ext == "xapk" || ext == "apks") || names.contains(where: { $0.lowercased().hasSuffix(".apk") }) {
                if let baseApk = reader.entries.first(where: { $0.name.lowercased().hasSuffix("base.apk") })
                    ?? reader.entries.first(where: { $0.name.lowercased().hasSuffix(".apk") })
                {
                    let tempApk = FileManager.default.temporaryDirectory.appendingPathComponent("precheck-\(UUID().uuidString).apk")
                    defer { try? FileManager.default.removeItem(at: tempApk) }
                    try reader.extractEntry(baseApk, to: tempApk)
                    let innerReader = try StreamingZipReader(url: tempApk)
                    let innerNames = innerReader.entries.filter { !$0.isDirectory }.map { $0.name.replacingOccurrences(of: "\\", with: "/") }
                    return buildPrecheck(
                        sourceURL: url,
                        isDirectory: false,
                        names: innerNames,
                        forcedSource: .apk,
                        readFile: { name in
                            guard let e = innerReader.entries.first(where: { $0.name.replacingOccurrences(of: "\\", with: "/") == name }) else {
                                return nil
                            }
                            return try? innerReader.readEntryData(e, maxBytes: 16 * 1024 * 1024)
                        },
                        scanRpa: { name in
                            guard let e = innerReader.entries.first(where: { $0.name.lowercased() == name.lowercased() || $0.name.replacingOccurrences(of: "\\", with: "/") == name }) else {
                                return nil
                            }
                            return innerReader.scanEntryForRpc2(e)
                        }
                    )
                }
            }

            let forcedSource: GameSourceType? = (ext == "apk" || names.contains("AndroidManifest.xml")) ? .apk : nil
            return buildPrecheck(
                sourceURL: url,
                isDirectory: false,
                names: names,
                forcedSource: forcedSource,
                readFile: { name in
                    guard let e = reader.entries.first(where: { $0.name.replacingOccurrences(of: "\\", with: "/") == name }) else {
                        return nil
                    }
                    return try? reader.readEntryData(e, maxBytes: 16 * 1024 * 1024)
                },
                scanRpa: { name in
                    guard let e = reader.entries.first(where: { $0.name.replacingOccurrences(of: "\\", with: "/") == name }) else {
                        return nil
                    }
                    return reader.scanEntryForRpc2(e)
                }
            )
        }
    }

    func importGame(
        precheck: ImportPrecheckResult,
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws -> GameEntry {
        defer {
            cleanupTempImportIfNeeded(url: precheck.sourceURL)
        }
        let store = await MainActor.run { CatalogStore.shared }
        let vaultRoot = await MainActor.run { store.vaultRoot }
        try await MainActor.run { try store.ensureBaseDirectories() }

        let gameID = UUID()
        let containerURL = vaultRoot.appendingPathComponent(gameID.uuidString, isDirectory: true)
        let gameDir = containerURL.appendingPathComponent("game", isDirectory: true)
        let fm = FileManager.default

        for sub in ["game", "saves", "cache", "logs"] {
            try fm.createDirectory(
                at: containerURL.appendingPathComponent(sub, isDirectory: true),
                withIntermediateDirectories: true
            )
        }

        do {
            let coverData: Data? = try coordinateRead(url: precheck.sourceURL) { coordinatedURL in
                if precheck.isDirectory {
                    return try importDirectory(
                        from: coordinatedURL,
                        to: gameDir,
                        prefix: precheck.contentPrefix,
                        stripX: precheck.stripXPrefix,
                        progressHandler: progressHandler
                    )
                } else {
                    return try importArchive(
                        from: coordinatedURL,
                        to: gameDir,
                        prefix: precheck.contentPrefix,
                        stripX: precheck.stripXPrefix,
                        progressHandler: progressHandler
                    )
                }
            }

            store.applyProtectionRecursively(at: containerURL)
            let bytes = store.computeDirectorySize(containerURL)

            if let coverData {
                try? await store.saveCover(for: gameID, rawImageData: coverData)
            }

            let entry = GameEntry(
                id: gameID,
                title: precheck.suggestedTitle,
                source: precheck.sourceType,
                engineHint: precheck.engineHint,
                importedAt: Date(),
                keyboardMode: .auto,
                hasCover: coverData != nil,
                containerBytes: bytes
            )
            try await store.addGame(entry)
            progressHandler(1.0, LocalizationManager.translateSync("Готово", "Done"))
            return entry
        } catch {
            try? fm.removeItem(at: containerURL)
            throw error
        }
    }

    // MARK: - Private Helpers

    private func precheckDirectory(_ dirURL: URL, originalURL: URL) throws -> ImportPrecheckResult {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw GameImportError.invalidArchive(
                LocalizationManager.translateSync("Не удалось прочитать содержимое папки", "Failed to read folder contents")
            )
        }
        var relPaths: [String] = []
        let basePath = dirURL.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
               vals.isRegularFile == true
            {
                let fullPath = fileURL.standardizedFileURL.path
                if fullPath.hasPrefix(basePath + "/") {
                    let rel = String(fullPath.dropFirst(basePath.count + 1))
                    relPaths.append(rel)
                }
            }
        }
        return buildPrecheck(
            sourceURL: originalURL,
            isDirectory: true,
            names: relPaths,
            forcedSource: nil,
            readFile: { rel in
                let target = dirURL.appendingPathComponent(rel)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: target.path),
                   let size = attrs[.size] as? NSNumber,
                   size.int64Value > 16 * 1024 * 1024
                {
                    return nil
                }
                return try? Data(contentsOf: target, options: [.mappedIfSafe])
            },
            scanRpa: { rel in
                scanDirectoryRpaForRpc2(at: dirURL.appendingPathComponent(rel))
            }
        )
    }

    private func buildPrecheck(
        sourceURL: URL,
        isDirectory: Bool,
        names: [String],
        forcedSource: GameSourceType?,
        readFile: (String) -> Data?,
        scanRpa: (String) -> Int?
    ) -> ImportPrecheckResult {
        let (prefix, detectedSource, stripX) = findContentPrefix(names: names, forcedSource: forcedSource)

        let structure = detectEngineFromStructure(names: names, readFile: readFile)
        var pyMajor: Int? = structure.pyMajor

        if pyMajor == nil {
            var rpycCandidates = names.filter { $0.hasPrefix(prefix) && $0.lowercased().hasSuffix(".rpyc") }
            rpycCandidates.sort { a, b in
                let aPri = (a.hasSuffix("script.rpyc") || a.hasSuffix("x-script.rpyc")) ? 0 : 1
                let bPri = (b.hasSuffix("script.rpyc") || b.hasSuffix("x-script.rpyc")) ? 0 : 1
                if aPri != bPri { return aPri < bPri }
                return a < b
            }

            for cand in rpycCandidates {
                if let data = readFile(cand) {
                    let info = RpycInspector.inspect(data: data)
                    if let py = info.pyMajor {
                        pyMajor = py
                        break
                    }
                }
            }
        }

        // Streaming fallback: scan .rpa archives of any size without loading entire file into RAM
        if pyMajor == nil {
            let rpaCandidates = names
                .filter { $0.hasPrefix(prefix) && $0.lowercased().hasSuffix(".rpa") }
                .sorted { a, b in
                    let pA = rpaScanPriority(a)
                    let pB = rpaScanPriority(b)
                    if pA != pB { return pA < pB }
                    return a < b
                }
            for rpaName in rpaCandidates {
                if let py = autoreleasepool(invoking: { scanRpa(rpaName) }) {
                    pyMajor = py
                    break
                }
            }
        }

        let engineHint: String
        if let exact = structure.exactVersion {
            engineHint = exact
        } else {
            switch pyMajor {
            case 3: engineHint = "8.x"
            case 2: engineHint = "7.x"
            default: engineHint = "unknown"
            }
        }

        let title = sourceURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ImportPrecheckResult(
            sourceURL: sourceURL,
            isDirectory: isDirectory,
            sourceType: detectedSource,
            detectedPyMajor: pyMajor,
            engineHint: engineHint,
            hostPyMajor: hostPythonMajor,
            suggestedTitle: title.isEmpty ? "Ren'Py Game" : title,
            contentPrefix: prefix,
            stripXPrefix: stripX
        )
    }

    private func detectEngineFromStructure(
        names: [String],
        readFile: (String) -> Data?
    ) -> (pyMajor: Int?, exactVersion: String?) {
        var exactVersion: String?
        let versionPaths = names.filter {
            $0.hasSuffix("renpy/vc_version.py")
                || $0.hasSuffix("renpy/__init__.py")
                || $0.hasSuffix("x-renpy/x-vc_version.py")
                || $0.hasSuffix("x-renpy/x-__init__.py")
        }
        for path in versionPaths {
            if let data = readFile(path),
               let text = String(data: data, encoding: .utf8)
            {
                if let ver = parseRenpyVersionTuple(in: text) {
                    exactVersion = ver
                    if let major = Int(ver.split(separator: ".").first ?? "") {
                        return (major >= 8 ? 3 : 2, exactVersion)
                    }
                }
            }
        }

        for name in names {
            if name.contains("/lib/py3-") || name.hasPrefix("lib/py3-") || name.contains("/libpython3.") {
                return (3, exactVersion)
            }
            if name.contains("/lib/py2-") || name.hasPrefix("lib/py2-") || name.contains("/libpython2.") {
                return (2, exactVersion)
            }
        }
        return (nil, exactVersion)
    }

    private func parseRenpyVersionTuple(in text: String) -> String? {
        let patterns = [
            #"version_tuple\s*=\s*\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)"#,
            #"(?:^|\b)version\s*=\s*u?['"](\d+)\.(\d+)\.(\d+)"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               match.numberOfRanges >= 4,
               let r1 = Range(match.range(at: 1), in: text),
               let r2 = Range(match.range(at: 2), in: text),
               let r3 = Range(match.range(at: 3), in: text)
            {
                return "\(text[r1]).\(text[r2]).\(text[r3])"
            }
        }
        return nil
    }

    private func rpaScanPriority(_ path: String) -> Int {
        let name = (path as NSString).lastPathComponent.lowercased()
        if name.contains("script") { return 0 }
        if name == "data.rpa" || name == "code.rpa" || name.contains("patch") { return 1 }
        if name.contains("image") || name.contains("audio") || name.contains("voice")
            || name.contains("video") || name.contains("music") || name.contains("movie")
        {
            return 3
        }
        return 2
    }

    private func scanDirectoryRpaForRpc2(at url: URL, maxScanBytes: Int = 64 * 1024 * 1024) -> Int? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }

        let fileSize = (try? fh.seekToEnd()) ?? 0
        try? fh.seek(toOffset: 0)
        if let head = try? fh.read(upToCount: 64),
           let idxOff = RpycInspector.parseRpaIndexOffset(headerData: head),
           idxOff < fileSize
        {
            let tailLen = fileSize - idxOff
            if tailLen > 0, tailLen <= 16 * 1024 * 1024 {
                try? fh.seek(toOffset: idxOff)
                if let compressed = try? fh.read(upToCount: Int(tailLen)),
                   let py = RpycInspector.inspectRpaIndex(compressedIndex: compressed)
                {
                    return py
                }
            }
        }
        try? fh.seek(toOffset: 0)

        var window = Data()
        var scanned = 0
        let chunkCap = 256 * 1024
        let windowCap = 1024 * 1024

        while scanned < maxScanBytes {
            let foundPy: Int? = autoreleasepool {
                guard let chunk = try? fh.read(upToCount: chunkCap), !chunk.isEmpty else { return -1 }
                scanned += chunk.count
                window.append(chunk)

                if let range = window.range(of: RpycInspector.rpc2Magic) {
                    if window.count - range.lowerBound >= RpycInspector.rpc2HeaderSize {
                        let slice = window.subdata(in: range.lowerBound..<window.count)
                        let info = RpycInspector.inspect(data: slice)
                        if let py = info.pyMajor { return py }
                    }
                    if range.lowerBound > 0 && window.count > windowCap {
                        window.removeSubrange(0..<range.lowerBound)
                    }
                } else if window.count > 64 {
                    window.removeSubrange(0..<(window.count - 64))
                }
                return nil
            }
            if let foundPy {
                return foundPy > 0 ? foundPy : nil
            }
        }
        return nil
    }

    private func findContentPrefix(names: [String], forcedSource: GameSourceType?) -> (String, GameSourceType, Bool) {
        if names.contains(where: { $0.hasPrefix("assets/x-game/") }) {
            return ("assets/x-game/", .apk, true)
        }
        if names.contains(where: { $0.hasPrefix("assets/game/") }) {
            return ("assets/game/", .apk, false)
        }
        let source = forcedSource ?? .pc
        if names.contains(where: { $0.hasPrefix("game/") }) {
            return ("game/", source, false)
        }
        var scores: [String: Int] = [:]
        for n in names {
            if let range = n.range(of: "/game/") {
                let pref = String(n[..<range.upperBound])
                let pts = (n.hasSuffix(".rpyc") || n.hasSuffix(".rpa") || n.hasSuffix(".rpy")) ? 10 : 1
                scores[pref, default: 0] += pts
            }
        }
        if let best = scores.max(by: { $0.value < $1.value })?.key {
            return (best, source, false)
        }
        return ("", source, false)
    }

    private func importDirectory(
        from srcDir: URL,
        to gameDir: URL,
        prefix: String,
        stripX: Bool,
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) throws -> Data? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: srcDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw GameImportError.invalidArchive(
                LocalizationManager.translateSync("Ошибка чтения папки", "Failed to read folder")
            )
        }

        let basePath = srcDir.standardizedFileURL.path
        var files: [(URL, URL)] = []
        var coverCandidate: URL?

        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  vals.isRegularFile == true
            else { continue }
            let full = fileURL.standardizedFileURL.path
            guard full.hasPrefix(basePath + "/") else { continue }
            let relRaw = String(full.dropFirst(basePath.count + 1))
            let clean = try sanitizeRelativePath(relRaw)
            if isCoverPath(clean) && coverCandidate == nil {
                coverCandidate = fileURL
            }
            guard let dest = try resolveDestinationURL(
                cleanPath: clean,
                prefix: prefix,
                stripX: stripX,
                gameDir: gameDir
            ) else { continue }
            files.append((fileURL, dest))
        }

        guard !files.isEmpty else { throw GameImportError.noGameContentFound }

        for (idx, item) in files.enumerated() {
            try autoreleasepool {
                let dest = item.1
                let parent = dest.deletingLastPathComponent()
                if !fm.fileExists(atPath: parent.path) {
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                }
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: item.0, to: dest)
                if idx % 20 == 0 || idx + 1 == files.count {
                    progressHandler(
                        Double(idx + 1) / Double(files.count),
                        LocalizationManager.translateSync(
                            "Копирование \(idx + 1)/\(files.count)...",
                            "Copying \(idx + 1)/\(files.count)..."
                        )
                    )
                }
            }
        }
        return coverCandidate.flatMap { try? Data(contentsOf: $0) }
    }

    private func importArchive(
        from archiveURL: URL,
        to gameDir: URL,
        prefix: String,
        stripX: Bool,
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) throws -> Data? {
        let reader = try StreamingZipReader(url: archiveURL)
        let ext = archiveURL.pathExtension.lowercased()

        // Support .xapk / .apks wrapping base.apk
        if (ext == "xapk" || ext == "apks")
            || reader.entries.contains(where: { $0.name.lowercased().hasSuffix(".apk") })
        {
            if let baseApk = reader.entries.first(where: { $0.name.lowercased().hasSuffix("base.apk") })
                ?? reader.entries.first(where: { $0.name.lowercased().hasSuffix(".apk") })
            {
                let tempApk = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString).apk")
                defer { try? FileManager.default.removeItem(at: tempApk) }
                progressHandler(
                    0.05,
                    LocalizationManager.translateSync("Распаковка контейнера APK...", "Unpacking APK container...")
                )
                try reader.extractEntry(baseApk, to: tempApk)
                return try importArchive(
                    from: tempApk,
                    to: gameDir,
                    prefix: prefix,
                    stripX: stripX,
                    progressHandler: progressHandler
                )
            }
        }

        let files = reader.entries.filter { !$0.isDirectory }
        var matched: [(StreamingZipReader.Entry, URL)] = []
        var coverCandidates: [(Int, StreamingZipReader.Entry)] = []

        for entry in files {
            let normalized = entry.name.replacingOccurrences(of: "\\", with: "/")
            let clean = try sanitizeRelativePath(normalized)

            if let prio = coverPriority(clean, prefix: prefix, stripX: stripX) {
                coverCandidates.append((prio, entry))
            }

            guard let dest = try resolveDestinationURL(
                cleanPath: clean,
                prefix: prefix,
                stripX: stripX,
                gameDir: gameDir
            ) else { continue }
            matched.append((entry, dest))
        }

        guard !matched.isEmpty else { throw GameImportError.noGameContentFound }

        for (idx, pair) in matched.enumerated() {
            try autoreleasepool {
                try reader.extractEntry(pair.0, to: pair.1)
                if idx % 20 == 0 || idx + 1 == matched.count {
                    progressHandler(
                        Double(idx + 1) / Double(matched.count),
                        LocalizationManager.translateSync(
                            "Распаковка \(idx + 1)/\(matched.count)...",
                            "Extracting \(idx + 1)/\(matched.count)..."
                        )
                    )
                }
            }
        }

        if let bestCover = coverCandidates.sorted(by: { $0.0 < $1.0 }).first {
            return try? reader.readEntryData(bestCover.1, maxBytes: 16 * 1024 * 1024)
        }
        return nil
    }

    private func sanitizeRelativePath(_ raw: String) throws -> String {
        if raw.isEmpty || raw.contains("\0") || raw.hasPrefix("/") {
            throw GameImportError.zipSlipDetected(raw)
        }
        let parts = raw.split(separator: "/").map(String.init)
        var clean: [String] = []
        for p in parts {
            if p.isEmpty || p == "." { continue }
            if p == ".." {
                throw GameImportError.zipSlipDetected(raw)
            }
            clean.append(p)
        }
        if clean.isEmpty {
            throw GameImportError.zipSlipDetected(raw)
        }
        return clean.joined(separator: "/")
    }

    private func stripRaptXPrefix(_ rel: String) -> String {
        rel.split(separator: "/")
            .map { seg -> String in
                let s = String(seg)
                return s.hasPrefix("x-") ? String(s.dropFirst(2)) : s
            }
            .joined(separator: "/")
    }

    private func resolveDestinationURL(
        cleanPath: String,
        prefix: String,
        stripX: Bool,
        gameDir: URL
    ) throws -> URL? {
        if !prefix.isEmpty {
            if cleanPath.hasPrefix(prefix) {
                let innerRel = String(cleanPath.dropFirst(prefix.count))
                guard !innerRel.isEmpty else { return nil }
                let mapped = stripX ? stripRaptXPrefix(innerRel) : innerRel
                return try safeDestinationURL(baseDir: gameDir, relativePath: mapped)
            }
            if !stripX, prefix != "assets/game/", prefix.hasSuffix("game/") {
                let basedirPrefix = String(prefix.dropLast("game/".count))
                if basedirPrefix.isEmpty || cleanPath.hasPrefix(basedirPrefix) {
                    let siblingRel = String(cleanPath.dropFirst(basedirPrefix.count))
                    if shouldCopyBasedirSibling(siblingRel) {
                        let containerDir = gameDir.deletingLastPathComponent()
                        return try safeDestinationURL(baseDir: containerDir, relativePath: siblingRel)
                    }
                }
            }
            return nil
        }
        return try safeDestinationURL(baseDir: gameDir, relativePath: cleanPath)
    }

    private func shouldCopyBasedirSibling(_ rel: String) -> Bool {
        guard !rel.isEmpty else { return false }
        let parts = rel.split(separator: "/").map(String.init)
        guard let top = parts.first?.lowercased() else { return false }
        let excludedDirs: Set<String> = ["game", "renpy", "lib", "__macosx", "update", ".git"]
        if excludedDirs.contains(top) || top.hasPrefix(".") || top.hasSuffix(".app") {
            return false
        }
        let lower = rel.lowercased()
        let excludedExts = [".exe", ".dll", ".so", ".dylib", ".bat", ".sh", ".py", ".pyc", ".pyo"]
        return !excludedExts.contains(where: { lower.hasSuffix($0) })
    }

    private func safeDestinationURL(baseDir: URL, relativePath: String) throws -> URL {
        let clean = try sanitizeRelativePath(relativePath)
        let dest = baseDir.appendingPathComponent(clean, isDirectory: false).standardizedFileURL
        let base = baseDir.standardizedFileURL.path
        guard dest.path.hasPrefix(base + "/") else {
            throw GameImportError.zipSlipDetected(relativePath)
        }
        return dest
    }

    private func coverPriority(_ cleanPath: String, prefix: String, stripX: Bool) -> Int? {
        let rel: String
        if !prefix.isEmpty && cleanPath.hasPrefix(prefix) {
            let trimmed = String(cleanPath.dropFirst(prefix.count))
            rel = stripX ? stripRaptXPrefix(trimmed) : trimmed
        } else {
            rel = cleanPath
        }
        switch rel {
        case "gui/window_icon.png": return 0
        case "gui/main_menu.png": return 1
        case "presplash.png": return 2
        default:
            if cleanPath.hasPrefix("res/mipmap-xxxhdpi/ic_launcher") && cleanPath.hasSuffix(".png") {
                return 3
            }
            if cleanPath.hasPrefix("res/drawable") && cleanPath.hasSuffix("/icon.png") {
                return 4
            }
            return nil
        }
    }

    func cleanupTempImportIfNeeded(url: URL) {
        let resolved = url.resolvingSymlinksInPath().path
        let tmpRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let inboxMarker = "/Documents/Inbox/"
        let isManagedTemp = resolved.hasPrefix(tmpRoot + "/")
            && (resolved.contains("-Inbox/") || resolved.contains("/ren2ios-paste/") || resolved.contains("/ren2ios-inbox/"))
        if isManagedTemp || resolved.contains(inboxMarker) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Imports `.save`, `persistent`, `.zip`, or a saves folder into `savesDir` (`vault/<uuid>/saves`).
    func importSaves(from sourceURL: URL, to savesDir: URL) async throws -> Int {
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "7z" {
            throw GameImportError.unsupported7z
        }

        return try await Task.detached(priority: .userInitiated) {
            try self.coordinateRead(url: sourceURL) { coordinatedURL in
                let fm = FileManager.default
                var isDirObj: ObjCBool = false
                guard fm.fileExists(atPath: coordinatedURL.path, isDirectory: &isDirObj) else {
                    throw GameImportError.invalidArchive(
                        LocalizationManager.translateSync("Файл не найден", "File not found")
                    )
                }

                if !fm.fileExists(atPath: savesDir.path) {
                    try fm.createDirectory(at: savesDir, withIntermediateDirectories: true)
                }

                let importedCount: Int
                if isDirObj.boolValue {
                    importedCount = try self.importSavesDirectory(from: coordinatedURL, to: savesDir)
                } else if ext == "zip" {
                    importedCount = try self.importSavesArchive(from: coordinatedURL, to: savesDir)
                } else {
                    let fileName = coordinatedURL.lastPathComponent
                    guard !self.isIgnoredSaveJunk(fileName) else {
                        throw GameImportError.noSavesFound
                    }
                    let dest = try self.safeDestinationURL(baseDir: savesDir, relativePath: fileName)
                    let parent = dest.deletingLastPathComponent()
                    if !fm.fileExists(atPath: parent.path) {
                        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    }
                    if fm.fileExists(atPath: dest.path) {
                        try fm.removeItem(at: dest)
                    }
                    try fm.copyItem(at: coordinatedURL, to: dest)
                    importedCount = 1
                }

                CatalogStore.shared.applyProtectionRecursively(at: savesDir)
                return importedCount
            }
        }.value
    }

    private func isIgnoredSaveJunk(_ cleanPath: String) -> Bool {
        let lower = cleanPath.lowercased()
        let base = (cleanPath as NSString).lastPathComponent.lowercased()
        return lower == "__macosx"
            || lower.hasPrefix("__macosx/")
            || lower.contains("/__macosx/")
            || base == ".ds_store"
            || base == "thumbs.db"
            || base.hasPrefix("._")
    }

    private func mapSaveRelativePaths(_ cleanPaths: [String]) -> [String: String] {
        let valid = cleanPaths.filter { !isIgnoredSaveJunk($0) }
        guard !valid.isEmpty else { return [:] }

        var mapping: [String: String] = [:]
        var hasSavesPrefix = false
        for path in valid {
            if path.lowercased().hasPrefix("saves/") || path.lowercased().contains("/saves/") {
                hasSavesPrefix = true
                break
            }
        }

        if hasSavesPrefix {
            for path in valid {
                let parts = path.split(separator: "/").map(String.init)
                if let idx = parts.lastIndex(where: { $0.lowercased() == "saves" }), idx + 1 < parts.count {
                    let rel = parts[(idx + 1)...].joined(separator: "/")
                    mapping[path] = rel
                }
            }
            return mapping
        }

        let splitPaths = valid.map { $0.split(separator: "/").map(String.init) }
        if let firstTop = splitPaths.first?.first,
           splitPaths.allSatisfy({ $0.count > 1 && $0.first == firstTop }),
           firstTop.lowercased() != "sync"
        {
            for path in valid {
                let parts = path.split(separator: "/").map(String.init)
                mapping[path] = parts.dropFirst().joined(separator: "/")
            }
            return mapping
        }

        for path in valid {
            mapping[path] = path
        }
        return mapping
    }

    private func importSavesDirectory(from srcDir: URL, to savesDir: URL) throws -> Int {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: srcDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw GameImportError.noSavesFound
        }

        let basePath = srcDir.standardizedFileURL.path
        var filesByCleanPath: [String: URL] = [:]
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  vals.isRegularFile == true
            else { continue }
            let full = fileURL.standardizedFileURL.path
            guard full.hasPrefix(basePath + "/") else { continue }
            let relRaw = String(full.dropFirst(basePath.count + 1))
            let clean = try sanitizeRelativePath(relRaw)
            filesByCleanPath[clean] = fileURL
        }

        let mapped = mapSaveRelativePaths(Array(filesByCleanPath.keys))
        guard !mapped.isEmpty else { throw GameImportError.noSavesFound }

        var count = 0
        for (cleanPath, relDest) in mapped.sorted(by: { $0.key < $1.key }) {
            guard let srcFile = filesByCleanPath[cleanPath] else { continue }
            let dest = try safeDestinationURL(baseDir: savesDir, relativePath: relDest)
            try autoreleasepool {
                let parent = dest.deletingLastPathComponent()
                if !fm.fileExists(atPath: parent.path) {
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                }
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: srcFile, to: dest)
                count += 1
            }
        }
        return count
    }

    private func importSavesArchive(from archiveURL: URL, to savesDir: URL) throws -> Int {
        let reader = try StreamingZipReader(url: archiveURL)
        var entriesByCleanPath: [String: StreamingZipReader.Entry] = [:]
        for entry in reader.entries where !entry.isDirectory {
            let normalized = entry.name.replacingOccurrences(of: "\\", with: "/")
            let clean = try sanitizeRelativePath(normalized)
            entriesByCleanPath[clean] = entry
        }

        let mapped = mapSaveRelativePaths(Array(entriesByCleanPath.keys))
        guard !mapped.isEmpty else { throw GameImportError.noSavesFound }

        var count = 0
        for (cleanPath, relDest) in mapped.sorted(by: { $0.key < $1.key }) {
            guard let entry = entriesByCleanPath[cleanPath] else { continue }
            let dest = try safeDestinationURL(baseDir: savesDir, relativePath: relDest)
            try autoreleasepool {
                try reader.extractEntry(entry, to: dest)
                count += 1
            }
        }
        return count
    }

    private func isCoverPath(_ cleanPath: String) -> Bool {
        cleanPath.hasSuffix("gui/window_icon.png")
            || cleanPath.hasSuffix("gui/main_menu.png")
            || cleanPath.hasSuffix("presplash.png")
            || (cleanPath.contains("ic_launcher") && cleanPath.hasSuffix(".png"))
    }
}

/// Manages incoming files shared via "Open in Ren2iOS" (CFBundleDocumentTypes / Documents/Inbox).
@MainActor
final class PendingImportManager: ObservableObject {
    static let shared = PendingImportManager()

    @Published private(set) var pendingQueueVersion: Int = 0
    private var queue: [URL] = []

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scanDocumentsInbox()
            }
        }
    }

    func dequeueNext() -> URL? {
        guard !queue.isEmpty else { return nil }
        return queue.removeFirst()
    }

    func scanDocumentsInbox() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let inboxDir = docs.appendingPathComponent("Inbox", isDirectory: true)
        guard let items = try? fm.contentsOfDirectory(
            at: inboxDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for item in items {
            enqueueIncomingURL(item)
        }
    }

    func enqueueIncomingURL(_ url: URL) {
        let fm = FileManager.default
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var isDirObj: ObjCBool = false
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var stagedURL: URL?

        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { coordinatedURL in
            guard fm.fileExists(atPath: coordinatedURL.path, isDirectory: &isDirObj) else { return }
            if isDirObj.boolValue {
                stagedURL = url
                return
            }
            let stagingDir = fm.temporaryDirectory
                .appendingPathComponent("ren2ios-inbox", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let dest = stagingDir.appendingPathComponent(coordinatedURL.lastPathComponent)
            try? fm.removeItem(at: dest)
            if (try? fm.copyItem(at: coordinatedURL, to: dest)) != nil {
                stagedURL = dest
            }
        }

        if let stagedURL {
            if url.resolvingSymlinksInPath().path.contains("/Documents/Inbox/") {
                try? fm.removeItem(at: url)
            }
            queue.append(stagedURL)
            pendingQueueVersion += 1
        }
    }
}
