import Foundation
import ImageIO
import SwiftUI
import UIKit

struct StorefrontProductPhoto: View {
    let url: URL?
    let bundledAsset: String?
    let fallbackSymbol: String
    @State private var loadedPhoto: (url: URL, image: UIImage)?

    var body: some View {
        Group {
            if let loadedPhoto, loadedPhoto.url == url {
                Image(uiImage: loadedPhoto.image)
                    .resizable()
                    .scaledToFit()
            } else if let bundledAsset, let image = UIImage(named: bundledAsset) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: 29, weight: .medium))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url, loadedPhoto?.url != url else { return }
            loadedPhoto = nil
            guard let image = try? await Self.loadPhoto(url), !Task.isCancelled else { return }
            loadedPhoto = (url, image)
        }
    }

    private nonisolated static func loadPhoto(_ url: URL) async throws -> UIImage? {
        // Catalog files are public. Use the app's ephemeral transport without auth headers or redirects.
        let request = URLRequest(url: url, timeoutInterval: 8)
        let (bytes, response) = try await ZooGetHTTPTransport.session.bytes(for: request)
        let maximumBytes = 2_000_000
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              let type = response.mimeType,
              ["image/jpeg", "image/png", "image/webp", "image/avif", "image/heic", "image/heif"].contains(type),
              response.expectedContentLength <= maximumBytes else { return nil }

        var data = Data()
        data.reserveCapacity(max(0, Int(response.expectedContentLength)))
        for try await byte in bytes {
            guard data.count < maximumBytes else { return nil }
            data.append(byte)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 720,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail)
    }
}
