import Foundation

struct DownloadURLRequest {
  let urls: [String]
  let options: [String: String]
  let onDone: String?

  init?(url: URL) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme == "tricklebar", components.host == "add-download"
    else { return nil }

    let items = components.queryItems ?? []
    urls = items.filter { $0.name == "url" }.compactMap { $0.value }.filter { !$0.isEmpty }
    guard !urls.isEmpty else { return nil }
    onDone = items.first { $0.name == "on_done" }?.value.flatMap { $0.isEmpty ? nil : $0 }

    var options: [String: String] = [:]
    for name in ["dir", "out", "continue"] {
      if let value = items.first(where: { $0.name == name })?.value, !value.isEmpty {
        options[name] = value
      }
    }
    self.options = options
  }
}

// Queues incoming tricklebar:// requests whenever the daemon is not running and
// flushes them on every transition into the running state.
struct URLRequestQueue {
  private(set) var pending: [DownloadURLRequest] = []
  private(set) var isDaemonRunning = false

  mutating func receive(_ request: DownloadURLRequest) -> [DownloadURLRequest] {
    if isDaemonRunning { return [request] }
    pending.append(request)
    return []
  }

  mutating func setDaemonRunning(_ running: Bool) -> [DownloadURLRequest] {
    isDaemonRunning = running
    guard running, !pending.isEmpty else { return [] }
    let flushed = pending
    pending = []
    return flushed
  }

  mutating func drainPending() -> [DownloadURLRequest] {
    let items = pending
    pending = []
    return items
  }
}
