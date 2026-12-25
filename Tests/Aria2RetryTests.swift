import Foundation

// Compile with Sources/Aria2RPC.swift and Sources/Models.swift, then pass the port
// and secret of a local test aria2c daemon as arguments.
@main
struct Aria2RetryTests {
  static func main() async throws {
    guard CommandLine.arguments.count == 3, let port = Int(CommandLine.arguments[1]) else {
      fatalError("Usage: Aria2RetryTests <rpc-port> <rpc-secret>")
    }
    let rpc = Aria2RPC(port: port, secret: CommandLine.arguments[2])
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let urls = ["http://127.0.0.1:1/test.zip"]
    let headers = ["X-Test: one", "X-Test-Other: two"]
    let original = try await rpc.addUri(
      urls: urls,
      options: [
        "dir": dir.path, "out": "custom.zip", "continue": "false", "header": headers,
        "max-tries": "1",
      ])
    defer { _ = try? rpc.callSync(method: "aria2.removeDownloadResult", params: [original]) }
    try await waitForFailure(rpc, gid: original)

    let retryOptions = try await rpc.getRetryOptions(gid: original)
    precondition(retryOptions["header"] as? [String] == headers)
    let retry = try await rpc.addUri(urls: urls, options: retryOptions)
    defer { _ = try? rpc.callSync(method: "aria2.removeDownloadResult", params: [retry]) }
    precondition(retry != original)
    try await waitForFailure(rpc, gid: retry)

    let saved = try await rpc.call(method: "aria2.getOption", params: [retry]) as? [String: String]
    precondition(saved?["dir"] == dir.path)
    precondition(saved?["out"] == "custom.zip")
    precondition(saved?["continue"] == "false")
    precondition(saved?["header"]?.split(separator: "\n").map(String.init) == headers)
    print("Passed retry option round trip against aria2c.")
  }

  private static func waitForFailure(_ rpc: Aria2RPC, gid: String) async throws {
    for _ in 0..<50 {
      let result = try await rpc.call(method: "aria2.tellStatus", params: [gid, ["status"]])
      if (result as? [String: String])?["status"] == "error" { return }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    fatalError("Test download did not fail: \(gid)")
  }
}
