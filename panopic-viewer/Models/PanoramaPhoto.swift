import Foundation
import CoreLocation
import AppKit

// MARK: - Sub-structures

struct CameraInfo {
    let make: String?
    let model: String?
    let software: String?
    let lensModel: String?
}

struct CaptureInfo {
    let date: Date?
    let pixelWidth: Int?
    let pixelHeight: Int?
    let focalLength: Double?
    let aperture: Double?
    let exposureTime: Double?
    let iso: Int?
    let exifProperties: [String: Any]
}

struct LocationInfo {
    /// Original WGS-84 coordinate from the photo metadata.
    let originalCoordinate: CLLocationCoordinate2D?
    /// Coordinate adjusted only for display on mainland China map tiles.
    let mapCoordinate: CLLocationCoordinate2D?
    let altitude: Double?
}

// MARK: - PanoramaPhoto

struct PanoramaPhoto: Identifiable, Hashable {
    let id: UUID
    let url: URL
    let fileName: String
    let thumbnail: NSImage?
    /// Cached full-resolution JPEG data（选中后按需加载，nil 表示尚未读入内存）。
    let imageData: Data?

    let camera: CameraInfo
    let capture: CaptureInfo
    let location: LocationInfo

    // MARK: Convenience accessors (backward-compatible)

    var cameraMake:    String?                  { camera.make }
    var cameraModel:   String?                  { camera.model }
    var software:      String?                  { camera.software }
    var lensModel:     String?                  { camera.lensModel }
    var captureDate:   Date?                    { capture.date }
    var pixelWidth:    Int?                     { capture.pixelWidth }
    var pixelHeight:   Int?                     { capture.pixelHeight }
    var focalLength:   Double?                  { capture.focalLength }
    var aperture:      Double?                  { capture.aperture }
    var exposureTime:  Double?                  { capture.exposureTime }
    var iso:           Int?                     { capture.iso }
    var exifProperties: [String: Any]           { capture.exifProperties }
    var gpsCoordinate: CLLocationCoordinate2D?  { location.originalCoordinate }
    var mapCoordinate: CLLocationCoordinate2D?  { location.mapCoordinate }
    var altitude:      Double?                  { location.altitude }

    // MARK: Hashable

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: PanoramaPhoto, rhs: PanoramaPhoto) -> Bool {
        lhs.id == rhs.id
    }

    // MARK: Helpers

    /// Returns a copy with `imageData` replaced (used when lazily loading the full file).
    func withImageData(_ data: Data?) -> PanoramaPhoto {
        PanoramaPhoto(
            id: id, url: url, fileName: fileName, thumbnail: thumbnail,
            imageData: data,
            camera: camera, capture: capture, location: location
        )
    }

    /// Returns a copy with `imageData` set to nil, to release cached JPEG data from memory.
    func withoutImageData() -> PanoramaPhoto {
        withImageData(nil)
    }

    var displaySize: String? {
        guard let w = pixelWidth, let h = pixelHeight else { return nil }
        return "\(w) × \(h)"
    }

    var displayDate: String? {
        guard let d = captureDate else { return nil }
        return Self.displayFormatter.string(from: d)
    }

    private static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 HH:mm:ss"
        return f
    }()
}
