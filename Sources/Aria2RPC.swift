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

  init(port: Int, secret: String) {
    self.port = port
    self.secret = secret
    self.baseURL = URL(string: "http://127.0.0.1:\(port)/jsonrpc")!
    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = 5
    cfg.timeoutIntervalForResource = 30
    self.session = URLSession(configuration: cfg)
  }

  // MARK: - Core call

  func call(method: String, params: [Any], completion: @escaping (Any?, Error?) -> Void) {
    let fullParams: [Any] = method == "system.multicall" ? params : ["token:\(secret)"] + params
    let body: [String: Any] = ["jsonrpc": "2.0", "id": "1", "method": method, "params": fullParams]
    guard let data = try? JSONSerialization.data(withJSONObject: body) else {
      completion(nil, RPCError.serialization)
      return
    }
    var req = URLRequest(url: baseURL)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = data
    session.dataTask(with: req) { data, _, error in
      if let error {
        completion(nil, error)
        return
      }
      guard let data,
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else {
        completion(nil, RPCError.parseError)
        return
      }
      if let rpcErr = json["error"] as? [String: Any] {
        completion(nil, RPCError.rpcError(rpcErr["message"] as? String ?? "RPC error"))
        return
      }
      completion(json["result"], nil)
    }.resume()
  }

  @discardableResult
  func callSync(method: String, params: [Any]) throws -> Any? {
    var result: Any?
    var callError: Error?
    let sem = DispatchSemaphore(value: 0)
    call(method: method, params: params) { r, e in
      result = r
      callError = e
      sem.signal()
    }
    sem.wait()
    if let callError { throw callError }
    return result
  }

  // MARK: - Methods

  func getVersion(completion: @escaping (Bool) -> Void) {
    call(method: "aria2.getVersion", params: []) { r, e in completion(e == nil && r != nil) }
  }

  func addUri(
    urls: [String], options: [String: Any] = [:], completion: @escaping (String?, Error?) -> Void
  ) {
    call(method: "aria2.addUri", params: [urls, options]) { r, e in completion(r as? String, e) }
  }

  func addUriSync(urls: [String], options: [String: Any] = [:]) throws -> String {
    guard let gid = try callSync(method: "aria2.addUri", params: [urls, options]) as? String else {
      throw RPCError.unexpectedResult
    }
    return gid
  }

  func getRetryOptions(gid: String, completion: @escaping ([String: Any]?, Error?) -> Void) {
    call(method: "aria2.getOption", params: [gid]) { result, error in
      guard let saved = result as? [String: String] else {
        completion(nil, error ?? RPCError.unexpectedResult)
        return
      }
      var options: [String: Any] = saved
      options.removeValue(forKey: "gid")
      options.removeValue(forKey: "pause")
      for key in ["header", "index-out"] {
        if let values = saved[key] {
          options[key] = values.split(separator: "\n").map(String.init)
        }
      }
      completion(options, nil)
    }
  }

  // Batch tellActive + tellWaiting (+ optional tellStopped) into a single HTTP round-trip.
  struct PollBatch {
    var active: [Download]?
    var waiting: [Download]?
    var stopped: [Download]?
  }

  func pollBatch(includeStopped: Bool, completion: @escaping (PollBatch?, Error?) -> Void) {
    let token = "token:\(secret)"
    var calls: [[String: Any]] = [
      ["methodName": "aria2.tellActive", "params": [token, Self.dlKeys]],
      ["methodName": "aria2.tellWaiting", "params": [token, 0, 50, Self.dlKeys]],
    ]
    if includeStopped {
      calls.append(["methodName": "aria2.tellStopped", "params": [token, 0, 200, Self.dlKeys]])
    }
    call(method: "system.multicall", params: [calls]) { raw, error in
      if let error {
        completion(nil, error)
        return
      }
      guard let results = raw as? [Any], results.count == calls.count else {
        completion(nil, RPCError.unexpectedResult)
        return
      }
      // system.multicall wraps each successful result in a 1-element array, or returns an error dict.
      func extract(_ item: Any) -> [Download]? {
        guard let arr = item as? [Any], let first = arr.first else { return nil }
        return Self.parseDownloads(first)
      }
      let batch = PollBatch(
        active: extract(results[0]),
        waiting: extract(results[1]),
        stopped: includeStopped ? extract(results[2]) : nil
      )
      completion(batch, nil)
    }
  }

  func pause(gid: String, completion: @escaping (Error?) -> Void) {
    call(method: "aria2.pause", params: [gid]) { _, e in completion(e) }
  }

  func unpause(gid: String, completion: @escaping (Error?) -> Void) {
    call(method: "aria2.unpause", params: [gid]) { _, e in completion(e) }
  }

  func pauseAll(completion: @escaping (Error?) -> Void) {
    call(method: "aria2.pauseAll", params: []) { _, e in completion(e) }
  }

  func unpauseAll(completion: @escaping (Error?) -> Void) {
    call(method: "aria2.unpauseAll", params: []) { _, e in completion(e) }
  }

  func changePosition(
    gid: String, pos: Int, how: String, completion: @escaping (Error?) -> Void
  ) {
    call(method: "aria2.changePosition", params: [gid, pos, how]) { _, e in completion(e) }
  }

  func remove(gid: String, completion: @escaping (Error?) -> Void) {
    call(method: "aria2.remove", params: [gid]) { _, e in
      if e != nil {
        self.call(method: "aria2.forceRemove", params: [gid]) { _, e2 in completion(e2) }
      } else {
        completion(nil)
      }
    }
  }

  func removeResult(gid: String, completion: @escaping (Error?) -> Void) {
    call(method: "aria2.removeDownloadResult", params: [gid]) { _, e in completion(e) }
  }

  func changeGlobalOption(_ opts: [String: Any], completion: @escaping (Error?) -> Void) {
    call(method: "aria2.changeGlobalOption", params: [opts]) { _, e in completion(e) }
  }

  func saveSession(completion: @escaping (Error?) -> Void) {
    call(method: "aria2.saveSession", params: []) { _, e in completion(e) }
  }

  func saveSessionSync() {
    _ = try? callSync(method: "aria2.saveSession", params: [])
  }

  private static func parseDownloads(_ raw: Any?) -> [Download] {
    (raw as? [[String: Any]])?.compactMap(Download.init(rpc:)) ?? []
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
    self.torrentName = ((d["bittorrent"] as? [String: Any])?["info"] as? [String: Any])?["name"] as? String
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
