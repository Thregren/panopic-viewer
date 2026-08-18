import SwiftUI
import CoreLocation

struct EXIFPanelView: View {
    let photo: PanoramaPhoto?

    var body: some View {
        if let photo {
            Form {
                fileSection(photo)
                captureSection(photo)
                cameraSection(photo)
                locationSection(photo)
                rawExifSection(photo)
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("未选中照片", systemImage: "info.circle")
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func fileSection(_ photo: PanoramaPhoto) -> some View {
        Section("文件信息") {
            LabeledContent("文件名") {
                Text(photo.fileName).textSelection(.enabled)
            }
            if let size = photo.displaySize {
                LabeledContent("分辨率", value: size)
            }
        }
    }

    @ViewBuilder
    private func captureSection(_ photo: PanoramaPhoto) -> some View {
        let items = captureItems(photo)
        if !items.isEmpty {
            Section("拍摄参数") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    LabeledContent(item.0) {
                        Text(item.1).textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func cameraSection(_ photo: PanoramaPhoto) -> some View {
        let items: [(String, String)] = [
            ("品牌", photo.cameraMake),
            ("型号", photo.cameraModel),
            ("软件", photo.software),
            ("镜头", photo.lensModel),
        ].compactMap { k, v in v.map { (k, $0) } }
        if !items.isEmpty {
            Section("相机信息") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    LabeledContent(item.0) {
                        Text(item.1).textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func locationSection(_ photo: PanoramaPhoto) -> some View {
        if let coord = photo.gpsCoordinate {
            Section("位置信息") {
                let lat = String(format: "%.6f° %@", abs(coord.latitude),
                                 coord.latitude >= 0 ? "N" : "S")
                let lon = String(format: "%.6f° %@", abs(coord.longitude),
                                 coord.longitude >= 0 ? "E" : "W")
                LabeledContent("坐标") {
                    Text("\(lat), \(lon)").textSelection(.enabled)
                }
                if let alt = photo.altitude {
                    LabeledContent("海拔", value: String(format: "%.1f m", alt))
                }
            }
        }
    }

    @ViewBuilder
    private func rawExifSection(_ photo: PanoramaPhoto) -> some View {
        let sortedKeys = photo.exifProperties.keys.sorted()
        if !sortedKeys.isEmpty {
            Section("完整 EXIF 数据") {
                DisclosureGroup("展开原始数据") {
                    VStack(spacing: 0) {
                        ForEach(sortedKeys, id: \.self) { key in
                            HStack(alignment: .top, spacing: 8) {
                                Text(key)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(formatEXIFValue(photo.exifProperties[key]))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(.caption, design: .monospaced))
                            .padding(.vertical, 2)
                            .textSelection(.enabled)
                            if key != sortedKeys.last {
                                Divider()
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    // MARK: - Helpers

    private func captureItems(_ photo: PanoramaPhoto) -> [(String, String)] {
        var a: [(String, String)] = []
        if let v = photo.displayDate { a.append(("拍摄时间", v)) }
        if let v = photo.focalLength { a.append(("焦距", String(format: "%.1f mm", v))) }
        if let v = photo.aperture { a.append(("光圈", String(format: "f/%.1f", v))) }
        if let v = photo.exposureTime { a.append(("快门速度", formatShutter(v))) }
        if let v = photo.iso { a.append(("ISO", "\(v)")) }
        return a
    }

    private func formatShutter(_ t: Double) -> String {
        t < 1 ? "1/\(Int(round(1.0 / t))) s" : String(format: "%.1f s", t)
    }

    private func formatEXIFValue(_ value: Any?) -> String {
        guard let value else { return "—" }
        if let array = value as? [Any] {
            return array.map { String(describing: $0) }.joined(separator: ", ")
        }
        return String(describing: value)
    }
}
