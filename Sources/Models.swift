import Foundation

enum DownloadStatus: String {
  case active, waiting, paused, complete, error, removed
}

enum DaemonState: Equatable {
  case starting
  case running
  case missingBinary
  case error(String)
}

enum QueueMove {
  case top, up, down, bottom

  var args: (pos: Int, how: String) {
    switch self {
    case .top: return (0, "POS_SET")
    case .up: return (-1, "POS_CUR")
    case .down: return (1, "POS_CUR")
    case .bottom: return (0, "POS_END")
    }
  }
}

struct DownloadFile: Equatable {
  let path: String
  let length: Int64
  let completedLength: Int64
  let uris: [String]
}

struct Download: Equatable {
  let gid: String
  let status: DownloadStatus
  let totalLength: Int64
  let completedLength: Int64
  let downloadSpeed: Int64
  let dir: String
  let files: [DownloadFile]
  let errorCode: String?
  let errorMessage: String?
  let torrentName: String?

  var progress: Double {
    guard totalLength > 0 else { return 0 }
    return Double(completedLength) / Double(totalLength)
  }

  var displayName: String {
    if let name = torrentName, !name.isEmpty { return name }
    if let file = files.first, !file.path.isEmpty {
      return URL(fileURLWithPath: file.path).lastPathComponent
    }
    if let name = uriFilename { return name }
    return gid
  }

  // Derive a filename from the source URL when aria2 hasn't opened the file yet
  // (e.g. downloads restored paused from a session report an empty file path).
  private var uriFilename: String? {
    guard let uri = primaryURI, let comps = URLComponents(string: uri) else { return nil }
    let last = (comps.path as NSString).lastPathComponent
    let decoded = last.removingPercentEncoding ?? last
    return decoded.isEmpty ? nil : decoded
  }

  var primaryFilePath: String? {
    guard let path = files.first?.path, !path.isEmpty else { return nil }
    return path
  }

  var primaryURI: String? {
    files.first?.uris.first
  }
}

struct TrickleBarConfig: Codable {
  var port: Int
  var secret: String
  // User-adjustable settings; nil means "use the app default".
  var downloadDir: String?
  var maxConcurrentDownloads: Int?
  var customOptions: String?
  var aria2cPath: String?
  var maxDownloadLimit: String?

  static let defaultMaxConcurrent = 5

  static var defaultDownloadDir: String {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Downloads").path
  }

  var resolvedDownloadDir: String {
    if let d = downloadDir, !d.isEmpty { return d }
    return TrickleBarConfig.defaultDownloadDir
  }

  var resolvedMaxConcurrent: Int {
    maxConcurrentDownloads ?? TrickleBarConfig.defaultMaxConcurrent
  }

  var resolvedSpeedLimit: String {
    let s = (maxDownloadLimit ?? "").trimmingCharacters(in: .whitespaces)
    return s.isEmpty ? "0" : s
  }

  // Turn the free-form custom-options text into aria2c command-line args:
  // one non-empty line each, with "--" prepended when a line lacks a leading dash.
  var customOptionArgs: [String] {
    (customOptions ?? "")
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .map { $0.hasPrefix("-") ? $0 : "--\($0)" }
  }
}

func formatBytes(_ bytes: Int64) -> String {
  let units = ["B", "KB", "MB", "GB", "TB"]
  var value = Double(bytes)
  var idx = 0
  while value >= 1024 && idx < units.count - 1 {
    value /= 1024
    idx += 1
  }
  if idx == 0 { return "\(Int(value)) B" }
  if value >= 999.95 { return String(format: "%.0f %@", value, units[idx]) }
  return String(format: "%.1f %@", value, units[idx])
}
