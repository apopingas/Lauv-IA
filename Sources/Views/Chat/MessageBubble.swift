import SwiftUI
import UIKit

// MARK: - Burbujas

struct MessageBubble: View, Equatable {
    let message: ChatMessage
    var onRetry: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onRegenerate: (() -> Void)? = nil
    var isSpeaking = false
    var onToggleSpeak: ((String) -> Void)? = nil
    var isStreaming = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false
    @State private var shareFile: ShareFile?
    @State private var viewingImage: ViewableImage?
    @State private var exportFailed = false

    /// Solo se vuelve a dibujar si cambia el mensaje (evita redibujar todas las burbujas en cada fragmento del streaming).
    static func == (lhs: MessageBubble, rhs: MessageBubble) -> Bool {
        lhs.message == rhs.message
            && (lhs.onRetry == nil) == (rhs.onRetry == nil)
            && (lhs.onEdit == nil) == (rhs.onEdit == nil)
            && (lhs.onRegenerate == nil) == (rhs.onRegenerate == nil)
            && lhs.isSpeaking == rhs.isSpeaking
            && lhs.isStreaming == rhs.isStreaming
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    private var userBubbleFill: Color {
        colorScheme == .dark ? Color(white: 0.16) : Color(white: 0.90)
    }

    var body: some View {
        HStack(spacing: 0) {
            if message.role == .user { Spacer(minLength: 48) }
            bubble
            if message.role == .assistant { Spacer(minLength: 8) }
        }
        .frame(maxWidth: .infinity)
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
        .sheet(item: $shareFile) { file in
            ShareSheet(url: file.url)
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $viewingImage) { item in
            FullscreenImageViewer(imageData: item.data)
        }
        .alert("No se pudo crear el archivo", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var bubble: some View {
        if message.isError {
            errorBubble
        } else if message.role == .user {
            VStack(alignment: .trailing, spacing: 8) {
                if !message.files.isEmpty {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(message.files) { file in
                            FileChip(file: file)
                        }
                    }
                }
                if !message.images.isEmpty { imageRow }
                if !message.text.isEmpty {
                    Text(message.text)
                        .foregroundStyle(colorScheme == .dark ? .white : .primary)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(userBubbleFill, in: shape)
            .overlay {
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                    lineWidth: 0.5
                )
            }
            .contextMenu {
                if !message.text.isEmpty {
                    Button {
                        UIPasteboard.general.string = message.text
                    } label: {
                        Label("Copiar", systemImage: "doc.on.doc")
                    }
                    if let onEdit {
                        Button(action: onEdit) {
                            Label("Editar mensaje", systemImage: "pencil")
                        }
                    }
                }
            }
        } else {
            // Respuesta de la IA sin fondo: se integra directamente sobre el negro puro con texto blanco.
            VStack(alignment: .leading, spacing: 10) {
                if !message.generatedImages.isEmpty {
                    GeneratedImagesView(images: message.generatedImages)
                }
                assistantBody
                    .foregroundStyle(colorScheme == .dark ? .white : .primary)
                if !message.sources.isEmpty {
                    sourcesStrip
                }
                if let routed = message.routedProvider.flatMap({ AIProvider(rawValue: $0) }) {
                    Label("Procesado con \(routed.displayName)", systemImage: "arrow.triangle.branch")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if !isStreaming && !message.text.isEmpty {
                    HStack(spacing: 16) {
                        copyButton
                        if onToggleSpeak != nil {
                            speakButton
                        }
                        if let onRegenerate {
                            regenerateButton(action: onRegenerate)
                        }
                        exportMenu
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
    }

    private var sourcesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(message.sources) { source in
                    if let url = URL(string: source.url) {
                        Link(destination: url) {
                            HStack(spacing: 5) {
                                Image(systemName: "globe")
                                    .font(.caption2)
                                Text(source.title)
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private var parsed: ParsedMessage {
        DocumentTag.parse(message.text, isStreaming: isStreaming)
    }

    /// Texto de la respuesta; si la IA creó un documento, aparece como tarjeta de archivo.
    @ViewBuilder
    private var assistantBody: some View {
        let content = parsed
        if !content.before.isEmpty {
            MarkdownView(text: content.before)
                .textSelection(.enabled)
        }
        if let document = content.document {
            DocumentCard(part: document)
        }
        if !content.after.isEmpty {
            MarkdownView(text: content.after)
                .textSelection(.enabled)
        }
    }

    private var imageRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(message.images.enumerated()), id: \.offset) { _, data in
                if let image = UIImage(data: data) {
                    Button {
                        viewingImage = ViewableImage(data: data)
                    } label: {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ver imagen en pantalla completa")
                }
            }
        }
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = parsed.plainText
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation { copied = true }
            Task {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                withAnimation { copied = false }
            }
        } label: {
            Label(copied ? "Copiado" : "Copiar", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copiar respuesta")
    }

    private var speakButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onToggleSpeak?(parsed.plainText)
        } label: {
            Label(
                isSpeaking ? "Detener" : "Escuchar",
                systemImage: isSpeaking ? "stop.circle.fill" : "speaker.wave.2"
            )
            .font(.caption2.weight(.medium))
            .foregroundStyle(isSpeaking ? LiveTheme.purple : Color.secondary)
            .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSpeaking ? "Detener lectura en voz alta" : "Escuchar respuesta")
    }

    private func regenerateButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Regenerar", systemImage: "arrow.clockwise")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Regenerar respuesta")
    }

    private var exportMenu: some View {
        Menu {
            Button {
                export(.pdf)
            } label: {
                Label("PDF", systemImage: "doc.richtext")
            }
            Button {
                export(.word)
            } label: {
                Label("Word (.docx)", systemImage: "doc.text")
            }
        } label: {
            Label("Exportar", systemImage: "square.and.arrow.up")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityLabel("Exportar respuesta como documento")
    }

    private func export(_ kind: ExportKind) {
        do {
            let url = try DocumentExporter.export(kind, markdown: parsed.plainText)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            shareFile = ShareFile(url: url)
        } catch {
            exportFailed = true
        }
    }

    private var errorBubble: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message.text)
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
            if let onRetry {
                Button(action: onRetry) {
                    Label("Reintentar", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                }
            }
        }
        .padding(14)
        .glass(in: shape, material: .ultraThinMaterial, tint: .red)
    }
}

struct ThinkingBubble: View {
    var label = "Pensando…"
    @State private var animating = false

    var body: some View {
        HStack {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(.secondary)
                            .frame(width: 7, height: 7)
                            .scaleEffect(animating ? 1 : 0.5)
                            .opacity(animating ? 1 : 0.35)
                            .animation(
                                .easeInOut(duration: 0.55).repeatForever(autoreverses: true).delay(Double(index) * 0.18),
                                value: animating
                            )
                    }
                }
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glass(in: Capsule(), material: .ultraThinMaterial)
            Spacer()
        }
        .onAppear { animating = true }
        .accessibilityLabel(label)
    }
}
