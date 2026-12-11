import Foundation

// MARK: - Contexto de enlaces (YouTube y páginas web)

struct WebPage: Sendable {
    let url: String
    let title: String?
    /// nil = no se pudo descargar la página o no tenía texto legible.
    let text: String?
}

/// Material extra que acompaña al último mensaje del usuario en una petición a Orion.
struct MessageContext: Sendable {
    var youtubeURLs: [String] = []
    var pages: [WebPage] = []
    /// Memoria de chats anteriores recuperada con la RAG local (inyectada automáticamente).
    var memoryBlock: String? = nil

    static let empty = MessageContext()

    /// Bloque de texto con las páginas web, que se antepone a la pregunta del usuario.
    var promptBlock: String? {
        var blocks: [String] = []
        if let memoryBlock, !memoryBlock.isEmpty {
            blocks.append(memoryBlock)
        }
        guard !pages.isEmpty else { return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n") }
        blocks.append("Contexto extraído de las páginas web que mencionó el usuario. Úsalo para responder y nombra la fuente cuando ayude:")
        for page in pages {
            if let text = page.text {
                var attributes = "url=\"\(page.url)\""
                if let title = page.title, !title.isEmpty {
                    let safeTitle = title.replacingOccurrences(of: "\"", with: "'")
                    attributes += " titulo=\"\(safeTitle)\""
                }
                blocks.append("<pagina \(attributes)>\n\(text)\n</pagina>")
            } else {
                blocks.append("<pagina url=\"\(page.url)\">No se pudo descargar el contenido de esta página. Responde con lo que sepas y avisa brevemente al usuario de que no pudiste leerla.</pagina>")
            }
        }
        blocks.append("Mensaje del usuario:")
        return blocks.joined(separator: "\n\n")
    }
}

// MARK: - Enrutamiento automático

enum RequestRouting {
    /// Solo PDFs, imágenes o enlaces requieren Orion (Gemini); .zip y archivos de texto funcionan con cualquier proveedor.
    static func needsGemini(_ message: ChatMessage) -> Bool {
        guard message.role == .user else { return false }
        let hasPDF = message.files.contains { $0.kind == .pdf }
        return hasPDF || !message.images.isEmpty || !LinkParser.links(in: message.text).isEmpty
    }
}

// MARK: - Detección de enlaces

enum LinkKind {
    case youtube(String)
    case web(URL)
}

enum LinkParser {
    private static let pattern = try? NSRegularExpression(pattern: #"https?://[^\s<>"'`]+"#)

    /// URLs http/https del texto, sin duplicados y sin la puntuación final.
    static func links(in text: String, limit: Int = 5) -> [URL] {
        guard let regex = pattern, !text.isEmpty else { return [] }
        let ns = text as NSString
        var urls: [URL] = []
        var seen = Set<String>()

        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let raw = trimTrailing(ns.substring(with: match.range))
            guard
                let url = URL(string: raw),
                let scheme = url.scheme?.lowercased(),
                scheme == "http" || scheme == "https",
                url.host != nil
            else { continue }

            if seen.insert(url.absoluteString).inserted {
                urls.append(url)
            }
            if urls.count >= limit { break }
        }
        return urls
    }

    static func classify(_ url: URL) -> LinkKind {
        if let id = youtubeID(from: url) {
            return .youtube("https://www.youtube.com/watch?v=\(id)")
        }
        return .web(url)
    }

    private static func trimTrailing(_ value: String) -> String {
        var text = value
        let punctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "\"", "'", "»", "”", "’", "…", "]", "}", "*", ">"]
        while let last = text.last {
            if punctuation.contains(last) {
                text.removeLast()
                continue
            }
            // Un ")" final solo se quita si no cierra un "(" de la propia URL (p. ej. Wikipedia).
            if last == ")" {
                let opens = text.filter { $0 == "(" }.count
                let closes = text.filter { $0 == ")" }.count
                if closes > opens {
                    text.removeLast()
                    continue
                }
            }
            break
        }
        return text
    }

    /// Identificador del vídeo si la URL es de YouTube (youtube.com o youtu.be); nil si no es un vídeo.
    private static func youtubeID(from url: URL) -> String? {
        guard let rawHost = url.host?.lowercased() else { return nil }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        let isYouTube = host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
        guard isYouTube else { return nil }

        let parts = url.pathComponents.filter { $0 != "/" }

        if host == "youtu.be" {
            return parts.first.flatMap(validID)
        }
        if parts.first == "watch" {
            let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "v" })?
                .value
            return value.flatMap(validID)
        }
        if let first = parts.first, ["shorts", "embed", "live", "v"].contains(first), parts.count > 1 {
            return validID(parts[1])
        }
        return nil
    }

    private static func validID(_ value: String) -> String? {
        guard value.count == 11 else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) } ? value : nil
    }
}

// MARK: - Carga de enlaces

enum WebContentLoader {
    /// Separa los enlaces de YouTube (se envían a Orion tal cual) de las páginas web (se descargan y se limpian).
    static func load(links: [URL]) async -> MessageContext {
        var context = MessageContext()
        var webURLs: [URL] = []

        for url in links {
            switch LinkParser.classify(url) {
            case .youtube(let normalized):
                if context.youtubeURLs.count < 3, !context.youtubeURLs.contains(normalized) {
                    context.youtubeURLs.append(normalized)
                }
            case .web(let page):
                if webURLs.count < 3 { webURLs.append(page) }
            }
        }

        context.pages = await withTaskGroup(of: (Int, WebPage).self, returning: [WebPage].self) { group in
            for (index, url) in webURLs.enumerated() {
                group.addTask { (index, await WebFetcher.load(url)) }
            }
            var results: [(Int, WebPage)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        return context
    }
}

// MARK: - Descarga de una página

enum WebFetcher {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        return URLSession(configuration: configuration)
    }()

    private static let maxBytes = 1_500_000

    static func load(_ url: URL, maxChars: Int = 12_000) async -> WebPage {
        let failure = WebPage(url: url.absoluteString, title: nil, text: nil)

        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue("es-ES,es;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return failure
            }

            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let readable = type.isEmpty || ["text/", "html", "xml", "json"].contains { type.contains($0) }
            guard readable else { return failure }

            let body = data.count > maxBytes ? Data(data.prefix(maxBytes)) : data
            guard let raw = decode(body) else { return failure }

            let title: String?
            let text: String
            if type.contains("text/plain") || type.contains("json") {
                title = nil
                text = HTMLText.truncate(raw.trimmed, maxChars: maxChars)
            } else {
                let extracted = HTMLText.extract(html: raw, maxChars: maxChars)
                title = extracted.title
                text = extracted.text
            }

            // Páginas que solo funcionan con JavaScript devuelven casi nada: se tratan como no legibles.
            guard text.count >= 80 else { return failure }
            return WebPage(url: url.absoluteString, title: title, text: text)
        } catch {
            return failure
        }
    }

    private static func decode(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
    }
}

// MARK: - HTML → texto legible

enum HTMLText {
    static func extract(html rawHTML: String, maxChars: Int) -> (title: String?, text: String) {
        var html = rawHTML

        var title: String? = nil
        if let found = firstCapture(#"<title[^>]*>(.*?)</title>"#, in: html) {
            let clean = collapseSpaces(decodeEntities(found))
            title = clean.isEmpty ? nil : String(clean.prefix(160))
        }

        // Fuera lo que no es contenido legible.
        for tag in ["script", "style", "noscript", "svg", "head", "nav", "footer", "iframe", "template"] {
            html = replacing("<\(tag)\\b[^>]*>.*?</\(tag)\\s*>", in: html, with: " ")
        }
        html = replacing("<!--.*?-->", in: html, with: " ")

        // Si hay un <main> o <article> con contenido suficiente, es lo que importa.
        if let main = firstCapture(#"<main\b[^>]*>(.*?)</main>"#, in: html), main.count > 400 {
            html = main
        } else if let article = firstCapture(#"<article\b[^>]*>(.*?)</article>"#, in: html), article.count > 400 {
            html = article
        }

        html = replacing(#"<br\s*/?>"#, in: html, with: "\n")
        html = replacing(#"</(p|div|li|tr|h[1-6]|section|article|ul|ol|table|blockquote|pre|header|dd|dt)\s*>"#, in: html, with: "\n")
        html = replacing(#"<li\b[^>]*>"#, in: html, with: "\n• ")
        html = replacing(#"<[^>]+>"#, in: html, with: "")

        let text = truncate(normalizeWhitespace(decodeEntities(html)), maxChars: maxChars)
        return (title, text)
    }

    static func truncate(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        var cut = String(text.prefix(maxChars))
        if let boundary = cut.lastIndex(where: { $0 == "\n" || $0 == " " }),
           cut.distance(from: boundary, to: cut.endIndex) < 200 {
            cut = String(cut[..<boundary])
        }
        return cut + "\n[…contenido recortado…]"
    }

    // MARK: Utilidades

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        guard let expression = regex(pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return expression.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let expression = regex(pattern) else { return nil }
        let ns = text as NSString
        guard
            let match = expression.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
            match.numberOfRanges > 1,
            match.range(at: 1).location != NSNotFound
        else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    private static func collapseSpaces(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        let spaced = replacing(#"[ \t\r]+"#, in: text.replacingOccurrences(of: "\u{00A0}", with: " "), with: " ")
        var lines: [String] = []
        var previousBlank = false
        for rawLine in spaced.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !previousBlank && !lines.isEmpty { lines.append("") }
                previousBlank = true
            } else {
                lines.append(line)
                previousBlank = false
            }
        }
        return lines.joined(separator: "\n").trimmed
    }

    private static let namedEntities: [String: String] = [
        "&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'",
        "&ntilde;": "ñ", "&Ntilde;": "Ñ", "&aacute;": "á", "&eacute;": "é", "&iacute;": "í",
        "&oacute;": "ó", "&uacute;": "ú", "&Aacute;": "Á", "&Eacute;": "É", "&Iacute;": "Í",
        "&Oacute;": "Ó", "&Uacute;": "Ú", "&uuml;": "ü", "&Uuml;": "Ü", "&iexcl;": "¡",
        "&iquest;": "¿", "&mdash;": "—", "&ndash;": "–", "&hellip;": "…", "&laquo;": "«",
        "&raquo;": "»", "&ldquo;": "“", "&rdquo;": "”", "&lsquo;": "‘", "&rsquo;": "’",
        "&copy;": "©", "&reg;": "®", "&euro;": "€", "&middot;": "·", "&bull;": "•"
    ]

    static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var text = input

        // Numéricas: &#233; y &#xE9;
        if let numeric = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|[0-9]+);"#) {
            let ns = text as NSString
            let matches = numeric.matches(in: text, range: NSRange(location: 0, length: ns.length))
            let mutable = NSMutableString(string: text)
            for match in matches.reversed() {
                let code = ns.substring(with: match.range(at: 1))
                let value: UInt32? = code.lowercased().hasPrefix("x")
                    ? UInt32(code.dropFirst(), radix: 16)
                    : UInt32(code, radix: 10)
                if let value, let scalar = Unicode.Scalar(value) {
                    mutable.replaceCharacters(in: match.range, with: String(Character(scalar)))
                }
            }
            text = mutable as String
        }

        for (entity, value) in namedEntities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.replacingOccurrences(of: "&amp;", with: "&")
    }
}
