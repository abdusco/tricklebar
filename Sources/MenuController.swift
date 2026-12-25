import AppKit
import SwiftUI

// MARK: - PopoverController

final class PopoverController: NSObject, NSPopoverDelegate {
  private let popover = NSPopover()
  private let model: DownloadsViewModel
  private weak var manager: DownloadManager?
  private weak var statusItem: NSStatusItem?
  private var settingsWC: SettingsWindowController?
  private var lastButtonKey: String?
  private let idleIcon: NSImage? = {
    let img = NSImage(
      systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: "TrickleBar")
    img?.isTemplate = true
    return img
  }()

  init(manager: DownloadManager, statusItem: NSStatusItem) {
    self.manager = manager
    self.statusItem = statusItem
    self.model = DownloadsViewModel(manager: manager)
    super.init()

    model.onClosePopover = { [weak self] in self?.popover.close() }
    model.onOpenSettings = { [weak self] in self?.openSettings() }
    model.onAddDownload = { [weak self] in self?.showAddDialog() }
    model.onShowError = { [weak self] dl in self?.showError(for: dl) }

    let rootView = DownloadsPopoverView(model: model)
    popover.contentViewController = NSHostingController(rootView: rootView)
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
    popover.contentSize = NSSize(width: kPopoverWidth, height: model.popoverHeight)

    if let btn = statusItem.button {
      btn.action = #selector(togglePopover(_:))
      btn.target = self
      btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    updateButton(active: 0, totalSpeed: 0)
  }

  func rebuild(with downloads: [Download]) {
    let active = downloads.filter { $0.status == .active }
    updateButton(active: active.count, totalSpeed: active.reduce(0) { $0 + $1.downloadSpeed })
    model.downloads = downloads
    let newSize = NSSize(width: kPopoverWidth, height: model.popoverHeight)
    if popover.contentSize != newSize { popover.contentSize = newSize }
  }

  func popoverWillShow(_ notification: Notification) {
    manager?.setPopoverOpen(true)
  }

  func popoverDidClose(_ notification: Notification) {
    manager?.setPopoverOpen(false)
  }

  private func updateButton(active: Int, totalSpeed: Int64) {
    guard let btn = statusItem?.button else { return }
    let speedText = active > 0 ? formatBytes(totalSpeed) : ""
    let key = "\(active)|\(speedText)"
    guard key != lastButtonKey else { return }
    lastButtonKey = key

    btn.imagePosition = .imageOnly
    btn.attributedTitle = NSAttributedString(string: "")

    if active > 0 {
      statusItem?.length = 62
      let parts = speedText.split(separator: " ")
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = .right
      paragraph.minimumLineHeight = 10
      paragraph.maximumLineHeight = 10
      let text = NSAttributedString(
        string: "\(parts[0])\n\(parts[1])/s",
        attributes: [
          .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .medium),
          .foregroundColor: NSColor.black,
          .paragraphStyle: paragraph,
        ])
      let icon = idleIcon
      let image = NSImage(size: NSSize(width: 54, height: 22), flipped: false) { rect in
        icon?.draw(in: NSRect(x: 0, y: rect.midY - 9, width: 18, height: 18))
        text.draw(
          with: NSRect(x: 22, y: rect.midY - 10, width: 32, height: 20),
          options: [.usesLineFragmentOrigin])
        return true
      }
      image.isTemplate = true
      btn.image = image
      btn.setAccessibilityLabel("TrickleBar, \(speedText) per second, \(active) active downloads")
    } else {
      statusItem?.length = NSStatusItem.variableLength
      btn.alignment = .center
      btn.image = idleIcon
      btn.setAccessibilityLabel("TrickleBar")
    }
  }

  @objc private func togglePopover(_ sender: NSButton) {
    if let event = NSApp.currentEvent, event.type == .rightMouseUp {
      let menu = NSMenu()
      menu.addItem(
        NSMenuItem(
          title: "Quit TrickleBar", action: #selector(NSApplication.terminate(_:)),
          keyEquivalent: ""))
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
      return
    }
    if popover.isShown {
      popover.close()
      return
    }
    NSApp.activate(ignoringOtherApps: true)
    popover.contentSize = NSSize(width: kPopoverWidth, height: model.popoverHeight)
    popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeFirstResponder(nil)
  }

  private func openSettings() {
    popover.close()
    guard let manager else { return }
    if settingsWC == nil { settingsWC = SettingsWindowController(manager: manager) }
    settingsWC?.show()
  }

  private func showAddDialog() {
    popover.close()
    let alert = NSAlert()
    alert.messageText = "Add Download"
    alert.informativeText = "Enter URL(s), one per line:"
    alert.addButton(withTitle: "Download")
    alert.addButton(withTitle: "Cancel")

    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 90))
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    let cs = scroll.contentSize
    let tf = NSTextView(frame: NSRect(origin: .zero, size: cs))
    tf.minSize = NSSize(width: 0, height: cs.height)
    tf.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    tf.isVerticallyResizable = true
    tf.isHorizontallyResizable = false
    tf.autoresizingMask = .width
    tf.textContainer?.containerSize = NSSize(
      width: cs.width, height: CGFloat.greatestFiniteMagnitude)
    tf.textContainer?.widthTracksTextView = true
    tf.isEditable = true
    tf.isSelectable = true
    tf.allowsUndo = true
    tf.isRichText = false
    tf.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    tf.textContainerInset = NSSize(width: 2, height: 4)
    scroll.documentView = tf
    alert.accessoryView = scroll
    alert.window.initialFirstResponder = tf

    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }

    let urls = tf.string.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    for url in urls {
      manager?.addDownload(urls: [url]) { _, err in
        if let err {
          DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Failed"
            a.informativeText = err.localizedDescription
            a.runModal()
          }
        }
      }
    }
  }

  private func showError(for dl: Download) {
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = "Download Failed"
    a.informativeText = "Error \(dl.errorCode ?? "?"): \(dl.errorMessage ?? "No details.")"
    a.addButton(withTitle: "OK")
    a.runModal()
  }
}

// MARK: - View Model

private let kPopoverWidth: CGFloat = 420
private let kRowHeight: CGFloat = 82
private let kHeaderHeight: CGFloat = 30
private let kTopBarHeight: CGFloat = 68
private let kBottomBarHeight: CGFloat = 44
private let kMaxTableHeight: CGFloat = 360

private struct DownloadSection: Identifiable {
  let title: String
  let status: DownloadStatus
  let downloads: [Download]
  var id: String { title }
}

final class DownloadsViewModel: ObservableObject {
  @Published var downloads: [Download] = []
  weak var manager: DownloadManager?

  var onClosePopover: (() -> Void)?
  var onOpenSettings: (() -> Void)?
  var onAddDownload: (() -> Void)?
  var onShowError: ((Download) -> Void)?

  init(manager: DownloadManager) {
    self.manager = manager
    self.downloads = manager.downloads
  }

  fileprivate var sections: [DownloadSection] {
    let order: [(String, DownloadStatus)] = [
      ("Downloading", .active),
      ("Paused", .paused),
      ("Queued", .waiting),
      ("Completed", .complete),
      ("Failed", .error),
    ]
    return order.compactMap { title, status in
      var group = downloads.filter { $0.status == status }
      guard !group.isEmpty else { return nil }
      if status == .complete { group.reverse() }
      return DownloadSection(title: title, status: status, downloads: group)
    }
  }

  var summaryText: String {
    let active = downloads.filter { $0.status == .active }
    guard !active.isEmpty else { return "Everything in one place" }
    let speed = active.reduce(Int64(0)) { $0 + $1.downloadSpeed }
    return "\(active.count) active · \(formatBytes(speed))/s"
  }

  var popoverHeight: CGFloat {
    let secs = sections
    guard !secs.isEmpty else { return kTopBarHeight + 168 + kBottomBarHeight }
    let contentH = secs.reduce(CGFloat(0)) { sum, sec in
      sum + kHeaderHeight + CGFloat(sec.downloads.count) * kRowHeight
    }
    return kTopBarHeight + min(max(contentH, 40), kMaxTableHeight) + kBottomBarHeight
  }

  func openDownloadsFolder() {
    let path = manager?.config?.resolvedDownloadDir ?? TrickleBarConfig.defaultDownloadDir
    NSWorkspace.shared.open(URL(fileURLWithPath: path))
  }

  func revealInFinder(_ dl: Download) {
    guard let path = dl.primaryFilePath else { return }
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
  }
}

// MARK: - SwiftUI Popover Views

private struct DownloadsPopoverView: View {
  @ObservedObject var model: DownloadsViewModel

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 3) {
          Text("Downloads")
            .font(.system(size: 17, weight: .semibold))
          Text(model.summaryText)
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .lineLimit(1)
        }
        Spacer()
        Button {
          model.onOpenSettings?()
        } label: {
          Image(systemName: "gearshape.fill")
            .font(.system(size: 13))
            .foregroundColor(.secondary)
            .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .help("Settings")
        .accessibilityLabel("Settings")

        Button {
          model.onAddDownload?()
        } label: {
          Image(systemName: "plus")
            .font(.system(size: 14, weight: .bold))
            .foregroundColor(.accentColor)
            .frame(width: 30, height: 28)
        }
        .buttonStyle(.bordered)
        .help("Add Download")
        .accessibilityLabel("Add Download")
      }
      .padding(.horizontal, 14)
      .frame(height: kTopBarHeight)

      Divider()

      let sections = model.sections
      if sections.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "tray.and.arrow.down")
            .font(.system(size: 30, weight: .medium))
            .foregroundColor(.secondary.opacity(0.6))
          Text("Ready for your next download")
            .font(.system(size: 13, weight: .medium))
          Text("Click + to add a download link.")
            .font(.system(size: 12))
            .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(sections) { section in
              HStack {
                Text(section.title)
                  .font(.system(size: 11, weight: .semibold))
                  .foregroundColor(.secondary)
                Spacer()
                if section.status == .complete {
                  Button("Clear All") { model.manager?.clearCompleted() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                }
              }
              .padding(.horizontal, 14)
              .frame(height: kHeaderHeight)

              ForEach(section.downloads, id: \.gid) { dl in
                DownloadRow(download: dl, model: model)
                  .frame(height: kRowHeight)
              }
            }
          }
        }
      }

      Divider()

      HStack {
        Button {
          model.openDownloadsFolder()
        } label: {
          Label("Open Downloads Folder", systemImage: "folder")
            .font(.system(size: 11))
        }
        .buttonStyle(.plain)

        Spacer()

        Button("Quit") { NSApp.terminate(nil) }
          .buttonStyle(.plain)
          .font(.system(size: 11))
      }
      .padding(.horizontal, 14)
      .frame(height: kBottomBarHeight)
    }
    .frame(width: kPopoverWidth, height: model.popoverHeight)
  }
}

private struct DownloadRow: View {
  let download: Download
  let model: DownloadsViewModel

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: stateIcon.name)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, stateIcon.color)
        .font(.system(size: 20))
        .frame(width: 22, height: 22)

      VStack(alignment: .leading, spacing: 3) {
        Text(download.displayName)
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
          .truncationMode(.middle)
          .help(download.displayName)

        if (download.status == .active || download.status == .paused) && download.totalLength > 0 {
          GeometryReader { geo in
            ZStack(alignment: .leading) {
              Capsule().fill(Color.secondary.opacity(0.2))
              Capsule()
                .fill(download.status == .active ? Color.blue : Color.orange)
                .frame(width: max(4, geo.size.width * min(download.progress, 1)))
            }
          }
          .frame(height: 4)
        }

        Text(detailLine1)
          .font(.system(size: 11))
          .foregroundColor(.secondary)
          .lineLimit(1)

        if !detailLine2.isEmpty {
          Text(detailLine2)
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .lineLimit(1)
        }
      }

      Spacer(minLength: 4)

      HStack(spacing: 4) {
        rowActions
      }
    }
    .padding(.horizontal, 12)
  }

  @ViewBuilder
  private var rowActions: some View {
    switch download.status {
    case .active:
      actionButton("xmark.circle.fill", .red, "Cancel") { model.manager?.cancel(gid: download.gid) }
      actionButton("pause.circle.fill", .orange, "Pause") { model.manager?.pause(gid: download.gid) }
    case .paused:
      actionButton("xmark.circle.fill", .red, "Cancel") { model.manager?.cancel(gid: download.gid) }
      actionButton("play.circle.fill", .green, "Resume") { model.manager?.resume(gid: download.gid) }
    case .waiting:
      actionButton("xmark.circle.fill", .red, "Remove") { model.manager?.cancel(gid: download.gid) }
    case .complete:
      actionButton("xmark.circle.fill", .red, "Remove from list") {
        model.manager?.removeResult(gid: download.gid)
      }
      actionButton("folder.fill", .blue, "Reveal in Finder") { model.revealInFinder(download) }
    case .error:
      actionButton("exclamationmark.circle.fill", .orange, "Show Error") {
        model.onShowError?(download)
      }
      actionButton("xmark.circle.fill", .red, "Remove") {
        model.manager?.removeResult(gid: download.gid)
      }
      actionButton("arrow.clockwise.circle.fill", .blue, "Retry") {
        model.manager?.retry(download: download)
      }
    case .removed:
      EmptyView()
    }
  }

  private func actionButton(
    _ symbol: String, _ color: Color, _ tip: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 15))
        .foregroundColor(color)
        .frame(width: 28, height: 28)
    }
    .buttonStyle(.plain)
    .help(tip)
    .accessibilityLabel(tip)
  }

  private var stateIcon: (name: String, color: Color) {
    switch download.status {
    case .active: return ("arrow.down.circle.fill", .blue)
    case .paused: return ("pause.circle.fill", .orange)
    case .waiting: return ("clock.circle.fill", .secondary)
    case .complete: return ("checkmark.circle.fill", .green)
    case .error, .removed: return ("xmark.circle.fill", .red)
    }
  }

  private var detailLine1: String {
    switch download.status {
    case .active, .paused:
      let pct = Int(download.progress * 100)
      var parts = [download.status == .paused ? "\(pct)% paused" : "\(pct)%"]
      if download.totalLength > 0 {
        parts.append("\(formatBytes(download.completedLength)) / \(formatBytes(download.totalLength))")
      }
      return parts.joined(separator: "  ·  ")
    case .waiting:
      return download.totalLength > 0 ? formatBytes(download.totalLength) : "Queued"
    case .complete:
      return download.totalLength > 0 ? formatBytes(download.totalLength) : "Complete"
    case .error:
      return download.errorMessage.flatMap { $0.isEmpty ? nil : $0 }
        ?? download.errorCode.map { "Error \($0)" }
        ?? "Failed"
    case .removed:
      return "Removed"
    }
  }

  private var detailLine2: String {
    guard download.status == .active else { return "" }
    var parts: [String] = []
    if download.downloadSpeed > 0 { parts.append("↓ \(formatBytes(download.downloadSpeed))/s") }
    if download.downloadSpeed > 0, download.totalLength > download.completedLength {
      let s = (download.totalLength - download.completedLength) / download.downloadSpeed
      let eta = s < 60 ? "\(s)s" : (s < 3600 ? "\(s / 60)m" : "\(s / 3600)h \((s % 3600) / 60)m")
      parts.append("ETA \(eta)")
    }
    return parts.joined(separator: "  ·  ")
  }
}
