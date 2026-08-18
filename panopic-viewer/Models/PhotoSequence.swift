import Foundation
import Combine

@MainActor
final class PhotoSequence: ObservableObject {
    @Published var photos: [PanoramaPhoto] = []
    @Published var selectedIndex: Int? = nil
    @Published var isLoading = false
    @Published var errorMessage: String? = nil

    var selectedPhoto: PanoramaPhoto? {
        guard let idx = selectedIndex, photos.indices.contains(idx) else { return nil }
        return photos[idx]
    }

    func selectNext() {
        guard let idx = selectedIndex, idx < photos.count - 1 else { return }
        selectedIndex = idx + 1
    }

    func selectPrevious() {
        guard let idx = selectedIndex, idx > 0 else { return }
        selectedIndex = idx - 1
    }

    func selectPhoto(at index: Int) {
        guard photos.indices.contains(index) else { return }
        selectedIndex = index
    }

    func clear() {
        photos = []
        selectedIndex = nil
        errorMessage = nil
    }

    /// Stores the lazily-loaded full JPEG data for a photo.
    func updateImageData(_ data: Data?, at index: Int) {
        guard photos.indices.contains(index) else { return }
        photos[index] = photos[index].withImageData(data)
    }

    /// Release cached JPEG data for photos not near the current selection.
    /// Keeps `imageData` for the selected photo and ±2 neighbours (up to 5 photos).
    func trimImageDataCache() {
        guard let center = selectedIndex, photos.indices.contains(center) else { return }
        let keepRange = max(0, center - 2)...min(photos.count - 1, center + 2)
        for i in photos.indices where !keepRange.contains(i) {
            photos[i] = photos[i].withoutImageData()
        }
    }
}
