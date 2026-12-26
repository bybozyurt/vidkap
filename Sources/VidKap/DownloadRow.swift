import QuickLookThumbnailing
import SwiftUI
import VidKapCore

struct DownloadRow: View {
    @Environment(AppModel.self) private var model
    let item: DownloadItem

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(remote: item.thumbnail, file: item.file, duration: item.duration)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).fontWeight(.semibold).lineLimit(2)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                progress
                status
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            buttons
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
        .onTapGesture(count: 2, perform: open)
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
    }

    private var subtitle: String {
        [item.site, item.quality.label, item.quality.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private var progress: some View {
        switch item.state {
        case .preparing, .joining:
            ProgressView().progressViewStyle(.linear)
        case .downloading, .converting:
            ProgressView(value: item.fraction).accessibilityLabel(item.title)
                // Converting starts from zero again. A new bar does that at once instead of sliding back.
                .id(item.state == .converting)
        case .paused where item.fraction != nil:
            ProgressView(value: item.fraction).tint(.gray)
        case .queued, .paused, .completed, .failed:
            EmptyView()
        }
    }

    @ViewBuilder private var status: some View {
        if case .failed(let error) = item.state {
            VStack(alignment: .leading, spacing: 1) {
                Text(error.message).foregroundStyle(.red)
                if let suggestion = error.suggestion {
                    Text(suggestion).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .font(.caption)
            .textSelection(.enabled)
        } else {
            Text(item.statusText).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var buttons: some View {
        HStack(spacing: 4) {
            switch item.state {
            case .queued, .preparing, .downloading, .joining, .converting:
                RowButton("Duraklat", systemImage: "pause.fill") { model.store.pause(item) }
            case .paused:
                RowButton("Devam et", systemImage: "play.fill") { model.store.resume(item) }
            case .failed:
                RowButton("Yeniden dene", systemImage: "arrow.clockwise") { model.store.resume(item) }
            case .completed:
                RowButton("Finder’da göster", systemImage: "folder") { model.reveal(item) }
            }
            RowButton(item.state.isFinished ? "Listeden kaldır" : "İptal et", systemImage: "xmark") {
                model.store.remove(item)
            }
        }
    }

    @ViewBuilder private var menu: some View {
        if item.state.isFinished {
            Button("Aç", action: open)
            Button("Finder’da Göster") { model.reveal(item) }
            Divider()
        }
        Button(item.state.isFinished ? "Listeden Kaldır" : "İptal Et") { model.store.remove(item) }
    }

    private func open() {
        guard let file = item.file else { return }
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.open(file)
        } else {
            // Moved or deleted since; the folder is the best starting point left.
            NSWorkspace.shared.open(file.deletingLastPathComponent())
        }
    }
}

private struct RowButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    init(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage).labelStyle(.iconOnly).frame(width: 26, height: 26).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(title)
    }
}

/// The site's preview picture, or a frame of the finished file when there is none.
struct Thumbnail: View {
    let remote: URL?
    let file: URL?
    let duration: Double?
    @State private var frame: CGImage?

    private static let size = CGSize(width: 112, height: 63)

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let remote {
                AsyncImage(url: remote) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    placeholder
                }
            } else if let frame {
                Image(decorative: frame, scale: 2).resizable().aspectRatio(contentMode: .fill)
            } else {
                placeholder
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(.rect(cornerRadius: 7))
        .overlay(alignment: .bottomTrailing) {
            if let duration, duration >= 1 {
                Text(Duration.seconds(duration.rounded()).formatted(.time(pattern: duration < 3600 ? .minuteSecond : .hourMinuteSecond)))
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.75), in: .rect(cornerRadius: 4))
                    .padding(4)
            }
        }
        .accessibilityHidden(true)
        .task(id: file) {
            guard remote == nil, let file else { return }
            let request = QLThumbnailGenerator.Request(
                fileAt: file, size: Self.size, scale: 2, representationTypes: .thumbnail
            )
            frame = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        }
    }

    private var placeholder: some View {
        Image(systemName: "film").font(.title2).foregroundStyle(.tertiary)
    }
}
