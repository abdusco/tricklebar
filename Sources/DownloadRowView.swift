import AppKit
import SwiftUI

private enum ProgressCenter: AlignmentID {
  static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
    dimensions[VerticalAlignment.center]
  }
}

private extension VerticalAlignment {
  static let progressCenter = VerticalAlignment(ProgressCenter.self)
}

private let filenameFont = NSFont.systemFont(ofSize: 13, weight: .medium)

private func isFilenameTruncated(_ text: String, availableWidth: CGFloat) -> Bool {
  guard availableWidth > 0 else { return false }
  let measured = (text as NSString).size(withAttributes: [.font: filenameFont]).width
  return measured > availableWidth - 2
}

struct DownloadRowView: View {
  private let lineSpacing: CGFloat = 3
  private let progressHeight: CGFloat = 4

  let download: Download
  let manager: DownloadManager
  let state: PopoverState
  let actions: PopoverActions
  let queueIndex: Int?
  let queueCount: Int
  @State private var isHovered = false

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
                    state.hoveredTooltip = (text: download.displayName, frame: frame)
                  } else if !hovering && state.hoveredTooltip?.text == download.displayName {
                    state.hoveredTooltip = nil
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
      if download.status == .complete { DesktopActions.openFile(download) }
    }
    .onDisappear {
      if state.hoveredTooltip?.text == download.displayName {
        state.hoveredTooltip = nil
      }
    }
    .contextMenu { rowContextMenu }
  }

  // MARK: - Context menu

  @ViewBuilder
  private var rowContextMenu: some View {
    let fileExists =
      download.primaryFilePath.map { FileManager.default.fileExists(atPath: $0) } ?? false

    if download.status == .waiting, let idx = queueIndex, queueCount > 1 {
      Button {
        manager.moveInQueue(gid: download.gid, move: .top)
      } label: {
        Label("Move to Top", systemImage: "arrow.up.to.line")
      }
      .disabled(idx == 0)

      Button {
        manager.moveInQueue(gid: download.gid, move: .up)
      } label: {
        Label("Move Up", systemImage: "arrow.up")
      }
      .disabled(idx == 0)

      Button {
        manager.moveInQueue(gid: download.gid, move: .down)
      } label: {
        Label("Move Down", systemImage: "arrow.down")
      }
      .disabled(idx >= queueCount - 1)

      Button {
        manager.moveInQueue(gid: download.gid, move: .bottom)
      } label: {
        Label("Move to Bottom", systemImage: "arrow.down.to.line")
      }
      .disabled(idx >= queueCount - 1)

      Divider()
    }

    switch download.status {
    case .active:
      Button {
        manager.pause(gid: download.gid)
      } label: {
        Label("Pause", systemImage: "pause.circle")
      }
      Button(role: .destructive) {
        manager.cancel(gid: download.gid)
      } label: {
        Label("Cancel Download", systemImage: "xmark.circle")
      }
    case .paused:
      Button {
        manager.resume(gid: download.gid)
      } label: {
        Label("Resume", systemImage: "play.circle")
      }
      Button(role: .destructive) {
        manager.cancel(gid: download.gid)
      } label: {
        Label("Cancel Download", systemImage: "xmark.circle")
      }
    case .waiting:
      Button(role: .destructive) {
        manager.cancel(gid: download.gid)
      } label: {
        Label("Cancel Download", systemImage: "xmark.circle")
      }
    case .complete:
      if fileExists {
        Button {
          DesktopActions.openFile(download)
        } label: {
          Label("Open", systemImage: "arrow.up.forward.app")
        }
        Button {
          DesktopActions.revealInFinder(download)
        } label: {
          Label("Reveal in Finder", systemImage: "folder")
        }
      }
      Button {
        manager.removeResult(gid: download.gid)
      } label: {
        Label("Remove from List", systemImage: "xmark.circle")
      }
    case .error:
      Button {
        manager.retry(download: download)
      } label: {
        Label("Retry Download", systemImage: "arrow.clockwise")
      }
      Button {
        actions.showError(download)
      } label: {
        Label("Show Error", systemImage: "exclamationmark.circle")
      }
      Button {
        actions.showLog()
      } label: {
        Label("Show Log", systemImage: "doc.text")
      }
      Button {
        manager.removeResult(gid: download.gid)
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
          DesktopActions.copy(uri)
        } label: {
          Label("Copy URL", systemImage: "link")
        }
      }
      if let path = download.primaryFilePath {
        Button {
          DesktopActions.copy(path)
        } label: {
          Label("Copy File Path", systemImage: "doc.on.doc")
        }
        if download.status != .complete && fileExists {
          Button {
            DesktopActions.revealInFinder(download)
          } label: {
            Label("Reveal in Finder", systemImage: "folder")
          }
        }
      }
    }

    if fileExists && (download.status == .complete || download.status == .error || download.status == .paused) {
      Divider()
      Button(role: .destructive) {
        manager.moveToTrash(download: download)
      } label: {
        Label("Move to Trash", systemImage: "trash")
      }
    }
  }

  // MARK: - Inline row buttons & status formatting

  @ViewBuilder
  private var rowActions: some View {
    switch download.status {
    case .active:
      actionButton("pause.fill", .accentColor, "Pause") { manager.pause(gid: download.gid) }
      actionButton("xmark", .red, "Cancel") { manager.cancel(gid: download.gid) }
    case .paused:
      actionButton("play.fill", .accentColor, "Resume") { manager.resume(gid: download.gid) }
      actionButton("xmark", .red, "Cancel") { manager.cancel(gid: download.gid) }
    case .waiting:
      actionButton("xmark", .red, "Remove") { manager.cancel(gid: download.gid) }
    case .complete:
      actionButton("folder", .accentColor, "Reveal in Finder") {
        DesktopActions.revealInFinder(download)
      }
      actionButton("xmark", .red, "Remove from list") { manager.removeResult(gid: download.gid) }
    case .error:
      actionButton("info.circle", .accentColor, "Show Error") { actions.showError(download) }
      actionButton("arrow.clockwise", .accentColor, "Retry") { manager.retry(download: download) }
      actionButton("xmark", .red, "Remove") { manager.removeResult(gid: download.gid) }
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

// MARK: - Instant Tooltip

struct InstantTooltipView: View {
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
