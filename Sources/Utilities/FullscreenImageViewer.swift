import SwiftUI
import UIKit

/// Contenedor identificable para abrir cualquier imagen (adjunta o generada) a pantalla completa.
struct ViewableImage: Identifiable {
    let id = UUID()
    let data: Data
}

/// Visor de imágenes a pantalla completa con zoom por pellizco, doble toque, guardar en Fotos y compartir.
struct FullscreenImageViewer: View {
    let imageData: Data
    @Environment(\.dismiss) private var dismiss
    @StateObject private var saver = PhotoSaver()
    @State private var shareFile: ShareFile?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private var uiImage: UIImage? {
        UIImage(data: imageData)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(magnificationGesture)
                    .simultaneousGesture(dragGesture)
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            if scale > 1.05 {
                                scale = 1
                                lastScale = 1
                                offset = .zero
                                lastOffset = .zero
                            } else {
                                scale = 2.4
                                lastScale = 2.4
                            }
                        }
                    }
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                    .glass(in: Circle(), material: .ultraThinMaterial, interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.top, 12)
            .accessibilityLabel("Cerrar")
        }
        .overlay(alignment: .bottom) {
            if let uiImage {
                HStack(spacing: 14) {
                    Button {
                        saver.save(uiImage)
                    } label: {
                        Label("Guardar", systemImage: "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .glass(in: Capsule(), material: .regularMaterial, interactive: true)
                    }
                    .buttonStyle(.plain)

                    Button {
                        shareImage(uiImage)
                    } label: {
                        Label("Compartir", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .glass(in: Capsule(), material: .regularMaterial, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 28)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(item: $shareFile) { file in
            ShareSheet(url: file.url)
                .presentationDetents([.medium, .large])
        }
        .alert(
            "Fotos",
            isPresented: Binding(
                get: { saver.result != nil },
                set: { if !$0 { saver.result = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saver.result?.message ?? "")
        }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = max(1, min(5, lastScale * value))
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.01 {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        scale = 1
                        lastScale = 1
                        offset = .zero
                        lastOffset = .zero
                    }
                }
            }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard scale > 1.05 else { return }
                offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func shareImage(_ image: UIImage) {
        guard let data = image.jpegData(compressionQuality: 0.92) else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LauvAI-\(UUID().uuidString.prefix(8)).jpg")
        try? data.write(to: url, options: .atomic)
        shareFile = ShareFile(url: url)
    }
}
