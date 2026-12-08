import SwiftUI
import UIKit

// MARK: - Burbujas

struct MessageBubble: View, Equatable {
    let message: ChatMessage
    var onRetry: (() -> Void)? = nil
    var isStreaming = false
    @State private var copied = false
    @State private var shareFile: ShareFile?
    @State private var exportFailed = false

    /// Solo se vuelve a dibujar si cambia el mensaje (evita redibujar todas las burbujas en cada fragmento del streaming).
    static func == (lhs: MessageBubble, rhs: MessageBubble) -> Bool {
        lhs.message == rhs.message && (lhs.onRetry == nil) == (rhs.onRetry == nil) && lhs.isStreaming == rhs.isStreaming
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    var body: some View {
        HStack(spacing: 0) {
            if message.role == .user { Spacer(minLength: 48) }
            bubble
            if message.role == .assistant { Spacer(minLength: 28) }
        }
        .frame(maxWidth: .infinity)
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
        .sheet(item: $shareFile) { file in
            ShareSheet(url: file.url)
                .presentationDetents([.medium, .large])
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
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glass(in: shape, material: .regularMaterial, tint: .blue)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !message.generatedImages.isEmpty {
                    GeneratedImagesView(images: message.generatedImages)
                }
                assistantBody
                if let routed = message.routedProvider.flatMap({ AIProvider(rawValue: $0) }) {
                    Label("Procesado con \(routed.displayName)", systemImage: "arrow.triangle.branch")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if !message.text.isEmpty {
                    HStack(spacing: 18) {
                        copyButton
                        exportMenu
                    }
                }
            }
            .padding(14)
            .glass(in: shape, material: .ultraThinMaterial)
        }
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
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
