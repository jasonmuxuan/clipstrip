import AppKit
import ClipStripCore
import SwiftUI

struct QuickPreviewView: View {
    let item: ClipItem
    let database: ClipboardDatabase
    let onPaste: () -> Void
    let onClose: () -> Void

    @State private var fullImage: NSImage?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label(item.sourceAppName ?? item.kind.displayName, systemImage: item.kind.systemImage)
                    .font(.headline)
                Spacer()
                Text(item.footerMetric)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("粘贴 (Return)") { onPaste() }
                    .buttonStyle(.borderedProminent)
                Button("关闭 (Esc)") { onClose() }
                    .buttonStyle(.bordered)
            }

            Divider()

            Group {
                if item.kind == .image {
                    if let fullImage {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: fullImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 680, maxHeight: 420)
                        }
                    } else {
                        ProgressView()
                    }
                } else {
                    ScrollView {
                        Text(item.plainText ?? item.filePaths.joined(separator: "\n"))
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .frame(maxWidth: 720, maxHeight: 440)
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 320)
        .task(id: item.id) {
            guard item.kind == .image, let blob = item.blobFilename else { return }
            if let data = await database.loadBlobData(filename: blob) {
                fullImage = NSImage(data: data)
            }
        }
    }
}
