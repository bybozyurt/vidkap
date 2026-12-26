import SwiftUI
import VidKapCore

/// Paste a link, see its qualities, pick one.
struct LinkBar: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var link = model.link
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "link").foregroundStyle(.secondary)
                    TextField("Video bağlantısını yapıştır", text: $link.text)
                        .textFieldStyle(.plain)
                        .focused($isFocused)
                        .onSubmit(link.start)
                    if !link.text.isEmpty {
                        Button("Temizle", systemImage: "xmark.circle.fill", action: link.clear)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 9))
                Button("Kaliteleri getir", action: link.start)
                    .controlSize(.large)
                    .disabled(link.text.isEmpty || link.isSearching)
            }
            results
        }
        .padding(16)
    }

    @ViewBuilder private var results: some View {
        switch model.link.phase {
        case .idle:
            EmptyView()
        case .searching:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Kaliteler aranıyor…").foregroundStyle(.secondary)
            }
        case .found(let videos):
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(videos) { FoundVideo(video: $0) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 280)
            .fixedSize(horizontal: false, vertical: true)
        case .failed(let error):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(error.message)
                    if let suggestion = error.suggestion { Text(suggestion).foregroundStyle(.secondary) }
                }
                .textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
        }
    }
}

private struct FoundVideo: View {
    @Environment(AppModel.self) private var model
    let video: VideoSource

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Thumbnail(remote: video.thumbnail, file: nil, duration: video.duration)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.title).font(.headline).lineLimit(2)
                    Text(video.site).font(.callout).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(video.qualities) { quality in
                        QualityButton(quality: quality) { model.download(video, quality: quality) }
                    }
                }
            }
        }
    }
}

private struct QualityButton: View {
    let quality: Quality
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(quality.label).fontWeight(.semibold)
                    if quality.needsConversion {
                        Image(systemName: "arrow.triangle.2.circlepath").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(caption).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .padding(.horizontal, 2)
        }
        .buttonStyle(.bordered)
        .help(quality.needsConversion
            ? "\(quality.label) indir. QuickTime bu kaliteyi doğrudan açamadığı için indirince dönüştürülür."
            : "\(quality.label) indir")
    }

    private var caption: String {
        let size = quality.estimatedBytes.map { "~\($0.fileSize)" }
        return [quality.detail.isEmpty ? nil : quality.detail, size].compactMap(\.self).joined(separator: " · ")
    }
}
