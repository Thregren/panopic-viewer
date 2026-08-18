import Foundation
import ImageIO
import CoreLocation
import AppKit

enum PhotoLoaderService {

    // MARK: - Loading (bounded parallel)

    nonisolated static func loadPhotos(from folderURL: URL) async -> [PanoramaPhoto] {
        let didAccess = folderURL.startAccessingSecurityScopedResource()
        defer { if didAccess { folderURL.stopAccessingSecurityScopedResource() } }

        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folderURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }

        return await loadPhotos(from: files)
    }

    nonisolated static func loadPhotos(from urls: [URL]) async -> [PanoramaPhoto] {
        let jpgURLs = urls.filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
        guard !jpgURLs.isEmpty else { return [] }
        return await loadPhotosParallel(jpgURLs)
    }

    /// 最多同时加载 `maxConcurrent` 张，避免大目录一次性并发读取/解码导致内存和 CPU 尖峰。
    nonisolated private static func loadPhotosParallel(_ urls: [URL]) async -> [PanoramaPhoto] {
        let maxConcurrent = 4
        return await withTaskGroup(of: PanoramaPhoto?.self) { group in
            var results: [PanoramaPhoto?] = []
            var iterator = urls.makeIterator()

            for _ in 0..<maxConcurrent {
                if let url = iterator.next() {
                    group.addTask { loadPhoto(url: url) }
                }
            }

            while let photo = await group.next() {
                results.append(photo)
                if let url = iterator.next() {
                    group.addTask { loadPhoto(url: url) }
                }
            }
            return results.compactMap { $0 }.sorted(by: defaultSort)
        }
    }

    // MARK: - Single file loading

    nonisolated static func loadPhoto(url: URL) -> PanoramaPhoto? {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        guard CGImageSourceGetCount(source) > 0 else { return nil }

        let exif = extractEXIF(from: source, at: 0)
        let gps = extractGPS(from: exif)
        let thumbnail = generateThumbnail(from: source, maxDimension: 200)

        let fileName = url.lastPathComponent
        let tiffDict = exif[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let exifDict = exif[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let gpsDict = exif[kCGImagePropertyGPSDictionary as String] as? [String: Any]

        let captureDate: Date? = {
            if let str = exifDict?[kCGImagePropertyExifDateTimeOriginal as String] as? String {
                return Self.parseExifDate(str)
            }
            return nil
        }()

        // 完整 JPEG 数据不在此处保留：改为选中照片时按需读取（见 loadImageData），
        // 并在 PhotoSequence 中仅缓存当前 ±2 张，避免整批照片常驻内存。
        return PanoramaPhoto(
            id: UUID(),
            url: url,
            fileName: fileName,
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
                pixelWidth: exifDict?[kCGImagePropertyExifPixelXDimension as String] as? Int
                    ?? (exif[kCGImagePropertyPixelWidth as String] as? Int),
                pixelHeight: exifDict?[kCGImagePropertyExifPixelYDimension as String] as? Int
                    ?? (exif[kCGImagePropertyPixelHeight as String] as? Int),
                focalLength: exifDict?[kCGImagePropertyExifFocalLength as String] as? Double,
                aperture: exifDict?[kCGImagePropertyExifFNumber as String] as? Double,
                exposureTime: exifDict?[kCGImagePropertyExifExposureTime as String] as? Double,
                iso: (exifDict?[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first,
                exifProperties: exif
            ),
            location: LocationInfo(
                coordinate: gps,
                altitude: gpsDict?[kCGImagePropertyGPSAltitude as String] as? Double
            )
        )
    }

    // MARK: - Full image loading & decoding (for texture)

    /// 按需读取完整 JPEG 文件（带沙盒安全作用域）。
    nonisolated static func loadImageData(for url: URL) -> Data? {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        return try? Data(contentsOf: url)
    }

    /// 从完整 JPEG 数据解码 CGImage，供 SceneKit 纹理使用。
    nonisolated static func decodeImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - Private

    nonisolated static let defaultSort: (PanoramaPhoto, PanoramaPhoto) -> Bool = { a, b in
        if let da = a.captureDate, let db = b.captureDate {
            if da != db { return da < db }
        } else if a.captureDate != nil { return true }
        else if b.captureDate != nil { return false }
        return a.fileName < b.fileName
    }

    /// DateFormatter 非线程安全，而 loadPhoto 会在多个任务中并发调用，
    /// 因此这里每次新建（只需解析少量字符串，开销可忽略）。
    nonisolated private static func parseExifDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: string)
    }

    nonisolated private static func extractEXIF(from source: CGImageSource, at index: Int) -> [String: Any] {
        (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]) ?? [:]
    }

    nonisolated private static func extractGPS(from exif: [String: Any]) -> CLLocationCoordinate2D? {
        guard let gpsDict = exif[kCGImagePropertyGPSDictionary as String] as? [String: Any],
              let lat = gpsDict[kCGImagePropertyGPSLatitude as String] as? Double,
              let lon = gpsDict[kCGImagePropertyGPSLongitude as String] as? Double else { return nil }
        let latRef = gpsDict[kCGImagePropertyGPSLatitudeRef as String] as? String ?? "N"
        let lonRef = gpsDict[kCGImagePropertyGPSLongitudeRef as String] as? String ?? "E"
        let latitude = latRef == "S" ? -lat : lat
        let longitude = lonRef == "W" ? -lon : lon
        return wgs84ToGcj02(lat: latitude, lon: longitude)
    }

    nonisolated private static func generateThumbnail(from source: CGImageSource, maxDimension: CGFloat) -> NSImage? {
        let opts: [String: Any] = [
            kCGImageSourceThumbnailMaxPixelSize as String: maxDimension,
            kCGImageSourceCreateThumbnailFromImageIfAbsent as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    // MARK: - GCJ-02

    nonisolated private static let pi = 3.14159265358979324

    nonisolated private static func wgs84ToGcj02(lat: Double, lon: Double) -> CLLocationCoordinate2D {
        guard isInChina(lat: lat, lon: lon) else {
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        let a = 6378245.0, ee = 0.00669342162296594323
        let dLat = transformLat(x: lon - 105, y: lat - 35)
        let dLon = transformLon(x: lon - 105, y: lat - 35)
        let radLat = lat / 180 * pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        let newLat = lat + (dLat * 180) / ((a * (1 - ee)) / (magic * sqrtMagic) * pi)
        let newLon = lon + (dLon * 180) / (a / sqrtMagic * cos(radLat) * pi)
        return CLLocationCoordinate2D(latitude: newLat, longitude: newLon)
    }

    nonisolated private static func isInChina(lat: Double, lon: Double) -> Bool {
        lat >= 0.8293 && lat <= 55.8271 && lon >= 72.004 && lon <= 137.8347
    }

    nonisolated private static func transformLat(x: Double, y: Double) -> Double {
        var ret = -100 + 2*x + 3*y + 0.2*y*y + 0.1*x*y + 0.2*sqrt(abs(x))
        ret += (20*sin(6*x*pi) + 20*sin(2*x*pi)) * 2/3
        ret += (20*sin(y*pi) + 40*sin(y/3*pi)) * 2/3
        ret += (160*sin(y/12*pi) + 320*sin(y*pi/30)) * 2/3
        return ret
    }

    nonisolated private static func transformLon(x: Double, y: Double) -> Double {
        var ret = 300 + x + 2*y + 0.1*x*x + 0.1*x*y + 0.1*sqrt(abs(x))
        ret += (20*sin(6*x*pi) + 20*sin(2*x*pi)) * 2/3
        ret += (20*sin(x*pi) + 40*sin(x/3*pi)) * 2/3
        ret += (150*sin(x/12*pi) + 300*sin(x/30*pi)) * 2/3
        return ret
    }
}
