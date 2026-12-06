import SwiftUI
import UIKit

// MARK: - Imagen creada por la IA

/// Imagen devuelta por el modelo de imágenes. La comparación usa solo el id: la burbuja del chat se
/// compara en cada fragmento del streaming y no debe recorrer los bytes de una imagen de varios MB.
struct GeneratedImage: Identifiable, Equatable, Sendable, Codable {
    var id = UUID()
    var data: Data

    static func == (lhs: GeneratedImage, rhs: GeneratedImage) -> Bool {
        lhs.id == rhs.id
    }
}

/// Evita decodificar la misma imagen en cada redibujado del chat.
enum GeneratedImageCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(for item: GeneratedImage) -> UIImage? {
        let key = item.id.uuidString as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = UIImage(data: item.data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - Guardar en Fotos

/// Envuelve `UIImageWriteToSavedPhotosAlbum` (requiere `NSPhotoLibraryAddUsageDescription` en Info.plist).
final class PhotoSaver: NSObject, ObservableObject {
    struct SaveResult: Identifiable {
        let id = UUID()
        let message: String
    }

    @Published var result: SaveResult?

    func save(_ image: UIImage) {
        UIImageWriteToSavedPhotosAlbum(
            image,
            self,
            #selector(saveCompleted(_:didFinishSavingWithError:contextInfo:)),
            nil
        )
    }

    @objc private func saveCompleted(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer) {
        let message = error == nil
            ? "Imagen guardada en Fotos."
            : "No se pudo guardar la imagen. Permite que Lauv AI añada fotos en Ajustes de iOS › Lauv AI › Fotos."
        DispatchQueue.main.async {
            self.result = SaveResult(message: message)
        }
    }
}

// MARK: - Imágenes dentro de la burbuja

struct GeneratedImagesView: View {
    let images: [GeneratedImage]

    @StateObject private var saver = PhotoSaver()
    @State private var viewing: GeneratedImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(images) { item in
                if let image = GeneratedImageCache.image(for: item) {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            viewing = item
                        } label: {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 380)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Ver imagen en grande")

                        Button {
                            saver.save(image)
                        } label: {
                            Label("Guardar en Fotos", systemImage: "square.and.arrow.down")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Guardar imagen en Fotos")
                    }
                }
            }
        }
        .fullScreenCover(item: $viewing) { item in
            GeneratedImageViewer(item: item)
        }
        .alert(
            "Fotos",
            isPresented: Binding(
                get: { saver.result != nil },
                set: { if !$0 { saver.result = nil } }
            )
        ) {
            Button("Aceptar", role: .cancel) {}
        } message: {
            Text(saver.result?.message ?? "")
        }
    }
}

// MARK: - Visor a pantalla completa

struct GeneratedImageViewer: View {
    let item: GeneratedImage

    @Environment(\.dismiss) private var dismiss
    @StateObject private var saver = PhotoSaver()
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let image = GeneratedImageCache.image(for: item) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = min(max(baseScale * value.magnification, 1), 5)
                            }
                            .onEnded { _ in
                                baseScale = scale
                                if scale < 1.05 {
                                    withAnimation { scale = 1 }
                                    baseScale = 1
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation {
                            scale = scale > 1 ? 1 : 2.5
                            baseScale = scale
                        }
                    }
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(GlassIconButtonStyle())
            .accessibilityLabel("Cerrar")
            .padding(.trailing, 16)
            .padding(.top, 8)
        }
        .overlay(alignment: .bottom) {
            Button {
                if let image = GeneratedImageCache.image(for: item) { saver.save(image) }
            } label: {
                Label("Guardar en Fotos", systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .glass(in: Capsule(), material: .regularMaterial, tint: .blue)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 24)
        }
        .alert(
            "Fotos",
            isPresented: Binding(
                get: { saver.result != nil },
                set: { if !$0 { saver.result = nil } }
            )
        ) {
            Button("Aceptar", role: .cancel) {}
        } message: {
            Text(saver.result?.message ?? "")
        }
        .preferredColorScheme(.dark)
    }
}
