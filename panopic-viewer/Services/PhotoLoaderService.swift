import Foundation
import ImageIO
import CoreLocation
import AppKit

struct PhotoLoadFailure: LocalizedError, Sendable {
    let url: URL
    let reason: String

    var errorDescription: String? {
        url.path.isEmpty ? reason : "\(url.lastPathComponent)：\(reason)"
    }
}

struct PhotoLoadResult {
    let photos: [PanoramaPhoto]
    let failures: [PhotoLoadFailure]
}

enum PhotoLoaderServiceError: LocalizedError, Sendable {
    case cannotReadDirectory(URL, String)

    var errorDescription: String? {
        switch self {
        case .cannotReadDirectory(let url, let reason):
            return "无法读取文件夹 \(url.lastPathComponent)：\(reason)"
        }
    }
}

enum PhotoLoaderService {
    typealias ProgressHandler = @MainActor @Sendable (_ processed: Int, _ total: Int) -> Void

    // MARK: - Loading (bounded parallel)

    nonisolated static func loadPhotos(
        from folderURL: URL,
        progress: @escaping ProgressHandler
    ) async throws -> PhotoLoadResult {
        let didAccess = folderURL.startAccessingSecurityScopedResource()
        defer { if didAccess { folderURL.stopAccessingSecurityScopedResource() } }

        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw PhotoLoaderServiceError.cannotReadDirectory(folderURL, error.localizedDescription)
        }

        return try await loadPhotos(from: files, progress: progress)
    }

    nonisolated static func loadPhotos(
        from urls: [URL],
        progress: @escaping ProgressHandler
    ) async throws -> PhotoLoadResult {
        try Task.checkCancellation()
        let jpgURLs = urls.filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
        await progress(0, jpgURLs.count)
        guard !jpgURLs.isEmpty else { return PhotoLoadResult(photos: [], failures: []) }
        return try await loadPhotosParallel(jpgURLs, progress: progress)
    }

    /// Keeps at most four metadata/thumbnail operations in flight.
    nonisolated private static func loadPhotosParallel(
        _ urls: [URL],
        progress: @escaping ProgressHandler
    ) async throws -> PhotoLoadResult {
        let maxConcurrent = 4
        return try await withThrowingTaskGroup(of: Result<PanoramaPhoto, PhotoLoadFailure>.self) { group in
            var photos: [PanoramaPhoto] = []
            var failures: [PhotoLoadFailure] = []
            var iterator = urls.makeIterator()
            var processed = 0

            func addNextTask() {
                guard let url = iterator.next() else { return }
                group.addTask {
                    do {
                        return .success(try loadPhoto(url: url))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let failure as PhotoLoadFailure {
                        return .failure(failure)
                    } catch {
                        return .failure(PhotoLoadFailure(url: url, reason: error.localizedDescription))
                    }
                }
            }

            for _ in 0..<min(maxConcurrent, urls.count) { addNextTask() }

            while let result = try await group.next() {
                try Task.checkCancellation()
                switch result {
                case .success(let photo): photos.append(photo)
                case .failure(let failure): failures.append(failure)
                }
                processed += 1
                await progress(processed, urls.count)
                addNextTask()
            }

            return PhotoLoadResult(
                photos: photos.sorted(by: defaultSort),
                failures: failures.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
            )
        }
    }

    // MARK: - Single file loading

    nonisolated static func loadPhoto(url: URL) throws -> PanoramaPhoto {
        try Task.checkCancellation()
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let options = [kCGImageSourceShouldCache as String: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) > 0 else {
            throw PhotoLoadFailure(url: url, reason: "文件不是可读取的图像")
        }
        try Task.checkCancellation()

        let metadata = extractMetadata(from: source, at: 0)
        let originalCoordinate = extractGPS(from: metadata)
        let thumbnail = generateThumbnail(from: source, maxDimension: 200)
        try Task.checkCancellation()

        let tiffDict = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let exifDict = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let gpsDict = metadata[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        let captureDate = (exifDict?[kCGImagePropertyExifDateTimeOriginal as String] as? String)
            .flatMap(parseExifDate)

        return PanoramaPhoto(
            id: UUID(),
            url: url,
            fileName: url.lastPathComponent,
            thumbnail: thumbnail,
            imageData: nil,
            camera: CameraInfo(
                make: tiffDict?[kCGImagePropertyTIFFMake as String] as? String,
                model: tiffDict?[kCGImagePropertyTIFFModel as String] as? String,
                software: tiffDict?[kCGImagePropertyTIFFSoftware as String] as? String,
                lensModel: exifDict?[kCGImagePropertyExifLensModel as String] as? String
            ),
            capture: CaptureInfo(
                date: captureDate,
                pixelWidth: integer(exifDict?[kCGImagePropertyExifPixelXDimension as String])
                    ?? integer(metadata[kCGImagePropertyPixelWidth as String]),
                pixelHeight: integer(exifDict?[kCGImagePropertyExifPixelYDimension as String])
                    ?? integer(metadata[kCGImagePropertyPixelHeight as String]),
                focalLength: double(exifDict?[kCGImagePropertyExifFocalLength as String]),
                aperture: double(exifDict?[kCGImagePropertyExifFNumber as String]),
                exposureTime: double(exifDict?[kCGImagePropertyExifExposureTime as String]),
                iso: isoValue(exifDict?[kCGImagePropertyExifISOSpeedRatings as String]),
                exifProperties: metadata
            ),
            location: LocationInfo(
                originalCoordinate: originalCoordinate,
                mapCoordinate: originalCoordinate.map(MapCoordinateConverter.mapCoordinate),
                altitude: double(gpsDict?[kCGImagePropertyGPSAltitude as String])
            )
        )
    }

    // MARK: - Full image loading & decoding

    nonisolated static func loadImageData(for url: URL) throws -> Data {
        try Task.checkCancellation()
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            try Task.checkCancellation()
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PhotoLoadFailure(url: url, reason: error.localizedDescription)
        }
    }

    nonisolated static func decodeImage(from data: Data) throws -> CGImage {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache as String: false] as CFDictionary
        ), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PhotoLoadFailure(url: URL(fileURLWithPath: ""), reason: "无法解码完整图像")
        }
        try Task.checkCancellation()
        return image
    }

    // MARK: - Metadata helpers

    nonisolated static let defaultSort: (PanoramaPhoto, PanoramaPhoto) -> Bool = { a, b in
        if let da = a.captureDate, let db = b.captureDate {
            if da != db { return da < db }
        } else if a.captureDate != nil { return true }
        else if b.captureDate != nil { return false }
        return a.fileName.localizedStandardCompare(b.fileName) == .orderedAscending
    }

    nonisolated private static func parseExifDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: string)
    }

    nonisolated private static func extractMetadata(from source: CGImageSource, at index: Int) -> [String: Any] {
        (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]) ?? [:]
    }

    nonisolated private static func extractGPS(from metadata: [String: Any]) -> CLLocationCoordinate2D? {
        guard let gpsDict = metadata[kCGImagePropertyGPSDictionary as String] as? [String: Any],
              let lat = double(gpsDict[kCGImagePropertyGPSLatitude as String]),
              let lon = double(gpsDict[kCGImagePropertyGPSLongitude as String]) else { return nil }
        let latRef = (gpsDict[kCGImagePropertyGPSLatitudeRef as String] as? String)?.uppercased() ?? "N"
        let lonRef = (gpsDict[kCGImagePropertyGPSLongitudeRef as String] as? String)?.uppercased() ?? "E"
        return CLLocationCoordinate2D(
            latitude: latRef == "S" ? -lat : lat,
            longitude: lonRef == "W" ? -lon : lon
        )
    }

    nonisolated private static func generateThumbnail(from source: CGImageSource, maxDimension: CGFloat) -> NSImage? {
        let options: [String: Any] = [
            kCGImageSourceThumbnailMaxPixelSize as String: maxDimension,
            kCGImageSourceCreateThumbnailFromImageIfAbsent as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
            kCGImageSourceShouldCacheImmediately as String: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    nonisolated private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        return value as? Double
    }

    nonisolated private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        return value as? Int
    }

    nonisolated private static func isoValue(_ value: Any?) -> Int? {
        if let values = value as? [NSNumber] { return values.first?.intValue }
        if let values = value as? [Int] { return values.first }
        return integer(value)
    }
}

enum MapCoordinateConverter {
    nonisolated private static let pi = 3.14159265358979324

    /// A simplified mainland boundary prevents the old bounding-box check from
    /// shifting coordinates in Korea, Japan, Mongolia, Nepal, Taiwan, Hong Kong, and Macao.
    nonisolated private static let mainlandBoundary: [CLLocationCoordinate2D] = [
        .init(latitude: 53.56, longitude: 122.34),
        .init(latitude: 53.20, longitude: 125.60),
        .init(latitude: 49.20, longitude: 134.80),
        .init(latitude: 47.70, longitude: 134.20),
        .init(latitude: 42.50, longitude: 130.60),
        .init(latitude: 40.90, longitude: 124.40),
        .init(latitude: 39.80, longitude: 124.10),
        .init(latitude: 39.00, longitude: 121.50),
        .init(latitude: 37.00, longitude: 122.60),
        .init(latitude: 34.70, longitude: 119.20),
        .init(latitude: 31.30, longitude: 121.90),
        .init(latitude: 28.00, longitude: 121.60),
        .init(latitude: 24.30, longitude: 118.00),
        .init(latitude: 22.50, longitude: 114.00),
        .init(latitude: 21.50, longitude: 109.50),
        .init(latitude: 20.20, longitude: 109.80),
        .init(latitude: 21.60, longitude: 108.00),
        .init(latitude: 22.70, longitude: 106.70),
        .init(latitude: 22.10, longitude: 102.20),
        .init(latitude: 21.20, longitude: 101.80),
        .init(latitude: 22.30, longitude: 99.20),
        .init(latitude: 25.00, longitude: 98.00),
        .init(latitude: 28.30, longitude: 97.40),
        .init(latitude: 28.10, longitude: 94.00),
        .init(latitude: 27.70, longitude: 91.70),
        .init(latitude: 27.90, longitude: 88.90),
        .init(latitude: 29.30, longitude: 86.00),
        .init(latitude: 30.50, longitude: 80.00),
        .init(latitude: 32.00, longitude: 79.00),
        .init(latitude: 35.00, longitude: 78.00),
        .init(latitude: 37.00, longitude: 74.00),
        .init(latitude: 40.50, longitude: 73.50),
        .init(latitude: 43.00, longitude: 80.00),
        .init(latitude: 45.00, longitude: 82.00),
        .init(latitude: 47.00, longitude: 85.00),
        .init(latitude: 49.00, longitude: 88.00),
        .init(latitude: 49.00, longitude: 96.00),
        .init(latitude: 44.80, longitude: 96.00),
        .init(latitude: 42.50, longitude: 103.00),
        .init(latitude: 42.50, longitude: 108.00),
        .init(latitude: 45.20, longitude: 113.00),
        .init(latitude: 46.70, longitude: 117.00),
        .init(latitude: 49.00, longitude: 116.00)
    ]

    nonisolated private static let hainanBoundary: [CLLocationCoordinate2D] = [
        .init(latitude: 20.20, longitude: 110.00),
        .init(latitude: 20.05, longitude: 111.15),
        .init(latitude: 18.65, longitude: 111.10),
        .init(latitude: 18.10, longitude: 109.75),
        .init(latitude: 18.20, longitude: 108.60),
        .init(latitude: 19.55, longitude: 108.55)
    ]

    nonisolated private static let hongKongBoundary: [CLLocationCoordinate2D] = [
        .init(latitude: 22.50, longitude: 113.82),
        .init(latitude: 22.51, longitude: 114.03),
        .init(latitude: 22.53, longitude: 114.12),
        .init(latitude: 22.56, longitude: 114.31),
        .init(latitude: 22.48, longitude: 114.43),
        .init(latitude: 22.15, longitude: 114.43),
        .init(latitude: 22.15, longitude: 113.82)
    ]

    nonisolated private static let macaoBoundary: [CLLocationCoordinate2D] = [
        .init(latitude: 22.23, longitude: 113.52),
        .init(latitude: 22.23, longitude: 113.63),
        .init(latitude: 22.10, longitude: 113.63),
        .init(latitude: 22.10, longitude: 113.52)
    ]

    nonisolated static func mapCoordinate(_ coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        guard isInMainlandChina(coordinate) else { return coordinate }
        let lat = coordinate.latitude
        let lon = coordinate.longitude
        let a = 6378245.0
        let ee = 0.00669342162296594323
        let dLat = transformLat(x: lon - 105, y: lat - 35)
        let dLon = transformLon(x: lon - 105, y: lat - 35)
        let radLat = lat / 180 * pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        return CLLocationCoordinate2D(
            latitude: lat + (dLat * 180) / ((a * (1 - ee)) / (magic * sqrtMagic) * pi),
            longitude: lon + (dLon * 180) / (a / sqrtMagic * cos(radLat) * pi)
        )
    }

    nonisolated static func isInMainlandChina(_ coordinate: CLLocationCoordinate2D) -> Bool {
        guard coordinate.latitude >= 18,
              coordinate.latitude <= 54,
              coordinate.longitude >= 73,
              coordinate.longitude <= 135 else { return false }

        if contains(coordinate, in: hainanBoundary) { return true }
        if contains(coordinate, in: hongKongBoundary) || contains(coordinate, in: macaoBoundary) {
            return false
        }

        return contains(coordinate, in: mainlandBoundary)
    }

    nonisolated private static func contains(
        _ coordinate: CLLocationCoordinate2D,
        in boundary: [CLLocationCoordinate2D]
    ) -> Bool {
        var inside = false
        guard var previous = boundary.last else { return false }
        for current in boundary {
            let crossesLatitude = (current.latitude > coordinate.latitude) != (previous.latitude > coordinate.latitude)
            if crossesLatitude {
                let longitudeAtCrossing = (previous.longitude - current.longitude)
                    * (coordinate.latitude - current.latitude)
                    / (previous.latitude - current.latitude)
                    + current.longitude
                if coordinate.longitude < longitudeAtCrossing { inside.toggle() }
            }
            previous = current
        }
        return inside
    }

    nonisolated private static func transformLat(x: Double, y: Double) -> Double {
        var result = -100 + 2*x + 3*y + 0.2*y*y + 0.1*x*y + 0.2*sqrt(abs(x))
        result += (20*sin(6*x*pi) + 20*sin(2*x*pi)) * 2/3
        result += (20*sin(y*pi) + 40*sin(y/3*pi)) * 2/3
        result += (160*sin(y/12*pi) + 320*sin(y*pi/30)) * 2/3
        return result
    }

    nonisolated private static func transformLon(x: Double, y: Double) -> Double {
        var result = 300 + x + 2*y + 0.1*x*x + 0.1*x*y + 0.1*sqrt(abs(x))
        result += (20*sin(6*x*pi) + 20*sin(2*x*pi)) * 2/3
        result += (20*sin(x*pi) + 40*sin(x/3*pi)) * 2/3
        result += (150*sin(x/12*pi) + 300*sin(x/30*pi)) * 2/3
        return result
    }
}
