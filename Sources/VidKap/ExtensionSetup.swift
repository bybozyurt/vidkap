import SwiftUI

/// Chrome only accepts extensions from outside its store by hand; these are the steps.
struct ExtensionSetup: View {
    @Environment(AppModel.self) private var model
    @State private var hasCopied = false

    private static let page = "chrome://extensions"
    /// Chrome speaks the language of the system, so that is what its buttons are called.
    private static let isTurkish = Locale.preferredLanguages.first?.hasPrefix("tr") == true
    private static let developerMode = isTurkish ? "Geliştirici modu" : "Developer mode"
    private static let loadUnpacked = isTurkish ? "Paketlenmemiş öğe yükle" : "Load unpacked"

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Chrome’a bağla").font(.title2.bold())
                Text("Bir kez yapılır. Sonra her videonun üzerinde İndir düğmesi çıkar.").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 16) {
                step(1, "Chrome’da bu adresi aç", detail: Self.page) {
                    Button(hasCopied ? "Kopyalandı" : "Adresi kopyala") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.page, forType: .string)
                        hasCopied = true
                    }
                }
                step(2, "Sağ üstteki “\(Self.developerMode)” anahtarını aç", detail: "Açık kalsın, kapatırsan eklenti durur.") { EmptyView() }
                step(3, "Eklenti klasörünü o sayfanın üzerine sürükle", detail: "Olmazsa “\(Self.loadUnpacked)” düğmesine bas, açılan pencereye sürükle.") {
                    Button("Klasörü göster") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.paths.chromeExtension])
                    }
                }
            }
            HStack(spacing: 8) {
                if model.preferences.isExtensionInstalled {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Eklenti bağlı")
                } else {
                    ProgressView().controlSize(.small)
                    Text("Eklenti bekleniyor…").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func step(
        _ number: Int, _ title: LocalizedStringKey, detail: String, @ViewBuilder action: () -> some View
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.callout.bold().monospacedDigit())
                .frame(width: 24, height: 24)
                .background(.quaternary, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer(minLength: 12)
            action()
        }
    }
}
