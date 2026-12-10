import AppKit
import ClipStripCore
import SwiftUI

struct StripRootView: View {
    @Bindable var controller: AppController

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )

            VStack(spacing: 10) {
                topToolbar
                cardStrip
                bottomHintBar
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            if let toast = controller.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.78))
                        .clipShape(Capsule())
                        .padding(.bottom, 14)
                }
                .transition(.opacity)
            }
        }
        .sheet(item: $controller.previewItem) { item in
            QuickPreviewView(
                item: item,
                database: controller.database,
                onPaste: {
                    controller.previewItem = nil
                    controller.pasteClip(item)
                },
                onClose: {
                    controller.previewItem = nil
                }
            )
        }
    }

    private var topToolbar: some View {
        HStack(spacing: 10) {
            // Search box
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索历史剪贴板、来源 App…", text: $controller.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !controller.searchQuery.isEmpty {
                    Button {
                        controller.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: 250)
            .background(Color.primary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            // Pinboard switcher
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterChip(
                        title: "全部历史",
                        isActive: controller.activePinboardID == nil && controller.selectedKind == nil
                    ) {
                        controller.activePinboardID = nil
                        controller.selectedKind = nil
                        controller.refreshClipsAndStats()
                    }

                    ForEach(controller.pinboards) { board in
                        filterChip(
                            title: board.name,
                            systemImage: "pin.fill",
                            isActive: controller.activePinboardID == board.id
                        ) {
                            let target = (controller.activePinboardID == board.id) ? nil : board.id
                            controller.selectPinboard(target)
                        }
                    }

                    Divider().frame(height: 16)

                    ForEach(ClipKind.allCases) { kind in
                        filterChip(
                            title: kind.displayName,
                            systemImage: kind.systemImage,
                            isActive: controller.selectedKind == kind
                        ) {
                            let target = (controller.selectedKind == kind) ? nil : kind
                            controller.selectFilter(kind: target)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if controller.settings.tailscaleEnabled {
                Button {
                    controller.pullFromTailscalePeer()
                } label: {
                    Label("Tailscale 拉取", systemImage: "arrow.down.circle")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                controller.onHidePanel?()
                controller.onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .help("设置（默认保留 7 天 / Tailscale 直连）")
        }
    }

    private var cardStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                if controller.clips.isEmpty {
                    HStack {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: "clipboard")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                            Text(controller.searchQuery.isEmpty ? "剪贴板历史为空，复制任意内容即可自动收录" : "未找到匹配的剪贴板记录")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 680, height: 204)
                        Spacer()
                    }
                } else {
                    LazyHStack(spacing: 12) {
                        ForEach(Array(controller.clips.enumerated()), id: \.element.id) { index, item in
                            ClipCardView(
                                item: item,
                                isSelected: index == controller.selectedIndex,
                                quickIndex: index < 9 ? (index + 1) : nil,
                                database: controller.database,
                                tailscaleEnabled: controller.settings.tailscaleEnabled,
                                onPaste: { controller.pasteClip(item) },
                                onPastePlain: { controller.pasteClip(item, asPlainText: true) },
                                onTogglePin: { controller.togglePin(item) },
                                onPreview: { controller.previewItem = item },
                                onDelete: { controller.deleteClip(item) },
                                onSendTailscale: { controller.sendToTailscalePeer(item) }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                }
            }
            .onChange(of: controller.selectedIndex) { _, newIdx in
                if controller.clips.indices.contains(newIdx) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        proxy.scrollTo(controller.clips[newIdx].id, anchor: .center)
                    }
                }
            }
            .onChange(of: controller.scrollResetToken) { _, _ in
                if let first = controller.clips.first {
                    proxy.scrollTo(first.id, anchor: .leading)
                }
            }
        }
    }

    private var bottomHintBar: some View {
        HStack(spacing: 14) {
            Text("保存策略：最近 \(controller.settings.retentionDays) 天（Pinboard 永久）")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Text("·")
                .foregroundStyle(.secondary)

            Text("共 \(controller.databaseStats.totalClips) 条（固定 \(controller.databaseStats.pinnedClips) 条）")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Spacer()

            Text("← → 选卡 · Return 粘贴 · ⇧Return 纯文本 · Space 预览 · ⌘1–9 快贴 · Esc 关闭")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func filterChip(
        title: String,
        systemImage: String? = nil,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 10.5))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(isActive ? Color.accentColor : Color.primary.opacity(0.08))
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}
