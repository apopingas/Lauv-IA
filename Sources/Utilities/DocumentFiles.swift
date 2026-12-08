import SwiftUI
import QuickLook

// MARK: - Documentos creados por la IA
//
// La IA escribe el documento entre las marcas  [[PDF: nombre]] ... [[FIN]]  (o [[WORD: nombre]]).
// La app las detecta, genera el archivo real y muestra una tarjeta para abrirlo o compartirlo.

struct DocumentPart {
    let kind: ExportKind
    let name: String
    let body: String
    let complete: Bool
}

struct ParsedMessage {
    var before: String
    var document: DocumentPart?
    var after: String

    /// Texto de la respuesta sin las marcas (para copiar o exportar).
    var plainText: String {
        [before, document?.body ?? "", after].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

enum DocumentTag {
    private static let startPattern = "\\[\\[\\s*(PDF|WORD)\\s*:[^\\]\\n]*\\]\\]"

    static func parse(_ text: String, isStreaming: Bool) -> ParsedMessage {
        guard let start = text.range(of: startPattern, options: [.regularExpression, .caseInsensitive]) else {
            return ParsedMessage(before: hidePartialMarker(text).trimmed, document: nil, after: "")
        }

        let before = String(text[..<start.lowerBound]).trimmed

        let inner = String(text[start])
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
        let parts = inner.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let tag = parts.first.map { String($0).trimmed.uppercased() } ?? "PDF"
        let name = parts.count > 1 ? String(parts[1]).trimmed : ""
        let kind: ExportKind = tag == "WORD" ? .word : .pdf

        let rest = String(text[start.upperBound...])
        let body: String
        let after: String
        let complete: Bool
        if let end = rest.range(of: "[[FIN]]", options: .caseInsensitive) {
            body = String(rest[..<end.lowerBound]).trimmed
            after = String(rest[end.upperBound...]).trimmed
            complete = true
        } else {
            body = (isStreaming ? hidePartialMarker(rest) : rest).trimmed
            after = ""
            complete = !isStreaming
        }

        return ParsedMessage(
            before: before,
            document: DocumentPart(kind: kind, name: name, body: body, complete: complete),
            after: after
        )
    }

    /// Mientras llega el texto, oculta una marca a medio escribir (por ejemplo "[[PD" o "[[FI").
    private static func hidePartialMarker(_ text: String) -> String {
        if text.hasSuffix("[") && !text.hasSuffix("[[") {
            return String(text.dropLast())
        }
        guard let open = text.range(of: "[[", options: .backwards) else { return text }
        if text[open.lowerBound...].contains("]]") { return text }
        return String(text[..<open.lowerBound])
    }
}

extension DocumentExporter {
    /// Nombre de archivo seguro; si la IA no dio uno, se deduce del contenido.
    static func safeName(_ raw: String, fallbackMarkdown: String) -> String {
        var name = raw.trimmed
        for ext in [".pdf", ".docx", ".doc"] where name.lowercased().hasSuffix(ext) {
            name = String(name.dropLast(ext.count))
        }
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r")
        name = name.components(separatedBy: forbidden).joined(separator: " ").trimmed
        if name.isEmpty { return suggestedTitle(from: fallbackMarkdown) }
        return String(name.prefix(50)).trimmed
    }
}

// MARK: - Tarjeta de archivo

struct DocumentCard: View {
    let part: DocumentPart

    @State private var fileURL: URL?
    @State private var failed = false
    @State private var preview: ShareFile?
    @State private var share: ShareFile?

    private var fileName: String {
        DocumentExporter.safeName(part.name, fallbackMarkdown: part.body) + (part.kind == .pdf ? ".pdf" : ".docx")
    }

    private var subtitle: String {
        if failed { return "No se pudo crear el archivo" }
        if !part.complete { return "Creando documento…" }
        if fileURL != nil { return (part.kind == .pdf ? "PDF" : "Word") + " · Toca para abrir" }
        return "Preparando…"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return HStack(spacing: 12) {
            Image(systemName: part.kind == .pdf ? "doc.richtext.fill" : "doc.text.fill")
                .font(.system(size: 26))
                .foregroundStyle(part.kind == .pdf ? Color.red : Color.blue)

            VStack(alignment: .leading, spacing: 2) {
                Text(fileName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if !part.complete {
                ProgressView()
            } else if let fileURL {
                Button {
                    share = ShareFile(url: fileURL)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Compartir archivo")
            }
        }
        .padding(12)
        .glass(in: shape, material: .thinMaterial)
        .contentShape(shape)
        .onTapGesture {
            if let fileURL { preview = ShareFile(url: fileURL) }
        }
        .task(id: part.complete ? part.body : "") {
            generate()
        }
        .sheet(item: $preview) { file in
            QuickLookPreview(url: file.url)
                .ignoresSafeArea()
        }
        .sheet(item: $share) { file in
            ShareSheet(url: file.url)
                .presentationDetents([.medium, .large])
        }
    }

    private func generate() {
        guard part.complete, !part.body.isEmpty else { return }
        let name = DocumentExporter.safeName(part.name, fallbackMarkdown: part.body)
        do {
            switch part.kind {
            case .pdf: fileURL = try DocumentExporter.makePDF(markdown: part.body, title: name)
            case .word: fileURL = try DocumentExporter.makeDOCX(markdown: part.body, title: name)
            }
            failed = false
        } catch {
            failed = true
        }
    }
}

// MARK: - Vista previa (QuickLook)

struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
