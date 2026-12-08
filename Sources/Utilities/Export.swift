import SwiftUI
import UIKit
import CoreText

// MARK: - Texto en línea (negrita, cursiva, código)

struct InlineRun {
    var text: String
    var bold = false
    var italic = false
    var code = false
}

enum InlineParser {
    /// Interpreta **negrita**, *cursiva*, `código` y [enlaces](url) de una línea de Markdown.
    static func runs(_ source: String) -> [InlineRun] {
        let chars = Array(MarkdownParser.clean(source))
        var runs: [InlineRun] = []
        var buffer = ""
        var bold = false
        var italic = false
        var code = false

        func flush() {
            if !buffer.isEmpty {
                runs.append(InlineRun(text: buffer, bold: bold, italic: italic, code: code))
                buffer = ""
            }
        }

        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "`" {
                flush()
                code.toggle()
                i += 1
                continue
            }
            if !code {
                if c == "*", i + 1 < chars.count, chars[i + 1] == "*" {
                    flush()
                    bold.toggle()
                    i += 2
                    continue
                }
                if c == "*" {
                    flush()
                    italic.toggle()
                    i += 1
                    continue
                }
                if c == "[",
                   let close = chars[i...].firstIndex(of: "]"),
                   close + 1 < chars.count, chars[close + 1] == "(",
                   let paren = chars[(close + 2)...].firstIndex(of: ")") {
                    buffer += String(chars[(i + 1)..<close])
                    i = paren + 1
                    continue
                }
            }
            buffer.append(c)
            i += 1
        }
        flush()
        return runs
    }
}

// MARK: - Exportador

enum ExportKind {
    case pdf
    case word
}

enum DocumentExporter {
    static func export(_ kind: ExportKind, markdown: String) throws -> URL {
        let title = suggestedTitle(from: markdown)
        switch kind {
        case .pdf: return try makePDF(markdown: markdown, title: title)
        case .word: return try makeDOCX(markdown: markdown, title: title)
        }
    }

    /// Nombre del archivo: el primer título del texto, o su primera línea.
    static func suggestedTitle(from markdown: String) -> String {
        let blocks = MarkdownParser.parse(markdown)
        var raw = ""
        for block in blocks {
            if case .heading(let text) = block { raw = text; break }
        }
        if raw.isEmpty {
            for block in blocks {
                if case .paragraph(let text) = block { raw = text; break }
            }
        }
        let plain = InlineParser.runs(raw).map { $0.text }.joined()
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r")
        let cleaned = plain.components(separatedBy: forbidden).joined(separator: " ").trimmed
        return cleaned.isEmpty ? "Lauv AI" : String(cleaned.prefix(50)).trimmed
    }

    private static func write(_ data: Data, name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lauv-export", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: PDF

    static func makePDF(markdown: String, title: String) throws -> URL {
        let attributed = pdfText(from: MarkdownParser.parse(markdown))
        let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)   // A4
        let margin: CGFloat = 54

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title]
        let renderer = UIGraphicsPDFRenderer(bounds: page, format: format)

        let data = renderer.pdfData { context in
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            var location = 0
            repeat {
                context.beginPage()
                let cg = context.cgContext
                cg.saveGState()
                cg.translateBy(x: 0, y: page.height)
                cg.scaleBy(x: 1, y: -1)

                let path = CGPath(rect: page.insetBy(dx: margin, dy: margin), transform: nil)
                let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
                CTFrameDraw(frame, cg)
                let visible = CTFrameGetVisibleStringRange(frame)
                cg.restoreGState()

                if visible.length == 0 { break }
                location += visible.length
            } while location < attributed.length
        }
        return try write(data, name: title + ".pdf")
    }

    private static func pdfFont(_ base: UIFont, _ run: InlineRun) -> UIFont {
        if run.code {
            return UIFont.monospacedSystemFont(ofSize: base.pointSize - 1, weight: .regular)
        }
        var traits = base.fontDescriptor.symbolicTraits
        if run.bold { traits.insert(.traitBold) }
        if run.italic { traits.insert(.traitItalic) }
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    private static func pdfText(from blocks: [MDBlock]) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let body = UIFont.systemFont(ofSize: 11.5)

        func style(spacing: CGFloat, before: CGFloat = 0, indent: CGFloat = 0, hanging: CGFloat = 0) -> NSParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            paragraph.paragraphSpacing = spacing
            paragraph.paragraphSpacingBefore = before
            paragraph.firstLineHeadIndent = indent
            paragraph.headIndent = indent + hanging
            return paragraph
        }

        func append(_ runs: [InlineRun], base: UIFont, color: UIColor = .black, style: NSParagraphStyle,
                    prefix: String = "", forceBold: Bool = false) {
            if !prefix.isEmpty {
                output.append(NSAttributedString(string: prefix, attributes: [
                    .font: base, .foregroundColor: color, .paragraphStyle: style
                ]))
            }
            for var run in runs {
                if forceBold { run.bold = true }
                output.append(NSAttributedString(string: run.text, attributes: [
                    .font: pdfFont(base, run), .foregroundColor: color, .paragraphStyle: style
                ]))
            }
            output.append(NSAttributedString(string: "\n", attributes: [
                .font: base, .foregroundColor: color, .paragraphStyle: style
            ]))
        }

        for block in blocks {
            switch block {
            case .paragraph(let text):
                append(InlineParser.runs(text), base: body, style: style(spacing: 8))
            case .heading(let text):
                append(InlineParser.runs(text), base: UIFont.systemFont(ofSize: 17), style: style(spacing: 6, before: 8), forceBold: true)
            case .bullet(let text, let indent):
                append(InlineParser.runs(text), base: body,
                       style: style(spacing: 3, indent: 6 + CGFloat(indent) * 16, hanging: 12), prefix: "•  ")
            case .numbered(let number, let text):
                append(InlineParser.runs(text), base: body,
                       style: style(spacing: 3, indent: 6, hanging: 16), prefix: "\(number).  ")
            case .quote(let text):
                append(InlineParser.runs(text), base: UIFont.italicSystemFont(ofSize: 11.5),
                       color: UIColor.darkGray, style: style(spacing: 8, indent: 12))
            case .code(_, let text):
                let mono = UIFont.monospacedSystemFont(ofSize: 10, weight: .regular)
                append([InlineRun(text: text, code: true)], base: mono,
                       color: UIColor(white: 0.15, alpha: 1), style: style(spacing: 8, indent: 8))
            case .rule:
                append([InlineRun(text: String(repeating: "─", count: 46))], base: body,
                       color: UIColor.lightGray, style: style(spacing: 8))
            case .table(let header, let rows):
                var headerRuns: [InlineRun] = []
                for (index, cell) in header.enumerated() {
                    if index > 0 { headerRuns.append(InlineRun(text: "  |  ")) }
                    headerRuns += InlineParser.runs(cell)
                }
                append(headerRuns, base: body, style: style(spacing: 3), forceBold: true)
                for row in rows {
                    var runs: [InlineRun] = []
                    for (index, cell) in row.enumerated() {
                        if index > 0 { runs.append(InlineRun(text: "  |  ")) }
                        var cellRuns = InlineParser.runs(cell)
                        if index == 0 { cellRuns = cellRuns.map { var r = $0; r.bold = true; return r } }
                        runs += cellRuns
                    }
                    append(runs, base: body, style: style(spacing: 3, indent: 6))
                }
                output.append(NSAttributedString(string: "\n", attributes: [.font: body]))
            }
        }
        return output
    }

    // MARK: Word (.docx)

    static func makeDOCX(markdown: String, title: String) throws -> URL {
        let body = MarkdownParser.parse(markdown).map { docxXML(for: $0) }.joined()

        let document = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>"
            + body
            + "<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/>"
            + "<w:pgMar w:top=\"1134\" w:right=\"1134\" w:bottom=\"1134\" w:left=\"1134\" w:header=\"709\" w:footer=\"709\" w:gutter=\"0\"/>"
            + "</w:sectPr></w:body></w:document>"

        let contentTypes = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + "<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>"
            + "<Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>"
            + "</Types>"

        let rootRels = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/>"
            + "</Relationships>"

        let documentRels = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
            + "</Relationships>"

        let styles = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
            + "<w:docDefaults><w:rPrDefault><w:rPr>"
            + "<w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:eastAsia=\"Calibri\" w:cs=\"Calibri\"/>"
            + "<w:sz w:val=\"22\"/><w:szCs w:val=\"22\"/><w:lang w:val=\"es-ES\"/>"
            + "</w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after=\"120\" w:line=\"264\" w:lineRule=\"auto\"/></w:pPr></w:pPrDefault></w:docDefaults>"
            + "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>"
            + "</w:styles>"

        let files: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rootRels.utf8)),
            ("word/_rels/document.xml.rels", Data(documentRels.utf8)),
            ("word/styles.xml", Data(styles.utf8)),
            ("word/document.xml", Data(document.utf8))
        ]
        return try write(ZipWriter.archive(files), name: title + ".docx")
    }

    private static func escape(_ text: String) -> String {
        let valid = String(text.unicodeScalars.filter { $0.value >= 0x20 || $0.value == 9 })
        return valid
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func docxRun(_ run: InlineRun, size: Int? = nil, forceBold: Bool = false, color: String? = nil) -> String {
        var props = ""
        if run.code { props += "<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/>" }
        if run.bold || forceBold { props += "<w:b/>" }
        if run.italic { props += "<w:i/>" }
        if let color { props += "<w:color w:val=\"\(color)\"/>" }
        if let size { props += "<w:sz w:val=\"\(size)\"/>" }
        let rPr = props.isEmpty ? "" : "<w:rPr>\(props)</w:rPr>"

        var xml = ""
        for (index, part) in run.text.components(separatedBy: "\n").enumerated() {
            if index > 0 { xml += "<w:r>\(rPr)<w:br/></w:r>" }
            if !part.isEmpty { xml += "<w:r>\(rPr)<w:t xml:space=\"preserve\">\(escape(part))</w:t></w:r>" }
        }
        return xml
    }

    private static func docxRuns(_ text: String, size: Int? = nil, forceBold: Bool = false,
                                 italic: Bool = false, color: String? = nil) -> String {
        InlineParser.runs(text).map { run -> String in
            var copy = run
            if italic { copy.italic = true }
            return docxRun(copy, size: size, forceBold: forceBold, color: color)
        }.joined()
    }

    private static func docxParagraph(_ content: String, properties: String = "") -> String {
        "<w:p>" + (properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>") + content + "</w:p>"
    }

    private static func docxXML(for block: MDBlock) -> String {
        switch block {
        case .paragraph(let text):
            return docxParagraph(docxRuns(text), properties: "<w:spacing w:after=\"120\"/>")

        case .heading(let text):
            return docxParagraph(
                docxRuns(text, size: 32, forceBold: true),
                properties: "<w:keepNext/><w:spacing w:before=\"240\" w:after=\"120\"/>"
            )

        case .bullet(let text, let indent):
            let left = 720 + indent * 360
            return docxParagraph(
                docxRun(InlineRun(text: "• ")) + docxRuns(text),
                properties: "<w:spacing w:after=\"60\"/><w:ind w:left=\"\(left)\" w:hanging=\"360\"/>"
            )

        case .numbered(let number, let text):
            return docxParagraph(
                docxRun(InlineRun(text: "\(number). ")) + docxRuns(text),
                properties: "<w:spacing w:after=\"60\"/><w:ind w:left=\"720\" w:hanging=\"360\"/>"
            )

        case .quote(let text):
            return docxParagraph(
                docxRuns(text, italic: true, color: "666666"),
                properties: "<w:pBdr><w:left w:val=\"single\" w:sz=\"12\" w:space=\"8\" w:color=\"999999\"/></w:pBdr>"
                    + "<w:spacing w:after=\"120\"/><w:ind w:left=\"360\"/>"
            )

        case .code(_, let text):
            let lines = text.components(separatedBy: "\n")
            let paragraphs = lines.map { line in
                docxParagraph(
                    line.isEmpty ? "" : docxRun(InlineRun(text: line, code: true), size: 20),
                    properties: "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/><w:spacing w:after=\"0\"/>"
                )
            }.joined()
            return paragraphs + docxParagraph("", properties: "<w:spacing w:after=\"60\"/>")

        case .rule:
            return docxParagraph(
                "",
                properties: "<w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"999999\"/></w:pBdr><w:spacing w:after=\"120\"/>"
            )

        case .table(let header, let rows):
            return docxTable(header: header, rows: rows)
        }
    }

    private static func docxTable(header: [String], rows: [[String]]) -> String {
        let columns = max(header.count, 1)
        let width = 9638 / columns
        let border = { (name: String) in "<w:\(name) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"999999\"/>" }

        var xml = "<w:tbl><w:tblPr><w:tblW w:w=\"9638\" w:type=\"dxa\"/><w:tblBorders>"
            + border("top") + border("left") + border("bottom") + border("right")
            + border("insideH") + border("insideV")
            + "</w:tblBorders><w:tblLayout w:type=\"fixed\"/>"
            + "<w:tblCellMar><w:top w:w=\"60\" w:type=\"dxa\"/><w:left w:w=\"100\" w:type=\"dxa\"/>"
            + "<w:bottom w:w=\"60\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr>"
        xml += "<w:tblGrid>" + String(repeating: "<w:gridCol w:w=\"\(width)\"/>", count: columns) + "</w:tblGrid>"

        func row(_ cells: [String], isHeader: Bool) -> String {
            var result = "<w:tr>"
            for column in 0..<columns {
                let text = cells.indices.contains(column) ? cells[column] : ""
                let shade = isHeader ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"E8E8F5\"/>" : ""
                result += "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>\(shade)</w:tcPr>"
                result += docxParagraph(docxRuns(text, forceBold: isHeader), properties: "<w:spacing w:after=\"0\"/>")
                result += "</w:tc>"
            }
            return result + "</w:tr>"
        }

        xml += row(header, isHeader: true)
        for cells in rows { xml += row(cells, isHeader: false) }
        xml += "</w:tbl><w:p/>"
        return xml
    }
}

// MARK: - ZIP sin compresión (suficiente para .docx)

enum ZipWriter {
    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for byte in data {
            c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
        }
        return c ^ 0xFFFFFFFF
    }

    private static func u16(_ value: Int) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
    }

    private static func u32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
    }

    static func archive(_ files: [(name: String, data: Data)]) -> Data {
        var output = Data()
        var central = Data()

        for file in files {
            let name = Data(file.name.utf8)
            let crc = crc32(file.data)
            let size = UInt32(file.data.count)
            let offset = UInt32(output.count)

            // Cabecera local
            output.append(contentsOf: u32(0x04034B50))
            output.append(contentsOf: u16(20))      // versión necesaria
            output.append(contentsOf: u16(0))       // flags
            output.append(contentsOf: u16(0))       // método: sin compresión
            output.append(contentsOf: u16(0))       // hora
            output.append(contentsOf: u16(33))      // fecha (1980-01-01)
            output.append(contentsOf: u32(crc))
            output.append(contentsOf: u32(size))
            output.append(contentsOf: u32(size))
            output.append(contentsOf: u16(name.count))
            output.append(contentsOf: u16(0))
            output.append(name)
            output.append(file.data)

            // Entrada del directorio central
            central.append(contentsOf: u32(0x02014B50))
            central.append(contentsOf: u16(20))
            central.append(contentsOf: u16(20))
            central.append(contentsOf: u16(0))
            central.append(contentsOf: u16(0))
            central.append(contentsOf: u16(0))
            central.append(contentsOf: u16(33))
            central.append(contentsOf: u32(crc))
            central.append(contentsOf: u32(size))
            central.append(contentsOf: u32(size))
            central.append(contentsOf: u16(name.count))
            central.append(contentsOf: u16(0))
            central.append(contentsOf: u16(0))
            central.append(contentsOf: u16(0))
            central.append(contentsOf: u16(0))
            central.append(contentsOf: u32(0))
            central.append(contentsOf: u32(offset))
            central.append(name)
        }

        let centralOffset = UInt32(output.count)
        output.append(central)

        // Fin del directorio central
        output.append(contentsOf: u32(0x06054B50))
        output.append(contentsOf: u16(0))
        output.append(contentsOf: u16(0))
        output.append(contentsOf: u16(files.count))
        output.append(contentsOf: u16(files.count))
        output.append(contentsOf: u32(UInt32(central.count)))
        output.append(contentsOf: u32(centralOffset))
        output.append(contentsOf: u16(0))
        return output
    }
}

// MARK: - Hoja de compartir

struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
