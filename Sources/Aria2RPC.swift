import Foundation

final class Aria2RPC {
  let port: Int
  let secret: String
  private let baseURL: URL
  private let session: URLSession

  private static let dlKeys = [
    "gid", "status", "totalLength", "completedLength", "downloadSpeed",
    "dir", "files", "errorCode", "errorMessage", "bittorrent",
  ]

  struct PollBatch {
    var active: [Download]?
    var waiting: [Download]?
    var stopped: [Download]?
  }

  init(port: Int, secret: String) {
    self.port = port
    self.secret = secret
    self.baseURL = URL(string: "http://127.0.0.1:\(port)/jsonrpc")!
    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = 5
    cfg.timeoutIntervalForResource = 30
    self.session = URLSession(configuration: cfg)
  }

  // MARK: - Core RPC transport

  private func makeRequest(method: String, params: [Any]) throws -> URLRequest {
    let fullParams: [Any] = method == "system.multicall" ? params : ["token:\(secret)"] + params
    let body: [String: Any] = ["jsonrpc": "2.0", "id": "1", "method": method, "params": fullParams]
    guard let data = try? JSONSerialization.data(withJSONObject: body) else {
      throw RPCError.serialization
    }
    var req = URLRequest(url: baseURL)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = data
    return req
  }

  private func parseResult(from data: Data) throws -> Any? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw RPCError.parseError
    }
    if let rpcErr = json["error"] as? [String: Any] {
      throw RPCError.rpcError(rpcErr["message"] as? String ?? "RPC error")
    }
    return json["result"]
  }

  @discardableResult
  func call(method: String, params: [Any] = []) async throws -> Any? {
    let req = try makeRequest(method: method, params: params)
    let (data, _) = try await session.data(for: req)
    return try parseResult(from: data)
  }

  // Synchronous bridge for CLI commands, duplicate-instance URL forwarding, and app termination.
  @discardableResult
  func callSync(method: String, params: [Any] = []) throws -> Any? {
    let req = try makeRequest(method: method, params: params)
    var responseData: Data?
    var responseError: Error?
    let sem = DispatchSemaphore(value: 0)
    session.dataTask(with: req) { data, _, error in
      responseData = data
      responseError = error
      sem.signal()
    }.resume()
    sem.wait()
    if let responseError { throw responseError }
    guard let responseData else { throw RPCError.parseError }
    return try parseResult(from: responseData)
  }

  // MARK: - Async RPC methods

  func isAlive() async -> Bool {
    (try? await call(method: "aria2.getVersion")) != nil
  }

  func addUri(urls: [String], options: [String: Any] = [:]) async throws -> String {
    guard let gid = try await call(method: "aria2.addUri", params: [urls, options]) as? String
    else { throw RPCError.unexpectedResult }
    return gid
  }

  func addUriSync(urls: [String], options: [String: Any] = [:]) throws -> String {
    guard let gid = try callSync(method: "aria2.addUri", params: [urls, options]) as? String else {
      throw RPCError.unexpectedResult
    }
    return gid
  }

  func getRetryOptions(gid: String) async throws -> [String: Any] {
    guard let saved = try await call(method: "aria2.getOption", params: [gid]) as? [String: String]
    else { throw RPCError.unexpectedResult }
    var options: [String: Any] = saved
    options.removeValue(forKey: "gid")
    options.removeValue(forKey: "pause")
    for key in ["header", "index-out"] {
      if let values = saved[key] {
        options[key] = values.split(separator: "\n").map(String.init)
      }
    }
    return options
  }

  // Batch tellActive + tellWaiting (+ optional tellStopped) into a single HTTP round-trip.
  func pollBatch(includeStopped: Bool) async throws -> PollBatch {
    let token = "token:\(secret)"
    var calls: [[String: Any]] = [
      ["methodName": "aria2.tellActive", "params": [token, Self.dlKeys]],
      ["methodName": "aria2.tellWaiting", "params": [token, 0, 50, Self.dlKeys]],
    ]
    if includeStopped {
      calls.append(["methodName": "aria2.tellStopped", "params": [token, 0, 200, Self.dlKeys]])
    }
    guard let results = try await call(method: "system.multicall", params: [calls]) as? [Any],
      results.count == calls.count
    else { throw RPCError.unexpectedResult }

    // system.multicall wraps each successful result in a 1-element array, or returns an error dict.
    func extract(_ item: Any) -> [Download]? {
      guard let arr = item as? [Any], let first = arr.first else { return nil }
      return (first as? [[String: Any]])?.compactMap(Download.init(rpc:)) ?? []
    }
    return PollBatch(
      active: extract(results[0]),
      waiting: extract(results[1]),
      stopped: includeStopped ? extract(results[2]) : nil
    )
  }

  func pause(gid: String) async throws {
    try await call(method: "aria2.pause", params: [gid])
  }

  func unpause(gid: String) async throws {
    try await call(method: "aria2.unpause", params: [gid])
  }

  func pauseAll() async throws {
    try await call(method: "aria2.pauseAll")
  }

  func unpauseAll() async throws {
    try await call(method: "aria2.unpauseAll")
  }

  func changePosition(gid: String, pos: Int, how: String) async throws {
    try await call(method: "aria2.changePosition", params: [gid, pos, how])
  }

  func remove(gid: String) async throws {
    do {
      try await call(method: "aria2.remove", params: [gid])
    } catch {
      try await call(method: "aria2.forceRemove", params: [gid])
    }
  }

  func removeResult(gid: String) async throws {
    try await call(method: "aria2.removeDownloadResult", params: [gid])
  }

  func changeGlobalOption(_ opts: [String: Any]) async throws {
    try await call(method: "aria2.changeGlobalOption", params: [opts])
  }

  func saveSession() async {
    _ = try? await call(method: "aria2.saveSession")
  }

  func saveSessionSync() {
    _ = try? callSync(method: "aria2.saveSession")
  }

  func forceShutdownSync() {
    _ = try? callSync(method: "aria2.forceShutdown")
  }
}

extension Download {
  init?(rpc d: [String: Any]) {
    guard let gid = d["gid"] as? String,
      let statusStr = d["status"] as? String,
      let status = DownloadStatus(rawValue: statusStr)
    else { return nil }

    self.gid = gid
    self.status = status
    self.totalLength = Int64(d["totalLength"] as? String ?? "0") ?? 0
    self.completedLength = Int64(d["completedLength"] as? String ?? "0") ?? 0
    self.downloadSpeed = Int64(d["downloadSpeed"] as? String ?? "0") ?? 0
    self.dir = d["dir"] as? String ?? ""
    self.errorCode = d["errorCode"] as? String
    self.errorMessage = d["errorMessage"] as? String
    self.torrentName =
      ((d["bittorrent"] as? [String: Any])?["info"] as? [String: Any])?["name"] as? String
    self.files = (d["files"] as? [[String: Any]] ?? []).map { f in
      DownloadFile(
        path: f["path"] as? String ?? "",
        length: Int64(f["length"] as? String ?? "0") ?? 0,
        completedLength: Int64(f["completedLength"] as? String ?? "0") ?? 0,
        uris: (f["uris"] as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String }
      )
    }
  }
}

enum RPCError: LocalizedError {
  case serialization, parseError, unexpectedResult, noConfig
  case rpcError(String)

  var errorDescription: String? {
    switch self {
    case .serialization: return "Failed to serialize request"
    case .parseError: return "Failed to parse response"
    case .unexpectedResult: return "Unexpected result type"
    case .noConfig: return "No daemon config found — launch TrickleBar.app first"
    case .rpcError(let m): return m
    }
  }
}
