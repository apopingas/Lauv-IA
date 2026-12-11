import Foundation
import Compression

/// Espacio de trabajo local del agente dentro de Documents/LauvWorkspace.
/// Permite guardar adjuntos .zip o descargas de Drive, descomprimirlos, leer/modificar archivos
/// y dejarlos listos para subir a GitHub o Google Drive.
enum WorkspaceManager {
    static var rootURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("LauvWorkspace", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// Resuelve una ruta relativa dentro del workspace bloqueando cualquier escape (`..`).
    static func resolve(_ relativePath: String) throws -> URL {
        let clean = relativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if clean.isEmpty || clean == "." { return rootURL }

        let target = rootURL.appendingPathComponent(clean).standardizedFileURL
        let rootStd = rootURL.standardizedFileURL.path
        guard target.path == rootStd || target.path.hasPrefix(rootStd + "/") else {
            throw WorkspaceError.message("Ruta no permitida fuera del workspace.")
        }
        return target
    }

    @discardableResult
    static func saveData(_ data: Data, to relativePath: String) throws -> URL {
        let target = try resolve(relativePath)
        let parent = target.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try data.write(to: target, options: .atomic)
        return target
    }

    static func readData(at relativePath: String) throws -> Data {
        let target = try resolve(relativePath)
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw WorkspaceError.message("No existe «\(relativePath)» en el workspace.")
        }
        return try Data(contentsOf: target)
    }

    static func readText(at relativePath: String) throws -> String {
        let text = try readTextRaw(at: relativePath)
        return String(text.prefix(40_000))
    }

    /// Como `readText`, pero con numeración de líneas y ventana por rangos (igual que el runner).
    static func readTextRange(at relativePath: String, startLine: Int? = nil, endLine: Int? = nil) throws -> [String: Any] {
        let text = try readTextRaw(at: relativePath)
        let lines = text.components(separatedBy: "\n")
        let total = lines.count
        let from = max(1, startLine ?? 1)
        let to = min(total, endLine ?? min(total, from + 299))
        let slice = from <= to ? Array(lines[(from - 1)..<to]) : []
        let numbered = slice.enumerated().map { "\(from + $0.offset): \($0.element)" }.joined(separator: "\n")
        return [
            "path": relativePath,
            "total_lines": total,
            "start_line": from,
            "end_line": to,
            "content": String(numbered.prefix(40_000))
        ]
    }

    private static func readTextRaw(at relativePath: String) throws -> String {
        let data = try readData(at: relativePath)
        guard !data.prefix(4096).contains(0),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else {
            throw WorkspaceError.message("«\(relativePath)» es binario y no se puede leer como texto.")
        }
        return text
    }

    /// Reemplaza UN bloque exacto de texto (como `patch_file` del runner).
    @discardableResult
    static func patchText(at relativePath: String, target: String, replacement: String) throws -> [String: Any] {
        let current = try readTextRaw(at: relativePath)
        guard !target.isEmpty, current.contains(target) else {
            throw WorkspaceError.message("No se encontró el bloque exacto a reemplazar en \(relativePath). Léelo con `workspace_read` y copia el fragmento tal cual.")
        }
        let updated = current.replacingOccurrences(of: target, with: replacement)
        try writeText(updated, to: relativePath)
        return [
            "ok": true,
            "path": relativePath,
            "lines": updated.components(separatedBy: "\n").count,
            "bytes": updated.utf8.count
        ]
    }

    /// Busca texto (literal, sin regex) en archivos de texto del workspace. Equivale a `rg` básico.
    static func search(query: String, subpath: String = "") throws -> [[String: Any]] {
        let needle = query.trimmed
        guard !needle.isEmpty else { return [] }
        let items = try listFiles(subpath: subpath)
        var hits: [[String: Any]] = []
        for item in items where (item["type"] as? String) == "file" {
            guard let rel = item["path"] as? String,
                  let text = try? readTextRaw(at: rel),
                  !text.prefix(4096).contains("\0")
            else { continue }
            let lines = text.components(separatedBy: "\n")
            for (idx, line) in lines.enumerated() where line.range(of: needle, options: .caseInsensitive) != nil {
                hits.append([
                    "path": rel,
                    "line": idx + 1,
                    "text": String(line.trimmed.prefix(240))
                ])
                if hits.count >= 120 { return hits }
            }
        }
        return hits
    }

    static func writeText(_ text: String, to relativePath: String) throws {
        try saveData(Data(text.utf8), to: relativePath)
    }

    static func listFiles(subpath: String = "") throws -> [[String: Any]] {
        let dir = try resolve(subpath)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            return []
        }
        let fm = FileManager.default
        let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        let rootPath = rootURL.standardizedFileURL.path
        var results: [[String: Any]] = []

        while let item = enumerator?.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = values?.isDirectory ?? false
            let rel = item.standardizedFileURL.path.replacingOccurrences(of: rootPath + "/", with: "")
            results.append([
                "path": rel,
                "type": isDir ? "folder" : "file",
                "size": values?.fileSize ?? 0
            ])
            if results.count >= 120 { break }
        }
        return results
    }

    /// Descomprime un archivo `.zip` del workspace en la carpeta indicada (o en una carpeta con su nombre).
    static func unzip(zipPath: String, destinationFolder: String?) throws -> [String] {
        let zipData = try readData(at: zipPath)
        let folderName: String
        if let dest = destinationFolder?.trimmingCharacters(in: .whitespacesAndNewlines), !dest.isEmpty {
            folderName = dest
        } else {
            let base = ((zipPath as NSString).lastPathComponent as NSString).deletingPathExtension
            folderName = base.isEmpty ? "extraido" : base
        }

        let entries = try ZipReader.extract(from: zipData)
        var extractedPaths: [String] = []

        for entry in entries {
            let cleanEntry = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleanEntry.isEmpty,
                  !cleanEntry.contains("__MACOSX"),
                  !cleanEntry.hasPrefix(".")
            else { continue }

            let relPath = folderName + "/" + cleanEntry
            try saveData(entry.data, to: relPath)
            extractedPaths.append(relPath)
        }
        return extractedPaths
    }

    /// Empaqueta una carpeta del workspace en un archivo `.zip` listo para subir a Drive o compartir.
    static func zip(folderPath: String, outputZipPath: String) throws -> URL {
        let items = try listFiles(subpath: folderPath)
        var archiveFiles: [(name: String, data: Data)] = []
        let prefix = folderPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        for item in items {
            guard (item["type"] as? String) == "file",
                  let rel = item["path"] as? String
            else { continue }
            let data = try readData(at: rel)
            let nameInZip: String
            if !prefix.isEmpty, rel.hasPrefix(prefix + "/") {
                nameInZip = String(rel.dropFirst(prefix.count + 1))
            } else {
                nameInZip = rel
            }
            archiveFiles.append((name: nameInZip, data: data))
        }

        let zipData = ZipWriter.archive(archiveFiles)
        return try saveData(zipData, to: outputZipPath)
    }
}

enum WorkspaceError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

// MARK: - Lector de archivos ZIP (Stored + Deflate nativo con Compression)

enum ZipReader {
    struct Entry {
        let path: String
        let data: Data
    }

    static func extract(from archiveData: Data) throws -> [Entry] {
        // Localizar End of Central Directory (0x06054b50) desde el final.
        guard archiveData.count >= 22 else {
            throw WorkspaceError.message("Archivo ZIP inválido o vacío.")
        }
        let bytes = [UInt8](archiveData)
        var eocdOffset: Int?
        let minOffset = max(0, bytes.count - 65_557)
        var pos = bytes.count - 22
        while pos >= minOffset {
            if bytes[pos] == 0x50, bytes[pos + 1] == 0x4B, bytes[pos + 2] == 0x05, bytes[pos + 3] == 0x06 {
                eocdOffset = pos
                break
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else {
            throw WorkspaceError.message("No se encontró el directorio central del ZIP.")
        }

        let entryCount = Int(readU16(bytes, eocd + 10))
        var cdOffset = Int(readU32(bytes, eocd + 16))
        var entries: [Entry] = []

        for _ in 0..<entryCount {
            guard cdOffset + 46 <= bytes.count,
                  readU32(bytes, cdOffset) == 0x02014B50
            else { break }

            let method = readU16(bytes, cdOffset + 10)
            let compressedSize = Int(readU32(bytes, cdOffset + 20))
            let uncompressedSize = Int(readU32(bytes, cdOffset + 24))
            let nameLen = Int(readU16(bytes, cdOffset + 28))
            let extraLen = Int(readU16(bytes, cdOffset + 30))
            let commentLen = Int(readU16(bytes, cdOffset + 32))
            let localHeaderOffset = Int(readU32(bytes, cdOffset + 42))

            let nameStart = cdOffset + 46
            guard nameStart + nameLen <= bytes.count else { break }
            let name = String(bytes: bytes[nameStart..<(nameStart + nameLen)], encoding: .utf8) ?? ""
            cdOffset = nameStart + nameLen + extraLen + commentLen

            // Saltar directorios explícitos
            if name.hasSuffix("/") { continue }

            guard localHeaderOffset + 30 <= bytes.count,
                  readU32(bytes, localHeaderOffset) == 0x04034B50
            else { continue }

            let localNameLen = Int(readU16(bytes, localHeaderOffset + 26))
            let localExtraLen = Int(readU16(bytes, localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compressedSize <= bytes.count else { continue }

            let compressedSlice = Data(bytes[dataStart..<(dataStart + compressedSize)])
            let extractedData: Data
            switch method {
            case 0:
                extractedData = compressedSlice
            case 8:
                extractedData = try inflateRawDeflate(compressedSlice, expectedSize: max(uncompressedSize, compressedSize * 4))
            default:
                continue
            }
            entries.append(Entry(path: name, data: extractedData))
        }
        return entries
    }

    private static func inflateRawDeflate(_ data: Data, expectedSize: Int) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var capacity = max(expectedSize, 4096)
        for _ in 0..<4 {
            var destination = Data(count: capacity)
            let decodedCount: Int = data.withUnsafeBytes { srcPtr in
                destination.withUnsafeMutableBytes { dstPtr in
                    guard let src = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let dst = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    else { return 0 }
                    return compression_decode_buffer(dst, capacity, src, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            if decodedCount > 0 && decodedCount < capacity {
                destination.count = decodedCount
                return destination
            }
            if decodedCount == capacity {
                capacity *= 2
                continue
            }
            break
        }
        throw WorkspaceError.message("No se pudo descomprimir una entrada Deflate del archivo ZIP.")
    }

    private static func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
