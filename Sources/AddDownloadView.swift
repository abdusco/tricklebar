import AppKit
import SwiftUI

func extractDownloadURLs(from text: String) -> [String] {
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

struct AddDownloadPanel: View {
  @ObservedObject var manager: DownloadManager
  @ObservedObject var state: PopoverState
  let actions: PopoverActions

  @State private var urlText = ""
  @State private var customDir = ""
  @State private var customOut = ""
  @State private var prefilledFromClipboard = false
  @State private var isSubmitting = false
  @FocusState private var isURLFieldFocused: Bool

  private var parsedURLs: [String] {
    urlText
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topLeading) {
        TextEditor(text: $urlText)
          .font(.system(size: 12, design: .monospaced))
          .scrollContentBackground(.hidden)
          .focused($isURLFieldFocused)
          .padding(4)
          .frame(height: 62)
          .insetSurface()
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(
                Color.accentColor.opacity(isURLFieldFocused ? 0.6 : 0), lineWidth: 1.5
              )
              .allowsHitTesting(false)
          )

        if urlText.isEmpty {
          Text("Enter URLs, one per line…")
            .font(.system(size: 12))
            .foregroundColor(.secondary.opacity(0.7))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .allowsHitTesting(false)
        }
      }

      if state.showAddOptions {
        VStack(spacing: 6) {
          HStack(spacing: 6) {
            Text("Folder")
              .font(.system(size: 11))
              .foregroundColor(.secondary)
              .frame(width: 46, alignment: .leading)
            Text(customDir.isEmpty ? manager.defaultDownloadDir : customDir)
              .font(.system(size: 11))
              .foregroundColor(customDir.isEmpty ? .secondary : .primary)
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer()
            Button("Choose…") {
              let start = customDir.isEmpty ? manager.defaultDownloadDir : customDir
              actions.chooseFolder(start) { chosen in customDir = chosen }
            }
            .controlSize(.small)
          }

          HStack(spacing: 6) {
            Text("Name")
              .font(.system(size: 11))
              .foregroundColor(.secondary)
              .frame(width: 46, alignment: .leading)
            TextField(
              parsedURLs.count > 1 ? "Single URL only" : "Optional filename",
              text: $customOut
            )
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .disabled(parsedURLs.count > 1)
          }
        }
      }

      if let err = state.addError {
        Text(err)
          .font(.system(size: 11))
          .foregroundColor(.red)
          .lineLimit(2)
      }

      HStack(spacing: 8) {
        Button {
          state.showAddOptions.toggle()
        } label: {
          Label("Options", systemImage: state.showAddOptions ? "chevron.up" : "chevron.down")
            .font(.system(size: 11))
            .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)

        if prefilledFromClipboard {
          Text("From clipboard")
            .font(.system(size: 10))
            .foregroundColor(.secondary)
        } else {
          Button("Paste URL") { pasteClipboardURLs() }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundColor(.accentColor)
        }

        Spacer()

        Button("Cancel") { state.closeAddDownload() }
          .controlSize(.small)
          .keyboardShortcut(.cancelAction)

        Button("Download") { submit() }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(parsedURLs.isEmpty || isSubmitting)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .onAppear {
      if urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        pasteClipboardURLs()
      }
      isURLFieldFocused = true
    }
  }

  private func pasteClipboardURLs() {
    guard let clip = NSPasteboard.general.string(forType: .string) else { return }
    let urls = extractDownloadURLs(from: clip)
    if !urls.isEmpty {
      urlText = urls.joined(separator: "\n")
      prefilledFromClipboard = true
      state.addError = nil
    }
  }

  private func submit() {
    guard !isSubmitting else { return }
    let urls = parsedURLs
    guard !urls.isEmpty else {
      state.addError = "Enter at least one URL."
      return
    }
    var options: [String: Any] = [:]
    let dir = customDir.trimmingCharacters(in: .whitespaces)
    if !dir.isEmpty { options["dir"] = dir }
    let out = customOut.trimmingCharacters(in: .whitespaces)
    if urls.count == 1 && !out.isEmpty { options["out"] = out }

    let session = state.addPanelSession
    isSubmitting = true
    state.addError = nil
    Task { @MainActor in
      defer { isSubmitting = false }
      var failedURLs: [String] = []
      var firstError: Error?
      for url in urls {
        do {
          _ = try await manager.addDownload(urls: [url], options: options)
        } catch {
          failedURLs.append(url)
          if firstError == nil { firstError = error }
        }
      }
      guard state.addPanelSession == session else { return }
      if let err = firstError {
        urlText = failedURLs.joined(separator: "\n")
        state.addError = err.localizedDescription
      } else {
        state.closeAddDownload()
      }
    }
  }
}
