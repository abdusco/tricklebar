import Darwin
import Foundation

// Manages TrickleBar's config files and the local aria2c daemon process.
final class Aria2Daemon {
  private(set) var binaryPath: String?
  private var process: Process?

  static let configDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/tricklebar")
  static let configFile = configDir.appendingPathComponent("config")
  static let dataDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".local/share/tricklebar")
  static let sessionFile = dataDir.appendingPathComponent("session.txt")
  static let logFile = dataDir.appendingPathComponent("aria2c.log")

  // MARK: - Config & directories

  static func ensureDirectories() {
    let fm = FileManager.default
    try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
    try? fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
  }

  static func readConfig() -> TrickleBarConfig? {
    guard let data = try? Data(contentsOf: configFile),
      let cfg = try? JSONDecoder().decode(TrickleBarConfig.self, from: data)
    else { return nil }
    return cfg
  }

  static func loadOrCreateConfig() -> TrickleBarConfig {
    if let existing = readConfig() { return existing }
    let cfg = TrickleBarConfig(
      port: findFreePort(),
      secret: UUID().uuidString.replacingOccurrences(of: "-", with: "")
    )
    saveConfig(cfg)
    return cfg
  }

  static func saveConfig(_ cfg: TrickleBarConfig) {
    if let data = try? JSONEncoder().encode(cfg) {
      try? data.write(to: configFile)
    }
  }

  private static func findFreePort() -> Int {
    let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard sock >= 0 else { return 49876 }
    defer { Darwin.close(sock) }

    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = INADDR_ANY
    addr.sin_port = 0

    let bound = withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0 else { return 49876 }

    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(sock, $0, &len)
      }
    }
    return Int(UInt16(bigEndian: addr.sin_port))
  }

  // MARK: - Process lifecycle

  func refreshResolvedBinary(customPath: String?) {
    binaryPath = Aria2Binary.resolve(customPath: customPath)
  }

  func launch(config cfg: TrickleBarConfig, rpc: Aria2RPC) async -> DaemonState {
    guard let path = Aria2Binary.resolve(customPath: cfg.aria2cPath),
      FileManager.default.isExecutableFile(atPath: path)
    else {
      fputs("tricklebar: aria2c not found — install it via 'brew install aria2'\n", stderr)
      return .missingBinary
    }

    var args = [
      "--enable-rpc=true",
      "--rpc-listen-all=false",
      "--rpc-listen-port=\(cfg.port)",
      "--rpc-secret=\(cfg.secret)",
      "--continue=true",
      "--dir=\(cfg.resolvedDownloadDir)",
      "--save-session=\(Self.sessionFile.path)",
      "--save-session-interval=30",
      "--file-allocation=none",
      "--auto-file-renaming=true",
      "--max-concurrent-downloads=\(cfg.resolvedMaxConcurrent)",
      "--max-overall-download-limit=\(cfg.resolvedSpeedLimit)",
      "--log=\(Self.logFile.path)",
      "--log-level=notice",
      "--async-dns=false",
    ]
    if FileManager.default.fileExists(atPath: Self.sessionFile.path) {
      args.append("--input-file=\(Self.sessionFile.path)")
    }
    // Custom options go last so, for any duplicate key, aria2c honors the user's
    // value over the app default (later command-line occurrence wins).
    args.append(contentsOf: cfg.customOptionArgs)

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: path)
    proc.arguments = args
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice

    do {
      try proc.run()
      binaryPath = path
      process = proc
      return await waitUntilReady(process: proc, rpc: rpc, timeout: 5)
    } catch {
      fputs("tricklebar: failed to launch aria2c: \(error)\n", stderr)
      return .error("Failed to start aria2c: \(error.localizedDescription)")
    }
  }

  private func waitUntilReady(
    process: Process, rpc: Aria2RPC, timeout: TimeInterval
  ) async -> DaemonState {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if Task.isCancelled {
        if process.isRunning { process.terminate() }
        if self.process === process { self.process = nil }
        return .starting
      }
      if await rpc.isAlive() { return .running }
      if !process.isRunning {
        return .error("aria2c exited unexpectedly (code \(process.terminationStatus)).")
      }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    if Task.isCancelled {
      if process.isRunning { process.terminate() }
      if self.process === process { self.process = nil }
      return .starting
    }
    return .error("Timed out waiting for aria2c to respond.")
  }

  // Flush the session and request shutdown; returns the owned process if one was terminated.
  @discardableResult
  func beginShutdownSync(rpc: Aria2RPC?) -> Process? {
    rpc?.saveSessionSync()
    let owned = process
    process = nil
    if let owned, owned.isRunning {
      owned.terminate()
      return owned
    }
    // A daemon adopted from a previous run (e.g. this instance crashed) has no Process handle.
    rpc?.forceShutdownSync()
    return nil
  }

  func shutdownAndWait(rpc: Aria2RPC?) async {
    let previousProcess = beginShutdownSync(rpc: rpc)
    if let previousProcess {
      await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
          previousProcess.waitUntilExit()
          continuation.resume()
        }
      }
    } else if let rpc {
      let deadline = Date().addingTimeInterval(1.0)
      while Date() < deadline, await rpc.isAlive() {
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
    }
  }
}
