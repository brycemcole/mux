import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

nonisolated enum ImageUploadHelper {
    struct PreparedImage: Sendable {
        let data: Data
        let fileExtension: String
        let suggestedName: String?
    }

    @concurrent
    static func prepareImage(from item: PhotosPickerItem) async throws -> PreparedImage {
        guard let rawData = try await item.loadTransferable(type: Data.self), !rawData.isEmpty else {
            throw NSError(
                domain: "MuxImageUpload",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Could not read selected photo."]
            )
        }

        let isPNG = rawData.starts(with: [0x89, 0x50, 0x4E, 0x47])
        if isPNG && rawData.count <= 4_000_000 {
            return PreparedImage(data: rawData, fileExtension: "png", suggestedName: nil)
        }

        if let image = UIImage(data: rawData) {
            return encodeOptimized(image: image, preferPNG: isPNG, suggestedName: nil)
        }

        return PreparedImage(data: rawData, fileExtension: isPNG ? "png" : "jpg", suggestedName: nil)
    }

    @concurrent
    static func prepareImage(from url: URL) async throws -> PreparedImage {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let rawData = try Data(contentsOf: url)
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
        let base = url.deletingPathExtension().lastPathComponent
        if rawData.count <= 6_000_000 {
            return PreparedImage(data: rawData, fileExtension: ext, suggestedName: base)
        }
        if let image = UIImage(data: rawData) {
            return encodeOptimized(image: image, preferPNG: ext == "png", suggestedName: base)
        }
        return PreparedImage(data: rawData, fileExtension: ext, suggestedName: base)
    }

    @concurrent
    static func prepareClipboardImage(_ image: UIImage) async throws -> PreparedImage {
        let timestamp = Int(Date().timeIntervalSince1970)
        if let png = image.pngData() {
            if png.count <= 4_500_000 {
                return PreparedImage(data: png, fileExtension: "png", suggestedName: "clipboard-\(timestamp)")
            }
            return encodeOptimized(image: image, preferPNG: true, suggestedName: "clipboard-\(timestamp)")
        }
        if let jpg = image.jpegData(compressionQuality: 0.9) {
            return PreparedImage(data: jpg, fileExtension: "jpg", suggestedName: "clipboard-\(timestamp)")
        }
        throw NSError(
            domain: "MuxImageUpload",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Could not encode clipboard image."]
        )
    }

    private static func encodeOptimized(image: UIImage, preferPNG: Bool, suggestedName: String?) -> PreparedImage {
        let maxDimension: CGFloat = 2560
        let size = image.size
        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let renderedImage: UIImage
        if scale < 1.0 {
            let targetSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            renderedImage = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        } else {
            renderedImage = image
        }

        if preferPNG, let pngData = renderedImage.pngData(), pngData.count <= 4_500_000 {
            return PreparedImage(data: pngData, fileExtension: "png", suggestedName: suggestedName)
        }
        if let jpegData = renderedImage.jpegData(compressionQuality: 0.88) {
            return PreparedImage(data: jpegData, fileExtension: "jpg", suggestedName: suggestedName)
        }
        let fallback = renderedImage.pngData() ?? Data()
        return PreparedImage(data: fallback, fileExtension: "png", suggestedName: suggestedName)
    }
}
