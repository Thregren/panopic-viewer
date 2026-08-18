import SwiftUI
import MapKit

struct MapView: View {
    let photos: [PanoramaPhoto]
    let selectedIndex: Int?
    let onSelectPhoto: (Int) -> Void

    @State private var mapType: MapType = .hybrid

    private var gpsPhotos: [(index: Int, photo: PanoramaPhoto)] {
        photos.enumerated().compactMap { idx, photo in
            photo.gpsCoordinate != nil ? (idx, photo) : nil
        }
    }

    var body: some View {
        ZStack {
            if gpsPhotos.isEmpty {
                emptyState
            } else {
                MapKitRepresentable(
                    gpsPhotos: gpsPhotos,
                    selectedIndex: selectedIndex,
                    onSelectPhoto: onSelectPhoto,
                    mapType: mapType
                )
            }

            // 图层切换 — 左上角
            if !gpsPhotos.isEmpty {
                VStack {
                    HStack {
                        mapTypePicker
                        Spacer()
                    }
                    Spacer()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyState: some View {
        if #available(macOS 14, *) {
            ContentUnavailableView(
                "无位置信息",
                systemImage: "location.slash",
                description: Text("当前照片序列中无 GPS 坐标")
            )
        } else {
            VStack(spacing: 8) {
                Image(systemName: "location.slash")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                Text("无位置信息")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Text("当前照片序列中无 GPS 坐标")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Map Type Picker

    private var mapTypePicker: some View {
        Picker("", selection: $mapType) {
            Text("标准").tag(MapType.standard)
            Text("卫星").tag(MapType.satellite)
            Text("混合").tag(MapType.hybrid)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(10)
    }
}

// MARK: - Map Type

private enum MapType: Hashable {
    case standard, satellite, hybrid

    var mkMapType: MKMapType {
        switch self {
        case .standard:  return .standard
        case .satellite: return .satellite
        case .hybrid:    return .hybrid
        }
    }
}

// MARK: - NSViewRepresentable

private struct MapKitRepresentable: NSViewRepresentable {
    let gpsPhotos: [(index: Int, photo: PanoramaPhoto)]
    let selectedIndex: Int?
    let onSelectPhoto: (Int) -> Void
    let mapType: MapType

    func makeNSView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.mapType = mapType.mkMapType
        mapView.showsCompass = true
        mapView.showsScale = true
        return mapView
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator
        mapView.mapType = mapType.mkMapType

        let currentIDs = gpsPhotos.map(\.photo.id)
        if coordinator.lastPhotoIDs != currentIDs {
            coordinator.lastPhotoIDs = currentIDs
            coordinator.lastSelectedIndex = nil

            mapView.removeAnnotations(mapView.annotations)
            mapView.removeOverlays(mapView.overlays)

            let annotations: [PhotoAnnotation] = gpsPhotos.map { idx, photo in
                PhotoAnnotation(
                    coordinate: photo.gpsCoordinate!,
                    title: photo.fileName,
                    photoIndex: idx
                )
            }
            mapView.addAnnotations(annotations)

            if gpsPhotos.count >= 2 {
                let coords = gpsPhotos.compactMap(\.photo.gpsCoordinate)
                let polyline = MKPolyline(coordinates: coords, count: coords.count)
                mapView.addOverlay(polyline)
            }

            if !annotations.isEmpty {
                mapView.showAnnotations(annotations, animated: false)
            }
        }

        // 高亮选中图钉 + 居中（仅在选中索引变化时，避免把用户手动平移的地图拉回来）
        if let idx = selectedIndex,
           coordinator.lastSelectedIndex != idx,
           let annotation = (mapView.annotations
                .compactMap { $0 as? PhotoAnnotation }
                .first { $0.photoIndex == idx }) {
            coordinator.isProgrammaticSelection = true
            mapView.selectAnnotation(annotation, animated: true)
            mapView.setCenter(annotation.coordinate, animated: true)
            coordinator.isProgrammaticSelection = false
            coordinator.lastSelectedIndex = idx
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectPhoto: onSelectPhoto)
    }
}

// MARK: - Coordinator

private final class Coordinator: NSObject, MKMapViewDelegate {
    let onSelectPhoto: (Int) -> Void
    var lastPhotoIDs: [UUID] = []
    var lastSelectedIndex: Int?
    var isProgrammaticSelection = false

    init(onSelectPhoto: @escaping (Int) -> Void) {
        self.onSelectPhoto = onSelectPhoto
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard let photoAnnotation = annotation as? PhotoAnnotation else { return nil }
        let id = "PhotoPin"
        let pinView = mapView.dequeueReusableAnnotationView(withIdentifier: id)
            ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
        pinView.annotation = photoAnnotation
        if let marker = pinView as? MKMarkerAnnotationView {
            marker.markerTintColor = .systemBlue
            marker.glyphImage = NSImage(systemSymbolName: "camera.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
            marker.canShowCallout = true
        }
        return pinView
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let polyline = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: polyline)
            renderer.strokeColor = .systemBlue.withAlphaComponent(0.6)
            renderer.lineWidth = 3
            renderer.lineDashPattern = [8, 6]
            return renderer
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        if let marker = view as? MKMarkerAnnotationView {
            marker.markerTintColor = .systemRed
        }
        guard !isProgrammaticSelection else { return }
        if let a = view.annotation as? PhotoAnnotation {
            onSelectPhoto(a.photoIndex)
        }
    }

    func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
        if let marker = view as? MKMarkerAnnotationView {
            marker.markerTintColor = .systemBlue
        }
    }
}

// MARK: - Annotation

private final class PhotoAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let photoIndex: Int

    init(coordinate: CLLocationCoordinate2D, title: String?, photoIndex: Int) {
        self.coordinate = coordinate
        self.title = title
        self.photoIndex = photoIndex
    }
}
