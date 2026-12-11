import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Archivo adjunto

/// Archivo adjunto a un mensaje. Los PDF conservan sus bytes (se envían a Orion en Base64);
/// los archivos de texto/código guardan su contenido como texto y sirven con cualquier proveedor.
struct FileAttachment: Identifiable, Equatable, Sendable, Codable {
    enum Kind: String, Codable, Sendable {
        case pdf
        case text
        case zip
    }

    var id = UUID()
    var name: String
    var kind: Kind
    var mimeType: String
    var byteCount: Int
    var data: Data?
    var text: String?

    /// Comparación ligera (sin los bytes): la burbuja del chat se compara en cada fragmento del streaming.
    static func == (lhs: FileAttachment, rhs: FileAttachment) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.byteCount == rhs.byteCount
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }

    /// Copia con texto extraído (PDF grande enviado como texto a Gemini).
    func copy(withText text: String) -> FileAttachment {
        FileAttachment(id: id, name: name, kind: kind, mimeType: mimeType,
                       byteCount: byteCount, data: nil, text: text)
    }

    /// Copia conservando el binario (cuando no hubo texto extraíble).
    func copy(withData data: Data) -> FileAttachment {
        FileAttachment(id: id, name: name, kind: kind, mimeType: mimeType,
                       byteCount: byteCount, data: data, text: nil)
    }
}

// MARK: - Errores de carga

enum AttachmentError: LocalizedError {
    case unreadable(String)
    case tooLarge(String)
    case unsupported(String)
    case limit(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name):
            return "No se pudo leer «\(name)». Si está en iCloud, descárgalo primero y vuelve a intentarlo."
        case .tooLarge(let name):
            return "«\(name)» supera el límite de 20 MB."
        case .unsupported(let name):
            return "«\(name)» no es un formato compatible. Usa PDF, imágenes o archivos de texto y código."
        case .limit(let text):
            return text
        }
    }
}

// MARK: - Lectura de archivos

enum AttachmentLoader {
    enum Loaded: Sendable {
        case file(FileAttachment)
        case image(Data)
    }

    static let maxFileBytes = 20 * 1024 * 1024
    static let maxTotalFileBytes = 12 * 1024 * 1024
    static let maxTextCharacters = 120_000

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff"
    ]

    /// Tipos que acepta el selector de archivos: PDF, imágenes, texto, CSV, JSON, Markdown y código fuente.
    static let allowedTypes: [UTType] = {
        var types: [UTType] = [
            .pdf, .zip, .image, .text, .plainText, .utf8PlainText, .commaSeparatedText, .tabSeparatedText,
            .json, .xml, .yaml, .html, .sourceCode, .swiftSource, .pythonScript, .javaScript,
            .cSource, .cPlusPlusSource, .shellScript
        ]
        let extensions = [
            "md", "markdown", "txt", "csv", "json", "swift", "py", "js", "jsx", "ts", "tsx", "java", "kt", "kts",
            "go", "rs", "rb", "php", "cs", "c", "h", "cpp", "hpp", "m", "mm", "sh", "sql", "css", "scss",
            "yml", "yaml", "toml", "ini", "log", "tex", "r", "dart", "lua", "gradle", "zip"
        ]
        types.append(contentsOf: extensions.compactMap { UTType(filenameExtension: $0) })
        return types
    }()

    /// Extrae el texto de un PDF con PDFKit (sin red). {} si es escaneado/imagen.
    static func extractPDFText(_ data: Data, maxChars: Int = 120_000) -> String {
        guard let doc = PDFDocument(data: data) else { return "" }
        var out = ""
        for i in 0..<doc.pageCount {
            if let page = doc.page(at: i), let s = page.string, !s.trimmed.isEmpty {
                out += s + "\n"
            }
            if out.count >= maxChars { break }
        }
        let trimmed = out.trimmed
        return trimmed.count > maxChars
            ? String(trimmed.prefix(maxChars)) + "\n[…texto del PDF recortado…]"
            : trimmed
    }

    /// Lee el archivo fuera del hilo principal y libera el acceso de seguridad al terminar.
    static func load(_ url: URL) async throws -> Loaded {
        try await Task.detached(priority: .userInitiated) {
            try Self.read(url)
        }.value
    }

    private static func read(_ url: URL) throws -> Loaded {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        let name = url.lastPathComponent
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > maxFileBytes {
            throw AttachmentError.tooLarge(name)
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            throw AttachmentError.unreadable(name)
        }
        guard data.count <= maxFileBytes else { throw AttachmentError.tooLarge(name) }

        let ext = url.pathExtension.lowercased()

        if ext == "pdf" {
            // Conserva el binario solo si es ligero; en caso contrario guarda el texto
            // extraído (sin binario) para que Gemini lo reciba como texto y no reviente
            // el límite de petición inline (~20 MB tras base64).
            let extracted = Self.extractPDFText(data)
            let keepBinary = data.count <= 5 * 1024 * 1024
            return .file(FileAttachment(
                name: name, kind: .pdf, mimeType: "application/pdf",
                byteCount: data.count, data: keepBinary ? data : nil,
                text: extracted.isEmpty ? nil : extracted
            ))
        }

        if ext == "zip" {
            _ = try? WorkspaceManager.saveData(data, to: name)
            return .file(FileAttachment(
                name: name, kind: .zip, mimeType: "application/zip",
                byteCount: data.count, data: data, text: nil
            ))
        }

        if imageExtensions.contains(ext) {
            guard let prepared = ImageUtils.prepare(data) else { throw AttachmentError.unsupported(name) }
            return .image(prepared)
        }

        // Texto / código: se descartan los binarios (contienen bytes nulos).
        if data.prefix(4096).contains(0) { throw AttachmentError.unsupported(name) }
        var text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        guard !text.trimmed.isEmpty else { throw AttachmentError.unsupported(name) }
        if text.count > maxTextCharacters {
            text = String(text.prefix(maxTextCharacters)) + "\n[…archivo recortado por su longitud…]"
        }
        return .file(FileAttachment(
            name: name, kind: .text, mimeType: "text/plain",
            byteCount: data.count, data: nil, text: text
        ))
    }
}

// MARK: - Chip de archivo

struct FileChip: View {
    let file: FileAttachment
    var onRemove: (() -> Void)? = nil

    private var iconName: String {
        switch file.kind {
        case .pdf: return "doc.richtext.fill"
        case .text: return "doc.text.fill"
        case .zip: return "doc.zipper"
        }
    }

    private var iconColor: Color {
        switch file.kind {
        case .pdf: return .red
        case .text: return .blue
        case .zip: return .orange
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 18))
                .foregroundStyle(iconColor)

            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(file.sizeLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 150, alignment: .leading)

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quitar archivo")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
