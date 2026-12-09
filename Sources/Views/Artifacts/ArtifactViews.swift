import SwiftUI
import WebKit
import UIKit

// MARK: - Visor nativo de HTML (WKWebView)

struct NativeHTMLWebView: UIViewRepresentable {
    let html: String

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.loadHTMLString(wrappedHTML, baseURL: nil)
    }

    private var wrappedHTML: String {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("<html") || lower.contains("<!doctype") {
            return trimmed
        }
        return """
        <!DOCTYPE html>
        <html lang="es">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=3.0">
        <style>
            :root { color-scheme: light dark; }
            body {
                margin: 0;
                padding: 16px;
                font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
                background: transparent;
                color: #111;
            }
            @media (prefers-color-scheme: dark) {
                body { color: #f5f5f7; background: #0b0b0f; }
            }
            svg { max-width: 100%; height: auto; display: block; margin: 0 auto; }
        </style>
        </head>
        <body>
        \(trimmed)
        </body>
        </html>
        """
    }
}

// MARK: - Tarjeta inline en el chat

struct ArtifactInlineCard: View {
    let artifact: ArtifactItem
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(artifact.kind.tint.opacity(0.18))
                        .frame(width: 42, height: 42)
                    Image(systemName: artifact.kind.icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(artifact.kind.tint)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(artifact.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(artifact.kind.label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(artifact.kind.tint)
                        if !artifact.summary.trimmed.isEmpty {
                            Text("· \(artifact.summary)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 8)

                Text("Abrir")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(artifact.kind.tint)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(artifact.kind.tint.opacity(0.16), in: Capsule())
            }
            .padding(12)
            .glass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), material: .regularMaterial)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Visor completo del Artifact (Vista previa nativa + Código + Exportar)

struct ArtifactViewerSheet: View {
    let artifact: ArtifactItem
    @Environment(\.dismiss) private var dismiss
    @State private var showSource = false
    @State private var copied = false
    @State private var savedToWorkspace = false
    @State private var shareFile: ShareFile?

    var body: some View {
        NavigationStack {
            Group {
                if showSource || artifact.kind == .code {
                    ScrollView([.vertical, .horizontal]) {
                        Text(artifact.content)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if artifact.kind == .html || artifact.kind == .svg {
                    NativeHTMLWebView(html: artifact.content)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    ScrollView {
                        MarkdownView(text: artifact.content)
                            .padding(16)
                    }
                }
            }
            .navigationTitle(artifact.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if artifact.kind != .code {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showSource.toggle()
                            }
                        } label: {
                            Image(systemName: showSource ? "eye.fill" : "chevron.left.forwardslash.chevron.right")
                        }
                        .accessibilityLabel(showSource ? "Ver vista previa" : "Ver código")
                    }

                    Menu {
                        Button {
                            UIPasteboard.general.string = artifact.content
                            copied = true
                        } label: {
                            Label(copied ? "Copiado" : "Copiar contenido", systemImage: "doc.on.doc")
                        }
                        Button {
                            saveToWorkspace()
                        } label: {
                            Label(savedToWorkspace ? "Guardado en Workspace" : "Guardar en Workspace", systemImage: "archivebox")
                        }
                        Button {
                            exportShare()
                        } label: {
                            Label("Compartir archivo", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(item: $shareFile) { file in
                ShareSheet(url: file.url)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private func sanitizedFileName() -> String {
        let base = artifact.title
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let name = base.isEmpty ? "artifact" : base
        return "\(name).\(artifact.kind.fileExtension)"
    }

    private func saveToWorkspace() {
        let fileName = sanitizedFileName()
        try? WorkspaceManager.writeText(artifact.content, to: fileName)
        savedToWorkspace = true
    }

    private func exportShare() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(sanitizedFileName())
        try? Data(artifact.content.utf8).write(to: url, options: .atomic)
        shareFile = ShareFile(url: url)
    }
}

// MARK: - Zona de Artifacts y Workspace

struct ArtifactsZoneView: View {
    @ObservedObject private var store = ArtifactStore.shared
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable {
        case artifacts = "Artifacts"
        case workspace = "Workspace"
    }

    @State private var tab: Tab = .artifacts
    @State private var selectedArtifact: ArtifactItem?
    @State private var workspaceFiles: [[String: Any]] = []
    @State private var shareFile: ShareFile?

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()

                VStack(spacing: 12) {
                    Picker("Sección", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    if tab == .artifacts {
                        artifactsList
                    } else {
                        workspaceList
                    }
                }
            }
            .navigationTitle("Artifacts y Archivos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cerrar") { dismiss() }
                }
                if tab == .artifacts && !store.artifacts.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Limpiar", role: .destructive) {
                            store.clearAll()
                        }
                    }
                } else if tab == .workspace {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            reloadWorkspace()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
            .onAppear { reloadWorkspace() }
            .onChange(of: tab) { _, newTab in
                if newTab == .workspace { reloadWorkspace() }
            }
            .sheet(item: $selectedArtifact) { item in
                ArtifactViewerSheet(artifact: item)
            }
            .sheet(item: $shareFile) { file in
                ShareSheet(url: file.url)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    @ViewBuilder
    private var artifactsList: some View {
        if store.artifacts.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 38))
                    .foregroundStyle(.secondary)
                Text("Aún no hay Artifacts")
                    .font(.headline)
                Text("Cuando Lauv cree una página HTML interactiva, un diagrama SVG, un documento o código, aparecerá aquí y en el chat.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(store.artifacts) { item in
                        ArtifactInlineCard(artifact: item) {
                            selectedArtifact = item
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                store.delete(item)
                            } label: {
                                Label("Eliminar", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private var workspaceList: some View {
        if workspaceFiles.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "archivebox")
                    .font(.system(size: 38))
                    .foregroundStyle(.secondary)
                Text("Workspace vacío")
                    .font(.headline)
                Text("Aquí aparecen los archivos .zip adjuntos o descargados de Drive/URLs, las carpetas descomprimidas y los archivos editados.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(workspaceFiles.enumerated()), id: \.offset) { _, entry in
                        let path = entry["path"] as? String ?? ""
                        let isDir = entry["isDirectory"] as? Bool ?? false
                        let size = entry["size"] as? Int ?? 0

                        HStack(spacing: 12) {
                            Image(systemName: isDir ? "folder.fill" : iconForPath(path))
                                .font(.system(size: 18))
                                .foregroundStyle(isDir ? .yellow : .blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(path)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                if !isDir {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !isDir {
                                Button {
                                    openWorkspaceFile(path: path)
                                } label: {
                                    Image(systemName: "eye")
                                        .font(.subheadline)
                                }
                                .buttonStyle(.plain)
                                Button {
                                    if let url = try? WorkspaceManager.resolve(path) {
                                        shareFile = ShareFile(url: url)
                                    }
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.subheadline)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(12)
                        .glass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), material: .regularMaterial)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }

    private func reloadWorkspace() {
        workspaceFiles = (try? WorkspaceManager.listFiles()) ?? []
    }

    private func iconForPath(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "zip": return "doc.zipper"
        case "html", "htm": return "globe"
        case "md": return "doc.richtext"
        case "svg": return "paintbrush"
        default: return "doc.text"
        }
    }

    private func openWorkspaceFile(path: String) {
        guard let text = try? WorkspaceManager.readText(at: path) else {
            if let url = try? WorkspaceManager.resolve(path) {
                shareFile = ShareFile(url: url)
            }
            return
        }
        let ext = (path as NSString).pathExtension.lowercased()
        let kind: ArtifactItem.Kind
        switch ext {
        case "html", "htm": kind = .html
        case "svg": kind = .svg
        case "md", "markdown": kind = .markdown
        default: kind = .code
        }
        let name = (path as NSString).lastPathComponent
        selectedArtifact = ArtifactItem(title: name, kind: kind, content: text, summary: "Workspace")
    }
}
