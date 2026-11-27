import AppKit
import SwiftUI

struct ClipboardPanelView: View {
    @ObservedObject var historyStore: ClipboardHistoryStore
    let pasteCoordinator: PasteCoordinator
    let panelController: ClipboardPanelController

    private var pinnedEntries: [ClipboardEntry] { historyStore.entries.filter(\.isPinned) }
    private var recentEntries: [ClipboardEntry] { historyStore.entries.filter { !$0.isPinned } }

    var body: some View {
        ZStack {
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                header
                Divider().opacity(0.45)

                if historyStore.entries.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if !pinnedEntries.isEmpty {
                                sectionTitle("Pinned")
                                ForEach(pinnedEntries) { entry in
                                    ClipboardEntryCard(entry: entry, sequenceNumber: historyStore.sequenceNumber(for: entry) ?? 0, historyStore: historyStore, choose: choose, panelController: panelController)
                                }
                            }
                            if !recentEntries.isEmpty {
                                sectionTitle(pinnedEntries.isEmpty ? "Clipboard history" : "Recent")
                                ForEach(recentEntries) { entry in
                                    ClipboardEntryCard(entry: entry, sequenceNumber: historyStore.sequenceNumber(for: entry) ?? 0, historyStore: historyStore, choose: choose, panelController: panelController)
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
        }
        .frame(width: 440, height: 560)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 10) {
            // Reserve space for the window-owned close button above this view.
            Color.clear.frame(width: 16, height: 14)
                .accessibilityHidden(true)
            Image(systemName: "clipboard")
                .foregroundStyle(.secondary)
            Text("Clipboard History")
                .font(.headline)
            Spacer()
            // The controller places the actual AppKit button above the hosting
            // view so SwiftUI's scroll-view hit testing cannot intercept it.
            Color.clear.frame(width: 68, height: 24).accessibilityHidden(true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("Nothing copied yet")
                .font(.headline)
            Text("Copy text or an image, then press \(AppEnvironment.shared.shortcutStore.shortcut(for: .clipboardHistory).displayString) to see it here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)
    }

    private func choose(_ entry: ClipboardEntry) {
        pasteCoordinator.paste(entry)
    }
}

private struct ClipboardEntryCard: View {
    let entry: ClipboardEntry
    let sequenceNumber: Int
    @ObservedObject var historyStore: ClipboardHistoryStore
    let choose: (ClipboardEntry) -> Void
    let panelController: ClipboardPanelController
    @State private var isHovering = false

    var body: some View {
        SecondaryClickContainer(entryID: entry.id, panelController: panelController,
                                onSecondaryClick: { panelController.showPreview(for: entry) }) {
            HStack(alignment: .top, spacing: 12) {
                Text("\(sequenceNumber)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 24, alignment: .center)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .accessibilityLabel("History item \(sequenceNumber)")
                preview
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(entry.previewText)
                        if entry.effectiveOperation == .cut {
                            Label("Cut", systemImage: "scissors")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                                .labelStyle(.titleAndIcon)
                        }
                    }
                        .font(.body)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Text(entry.createdAt, style: .relative)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if isHovering {
                    VStack(spacing: 6) {
                        Button {
                            historyStore.togglePin(entry)
                        } label: {
                            Image(systemName: entry.isPinned ? "pin.slash" : "pin")
                        }
                        .accessibilityLabel(entry.isPinned ? "Unpin" : "Pin")
                        Button(role: .destructive) {
                            historyStore.remove(entry)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("Remove")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                } else if entry.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovering ? Color.primary.opacity(0.10) : Color.primary.opacity(0.055))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onTapGesture { choose(entry) }
            .onHover {
                isHovering = $0
                panelController.setHoveredEntry(entry.id, isHovered: $0)
            }
            .onDisappear { panelController.setHoveredEntry(entry.id, isHovered: false) }
        }
        .help("Hover and press Space to preview")
    }

    @ViewBuilder
    private var preview: some View {
        if entry.kind == .image, let image = historyStore.image(for: entry) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 58, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else if entry.kind == .files, let icon = historyStore.fileIcon(for: entry) {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 42, height: 42)
                .frame(width: 58, height: 48)
        } else {
            Image(systemName: entry.kind == .files ? "folder" : "doc.on.clipboard")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 58, height: 48)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}

struct RecentClipboardMenuView: View {
    @ObservedObject var historyStore: ClipboardHistoryStore
    @ObservedObject var controller: ClipboardPanelController

    var body: some View {
        ZStack {
            VisualEffectView(material: .menu, blendingMode: .behindWindow)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    Text("Recent 5")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(height: RecentItemsLayout.headerHeight)

                    VStack(spacing: RecentItemsLayout.rowSpacing) {
                        if historyStore.entries.isEmpty {
                            Text("Nothing copied yet")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: RecentItemsLayout.commandHeight)
                        } else {
                            ForEach(Array(historyStore.entries.prefix(5))) { entry in
                                RecentClipboardRow(entry: entry, historyStore: historyStore, controller: controller,
                                                   shortcutLabel: controller.quickPasteLabel(for: entry.id))
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, RecentItemsLayout.recentBottomPadding)
                    Divider().frame(height: RecentItemsLayout.dividerHeight)

                    VStack(spacing: 0) {
                        menuCommand(.history)
                        menuDivider
                        menuCommand(.fullScreen)
                        menuCommand(.area)
                        menuDivider
                        menuCommand(.settings)
                        menuDivider
                        menuCommand(.quit)
                    }
                    .padding(.top, RecentItemsLayout.commandsTopPadding)
                    .padding(.bottom, RecentItemsLayout.bottomPadding)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .scrollDisabled(RecentItemsLayout.contentHeight(for: controller.recentEntries) <= controller.menuSize.height)
        }
        .frame(width: controller.menuSize.width, height: controller.menuSize.height, alignment: .top)
        .font(.system(size: 13))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityLabel("Clipboard History menu")
    }

    private var menuDivider: some View {
        Divider().frame(height: RecentItemsLayout.dividerHeight)
            .padding(.horizontal, 10).padding(.vertical, RecentItemsLayout.dividerPadding)
    }

    private func menuCommand(_ action: ClipboardMenuAction) -> some View {
        ClipboardMenuCommand(action: action) { controller.performMenuAction(action) }
    }
}

private struct ClipboardMenuCommand: View {
    let action: ClipboardMenuAction
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            HStack {
                Text(action.title).lineLimit(1)
                Spacer(minLength: 6)
                if let keyLabel = action.keyLabel { Text(keyLabel).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10)
            .frame(height: RecentItemsLayout.commandHeight)
            .contentShape(Rectangle())
            .background(MenuCommandBounds(identifier: "ClipboardHistory.Menu.\(action)"))
            .background(isHovered ? Color.accentColor.opacity(0.2) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ClipboardHistory.Menu.\(action)")
        .padding(.horizontal, 8)
        .onHover { isHovered = $0 }
    }
}

// Keep an identifiable AppKit region for command geometry, independent of
// SwiftUI's lazily constructed accessibility tree. It never receives clicks.
private struct MenuCommandBounds: NSViewRepresentable {
    let identifier: String
    func makeNSView(context: Context) -> NSView {
        let view = PassiveMenuBoundsView()
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class PassiveMenuBoundsView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct RecentClipboardRow: View {
    let entry: ClipboardEntry
    @ObservedObject var historyStore: ClipboardHistoryStore
    let controller: ClipboardPanelController
    let shortcutLabel: String?
    @State private var isHovered = false

    var body: some View {
        SecondaryClickContainer(entryID: entry.id, panelController: controller,
                                onSecondaryClick: { controller.showPreview(for: entry) }) {
            Button { controller.chooseRecentEntry(id: entry.id) } label: {
                HStack(spacing: 8) {
                    if entry.kind == .image {
                        thumbnail.frame(width: 60, height: 36).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        if entry.kind != .text { thumbnail.frame(width: 16, height: 16) }
                        Text(entry.previewText).lineLimit(1).truncationMode(.middle)
                    }
                    if entry.effectiveOperation == .cut {
                        Image(systemName: "scissors").font(.caption).foregroundStyle(.orange)
                            .accessibilityLabel("Cut")
                    }
                    Spacer(minLength: 0)
                    if let shortcutLabel {
                        Text(shortcutLabel).font(.system(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: RecentItemsLayout.rowHeight(for: entry))
                .contentShape(Rectangle())
                .background(isHovered ? Color.accentColor.opacity(0.2) : .clear,
                            in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .onHover {
                isHovered = $0
                controller.setHoveredEntry(entry.id, isHovered: $0)
            }
        }
        .frame(height: RecentItemsLayout.rowHeight(for: entry))
        .accessibilityLabel(entry.kind == .image ? "Image" : entry.previewText)
        .onDisappear { controller.setHoveredEntry(entry.id, isHovered: false) }
        .accessibilityHint("Click to paste. Hover and press Space to preview.")
    }

    @ViewBuilder private var thumbnail: some View {
        if entry.kind == .image, let image = historyStore.image(for: entry) {
            RecentClipboardThumbnail(image: image)
        } else if entry.kind == .files, let path = entry.fileURLs?.first {
            RecentClipboardThumbnail(image: NSWorkspace.shared.icon(forFile: path))
        } else {
            Image(systemName: entry.kind == .text ? "doc.text" : "doc.on.clipboard")
                .font(.system(size: 14)).foregroundStyle(.secondary)
        }
    }

}

private struct RecentClipboardThumbnail: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) { nsView.image = image }
}

struct ClipboardPreviewView: View {
    let entry: ClipboardEntry
    @ObservedObject var historyStore: ClipboardHistoryStore
    let size: CGSize

    var body: some View {
        ZStack {
            PreviewVisualEffectView()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Color.clear.frame(width: 16, height: 14)
                        .accessibilityHidden(true)
                    Text(previewTitle)
                        .font(.headline)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .frame(height: PreviewLayout.headerHeight - 1)

                Divider().opacity(0.45)

                Group {
                    if entry.kind == .image, let image = historyStore.image(for: entry) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(PreviewLayout.imagePadding)
                    } else if entry.kind == .text {
                        ScrollView {
                            Text(entry.text ?? "")
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(22)
                        }
                    } else if entry.kind == .files {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(entry.fileURLs ?? [], id: \.self) { path in
                                    HStack(spacing: 12) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                            .resizable()
                                            .scaledToFit()
                                            .frame(width: 38, height: 38)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                                .font(.body.weight(.medium))
                                            Text(path)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .textSelection(.enabled)
                                                .lineLimit(2)
                                        }
                                    }
                                }
                            }
                            .padding(22)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 34))
                                .foregroundStyle(.secondary)
                            Text("This app saved the available native clipboard formats. It can be pasted back into compatible apps, but a visual preview is not available.")
                                .foregroundStyle(.secondary)
                            if let types = entry.genericTypeNames, !types.isEmpty {
                                Text(types.joined(separator: "\n"))
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(22)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .ignoresSafeArea()
    }

    private var previewTitle: String {
        switch entry.kind {
        case .text:
            return entry.effectiveOperation == .cut ? "Cut Text Preview" : "Text Preview"
        case .image:
            return entry.effectiveOperation == .cut ? "Cut Image Preview" : "Image Preview"
        case .files:
            return entry.effectiveOperation == .cut ? "Cut Files Preview" : "Files Preview"
        case .generic:
            return "Clipboard Item Preview"
        }
    }
}

private struct SecondaryClickContainer<Content: View>: NSViewRepresentable {
    let content: Content
    let onSecondaryClick: () -> Void
    let entryID: UUID
    let panelController: ClipboardPanelController

    init(entryID: UUID, panelController: ClipboardPanelController,
         onSecondaryClick: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.entryID = entryID
        self.panelController = panelController
        self.onSecondaryClick = onSecondaryClick
        self.content = content()
    }

    func makeNSView(context: Context) -> SecondaryClickHostingView<Content> {
        SecondaryClickHostingView(content: content, entryID: entryID, panelController: panelController,
                                  onSecondaryClick: onSecondaryClick)
    }

    func updateNSView(_ nsView: SecondaryClickHostingView<Content>, context: Context) {
        nsView.hostingController.rootView = content
        nsView.onSecondaryClick = onSecondaryClick
        nsView.entryID = entryID
        if nsView.window != nil { panelController.registerPreviewTarget(nsView, entryID: entryID) }
    }

    static func dismantleNSView(_ nsView: SecondaryClickHostingView<Content>, coordinator: ()) {
        nsView.panelController?.unregisterPreviewTarget(nsView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SecondaryClickHostingView<Content>, context: Context) -> CGSize? {
        // Measure SwiftUI at the actual proposed width. An NSHostingView with
        // sizingOptions=[] reports a zero fitting height and stacks cards on
        // top of one another; an unconstrained fittingSize also misses wrapping.
        let constraint = CGSize(width: proposal.width ?? 440, height: proposal.height ?? .greatestFiniteMagnitude)
        let measured = nsView.hostingController.sizeThatFits(in: constraint)
        return CGSize(width: proposal.width ?? measured.width, height: proposal.height ?? measured.height)
    }
}

private final class SecondaryClickHostingView<Content: View>: NSView {
    let hostingController: NSHostingController<Content>
    private var hostingView: NSView { hostingController.view }
    var onSecondaryClick: () -> Void
    weak var panelController: ClipboardPanelController?
    var entryID: UUID

    init(content: Content, entryID: UUID, panelController: ClipboardPanelController,
         onSecondaryClick: @escaping () -> Void) {
        hostingController = NSHostingController(rootView: content)
        self.entryID = entryID
        self.panelController = panelController
        self.onSecondaryClick = onSecondaryClick
        super.init(frame: .zero)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        let recognizer = NSClickGestureRecognizer(target: self, action: #selector(handleSecondaryClick))
        recognizer.buttonMask = 0x2
        addGestureRecognizer(recognizer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            panelController?.registerPreviewTarget(self, entryID: entryID)
        } else {
            panelController?.unregisterPreviewTarget(self)
        }
    }

    @objc private func handleSecondaryClick() {
        onSecondaryClick()
    }
}

private struct PreviewVisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct VisualEffectView: NSViewRepresentable {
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
