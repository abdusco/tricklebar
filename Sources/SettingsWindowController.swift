import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
  private weak var manager: DownloadManager?
  private var window: NSWindow?
  private var model: SettingsViewModel?
  private var retainedSelf: SettingsWindowController?

  init(manager: DownloadManager) {
    self.manager = manager
    super.init()
  }

  func show() {
    if let window {
      NSApp.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      return
    }
    guard let manager else { return }
    let vm = SettingsViewModel(manager: manager)
    vm.onDismiss = { [weak self] in self?.window?.close() }
    self.model = vm

    let win = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    win.title = "TrickleBar Settings"
    win.titlebarAppearsTransparent = true
    win.backgroundColor = .windowBackgroundColor
    win.contentViewController = NSHostingController(rootView: SettingsView(model: vm))
    win.isReleasedWhenClosed = false
    win.delegate = self
    win.center()
    vm.window = win
    window = win
    retainedSelf = self
    NSApp.activate(ignoringOtherApps: true)
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(nil)
    vm.refreshBinary()
  }

  func windowWillClose(_ notification: Notification) {
    model?.cancelChecks()
    model = nil
    window = nil
    retainedSelf = nil
  }
}

// MARK: - View Model

@MainActor
private final class SettingsViewModel: ObservableObject {
  @Published var downloadDir: String
  @Published var maxConcurrent: Int
  @Published var customOptions: String
  @Published var selectedBinaryPath: String?
  @Published var binaryDisplayPath = ""
  @Published var binaryVersion = "Checking…"
  @Published var binaryError = false
  @Published var canSave = false

  weak var manager: DownloadManager?
  weak var window: NSWindow?
  var onDismiss: (() -> Void)?
  private var checkGeneration = 0

  init(manager: DownloadManager) {
    self.manager = manager
    let cfg = manager.config
    self.downloadDir = cfg?.resolvedDownloadDir ?? TrickleBarConfig.defaultDownloadDir
    self.maxConcurrent = cfg?.resolvedMaxConcurrent ?? TrickleBarConfig.defaultMaxConcurrent
    self.customOptions = cfg?.customOptions ?? ""
    self.selectedBinaryPath = cfg?.aria2cPath
  }

  func cancelChecks() { checkGeneration += 1 }

  func chooseDir() {
    guard let window else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.prompt = "Choose Folder"
    panel.directoryURL = URL(fileURLWithPath: downloadDir)
    panel.beginSheetModal(for: window) { [weak self] response in
      guard response == .OK, let url = panel.url else { return }
      self?.downloadDir = url.path
    }
  }

  func chooseBinary() {
    guard let window else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    panel.treatsFilePackagesAsDirectories = true
    panel.message = "Choose the aria2c executable."
    panel.prompt = "Choose Binary"
    if let path = Aria2Binary.resolve(customPath: selectedBinaryPath) {
      panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent()
    }
    panel.beginSheetModal(for: window) { [weak self] response in
      guard response == .OK, let url = panel.url else { return }
      self?.selectedBinaryPath = url.path
      self?.refreshBinary()
    }
  }

  func useDefaultBinary() {
    selectedBinaryPath = nil
    refreshBinary()
  }

  func refreshBinary() {
    checkGeneration += 1
    let gen = checkGeneration
    canSave = false
    binaryError = false
    let currentPath =
      selectedBinaryPath == manager?.config?.aria2cPath ? manager?.aria2cBinaryPath : nil
    let path = currentPath ?? Aria2Binary.resolve(customPath: selectedBinaryPath)
    binaryDisplayPath = path ?? "Not found — choose an aria2c binary"
    binaryVersion = path == nil ? "Unavailable" : "Checking…"
    guard let path else { return }

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result { try Aria2Binary.version(at: path) }
      DispatchQueue.main.async {
        guard let self, self.checkGeneration == gen else { return }
        switch result {
        case .success(let version):
          self.binaryVersion = version
          self.binaryError = false
          self.canSave = true
        case .failure(let error):
          self.binaryVersion = error.localizedDescription
          self.binaryError = true
          self.canSave = false
        }
      }
    }
  }

  func save() {
    let dir = downloadDir.trimmingCharacters(in: .whitespaces)
    let opts = customOptions
    manager?.applySettings(
      downloadDir: dir.isEmpty ? nil : dir,
      maxConcurrent: min(max(maxConcurrent, 1), 50),
      customOptions: opts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : opts,
      aria2cPath: selectedBinaryPath
    )
    onDismiss?()
  }
}

// MARK: - SwiftUI Settings View

private struct SettingsView: View {
  @ObservedObject var model: SettingsViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("Downloads")
        .font(.headline)
        .padding(.leading, 4)

      SettingsCard {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 4) {
            Text("Download folder")
            Text(model.downloadDir)
              .font(.system(size: 12))
              .foregroundColor(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
              .textSelection(.enabled)
              .help(model.downloadDir)
          }
          Spacer()
          Button {
            model.chooseDir()
          } label: {
            Label("Choose…", systemImage: "folder")
          }
          .controlSize(.small)
        }

        Divider()

        HStack {
          Text("Max active downloads")
          Spacer()
          TextField("", value: $model.maxConcurrent, format: .number)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 44)
            .textFieldStyle(.roundedBorder)
            .onSubmit { model.maxConcurrent = min(max(model.maxConcurrent, 1), 50) }
          Stepper("", value: $model.maxConcurrent, in: 1...50)
            .labelsHidden()
        }
      }

      Text("Advanced")
        .font(.headline)
        .padding(.leading, 4)
        .padding(.top, 10)

      SettingsCard {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 4) {
            Text("aria2c binary")
            Text(model.binaryDisplayPath)
              .font(.system(size: 12))
              .foregroundColor(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
              .textSelection(.enabled)
              .help(model.binaryDisplayPath)
          }
          Spacer()
          Button {
            model.chooseBinary()
          } label: {
            Label("Choose…", systemImage: "folder")
          }
          .controlSize(.small)
        }

        Divider()

        HStack(spacing: 12) {
          Text("Version")
          Text(model.binaryVersion)
            .font(.system(size: 12))
            .foregroundColor(model.binaryError ? .red : .secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .textSelection(.enabled)
            .help(model.binaryVersion)
          Spacer()
          Button("Use Default") { model.useDefaultBinary() }
            .controlSize(.small)
            .disabled(model.selectedBinaryPath == nil)
        }
      }

      SettingsCard {
        Text("Custom aria2c options")

        Divider()

        TextEditor(text: $model.customOptions)
          .font(.system(size: 12, design: .monospaced))
          .scrollContentBackground(.hidden)
          .frame(height: 96)
          .accessibilityLabel("Custom aria2c options, one flag per line")
      }

      Text(
        "Enter one flag per line, e.g. --max-connection-per-server=16.\nOptions override app defaults. Changing the binary or options restarts aria2c and resumes downloads."
      )
      .font(.system(size: 12))
      .foregroundColor(.secondary)
      .padding(.horizontal, 4)
      .fixedSize(horizontal: false, vertical: true)

      Spacer(minLength: 4)

      HStack {
        Spacer()
        Button("Cancel") { model.onDismiss?() }
          .keyboardShortcut(.cancelAction)
        Button("Save Changes") { model.save() }
          .keyboardShortcut(.defaultAction)
          .disabled(!model.canSave)
      }
    }
    .padding(18)
    .frame(width: 520)
    .background(Color.primary.opacity(0.025))
    .background(Color(nsColor: .windowBackgroundColor))
  }
}

private struct SettingsCard<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      content()
    }
    .padding(12)
    .insetSurface()
  }
}
