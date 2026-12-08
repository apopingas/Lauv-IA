import SwiftUI
import UIKit

// MARK: - Markdown básico

enum MDBlock {
    case paragraph(String)
    case heading(String)
    case bullet(String, indent: Int)
    case numbered(String, String)
    case quote(String)
    case code(language: String?, content: String)
    case table(header: [String], rows: [[String]])
    case rule
}

enum MarkdownParser {
    /// Convierte etiquetas <br> (que algunos modelos escriben en tablas y listas) en saltos de línea.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(
            of: "<br\\s*/?>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
    }

    static func parse(_ text: String) -> [MDBlock] {
        let lines = text
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "\r", with: "") }

        var blocks: [MDBlock] = []
        var paragraph: [String] = []
        var code: [String] = []
        var codeLanguage: String?
        var inCode = false
        var index = 0

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }

        while index < lines.count {
            let line = lines[index]
            index += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCode {
                    blocks.append(.code(language: codeLanguage, content: code.joined(separator: "\n")))
                    code.removeAll()
                    codeLanguage = nil
                    inCode = false
                } else {
                    flushParagraph()
                    let lang = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    codeLanguage = lang.isEmpty ? nil : lang
                    inCode = true
                }
                continue
            }
            if inCode {
                code.append(line)
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            if isRule(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                continue
            }
            if let heading = headingText(trimmed) {
                flushParagraph()
                blocks.append(.heading(heading))
                continue
            }

            // Tabla: una fila que empieza por "|" seguida de la fila separadora |---|---|
            if trimmed.hasPrefix("|"), index < lines.count, isSeparator(lines[index]) {
                flushParagraph()
                let header = cells(of: trimmed)
                index += 1   // salta la fila separadora

                var rows: [[String]] = []
                var current = ""
                while index < lines.count {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    if next.isEmpty { break }

                    let currentComplete = current.hasSuffix("|") && cells(of: current).count >= header.count
                    if current.isEmpty {
                        if next.hasPrefix("|") { current = next } else { break }
                    } else if !currentComplete {
                        current += " " + next            // fila partida en varias líneas
                    } else if next.hasPrefix("|") {
                        rows.append(cells(of: current))
                        current = next
                    } else {
                        break
                    }
                    index += 1
                }
                if !current.isEmpty { rows.append(cells(of: current)) }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                let leadingSpaces = line.prefix(while: { $0 == " " }).count
                blocks.append(.bullet(String(trimmed.dropFirst(2)), indent: min(leadingSpaces / 2, 3)))
                continue
            }
            if let item = numberedItem(trimmed) {
                flushParagraph()
                blocks.append(.numbered(item.number, item.text))
                continue
            }
            if trimmed.hasPrefix("> ") {
                flushParagraph()
                blocks.append(.quote(String(trimmed.dropFirst(2))))
                continue
            }
            paragraph.append(trimmed)
        }

        if inCode {
            blocks.append(.code(language: codeLanguage, content: code.joined(separator: "\n")))
        }
        flushParagraph()
        return blocks
    }

    private static func isRule(_ line: String) -> Bool {
        guard line.count >= 3, let first = line.first, "-*_".contains(first) else { return false }
        return line.allSatisfy { $0 == first }
    }

    private static func isSeparator(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return text.contains("-") && text.contains("|") && text.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(of row: String) -> [String] {
        var text = row.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func headingText(_ line: String) -> String? {
        let hashes = line.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = line.dropFirst(hashes.count)
        guard rest.hasPrefix(" ") else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    private static func numberedItem(_ line: String) -> (number: String, text: String)? {
        let digits = line.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return (String(digits), String(rest.dropFirst(2)))
    }
}

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownParser.parse(text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ string: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let cleaned = MarkdownParser.clean(string)
        if let attributed = try? AttributedString(markdown: cleaned, options: options) {
            return Text(attributed)
        }
        return Text(cleaned)
    }

    @ViewBuilder
    private func blockView(_ block: MDBlock) -> some View {
        switch block {
        case .paragraph(let value):
            inline(value)
        case .heading(let value):
            inline(value)
                .font(.headline)
                .padding(.top, 2)
        case .bullet(let value, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                inline(value)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .numbered(let number, let value):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(number).").monospacedDigit()
                inline(value)
            }
        case .quote(let value):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.secondary.opacity(0.6))
                    .frame(width: 3)
                inline(value)
                    .foregroundStyle(.secondary)
            }
        case .code(let language, let value):
            CodeBlockView(language: language, code: value)
        case .table(let header, let rows):
            tableView(header: header, rows: rows)
        case .rule:
            Divider()
                .padding(.vertical, 4)
        }
    }

    // MARK: Tablas

    private func tableView(header: [String], rows: [[String]]) -> some View {
        let columns = max(header.count, 1)
        return ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        tableCell(header.indices.contains(column) ? header[column] : "", isHeader: true)
                    }
                }
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { column in
                            tableCell(rows[row].indices.contains(column) ? rows[row][column] : "", isHeader: false)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            }
        }
    }

    private func tableCell(_ text: String, isHeader: Bool) -> some View {
        inline(text)
            .font(.footnote.weight(isHeader ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minWidth: 90, maxWidth: 240, alignment: .topLeading)
            .background(isHeader ? Color.primary.opacity(0.12) : Color.primary.opacity(0.04))
            .overlay {
                Rectangle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
            }
    }
}

// MARK: - Bloque de código separado con botón de copiar

private struct CodeBlockView: View {
    let language: String?
    let code: String
    @State private var copied = false

    private var headerLabel: String {
        guard let language, !language.isEmpty else { return "Código" }
        return language.uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(headerLabel, systemImage: "chevron.left.forwardslash.chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation { copied = true }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        withAnimation { copied = false }
                    }
                } label: {
                    Label(copied ? "Copiado" : "Copiar código", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(copied ? Color.green : Color.primary.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.10), in: Capsule())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copiar bloque de código")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.28))

            Divider().opacity(0.25)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        }
        .padding(.vertical, 2)
    }
}
