import SwiftUI

struct PhotoListView: View {
    @ObservedObject var sequence: PhotoSequence

    var body: some View {
        List(selection: selectionBinding) {
            ForEach(Array(sequence.photos.enumerated()), id: \.element.id) { index, photo in
                PhotoRowView(photo: photo)
                    .tag(photo.id)
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if sequence.photos.isEmpty {
                ContentUnavailableView("没有照片",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("打开文件夹或拖入照片"))
            }
        }
    }

    // MARK: - Selection Binding

    private var selectionBinding: Binding<Set<UUID>> {
        Binding(
            get: {
                guard let idx = sequence.selectedIndex,
                      sequence.photos.indices.contains(idx) else { return [] }
                return [sequence.photos[idx].id]
            },
            set: { newSelection in
                guard let selectedID = newSelection.first,
                      let idx = sequence.photos.firstIndex(where: { $0.id == selectedID }) else {
                    sequence.selectedIndex = nil
                    return
                }
                sequence.selectPhoto(at: idx)
            }
        )
    }
}

// MARK: - Row

private struct PhotoRowView: View {
    let photo: PanoramaPhoto

    /// "6月4日 14:30" 格式
    private var shortDate: String? {
        guard let d = photo.captureDate else { return nil }
        return Self.shortFormatter.string(from: d)
    }

    private static let shortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    var body: some View {
        HStack(spacing: 10) {
            // 72 × 36 缩略图，圆角 6pt
            thumbnailView
                .frame(width: 72, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            // 文件名 + 日期，垂直居中
            VStack(alignment: .leading, spacing: 2) {
                Text(photo.fileName)
                    .font(.body)
                    .lineLimit(1)

                if let date = shortDate {
                    Text(date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .frame(minHeight: 58)
        .contentShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Thumbnail

    @ViewBuilder
    private var thumbnailView: some View {
        if let nsImage = photo.thumbnail {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 72, height: 36)
                .clipped()
        } else {
            ZStack {
                Rectangle()
                    .fill(.quaternary)
                Image(systemName: "pano")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
