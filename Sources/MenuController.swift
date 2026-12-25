import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - PopoverController

@MainActor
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
    model.onShowError = { [weak self] dl in self?.showError(for: dl) }
    model.onShowLog = { [weak self] in self?.showLog() }
    model.onResizePopover = { [weak self] in self?.syncPopoverSize() }
    model.onChooseAddDir = { [weak self] current, completion in
      self?.chooseDirectoryForAdd(initialPath: current, completion: completion)
    }

    let rootView = DownloadsPopoverView(model: model)
    popover.contentViewController = NSHostingController(rootView: rootView)
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
    popover.contentSize = model.popoverSize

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
    if let manager {
      model.daemonState = manager.daemonState
      model.speedLimit = manager.config?.resolvedSpeedLimit ?? "0"
    }
    syncPopoverSize()
  }

  func popoverWillShow(_ notification: Notification) {
    manager?.setPopoverOpen(true)
  }

  func popoverDidClose(_ notification: Notification) {
    model.hoveredTooltip = nil
    model.closeAddDownload()
    manager?.setPopoverOpen(false)
  }

  private func syncPopoverSize() {
    let newSize = model.popoverSize
    if popover.contentSize != newSize { popover.contentSize = newSize }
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
    popover.contentSize = model.popoverSize
    popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeFirstResponder(nil)
  }

  private func openSettings() {
    popover.close()
    guard let manager else { return }
    if settingsWC == nil { settingsWC = SettingsWindowController(manager: manager) }
    settingsWC?.show()
  }

  private func chooseDirectoryForAdd(initialPath: String, completion: @escaping (String) -> Void) {
    let previousBehavior = popover.behavior
    popover.behavior = .applicationDefined
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.prompt = "Choose Folder"
    panel.directoryURL = URL(fileURLWithPath: initialPath)
    NSApp.activate(ignoringOtherApps: true)
    let response = panel.runModal()
    popover.behavior = previousBehavior
    if response == .OK, let url = panel.url {
      completion(url.path)
    }
  }

  private func showError(for dl: Download) {
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = "Download Failed"
    a.informativeText = "Error \(dl.errorCode ?? "?"): \(dl.errorMessage ?? "No details.")"
    a.addButton(withTitle: "OK")
    a.addButton(withTitle: "Show Log")
    if a.runModal() == .alertSecondButtonReturn {
      showLog()
    }
  }

  private func showLog() {
    let logURL = DownloadManager.logFile
    if FileManager.default.fileExists(atPath: logURL.path) {
      NSWorkspace.shared.open(logURL)
      return
    }
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = "No Log File Yet"
    a.informativeText = "aria2c has not written a log at \(logURL.path) yet."
    a.addButton(withTitle: "OK")
    a.runModal()
  }
}

// MARK: - View Model & Helpers

private let kDefaultPopoverWidth: CGFloat = 420
private let kMinPopoverWidth: CGFloat = 360
private let kMaxPopoverWidth: CGFloat = 760
private let kMinPopoverHeight: CGFloat = 240
private let kMaxPopoverHeight: CGFloat = 760
private let kHeaderHeight: CGFloat = 28
private let kTopBarHeight: CGFloat = 62
private let kBottomBarHeight: CGFloat = 40
private let kMaxTableHeight: CGFloat = 430
private let kHealthBannerHeight: CGFloat = 76
private let kAddPanelBaseHeight: CGFloat = 112
private let kAddPanelOptionsExtraHeight: CGFloat = 54

private let kSavedWidthKey = "popoverCustomWidth"
private let kSavedHeightKey = "popoverCustomHeight"

private let kFilenameFont = NSFont.systemFont(ofSize: 13, weight: .medium)

private func isFilenameTruncated(_ text: String, availableWidth: CGFloat) -> Bool {
  guard availableWidth > 0 else { return false }
  let measured = (text as NSString).size(withAttributes: [.font: kFilenameFont]).width
  return measured > availableWidth - 2
}

private func estimatedRowHeight(for status: DownloadStatus) -> CGFloat {
  switch status {
  case .active: return 72
  case .paused: return 55
  case .waiting, .complete, .error, .removed: return 48
  }
}

private struct SpeedPreset: Identifiable {
  let label: String
  let shortLabel: String
  let value: String
  var id: String { value }
}

private let kSpeedPresets: [SpeedPreset] = [
  SpeedPreset(label: "Unlimited", shortLabel: "Unlimited", value: "0"),
  SpeedPreset(label: "500 KB/s", shortLabel: "500K", value: "500K"),
  SpeedPreset(label: "1 MB/s", shortLabel: "1M", value: "1M"),
  SpeedPreset(label: "2 MB/s", shortLabel: "2M", value: "2M"),
  SpeedPreset(label: "5 MB/s", shortLabel: "5M", value: "5M"),
  SpeedPreset(label: "10 MB/s", shortLabel: "10M", value: "10M"),
]

private func extractDownloadURLs(from text: String) -> [String] {
  let allowedSchemes: Set<String> = ["http", "https", "ftp", "sftp", "magnet"]
  return text
    .components(separatedBy: .whitespacesAndNewlines)
    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    .filter { token in
      guard !token.isEmpty,
        let url = URL(string: token),
        let scheme = url.scheme?.lowercased(),
        allowedSchemes.contains(scheme)
      else { return false }
      return scheme == "magnet" || (url.host?.isEmpty == false)
    }
}

private struct DownloadSection: Identifiable {
  let title: String
  let status: DownloadStatus
  let downloads: [Download]
  var id: String { title }
}

@MainActor
final class DownloadsViewModel: ObservableObject {
  @Published var downloads: [Download] = []
  @Published var daemonState: DaemonState = .starting
  @Published var speedLimit: String = "0"
  @Published var customWidth: CGFloat?
  @Published var customHeight: CGFloat?
  @Published var hoveredTooltip: (text: String, frame: CGRect)?

  @Published var isAddingDownload = false
  @Published var addURLText = ""
  @Published var addCustomDir = ""
  @Published var addCustomOut = ""
  @Published var showAddOptions = false
  @Published var prefilledFromClipboard = false
  @Published var addError: String?

  weak var manager: DownloadManager?

  var onClosePopover: (() -> Void)?
  var onOpenSettings: (() -> Void)?
  var onShowError: ((Download) -> Void)?
  var onShowLog: (() -> Void)?
  var onResizePopover: (() -> Void)?
  var onChooseAddDir: ((String, @escaping (String) -> Void) -> Void)?

  init(manager: DownloadManager) {
    self.manager = manager
    self.downloads = manager.downloads
    self.daemonState = manager.daemonState
    self.speedLimit = manager.config?.resolvedSpeedLimit ?? "0"
    let defaults = UserDefaults.standard
    let w = defaults.double(forKey: kSavedWidthKey)
    if w >= Double(kMinPopoverWidth) {
      self.customWidth = min(CGFloat(w), kMaxPopoverWidth)
    }
    let h = defaults.double(forKey: kSavedHeightKey)
    if h >= Double(kMinPopoverHeight) {
      self.customHeight = min(CGFloat(h), kMaxPopoverHeight)
    }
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

  var hasActiveDownloads: Bool { downloads.contains { $0.status == .active } }
  var hasPausedDownloads: Bool { downloads.contains { $0.status == .paused } }
  var isSpeedLimited: Bool { speedLimit != "0" && !speedLimit.isEmpty }

  var defaultDownloadDir: String {
    manager?.config?.resolvedDownloadDir ?? TrickleBarConfig.defaultDownloadDir
  }

  var showsHealthBanner: Bool {
    switch daemonState {
    case .missingBinary, .error: return true
    case .starting, .running: return false
    }
  }

  var summaryText: String {
    let active = downloads.filter { $0.status == .active }
    let limit = kSpeedPresets.first { $0.value == speedLimit }?.label ?? "\(speedLimit)/s"
    let limitSuffix = isSpeedLimited ? " · Limit \(limit)" : ""
    guard !active.isEmpty else {
      return isSpeedLimited ? "Limit \(limit)" : "No active downloads"
    }
    let speed = active.reduce(Int64(0)) { $0 + $1.downloadSpeed }
    return "\(active.count) active · \(formatBytes(speed))/s\(limitSuffix)"
  }

  var popoverWidth: CGFloat {
    customWidth ?? kDefaultPopoverWidth
  }

  var popoverHeight: CGFloat {
    let bannerH = showsHealthBanner ? kHealthBannerHeight : 0
    let addH =
      isAddingDownload
      ? kAddPanelBaseHeight + (showAddOptions ? kAddPanelOptionsExtraHeight : 0) : 0
    if let customHeight {
      return max(customHeight, kTopBarHeight + bannerH + addH + 80 + kBottomBarHeight)
    }
    let secs = sections
    let listH: CGFloat
    if secs.isEmpty {
      listH = isAddingDownload ? 92 : 168
    } else {
      let contentH = secs.reduce(CGFloat(10)) { sum, sec in
        sum + kHeaderHeight + CGFloat(sec.downloads.count) * estimatedRowHeight(for: sec.status)
      }
      let maxList = max(140, kMaxTableHeight - addH * 0.5)
      listH = min(max(contentH, 40), maxList)
    }
    return kTopBarHeight + bannerH + addH + listH + kBottomBarHeight
  }

  var popoverSize: NSSize {
    NSSize(width: popoverWidth, height: popoverHeight)
  }

  func setCustomSize(width: CGFloat, height: CGFloat, persist: Bool = false) {
    let clampedW = min(max(round(width), kMinPopoverWidth), kMaxPopoverWidth)
    let clampedH = min(max(round(height), kMinPopoverHeight), kMaxPopoverHeight)
    customWidth = clampedW
    customHeight = clampedH
    if persist {
      UserDefaults.standard.set(Double(clampedW), forKey: kSavedWidthKey)
      UserDefaults.standard.set(Double(clampedH), forKey: kSavedHeightKey)
    }
    onResizePopover?()
  }

  func resetCustomSize() {
    customWidth = nil
    customHeight = nil
    UserDefaults.standard.removeObject(forKey: kSavedWidthKey)
    UserDefaults.standard.removeObject(forKey: kSavedHeightKey)
    onResizePopover?()
  }

  // MARK: - Inline Add Download

  func toggleAddDownload() {
    if isAddingDownload {
      closeAddDownload()
    } else {
      openAddDownload()
    }
  }

  func openAddDownload() {
    addError = nil
    addCustomDir = ""
    addCustomOut = ""
    showAddOptions = false
    prefilledFromClipboard = false
    if addURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let clip = NSPasteboard.general.string(forType: .string)
    {
      let urls = extractDownloadURLs(from: clip)
      if !urls.isEmpty {
        addURLText = urls.joined(separator: "\n")
        prefilledFromClipboard = true
      }
    }
    isAddingDownload = true
    onResizePopover?()
  }

  func closeAddDownload() {
    guard isAddingDownload else { return }
    isAddingDownload = false
    addURLText = ""
    addCustomDir = ""
    addCustomOut = ""
    showAddOptions = false
    prefilledFromClipboard = false
    addError = nil
    onResizePopover?()
  }

  func toggleAddOptions() {
    showAddOptions.toggle()
    onResizePopover?()
  }

  func pasteClipboardURLs() {
    guard let clip = NSPasteboard.general.string(forType: .string) else { return }
    let urls = extractDownloadURLs(from: clip)
    if !urls.isEmpty {
      addURLText = urls.joined(separator: "\n")
      prefilledFromClipboard = true
      addError = nil
    }
  }

  var parsedAddURLs: [String] {
    addURLText
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  func submitAddDownload() {
    let urls = parsedAddURLs
    guard !urls.isEmpty else {
      addError = "Enter at least one URL."
      return
    }
    var options: [String: Any] = [:]
    let dir = addCustomDir.trimmingCharacters(in: .whitespaces)
    if !dir.isEmpty { options["dir"] = dir }
    let out = addCustomOut.trimmingCharacters(in: .whitespaces)
    if urls.count == 1 && !out.isEmpty { options["out"] = out }
    addURLs(urls, options: options, closeOnSuccess: true)
  }

  func addURLs(_ urls: [String], options: [String: Any] = [:], closeOnSuccess: Bool = false) {
    guard !urls.isEmpty else { return }
    addError = nil
    let group = DispatchGroup()
    var firstError: Error?

    for url in urls {
      group.enter()
      manager?.addDownload(urls: [url], options: options) { _, err in
        if let err, firstError == nil { firstError = err }
        group.leave()
      }
    }

    group.notify(queue: .main) { [weak self] in
      guard let self else { return }
      if let err = firstError {
        self.addError = err.localizedDescription
        if !self.isAddingDownload {
          self.isAddingDownload = true
          self.onResizePopover?()
        }
      } else if closeOnSuccess {
        self.closeAddDownload()
      }
    }
  }

  // MARK: - Actions

  func setSpeedLimit(_ limit: String) {
    speedLimit = limit
    manager?.setSpeedLimit(limit)
  }

  func clearFailed() {
    for dl in downloads where dl.status == .error {
      manager?.removeResult(gid: dl.gid)
    }
  }

  func openDownloadsFolder() {
    NSWorkspace.shared.open(URL(fileURLWithPath: defaultDownloadDir))
  }

  func openFile(_ dl: Download) {
    guard let path = dl.primaryFilePath, FileManager.default.fileExists(atPath: path) else {
      revealInFinder(dl)
      return
    }
    NSWorkspace.shared.open(URL(fileURLWithPath: path))
  }

  func revealInFinder(_ dl: Download) {
    guard let path = dl.primaryFilePath else { return }
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
  }

  func copyToPasteboard(_ text: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(text, forType: .string)
  }
}

// MARK: - SwiftUI Popover Views

// A regular toolbar button gives the menu the same keyboard focus bounds as its neighbors.
private struct SpeedLimitButton: View {
  @ObservedObject var model: DownloadsViewModel
  @State private var anchor = MenuAnchor()

  var body: some View {
    Button {
      anchor.show(model)
    } label: {
      Image(systemName: "speedometer")
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(model.isSpeedLimited ? .orange : nil)
    }
    .buttonStyle(IconButtonStyle())
    .background(AnchorView(anchor: anchor).allowsHitTesting(false))
    .help(model.isSpeedLimited ? "Speed Limit: \(model.speedLimit)/s" : "Speed Limit: Unlimited")
    .accessibilityLabel("Speed Limit")
    .accessibilityValue(kSpeedPresets.first { $0.value == model.speedLimit }?.label ?? model.speedLimit)
  }

  private struct AnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> MenuAnchor { anchor }
    func updateNSView(_ view: MenuAnchor, context: Context) {}
  }

  private final class MenuAnchor: NSView {
    weak var model: DownloadsViewModel?

    func show(_ model: DownloadsViewModel) {
      self.model = model
      let menu = NSMenu(title: "Speed Limit")
      for preset in kSpeedPresets {
        let item = menu.addItem(withTitle: preset.label, action: #selector(selectLimit(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = preset.value
        item.state = model.speedLimit == preset.value ? .on : .off
      }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
    }

    @objc private func selectLimit(_ item: NSMenuItem) {
      if let value = item.representedObject as? String { model?.setSpeedLimit(value) }
    }
  }
}

struct DownloadsPopoverView: View {
  @ObservedObject var model: DownloadsViewModel
  @State private var isDropTargeted = false

  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        topBar
        Divider()

        if model.showsHealthBanner {
          DaemonHealthBanner(model: model)
          Divider()
        }

        if model.isAddingDownload {
          AddDownloadPanel(model: model)
          Divider()
        }

        downloadList
          .background(Color.primary.opacity(0.025))

        Divider()
        bottomBar
      }
      .frame(width: model.popoverWidth, height: model.popoverHeight)
      .background(Color(nsColor: .windowBackgroundColor))

      if let tooltip = model.hoveredTooltip {
        InstantTooltipView(
          text: tooltip.text,
          anchor: tooltip.frame,
          containerSize: model.popoverSize
        )
        .allowsHitTesting(false)
      }

      if isDropTargeted {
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
    }
    .coordinateSpace(name: "popover")
    .onDrop(of: [.url, .plainText], isTargeted: $isDropTargeted, perform: handleDrop(providers:))
  }

  private var topBar: some View {
    HStack(spacing: 4) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Downloads")
          .font(.system(size: 17, weight: .semibold))
        Text(model.summaryText)
          .font(.system(size: 11))
          .monospacedDigit()
          .foregroundColor(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 4)

      if model.hasActiveDownloads {
        Button {
          model.manager?.pauseAll()
        } label: {
          Image(systemName: "pause.fill")
        }
        .buttonStyle(IconButtonStyle())
        .help("Pause All")
        .accessibilityLabel("Pause All")
      }

      if model.hasPausedDownloads {
        Button {
          model.manager?.resumeAll()
        } label: {
          Image(systemName: "play.fill")
        }
        .buttonStyle(IconButtonStyle())
        .help("Resume All")
        .accessibilityLabel("Resume All")
      }

      SpeedLimitButton(model: model)

      Button {
        model.onOpenSettings?()
      } label: {
        Image(systemName: "gearshape")
          .font(.system(size: 14, weight: .medium))
      }
      .buttonStyle(IconButtonStyle())
      .help("Settings")
      .accessibilityLabel("Settings")

      Button {
        model.toggleAddDownload()
      } label: {
        Image(systemName: model.isAddingDownload ? "xmark" : "plus")
          .font(.system(size: 13, weight: .bold))
      }
      .buttonStyle(IconButtonStyle(prominent: !model.isAddingDownload))
      .padding(.leading, 4)
      .help(model.isAddingDownload ? "Close Add Download" : "Add Download")
      .accessibilityLabel(model.isAddingDownload ? "Close Add Download" : "Add Download")
    }
    .padding(.horizontal, 14)
    .frame(height: kTopBarHeight)
  }

  @ViewBuilder
  private var downloadList: some View {
    let sections = model.sections
    if sections.isEmpty {
      VStack(spacing: 8) {
        Image(systemName: "tray.and.arrow.down")
          .font(.system(size: model.isAddingDownload ? 22 : 30, weight: .medium))
          .foregroundColor(.accentColor)
          .padding(10)
          .background(Color.accentColor.opacity(0.1), in: Circle())
        Text("No downloads yet")
          .font(.system(size: 13, weight: .medium))
        if !model.isAddingDownload {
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
                Button("Clear") { model.manager?.clearCompleted() }
                  .buttonStyle(.plain)
                  .accessibilityLabel("Clear completed downloads")
              } else if section.status == .error {
                Button("Clear") { model.clearFailed() }
                  .buttonStyle(.plain)
                  .accessibilityLabel("Clear failed downloads")
              }
            }
            .padding(.horizontal, 14)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(.secondary)
            .padding(.top, 5)
            .frame(height: kHeaderHeight - 3)

            ForEach(Array(section.downloads.enumerated()), id: \.element.gid) { index, dl in
              DownloadRow(
                download: dl,
                model: model,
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

  private var bottomBar: some View {
    HStack(spacing: 8) {
      Button {
        model.openDownloadsFolder()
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

      ResizeGrip(model: model)
    }
    .padding(.leading, 14)
    .padding(.trailing, 6)
    .frame(height: kBottomBarHeight)
  }

  private func handleDrop(providers: [NSItemProvider]) -> Bool {
    var handled = false
    let group = DispatchGroup()
    var collected: [String] = []
    let lock = NSLock()

    for provider in providers {
      if provider.canLoadObject(ofClass: URL.self) {
        handled = true
        group.enter()
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
          if let str = url?.absoluteString {
            let valid = extractDownloadURLs(from: str)
            lock.lock()
            collected.append(contentsOf: valid)
            lock.unlock()
          }
          group.leave()
        }
      } else if provider.canLoadObject(ofClass: String.self) {
        handled = true
        group.enter()
        _ = provider.loadObject(ofClass: String.self) { text, _ in
          if let text {
            let valid = extractDownloadURLs(from: text)
            lock.lock()
            collected.append(contentsOf: valid)
            lock.unlock()
          }
          group.leave()
        }
      }
    }

    if handled {
      group.notify(queue: .main) {
        var seen = Set<String>()
        let unique = collected.filter { seen.insert($0).inserted }
        if !unique.isEmpty {
          model.addURLs(unique)
        }
      }
    }
    return handled
  }
}

// MARK: - Daemon Health Banner

private struct DaemonHealthBanner: View {
  @ObservedObject var model: DownloadsViewModel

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
          if case .error = model.daemonState {
            Button("Retry") { model.manager?.retryDaemon() }
              .controlSize(.small)
            Button("Show Log") { model.onShowLog?() }
              .controlSize(.small)
          }
          Button("Open Settings") { model.onOpenSettings?() }
            .controlSize(.small)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(height: kHealthBannerHeight)
    .background(Color.orange.opacity(0.1))
  }

  private var bannerMessage: String {
    switch model.daemonState {
    case .missingBinary:
      return "aria2c was not found. Install it or choose its path in Settings."
    case .error(let msg):
      return msg
    case .starting, .running:
      return ""
    }
  }
}

// MARK: - Inline Add Download Panel

private struct AddDownloadPanel: View {
  @ObservedObject var model: DownloadsViewModel
  @FocusState private var isURLFieldFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topLeading) {
        TextEditor(text: $model.addURLText)
          .font(.system(size: 12, design: .monospaced))
          .scrollContentBackground(.hidden)
          .focused($isURLFieldFocused)
          .padding(4)
          .frame(height: 62)
          .insetSurface()
          .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(isURLFieldFocused ? 0.6 : 0), lineWidth: 1.5)
            .allowsHitTesting(false))

        if model.addURLText.isEmpty {
          Text("Enter URLs, one per line…")
            .font(.system(size: 12))
            .foregroundColor(.secondary.opacity(0.7))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .allowsHitTesting(false)
        }
      }

      if model.showAddOptions {
        VStack(spacing: 6) {
          HStack(spacing: 6) {
            Text("Folder")
              .font(.system(size: 11))
              .foregroundColor(.secondary)
              .frame(width: 46, alignment: .leading)
            Text(model.addCustomDir.isEmpty ? model.defaultDownloadDir : model.addCustomDir)
              .font(.system(size: 11))
              .foregroundColor(model.addCustomDir.isEmpty ? .secondary : .primary)
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer()
            Button("Choose…") {
              let start = model.addCustomDir.isEmpty ? model.defaultDownloadDir : model.addCustomDir
              model.onChooseAddDir?(start) { chosen in
                model.addCustomDir = chosen
              }
            }
            .controlSize(.small)
          }

          HStack(spacing: 6) {
            Text("Name")
              .font(.system(size: 11))
              .foregroundColor(.secondary)
              .frame(width: 46, alignment: .leading)
            TextField(
              model.parsedAddURLs.count > 1 ? "Single URL only" : "Optional filename",
              text: $model.addCustomOut
            )
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .disabled(model.parsedAddURLs.count > 1)
          }
        }
      }

      if let err = model.addError {
        Text(err)
          .font(.system(size: 11))
          .foregroundColor(.red)
          .lineLimit(2)
      }

      HStack(spacing: 8) {
        Button {
          model.toggleAddOptions()
        } label: {
          Label("Options", systemImage: model.showAddOptions ? "chevron.up" : "chevron.down")
            .font(.system(size: 11))
            .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)

        if model.prefilledFromClipboard {
          Text("From clipboard")
            .font(.system(size: 10))
            .foregroundColor(.secondary)
        } else {
          Button("Paste URL") { model.pasteClipboardURLs() }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundColor(.accentColor)
        }

        Spacer()

        Button("Cancel") { model.closeAddDownload() }
          .controlSize(.small)
          .keyboardShortcut(.cancelAction)

        Button("Download") { model.submitAddDownload() }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(model.parsedAddURLs.isEmpty)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .onAppear { isURLFieldFocused = true }
  }
}

// MARK: - Download Row

private enum ProgressCenter: AlignmentID {
  static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
    dimensions[VerticalAlignment.center]
  }
}

private extension VerticalAlignment {
  static let progressCenter = VerticalAlignment(ProgressCenter.self)
}

private struct DownloadRow: View {
  private let lineSpacing: CGFloat = 3
  private let progressHeight: CGFloat = 4
  let download: Download
  let model: DownloadsViewModel
  let queueIndex: Int?
  let queueCount: Int
  @State private var isHovered = false

  private var fileExistsOnDisk: Bool {
    guard let path = download.primaryFilePath else { return false }
    return FileManager.default.fileExists(atPath: path)
  }

  var body: some View {
    HStack(alignment: .progressCenter, spacing: 8) {
      Image(systemName: stateIcon.name)
        .foregroundStyle(stateIcon.color)
        .font(.system(size: 13, weight: .bold))
        .frame(width: 28, height: 28)
        .background(stateIcon.color.opacity(0.12), in: Circle())

      VStack(alignment: .leading, spacing: lineSpacing) {
        Text(download.displayName)
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
          .truncationMode(.middle)
          // Keep the same anchor even when the progress bar is absent.
          .alignmentGuide(.progressCenter) { $0.height + lineSpacing + progressHeight / 2 }
          .background(
            GeometryReader { geo in
              Color.clear
                .onHover { hovering in
                  let frame = geo.frame(in: .named("popover"))
                  if hovering && isFilenameTruncated(download.displayName, availableWidth: frame.width) {
                    model.hoveredTooltip = (text: download.displayName, frame: frame)
                  } else if !hovering && model.hoveredTooltip?.text == download.displayName {
                    model.hoveredTooltip = nil
                  }
                }
            }
          )

        if (download.status == .active || download.status == .paused) && download.totalLength > 0 {
          GeometryReader { geo in
            ZStack(alignment: .leading) {
              Capsule().fill(Color.primary.opacity(0.09))
              Capsule()
                .fill(stateIcon.color)
                .frame(width: max(4, geo.size.width * min(download.progress, 1)))
            }
          }
          .frame(height: progressHeight)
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

      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 1) {
        rowActions
      }
      .fixedSize()
    }
    .padding(.leading, 9)
    .padding(.trailing, 6)
    .padding(.vertical, 6)
    .insetSurface(hovered: isHovered)
    .padding(.horizontal, 10)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(count: 2) {
      if download.status == .complete {
        model.openFile(download)
      }
    }
    .contextMenu { rowContextMenu }
  }

  @ViewBuilder
  private var rowContextMenu: some View {
    if download.status == .waiting, let idx = queueIndex, queueCount > 1 {
      Button {
        model.manager?.moveInQueue(gid: download.gid, move: .top)
      } label: {
        Label("Move to Top", systemImage: "arrow.up.to.line")
      }
      .disabled(idx == 0)

      Button {
        model.manager?.moveInQueue(gid: download.gid, move: .up)
      } label: {
        Label("Move Up", systemImage: "arrow.up")
      }
      .disabled(idx == 0)

      Button {
        model.manager?.moveInQueue(gid: download.gid, move: .down)
      } label: {
        Label("Move Down", systemImage: "arrow.down")
      }
      .disabled(idx >= queueCount - 1)

      Button {
        model.manager?.moveInQueue(gid: download.gid, move: .bottom)
      } label: {
        Label("Move to Bottom", systemImage: "arrow.down.to.line")
      }
      .disabled(idx >= queueCount - 1)

      Divider()
    }

    switch download.status {
    case .active:
      Button {
        model.manager?.pause(gid: download.gid)
      } label: {
        Label("Pause", systemImage: "pause.circle")
      }
      Button(role: .destructive) {
        model.manager?.cancel(gid: download.gid)
      } label: {
        Label("Cancel Download", systemImage: "xmark.circle")
      }
    case .paused:
      Button {
        model.manager?.resume(gid: download.gid)
      } label: {
        Label("Resume", systemImage: "play.circle")
      }
      Button(role: .destructive) {
        model.manager?.cancel(gid: download.gid)
      } label: {
        Label("Cancel Download", systemImage: "xmark.circle")
      }
    case .waiting:
      Button(role: .destructive) {
        model.manager?.cancel(gid: download.gid)
      } label: {
        Label("Cancel Download", systemImage: "xmark.circle")
      }
    case .complete:
      if fileExistsOnDisk {
        Button {
          model.openFile(download)
        } label: {
          Label("Open", systemImage: "arrow.up.forward.app")
        }
        Button {
          model.revealInFinder(download)
        } label: {
          Label("Reveal in Finder", systemImage: "folder")
        }
      }
      Button {
        model.manager?.removeResult(gid: download.gid)
      } label: {
        Label("Remove from List", systemImage: "xmark.circle")
      }
    case .error:
      Button {
        model.manager?.retry(download: download)
      } label: {
        Label("Retry Download", systemImage: "arrow.clockwise")
      }
      Button {
        model.onShowError?(download)
      } label: {
        Label("Show Error", systemImage: "exclamationmark.circle")
      }
      Button {
        model.onShowLog?()
      } label: {
        Label("Show Log", systemImage: "doc.text")
      }
      Button {
        model.manager?.removeResult(gid: download.gid)
      } label: {
        Label("Remove from List", systemImage: "xmark.circle")
      }
    case .removed:
      EmptyView()
    }

    if download.primaryURI != nil || download.primaryFilePath != nil {
      Divider()
      if let uri = download.primaryURI {
        Button {
          model.copyToPasteboard(uri)
        } label: {
          Label("Copy URL", systemImage: "link")
        }
      }
      if let path = download.primaryFilePath {
        Button {
          model.copyToPasteboard(path)
        } label: {
          Label("Copy File Path", systemImage: "doc.on.doc")
        }
        if download.status != .complete && fileExistsOnDisk {
          Button {
            model.revealInFinder(download)
          } label: {
            Label("Reveal in Finder", systemImage: "folder")
          }
        }
      }
    }

    if fileExistsOnDisk && (download.status == .complete || download.status == .error || download.status == .paused) {
      Divider()
      Button(role: .destructive) {
        model.manager?.moveToTrash(download: download)
      } label: {
        Label("Move to Trash", systemImage: "trash")
      }
    }
  }

  @ViewBuilder
  private var rowActions: some View {
    switch download.status {
    case .active:
      actionButton("pause.fill", .accentColor, "Pause") { model.manager?.pause(gid: download.gid) }
      actionButton("xmark", .red, "Cancel") { model.manager?.cancel(gid: download.gid) }
    case .paused:
      actionButton("play.fill", .accentColor, "Resume") { model.manager?.resume(gid: download.gid) }
      actionButton("xmark", .red, "Cancel") { model.manager?.cancel(gid: download.gid) }
    case .waiting:
      actionButton("xmark", .red, "Remove") { model.manager?.cancel(gid: download.gid) }
    case .complete:
      actionButton("folder", .accentColor, "Reveal in Finder") { model.revealInFinder(download) }
      actionButton("xmark", .red, "Remove from list") {
        model.manager?.removeResult(gid: download.gid)
      }
    case .error:
      actionButton("info.circle", .accentColor, "Show Error") {
        model.onShowError?(download)
      }
      actionButton("arrow.clockwise", .accentColor, "Retry") {
        model.manager?.retry(download: download)
      }
      actionButton("xmark", .red, "Remove") {
        model.manager?.removeResult(gid: download.gid)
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
    }
    .buttonStyle(IconButtonStyle(highlight: color))
    .help(tip)
    .accessibilityLabel(tip)
  }

  private var stateIcon: (name: String, color: Color) {
    switch download.status {
    case .active: return ("arrow.down", .accentColor)
    case .paused: return ("pause.fill", .orange)
    case .waiting: return ("clock", .secondary)
    case .complete: return ("checkmark", .green)
    case .error, .removed: return ("exclamationmark", .red)
    }
  }

  private var detailLine1: String {
    switch download.status {
    case .active, .paused:
      let pct = Int(download.progress * 100)
      var parts = ["\(pct)%"]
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

// MARK: - Resize Grip & Instant Tooltip

private struct ResizeGrip: View {
  let model: DownloadsViewModel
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
    .onTapGesture(count: 2) {
      model.resetCustomSize()
    }
    .gesture(
      DragGesture(minimumDistance: 1)
        .onChanged { _ in
          let mouse = NSEvent.mouseLocation
          if dragStartMouse == nil {
            dragStartMouse = mouse
            dragStartSize = model.popoverSize
          }
          guard let startMouse = dragStartMouse, let startSize = dragStartSize else { return }
          let newW = startSize.width + (mouse.x - startMouse.x)
          let newH = startSize.height + (startMouse.y - mouse.y)
          model.setCustomSize(width: newW, height: newH, persist: false)
        }
        .onEnded { _ in
          if let startMouse = dragStartMouse, let startSize = dragStartSize {
            let mouse = NSEvent.mouseLocation
            let newW = startSize.width + (mouse.x - startMouse.x)
            let newH = startSize.height + (startMouse.y - mouse.y)
            model.setCustomSize(width: newW, height: newH, persist: true)
          }
          dragStartMouse = nil
          dragStartSize = nil
        }
    )
  }
}

private struct InstantTooltipView: View {
  let text: String
  let anchor: CGRect
  let containerSize: NSSize
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let showBelow = anchor.minY < 115
    let yPos =
      showBelow
      ? min(anchor.maxY + 26, containerSize.height - 28)
      : max(anchor.minY - 26, 28)

    Text(text)
      .font(.system(size: 11, weight: .medium))
      .foregroundColor(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .multilineTextAlignment(.leading)
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .frame(maxWidth: max(200, containerSize.width - 28), alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(
            colorScheme == .dark
              ? Color(nsColor: NSColor(white: 0.22, alpha: 0.98))
              : Color(nsColor: NSColor(white: 0.99, alpha: 0.98))
          )
          .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.18), radius: 6, y: 2)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
      )
      .position(x: containerSize.width / 2, y: yPos)
  }
}
