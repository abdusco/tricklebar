import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DownloadsPopoverView: View {
  @ObservedObject var manager: DownloadManager
  @ObservedObject var state: PopoverState
  let actions: PopoverActions
  @State private var isDropTargeted = false

  private var showsHealthBanner: Bool {
    switch manager.daemonState {
    case .missingBinary, .error: return true
    case .starting, .running: return false
    }
  }

  private var summaryText: String {
    let active = manager.downloads.filter { $0.status == .active }
    let limit =
      speedPresets.first { $0.value == manager.speedLimit }?.label ?? "\(manager.speedLimit)/s"
    let limitSuffix = manager.isSpeedLimited ? " · Limit \(limit)" : ""
    guard !active.isEmpty else {
      return manager.isSpeedLimited ? "Limit \(limit)" : "No active downloads"
    }
    let speed = active.reduce(Int64(0)) { $0 + $1.downloadSpeed }
    return "\(active.count) active · \(formatBytes(speed))/s\(limitSuffix)"
  }

  var body: some View {
    let size = state.size(for: manager)
    ZStack {
      VStack(spacing: 0) {
        topBar
        Divider()

        if showsHealthBanner {
          DaemonHealthBanner(manager: manager, actions: actions)
          Divider()
        }

        if state.isAddingDownload {
          AddDownloadPanel(manager: manager, state: state, actions: actions)
          Divider()
        }

        downloadList
          .background(Color.primary.opacity(0.025))

        Divider()
        bottomBar
      }
      .frame(width: size.width, height: size.height)
      .background(Color(nsColor: .windowBackgroundColor))

      if let tooltip = state.hoveredTooltip {
        InstantTooltipView(
          text: tooltip.text,
          anchor: tooltip.frame,
          containerSize: size
        )
        .allowsHitTesting(false)
      }

      if isDropTargeted {
        dropOverlay
      }
    }
    .coordinateSpace(name: "popover")
    .onDrop(of: [.url, .plainText], isTargeted: $isDropTargeted, perform: handleDrop(providers:))
  }

  private var topBar: some View {
    HStack(spacing: 4) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Downloads")
          .font(.system(size: 17, weight: .semibold))
        Text(summaryText)
          .font(.system(size: 11))
          .monospacedDigit()
          .foregroundColor(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 4)

      if manager.hasActiveDownloads {
        Button {
          manager.pauseAll()
        } label: {
          Image(systemName: "pause.fill")
        }
        .buttonStyle(IconButtonStyle())
        .help("Pause All")
        .accessibilityLabel("Pause All")
      }

      if manager.hasPausedDownloads {
        Button {
          manager.resumeAll()
        } label: {
          Image(systemName: "play.fill")
        }
        .buttonStyle(IconButtonStyle())
        .help("Resume All")
        .accessibilityLabel("Resume All")
      }

      SpeedLimitButton(manager: manager)

      Button {
        actions.openSettings()
      } label: {
        Image(systemName: "gearshape")
          .font(.system(size: 14, weight: .medium))
      }
      .buttonStyle(IconButtonStyle())
      .help("Settings")
      .accessibilityLabel("Settings")

      Button {
        state.toggleAddDownload()
      } label: {
        Image(systemName: state.isAddingDownload ? "xmark" : "plus")
          .font(.system(size: 13, weight: .bold))
      }
      .buttonStyle(IconButtonStyle(prominent: !state.isAddingDownload))
      .padding(.leading, 4)
      .help(state.isAddingDownload ? "Close Add Download" : "Add Download")
      .accessibilityLabel(state.isAddingDownload ? "Close Add Download" : "Add Download")
    }
    .padding(.horizontal, 14)
    .frame(height: PopoverMetrics.topBarHeight)
  }

  @ViewBuilder
  private var downloadList: some View {
    let sections = DownloadSection.group(manager.downloads)
    if sections.isEmpty {
      VStack(spacing: 8) {
        Image(systemName: "tray.and.arrow.down")
          .font(.system(size: state.isAddingDownload ? 22 : 30, weight: .medium))
          .foregroundColor(.accentColor)
          .padding(10)
          .background(Color.accentColor.opacity(0.1), in: Circle())
        Text("No downloads yet")
          .font(.system(size: 13, weight: .medium))
        if !state.isAddingDownload {
          Text("Click + or drop a link here to start.")
            .font(.system(size: 12))
            .foregroundColor(.secondary)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 3) {
          ForEach(sections) { section in
            sectionHeader(section)
            ForEach(Array(section.downloads.enumerated()), id: \.element.gid) { index, dl in
              DownloadRowView(
                download: dl,
                manager: manager,
                state: state,
                actions: actions,
                queueIndex: section.status == .waiting ? index : nil,
                queueCount: section.status == .waiting ? section.downloads.count : 0
              )
            }
          }
        }
        .padding(.bottom, 8)
      }
    }
  }

  private func sectionHeader(_ section: DownloadSection) -> some View {
    HStack(spacing: 6) {
      Text(section.title)
        .font(.system(size: 12, weight: .semibold))
      Text("\(section.downloads.count)")
        .font(.system(size: 10, weight: .semibold).monospacedDigit())
        .foregroundColor(.secondary)
        .padding(.horizontal, 5)
        .frame(height: 15)
        .background(Color.primary.opacity(0.07), in: Capsule())
      Spacer()
      if section.status == .complete {
        Button("Clear") { manager.clearCompleted() }
          .buttonStyle(.plain)
          .accessibilityLabel("Clear completed downloads")
      } else if section.status == .error {
        Button("Clear") { manager.clearFailed() }
          .buttonStyle(.plain)
          .accessibilityLabel("Clear failed downloads")
      }
    }
    .padding(.horizontal, 14)
    .font(.system(size: 11, weight: .medium))
    .foregroundColor(.secondary)
    .padding(.top, 5)
    .frame(height: PopoverMetrics.headerHeight - 3)
  }

  private var bottomBar: some View {
    HStack(spacing: 8) {
      Button {
        DesktopActions.openFolder(manager.defaultDownloadDir)
      } label: {
        Label("Open Downloads Folder", systemImage: "folder")
          .font(.system(size: 12, weight: .medium))
      }
      .buttonStyle(.plain)

      Spacer()

      Button("Quit") { NSApp.terminate(nil) }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .foregroundColor(.secondary)

      ResizeGrip(manager: manager, state: state)
    }
    .padding(.leading, 14)
    .padding(.trailing, 6)
    .frame(height: PopoverMetrics.bottomBarHeight)
  }

  private var dropOverlay: some View {
    RoundedRectangle(cornerRadius: 10, style: .continuous)
      .fill(Color.accentColor.opacity(0.14))
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
      )
      .overlay(
        VStack(spacing: 6) {
          Image(systemName: "arrow.down.doc.fill")
            .font(.system(size: 26))
            .foregroundColor(.accentColor)
          Text("Drop URLs to download")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.accentColor)
        }
      )
      .padding(8)
      .allowsHitTesting(false)
  }

  private func handleDrop(providers: [NSItemProvider]) -> Bool {
    let urlProviders = providers.filter {
      $0.canLoadObject(ofClass: URL.self) || $0.canLoadObject(ofClass: String.self)
    }
    guard !urlProviders.isEmpty else { return false }

    Task { @MainActor in
      var collected: [String] = []
      for provider in urlProviders {
        if let text = await loadDroppedText(from: provider) {
          collected.append(contentsOf: extractDownloadURLs(from: text))
        }
      }
      var seen = Set<String>()
      let unique = collected.filter { seen.insert($0).inserted }
      guard !unique.isEmpty else { return }

      var firstError: Error?
      for url in unique {
        do {
          _ = try await manager.addDownload(urls: [url])
        } catch {
          if firstError == nil { firstError = error }
        }
      }
      if let err = firstError {
        state.addError = err.localizedDescription
        state.isAddingDownload = true
      }
    }
    return true
  }

  private func loadDroppedText(from provider: NSItemProvider) async -> String? {
    await withCheckedContinuation { continuation in
      if provider.canLoadObject(ofClass: URL.self) {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
          continuation.resume(returning: url?.absoluteString)
        }
      } else {
        _ = provider.loadObject(ofClass: String.self) { text, _ in
          continuation.resume(returning: text)
        }
      }
    }
  }
}

// MARK: - Speed Limit Button

// A regular toolbar button gives the menu the same keyboard focus bounds as its neighbors.
private struct SpeedLimitButton: View {
  @ObservedObject var manager: DownloadManager
  @State private var anchor = MenuAnchor()

  var body: some View {
    Button {
      anchor.show(manager)
    } label: {
      Image(systemName: "speedometer")
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(manager.isSpeedLimited ? .orange : nil)
    }
    .buttonStyle(IconButtonStyle())
    .background(AnchorView(anchor: anchor).allowsHitTesting(false))
    .help(
      manager.isSpeedLimited
        ? "Speed Limit: \(manager.speedLimit)/s" : "Speed Limit: Unlimited")
    .accessibilityLabel("Speed Limit")
    .accessibilityValue(
      speedPresets.first { $0.value == manager.speedLimit }?.label ?? manager.speedLimit)
  }

  private struct AnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> MenuAnchor { anchor }
    func updateNSView(_ view: MenuAnchor, context: Context) {}
  }

  @MainActor
  private final class MenuAnchor: NSView {
    weak var manager: DownloadManager?

    func show(_ manager: DownloadManager) {
      self.manager = manager
      let menu = NSMenu(title: "Speed Limit")
      for preset in speedPresets {
        let item = menu.addItem(
          withTitle: preset.label, action: #selector(selectLimit(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = preset.value
        item.state = manager.speedLimit == preset.value ? .on : .off
      }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
    }

    @objc private func selectLimit(_ item: NSMenuItem) {
      if let value = item.representedObject as? String { manager?.setSpeedLimit(value) }
    }
  }
}

// MARK: - Daemon Health Banner

private struct DaemonHealthBanner: View {
  @ObservedObject var manager: DownloadManager
  let actions: PopoverActions

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 16))
        .foregroundColor(.orange)
        .padding(.top, 2)

      VStack(alignment: .leading, spacing: 6) {
        Text(bannerMessage)
          .font(.system(size: 11, weight: .medium))
          .foregroundColor(.primary)
          .lineLimit(2)

        HStack(spacing: 8) {
          if case .error = manager.daemonState {
            Button("Retry") { manager.retryDaemon() }
              .controlSize(.small)
            Button("Show Log") { actions.showLog() }
              .controlSize(.small)
          }
          Button("Open Settings") { actions.openSettings() }
            .controlSize(.small)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(height: PopoverMetrics.healthBannerHeight)
    .background(Color.orange.opacity(0.1))
  }

  private var bannerMessage: String {
    switch manager.daemonState {
    case .missingBinary:
      return "aria2c was not found. Install it or choose its path in Settings."
    case .error(let msg):
      return msg
    case .starting, .running:
      return ""
    }
  }
}

// MARK: - Resize Grip

private struct ResizeGrip: View {
  let manager: DownloadManager
  let state: PopoverState
  @State private var isHovered = false
  @State private var dragStartMouse: NSPoint?
  @State private var dragStartSize: NSSize?

  var body: some View {
    Canvas { context, size in
      let color = isHovered ? Color.primary.opacity(0.65) : Color.secondary.opacity(0.45)
      let corner = CGPoint(x: size.width / 2 + 5, y: size.height / 2 + 5)
      for length in stride(from: CGFloat(2), through: 10, by: 4) {
        var path = Path()
        path.move(to: CGPoint(x: corner.x - length, y: corner.y))
        path.addLine(to: CGPoint(x: corner.x, y: corner.y - length))
        context.stroke(path, with: .color(color), lineWidth: 1.2)
      }
    }
    .frame(width: 18, height: 18)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .help("Drag to resize · Double-click to reset")
    .onTapGesture(count: 2) { state.resetCustomSize() }
    .gesture(
      DragGesture(minimumDistance: 1)
        .onChanged { _ in
          let mouse = NSEvent.mouseLocation
          if dragStartMouse == nil {
            dragStartMouse = mouse
            dragStartSize = state.size(for: manager)
          }
          guard let startMouse = dragStartMouse, let startSize = dragStartSize else { return }
          state.setCustomSize(
            width: startSize.width + (mouse.x - startMouse.x),
            height: startSize.height + (startMouse.y - mouse.y),
            persist: false)
        }
        .onEnded { _ in
          if let startMouse = dragStartMouse, let startSize = dragStartSize {
            let mouse = NSEvent.mouseLocation
            state.setCustomSize(
              width: startSize.width + (mouse.x - startMouse.x),
              height: startSize.height + (startMouse.y - mouse.y),
              persist: true)
          }
          dragStartMouse = nil
          dragStartSize = nil
        }
    )
  }
}
