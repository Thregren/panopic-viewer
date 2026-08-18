import XCTest
import CoreLocation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import 环幕

@MainActor
final class panopic_viewerTests: XCTestCase {
    func testMainlandCoordinateIsShiftedButOriginalIsPreserved() throws {
        let beijing = CLLocationCoordinate2D(latitude: 39.9042, longitude: 116.4074)

        XCTAssertTrue(MapCoordinateConverter.isInMainlandChina(beijing))
        let mapped = MapCoordinateConverter.mapCoordinate(beijing)
        XCTAssertGreaterThan(abs(mapped.latitude - beijing.latitude), 0.001)
        XCTAssertGreaterThan(abs(mapped.longitude - beijing.longitude), 0.001)

        let photo = makePhoto(
            name: "beijing.jpg",
            location: LocationInfo(
                originalCoordinate: beijing,
                mapCoordinate: mapped,
                altitude: 45
            )
        )
        XCTAssertEqual(photo.gpsCoordinate?.latitude, beijing.latitude)
        XCTAssertEqual(photo.gpsCoordinate?.longitude, beijing.longitude)
        XCTAssertEqual(photo.mapCoordinate?.latitude, mapped.latitude)

        let otherMainlandLocations = [
            CLLocationCoordinate2D(latitude: 22.5431, longitude: 114.0579), // Shenzhen
            CLLocationCoordinate2D(latitude: 18.2528, longitude: 109.5119)  // Sanya
        ]
        for coordinate in otherMainlandLocations {
            XCTAssertTrue(MapCoordinateConverter.isInMainlandChina(coordinate))
            XCTAssertNotEqual(MapCoordinateConverter.mapCoordinate(coordinate).longitude, coordinate.longitude)
        }
    }

    func testNearbyNonMainlandCoordinatesAreNotShifted() {
        let locations = [
            CLLocationCoordinate2D(latitude: 37.5665, longitude: 126.9780), // Seoul
            CLLocationCoordinate2D(latitude: 27.7172, longitude: 85.3240),  // Kathmandu
            CLLocationCoordinate2D(latitude: 34.6937, longitude: 135.5023), // Osaka
            CLLocationCoordinate2D(latitude: 47.8864, longitude: 106.9057), // Ulaanbaatar
            CLLocationCoordinate2D(latitude: 25.0330, longitude: 121.5654), // Taipei
            CLLocationCoordinate2D(latitude: 22.3193, longitude: 114.1694), // Hong Kong
            CLLocationCoordinate2D(latitude: 22.1987, longitude: 113.5439)  // Macao
        ]

        for coordinate in locations {
            XCTAssertFalse(MapCoordinateConverter.isInMainlandChina(coordinate))
            let mapped = MapCoordinateConverter.mapCoordinate(coordinate)
            XCTAssertEqual(mapped.latitude, coordinate.latitude, accuracy: 0.000_001)
            XCTAssertEqual(mapped.longitude, coordinate.longitude, accuracy: 0.000_001)
        }
    }

    func testPhotoSortUsesCaptureDateThenNaturalFileName() {
        let earlier = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)
        let photos = [
            makePhoto(name: "GSCK10.JPG", date: later),
            makePhoto(name: "GSCK2.JPG", date: later),
            makePhoto(name: "undated.JPG"),
            makePhoto(name: "first.JPG", date: earlier)
        ]

        XCTAssertEqual(
            photos.sorted(by: PhotoLoaderService.defaultSort).map(\.fileName),
            ["first.JPG", "GSCK2.JPG", "GSCK10.JPG", "undated.JPG"]
        )
    }

    func testImageDataCacheKeepsOnlySelectedPhotoAndTwoNeighbours() {
        let sequence = PhotoSequence()
        sequence.photos = (0..<7).map {
            makePhoto(name: "\($0).jpg", imageData: Data([$0]))
        }
        sequence.selectedIndex = 3

        sequence.trimImageDataCache()

        XCTAssertNil(sequence.photos[0].imageData)
        XCTAssertNotNil(sequence.photos[1].imageData)
        XCTAssertNotNil(sequence.photos[5].imageData)
        XCTAssertNil(sequence.photos[6].imageData)
    }

    func testLoaderReportsInvalidJPEGInsteadOfSilentlyDroppingIt() async throws {
        let url = temporaryURL(extension: "jpg")
        try Data("not a jpeg".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        var progressValues: [(Int, Int)] = []
        let result = try await PhotoLoaderService.loadPhotos(from: [url]) { processed, total in
            progressValues.append((processed, total))
        }

        XCTAssertTrue(result.photos.isEmpty)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(result.failures[0].url, url)
        XCTAssertEqual(progressValues.last?.0, 1)
        XCTAssertEqual(progressValues.last?.1, 1)
    }

    func testLoaderExtractsMetadataWithoutCachingFullJPEG() throws {
        let url = temporaryURL(extension: "jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeJPEGFixture(to: url)

        let photo = try PhotoLoaderService.loadPhoto(url: url)
        let coordinate = try XCTUnwrap(photo.gpsCoordinate)

        XCTAssertEqual(photo.pixelWidth, 2)
        XCTAssertEqual(photo.pixelHeight, 1)
        XCTAssertEqual(coordinate.latitude, 39.9, accuracy: 0.000_001)
        XCTAssertEqual(coordinate.longitude, 116.4, accuracy: 0.000_001)
        XCTAssertNotNil(photo.thumbnail)
        XCTAssertNil(photo.imageData)
    }

    private func makePhoto(
        name: String,
        date: Date? = nil,
        imageData: Data? = nil,
        location: LocationInfo = LocationInfo(
            originalCoordinate: nil,
            mapCoordinate: nil,
            altitude: nil
        )
    ) -> PanoramaPhoto {
        PanoramaPhoto(
            id: UUID(),
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            fileName: name,
            thumbnail: nil,
            imageData: imageData,
            camera: CameraInfo(make: nil, model: nil, software: nil, lensModel: nil),
            capture: CaptureInfo(
                date: date,
                pixelWidth: nil,
                pixelHeight: nil,
                focalLength: nil,
                aperture: nil,
                exposureTime: nil,
                iso: nil,
                exifProperties: [:]
            ),
            location: location
        )
    }

    private func temporaryURL(extension pathExtension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(pathExtension)
    }

    private func writeJPEGFixture(to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bytes: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255]
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(
                width: 2,
                height: 1,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: 8,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
              ) else {
            XCTFail("Unable to create JPEG fixture")
            return
        }

        let properties: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2026:08:18 12:00:00"
            ],
            kCGImagePropertyGPSDictionary as String: [
                kCGImagePropertyGPSLatitude as String: 39.9,
                kCGImagePropertyGPSLatitudeRef as String: "N",
                kCGImagePropertyGPSLongitude as String: 116.4,
                kCGImagePropertyGPSLongitudeRef as String: "E"
            ]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
