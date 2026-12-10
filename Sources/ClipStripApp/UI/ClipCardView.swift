import AppKit
import ClipStripCore
import SwiftUI

struct ClipCardView: View {
    let item: ClipItem
    let isSelected: Bool
    let quickIndex: Int?
    let database: ClipboardDatabase
    let tailscaleEnabled: Bool
    let onPaste: () -> Void
    let onPastePlain: () -> Void
    let onTogglePin: () -> Void
    let onPreview: () -> Void
    let onDelete: () -> Void
    let onSendTailscale: () -> Void

    @State private var thumbnailImage: NSImage?
    @State private var isHovered = false

    private var headerColor: Color {
        Self.brandColor(for: item.sourceBundleID, kind: item.kind)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBand
            contentPreview
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footerBar
        }
        .frame(width: 248, height: 204)
        .background(.background.opacity(0.94))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : Color.primary.opacity(isHovered ? 0.22 : 0.10),
                    lineWidth: isSelected ? 2.5 : 1
                )
        )
        .shadow(color: Color.black.opacity(isSelected ? 0.22 : 0.10), radius: isSelected ? 10 : 4, y: 3)
        .scaleEffect(isSelected ? 1.015 : 1.0)
        .animation(.easeOut(duration: 0.12), value: isSelected)
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(count: 2) {
            onPaste()
        }
        .onTapGesture(count: 1) {
            onPaste()
        }
        .contextMenu {
            Button("粘贴") { onPaste() }
            Button("纯文本粘贴") { onPastePlain() }
            Button("大图/全文预览 (Space)") { onPreview() }
            Divider()
            Button(item.isPinned ? "取消固定" : "固定到 Pinboard（永不过期）") { onTogglePin() }
            if tailscaleEnabled && item.kind != .file {
                Button("通过 Tailscale 发送到对端设备") { onSendTailscale() }
            }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
        }
        .task(id: item.blobFilename) {
            await loadThumbnailIfNeeded()
        }
    }

    private var headerBand: some View {
        HStack(spacing: 8) {
            AppIconView(bundleID: item.sourceBundleID)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.sourceAppName ?? item.kind.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(relativeTimeString(from: item.createdAt))
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.84))
            }

            Spacer(minLength: 4)

            Button(action: onTogglePin) {
                Image(systemName: item.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(item.isPinned ? Color.yellow : Color.white.opacity(0.85))
                    .padding(4)
                    .background(Color.black.opacity(0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help(item.isPinned ? "已固定（不受 7 天过期清理影响）" : "固定到 Pinboard")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(headerColor.gradient)
    }

    @ViewBuilder
    private var contentPreview: some View {
        switch item.kind {
        case .image:
            ZStack {
                Color.primary.opacity(0.04)
                if let thumbnailImage {
                    Image(nsImage: thumbnailImage)
                        .resizable()
                        .scaledToFit()
                        .padding(6)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }

        case .color:
            let parsed = item.colorHex.flatMap { ColorParser.parse($0) }
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(
                        red: parsed?.red ?? 0.5,
                        green: parsed?.green ?? 0.5,
                        blue: parsed?.blue ?? 0.5,
                        opacity: parsed?.alpha ?? 1.0
                    ))
                    .frame(height: 68)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(.primary.opacity(0.15), lineWidth: 1)
                    )
                Text(item.colorHex ?? item.plainText ?? "")
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(12)

        case .link:
            VStack(alignment: .leading, spacing: 6) {
                if let text = item.plainText, let host = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))?.host {
                    Label(host, systemImage: "globe")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.10))
                        .clipShape(Capsule())
                }
                Text(item.plainText ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)
            }
            .padding(10)

        case .file:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(item.filePaths.prefix(3).enumerated()), id: \.offset) { _, path in
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                }
                if item.filePaths.count > 3 {
                    Text("还有 \(item.filePaths.count - 3) 个文件…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if let first = item.filePaths.first {
                    Text(URL(fileURLWithPath: first).deletingLastPathComponent().path)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(10)

        case .text, .richText:
            Text(item.previewSummary)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(7)
                .multilineTextAlignment(.leading)
                .padding(10)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            Label(item.footerMetric, systemImage: item.kind.systemImage)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let quickIndex, quickIndex <= 9 {
                Text("⌘\(quickIndex)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.035))
    }

    private func loadThumbnailIfNeeded() async {
        guard item.kind == .image, let blob = item.blobFilename else {
            thumbnailImage = nil
            return
        }
        let url = database.blobURL(for: blob)
        thumbnailImage = await ThumbnailCache.shared.thumbnailAsync(for: url, maxPixelSize: 480)
    }

    private func relativeTimeString(from date: Date) -> String {
        let diff = Int(Date().timeIntervalSince(date))
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86_400 { return "\(diff / 3600) 小时前" }
        let days = diff / 86_400
        return "\(days) 天前"
    }

    private static func brandColor(for bundleID: String?, kind: ClipKind) -> Color {
        if kind == .color { return Color(red: 0.45, green: 0.35, blue: 0.78) }
        guard let bundleID, !bundleID.isEmpty else {
            return Color(red: 0.28, green: 0.45, blue: 0.68)
        }
        let palette: [Color] = [
            Color(red: 0.16, green: 0.48, blue: 0.85), // Blue
            Color(red: 0.12, green: 0.58, blue: 0.45), // Emerald
            Color(red: 0.82, green: 0.44, blue: 0.16), // Amber/Orange
            Color(red: 0.52, green: 0.33, blue: 0.78), // Purple
            Color(red: 0.76, green: 0.26, blue: 0.42), // Rose
            Color(red: 0.14, green: 0.55, blue: 0.66), // Teal
            Color(red: 0.32, green: 0.38, blue: 0.48)  // Slate
        ]
        var hash: UInt64 = 5381
        for byte in bundleID.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

private struct AppIconView: View {
    let bundleID: String?

    var body: some View {
        Group {
            if let icon = resolveIcon() {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "app.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private func resolveIcon() -> NSImage? {
        guard let bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
