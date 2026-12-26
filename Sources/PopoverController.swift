import AppKit
import Combine
import SwiftUI

// MARK: - Shared Types & Constants

struct SpeedPreset: Identifiable {
  let label: String
  let shortLabel: String
  let value: String
  var id: String { value }
}

let speedPresets: [SpeedPreset] = [
  SpeedPreset(label: "Unlimited", shortLabel: "Unlimited", value: "0"),
  SpeedPreset(label: "500 KB/s", shortLabel: "500K", value: "500K"),
  SpeedPreset(label: "1 MB/s", shortLabel: "1M", value: "1M"),
  SpeedPreset(label: "2 MB/s", shortLabel: "2M", value: "2M"),
  SpeedPreset(label: "5 MB/s", shortLabel: "5M", value: "5M"),
  SpeedPreset(label: "10 MB/s", shortLabel: "10M", value: "10M"),
]

struct DownloadSection: Identifiable {
  let title: String
  let status: DownloadStatus
  let downloads: [Download]
  var id: String { title }

  static func group(_ downloads: [Download]) -> [DownloadSection] {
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
}

struct PopoverActions {
  var openSettings: () -> Void = {}
  var showError: (Download) -> Void = { _ in }
  var showLog: () -> Void = {}
  var chooseFolder: (String, @escaping (String) -> Void) -> Void = { _, _ in }
}

enum DesktopActions {
  static func openFolder(_ path: String) {
    NSWorkspace.shared.open(URL(fileURLWithPath: path))
  }

  static func openFile(_ dl: Download) {
    guard let path = dl.primaryFilePath, FileManager.default.fileExists(atPath: path) else {
      revealInFinder(dl)
      return
    }
    NSWorkspace.shared.open(URL(fileURLWithPath: path))
  }

  static func revealInFinder(_ dl: Download) {
    guard let path = dl.primaryFilePath else { return }
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
  }

  static func copy(_ text: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(text, forType: .string)
  }
}

// MARK: - Popover UI State & Sizing

enum PopoverMetrics {
  static let defaultWidth: CGFloat = 420
  static let minWidth: CGFloat = 360
  static let maxWidth: CGFloat = 760
  static let minHeight: CGFloat = 240
  static let maxHeight: CGFloat = 760
  static let headerHeight: CGFloat = 28
  static let topBarHeight: CGFloat = 62
  static let bottomBarHeight: CGFloat = 40
  static let maxTableHeight: CGFloat = 430
  static let healthBannerHeight: CGFloat = 76
  static let addPanelBaseHeight: CGFloat = 112
  static let addPanelOptionsExtraHeight: CGFloat = 54

  static func estimatedRowHeight(for status: DownloadStatus) -> CGFloat {
    switch status {
    case .active: return 72
    case .paused: return 55
    case .waiting, .complete, .error, .removed: return 48
    }
  }
}

@MainActor
final class PopoverState: ObservableObject {
  @Published var isAddingDownload = false
  @Published var addPanelSession = 0
  @Published var showAddOptions = false
  @Published var addError: String?
  @Published var customWidth: CGFloat?
  @Published var customHeight: CGFloat?
  @Published var hoveredTooltip: (text: String, frame: CGRect)?

  private static let savedWidthKey = "popoverCustomWidth"
  private static let savedHeightKey = "popoverCustomHeight"

  init() {
    let defaults = UserDefaults.standard
    let w = defaults.double(forKey: Self.savedWidthKey)
    if w >= Double(PopoverMetrics.minWidth) {
      customWidth = min(CGFloat(w), PopoverMetrics.maxWidth)
    }
    let h = defaults.double(forKey: Self.savedHeightKey)
    if h >= Double(PopoverMetrics.minHeight) {
      customHeight = min(CGFloat(h), PopoverMetrics.maxHeight)
    }
  }

  var width: CGFloat { customWidth ?? PopoverMetrics.defaultWidth }

  func height(for manager: DownloadManager) -> CGFloat {
    let showsBanner: Bool = {
      switch manager.daemonState {
      case .missingBinary, .error: return true
      case .starting, .running: return false
      }
    }()
    let bannerH = showsBanner ? PopoverMetrics.healthBannerHeight : 0
    let addH =
      isAddingDownload
      ? PopoverMetrics.addPanelBaseHeight
        + (showAddOptions ? PopoverMetrics.addPanelOptionsExtraHeight : 0)
      : 0

    if let customHeight {
      return max(
        customHeight,
        PopoverMetrics.topBarHeight + bannerH + addH + 80 + PopoverMetrics.bottomBarHeight)
    }

    let sections = DownloadSection.group(manager.downloads)
    let listH: CGFloat
    if sections.isEmpty {
      listH = isAddingDownload ? 92 : 168
    } else {
      let contentH = sections.reduce(CGFloat(10)) { sum, sec in
        sum + PopoverMetrics.headerHeight
          + CGFloat(sec.downloads.count) * PopoverMetrics.estimatedRowHeight(for: sec.status)
      }
      let maxList = max(140, PopoverMetrics.maxTableHeight - addH * 0.5)
      listH = min(max(contentH, 40), maxList)
    }
    return PopoverMetrics.topBarHeight + bannerH + addH + listH + PopoverMetrics.bottomBarHeight
  }

  func size(for manager: DownloadManager) -> NSSize {
    NSSize(width: width, height: height(for: manager))
  }

  func setCustomSize(width: CGFloat, height: CGFloat, persist: Bool = false) {
    let clampedW = min(max(round(width), PopoverMetrics.minWidth), PopoverMetrics.maxWidth)
    let clampedH = min(max(round(height), PopoverMetrics.minHeight), PopoverMetrics.maxHeight)
    customWidth = clampedW
    customHeight = clampedH
    hoveredTooltip = nil
    if persist {
      UserDefaults.standard.set(Double(clampedW), forKey: Self.savedWidthKey)
      UserDefaults.standard.set(Double(clampedH), forKey: Self.savedHeightKey)
    }
  }

  func resetCustomSize() {
    customWidth = nil
    customHeight = nil
    hoveredTooltip = nil
    UserDefaults.standard.removeObject(forKey: Self.savedWidthKey)
    UserDefaults.standard.removeObject(forKey: Self.savedHeightKey)
  }

  func pruneTooltip(for downloads: [Download]) {
    guard let tooltip = hoveredTooltip else { return }
    if !downloads.contains(where: { $0.displayName == tooltip.text }) {
      hoveredTooltip = nil
    }
  }

  func toggleAddDownload() {
    if isAddingDownload {
      closeAddDownload()
    } else {
      addPanelSession += 1
      addError = nil
      showAddOptions = false
      isAddingDownload = true
    }
  }

  func closeAddDownload() {
    guard isAddingDownload else { return }
    addPanelSession += 1
    isAddingDownload = false
    showAddOptions = false
    addError = nil
  }
}

// MARK: - PopoverController

@MainActor
final class PopoverController: NSObject, NSPopoverDelegate {
  private let popover = NSPopover()
  private let state = PopoverState()
  private let manager: DownloadManager
  private weak var statusItem: NSStatusItem?
  private var settingsWC: SettingsWindowController?
  private var lastButtonKey: String?
  private var feedbackTask: Task<Void, Never>?
  private var feedbackIcon: NSImage?
  private var cancellables = Set<AnyCancellable>()

  private let idleIcon: NSImage? = {
    let img = NSImage(
      systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: "TrickleBar")
    img?.isTemplate = true
    return img
  }()

  init(manager: DownloadManager, statusItem: NSStatusItem) {
    self.manager = manager
    self.statusItem = statusItem
    super.init()

    let actions = PopoverActions(
      openSettings: { [weak self] in self?.openSettings() },
      showError: { [weak self] dl in self?.showError(for: dl) },
      showLog: { [weak self] in self?.showLog() },
      chooseFolder: { [weak self] current, completion in
        self?.chooseDirectoryForAdd(initialPath: current, completion: completion)
      }
    )

    let rootView = DownloadsPopoverView(manager: manager, state: state, actions: actions)
    popover.contentViewController = NSHostingController(rootView: rootView)
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
    popover.contentSize = state.size(for: manager)

    if let btn = statusItem.button {
      btn.action = #selector(togglePopover(_:))
      btn.target = self
      btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    bindState()
    updateButton(for: manager.downloads)
  }

  private func bindState() {
    DistributedNotificationCenter.default().publisher(for: .externalDownloadAdded)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.showDownloadAdded() }
      .store(in: &cancellables)

    manager.$downloads
      .sink { [weak self] downloads in
        guard let self else { return }
        self.state.pruneTooltip(for: downloads)
        self.updateButton(for: downloads)
        DispatchQueue.main.async { self.syncPopoverSize() }
      }
      .store(in: &cancellables)

    Publishers.MergeMany([
      manager.$daemonState.map { _ in () }.eraseToAnyPublisher(),
      state.$isAddingDownload.map { _ in () }.eraseToAnyPublisher(),
      state.$showAddOptions.map { _ in () }.eraseToAnyPublisher(),
      state.$customWidth.map { _ in () }.eraseToAnyPublisher(),
      state.$customHeight.map { _ in () }.eraseToAnyPublisher(),
    ])
    .sink { [weak self] in
      // Defer one tick so @Published values have finished updating before measuring size.
      DispatchQueue.main.async { self?.syncPopoverSize() }
    }
    .store(in: &cancellables)
  }

  func popoverWillShow(_ notification: Notification) {
    manager.setPopoverOpen(true)
  }

  func popoverDidClose(_ notification: Notification) {
    state.hoveredTooltip = nil
    state.closeAddDownload()
    manager.setPopoverOpen(false)
  }

  private func syncPopoverSize() {
    let newSize = state.size(for: manager)
    if popover.contentSize != newSize { popover.contentSize = newSize }
  }

  func showDownloadAdded() {
    guard let idleIcon,
      let check = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Download added")
    else { return }

    feedbackTask?.cancel()
    feedbackTask = Task { [weak self] in
      let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      do {
        if reducedMotion {
          self?.setFeedbackIcon(check)
        } else {
          try await self?.bounce(from: idleIcon, to: check)
        }
        try await Task.sleep(for: .milliseconds(650))
        if !reducedMotion {
          try await self?.bounce(from: check, to: idleIcon)
        }
        self?.setFeedbackIcon(nil)
      } catch {
        // A newer download took over the animation.
      }
    }
  }

  private func bounce(from start: NSImage, to end: NSImage) async throws {
    let scales = [0.9, 0.75, 0.6, 0.75, 0.9, 1.0, 0.95, 1.0]
    for (index, scale) in scales.enumerated() {
      try Task.checkCancellation()
      let symbol = index >= 3 ? end : start
      // Keep the image bounds fixed so the menu bar and speed text stay still.
      let frame = NSImage(size: start.size, flipped: false) { rect in
        let inset = (1 - scale) / 2
        symbol.draw(in: rect.insetBy(dx: rect.width * inset, dy: rect.height * inset))
        return true
      }
      frame.isTemplate = true
      setFeedbackIcon(frame)
      try await Task.sleep(for: .milliseconds(30))
    }
  }

  private func setFeedbackIcon(_ image: NSImage?) {
    feedbackIcon = image
    lastButtonKey = nil
    updateButton(for: manager.downloads)
  }

  private func updateButton(for downloads: [Download]) {
    let active = downloads.filter { $0.status == .active }
    let totalSpeed = active.reduce(Int64(0)) { $0 + $1.downloadSpeed }
    guard let btn = statusItem?.button else { return }

    let speedText = active.isEmpty ? "" : formatBytes(totalSpeed)
    let key = "\(active.count)|\(speedText)"
    guard key != lastButtonKey else { return }
    lastButtonKey = key

    btn.imagePosition = .imageOnly
    btn.attributedTitle = NSAttributedString(string: "")

    let icon = feedbackIcon ?? idleIcon
    if !active.isEmpty {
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
      let image = NSImage(size: NSSize(width: 54, height: 22), flipped: false) { rect in
        icon?.draw(in: NSRect(x: 0, y: rect.midY - 9, width: 18, height: 18))
        text.draw(
          with: NSRect(x: 22, y: rect.midY - 10, width: 32, height: 20),
          options: [.usesLineFragmentOrigin])
        return true
      }
      image.isTemplate = true
      btn.image = image
      btn.setAccessibilityLabel(
        "TrickleBar, \(speedText) per second, \(active.count) active downloads")
    } else {
      statusItem?.length = NSStatusItem.variableLength
      btn.alignment = .center
      btn.image = icon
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
    popover.contentSize = state.size(for: manager)
    popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeFirstResponder(nil)
  }

  private func openSettings() {
    popover.close()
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
