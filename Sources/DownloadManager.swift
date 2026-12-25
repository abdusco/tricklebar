import Darwin
import Foundation

final class DownloadManager {
  private(set) var downloads: [Download] = []
  private(set) var config: TrickleBarConfig?
  private(set) var aria2cBinaryPath: String?
  private(set) var daemonState: DaemonState = .starting
  var onUpdate: (() -> Void)?

  private var rpc: Aria2RPC?
  private var aria2cProcess: Process?
  private var pollTimer: Timer?
  private var pollInterval: TimeInterval = 0
  private var popoverOpen = false
  private var hasDeliveredInitialUpdate = false
  private var pollInFlight = false
  private var pollGeneration = 0
  private var consecutivePollFailures = 0
  private var stoppedPollRequested = true
  private var lastStoppedPollAt = Date.distantPast

  private var retryingGIDs = Set<String>()
  // Called on the main thread with (download display name, combined stdout+stderr)
  // when an on_done script exits non-zero.
  var onScriptFailure: ((String, String) -> Void)?

  private static let activePollInterval: TimeInterval = 1.0
  private static let idlePollInterval: TimeInterval = 5.0
  private static let stoppedPollInterval: TimeInterval = 15

  static let configDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/tricklebar")
  static let configFile = configDir.appendingPathComponent("config")
  static let dataDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".local/share/tricklebar")
  static let onDoneStore = OnDoneStore(file: dataDir.appendingPathComponent("on_done.json"))
  static let sessionFile = dataDir.appendingPathComponent("session.txt")
  static let logFile = dataDir.appendingPathComponent("aria2c.log")

  // MARK: - GUI start

  func start() {
    createDirs()
    let cfg = loadOrCreateConfig()
    self.config = cfg
    aria2cBinaryPath = Aria2Binary.resolve(customPath: cfg.aria2cPath)
    setDaemonState(.starting)
    let rpc = Aria2RPC(port: cfg.port, secret: cfg.secret)
    self.rpc = rpc

    rpc.getVersion { [weak self] alive in
      if alive {
        DispatchQueue.main.async {
          self?.setDaemonState(.running)
          self?.startPolling()
        }
      } else {
        self?.launchAria2c(cfg) {
          DispatchQueue.main.async { self?.startPolling() }
        }
      }
    }
  }

  private func setDaemonState(_ state: DaemonState) {
    let apply = { [weak self] in
      guard let self, self.daemonState != state else { return }
      self.daemonState = state
      self.onUpdate?()
    }
    if Thread.isMainThread {
      apply()
    } else {
      DispatchQueue.main.async(execute: apply)
    }
  }

  func stop() {
    pollTimer?.invalidate()
    pollTimer = nil
    pollInterval = 0
    pollGeneration += 1
    pollInFlight = false
    // Flush the session deterministically before SIGTERM so the latest
    // paused/queued state is captured even on a quick quit.
    rpc?.saveSessionSync()
    if let aria2cProcess, aria2cProcess.isRunning {
      aria2cProcess.terminate()
    } else {
      // A daemon adopted from a previous run (e.g. this instance crashed
      // or was force-quit) has no Process handle to terminate.
      _ = try? rpc?.callSync(method: "aria2.forceShutdown", params: [])
    }
    aria2cProcess = nil
  }

  // MARK: - Config

  private func createDirs() {
    let fm = FileManager.default
    try? fm.createDirectory(at: DownloadManager.configDir, withIntermediateDirectories: true)
    try? fm.createDirectory(at: DownloadManager.dataDir, withIntermediateDirectories: true)
  }

  @discardableResult
  private func loadOrCreateConfig() -> TrickleBarConfig {
    if let data = try? Data(contentsOf: DownloadManager.configFile),
      let cfg = try? JSONDecoder().decode(TrickleBarConfig.self, from: data)
    {
      return cfg
    }
    let cfg = TrickleBarConfig(
      port: findFreePort(), secret: UUID().uuidString.replacingOccurrences(of: "-", with: ""))
    if let data = try? JSONEncoder().encode(cfg) {
      try? data.write(to: DownloadManager.configFile)
    }
    return cfg
  }

  private func saveConfig(_ cfg: TrickleBarConfig) {
    if let data = try? JSONEncoder().encode(cfg) {
      try? data.write(to: DownloadManager.configFile)
    }
  }

  // Read existing config — used by CLI path
  static func readConfig() -> TrickleBarConfig? {
    guard let data = try? Data(contentsOf: configFile),
      let cfg = try? JSONDecoder().decode(TrickleBarConfig.self, from: data)
    else { return nil }
    return cfg
  }

  // MARK: - Free port via OS assignment

  private func findFreePort() -> Int {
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

  // MARK: - aria2c process

  private func launchAria2c(_ cfg: TrickleBarConfig, completion: @escaping () -> Void) {
    guard let aria2cPath = Aria2Binary.resolve(customPath: cfg.aria2cPath),
      FileManager.default.isExecutableFile(atPath: aria2cPath)
    else {
      fputs("tricklebar: aria2c not found — install it via 'brew install aria2'\n", stderr)
      setDaemonState(.missingBinary)
      return
    }
    var args = [
      "--enable-rpc=true",
      "--rpc-listen-all=false",
      "--rpc-listen-port=\(cfg.port)",
      "--rpc-secret=\(cfg.secret)",
      "--continue=true",
      "--dir=\(cfg.resolvedDownloadDir)",
      "--save-session=\(DownloadManager.sessionFile.path)",
      "--save-session-interval=30",
      "--file-allocation=none",
      "--auto-file-renaming=true",
      "--max-concurrent-downloads=\(cfg.resolvedMaxConcurrent)",
      "--max-overall-download-limit=\(cfg.resolvedSpeedLimit)",
      "--log=\(DownloadManager.logFile.path)",
      "--log-level=notice",
      "--async-dns=false",
    ]
    if FileManager.default.fileExists(atPath: DownloadManager.sessionFile.path) {
      args.append("--input-file=\(DownloadManager.sessionFile.path)")
    }
    // Custom options go last so, for any duplicate key, aria2c honors the user's
    // value over the app default (later command-line occurrence wins).
    args.append(contentsOf: cfg.customOptionArgs)

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: aria2cPath)
    proc.arguments = args
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice

    do {
      try proc.run()
      aria2cBinaryPath = aria2cPath
      aria2cProcess = proc
      waitForDaemonReady(process: proc, deadline: Date().addingTimeInterval(5), completion: completion)
    } catch {
      fputs("tricklebar: failed to launch aria2c: \(error)\n", stderr)
      setDaemonState(.error("Failed to start aria2c: \(error.localizedDescription)"))
    }
  }

  private func waitForDaemonReady(
    process: Process, deadline: Date, completion: @escaping () -> Void
  ) {
    guard let rpc else {
      completion()
      return
    }
    rpc.getVersion { [weak self] alive in
      if alive {
        self?.setDaemonState(.running)
        completion()
      } else if !process.isRunning {
        self?.setDaemonState(
          .error("aria2c exited unexpectedly (code \(process.terminationStatus))."))
        completion()
      } else if Date() >= deadline {
        self?.setDaemonState(.error("Timed out waiting for aria2c to respond."))
        completion()
      } else {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { [weak self] in
          self?.waitForDaemonReady(process: process, deadline: deadline, completion: completion)
        }
      }
    }
  }

  // MARK: - Polling

  func setPopoverOpen(_ open: Bool) {
    guard popoverOpen != open else { return }
    popoverOpen = open
    guard pollTimer != nil else { return }
    updatePollCadence()
    if open { pollOnce() }
  }

  private func startPolling() {
    pollGeneration += 1
    pollInFlight = false
    stoppedPollRequested = true
    pollOnce()
    updatePollCadence()
  }

  private func updatePollCadence() {
    let hasActive = downloads.contains { $0.status == .active }
    let desired = (hasActive || popoverOpen) ? Self.activePollInterval : Self.idlePollInterval
    guard pollTimer == nil || pollInterval != desired else { return }
    pollTimer?.invalidate()
    pollInterval = desired
    let timer = Timer.scheduledTimer(withTimeInterval: desired, repeats: true) { [weak self] _ in
      self?.pollOnce()
    }
    timer.tolerance = desired * 0.2
    pollTimer = timer
  }

  private func pollOnce() {
    guard let rpc, !pollInFlight else { return }
    pollInFlight = true
    let generation = pollGeneration
    var active = downloads.filter { $0.status == .active }
    var waiting = downloads.filter { $0.status == .waiting || $0.status == .paused }
    var stopped = downloads.filter {
      $0.status == .complete || $0.status == .error || $0.status == .removed
    }
    let previousActiveGIDs = Set(active.map(\.gid))
    let shouldPollStopped =
      stoppedPollRequested
      || Date().timeIntervalSince(lastStoppedPollAt) >= Self.stoppedPollInterval
    if shouldPollStopped { stoppedPollRequested = false }

    rpc.pollBatch(includeStopped: shouldPollStopped) { [weak self] batch, _ in
      DispatchQueue.main.async {
        guard let self, self.pollGeneration == generation, self.rpc === rpc else { return }
        self.pollInFlight = false
        let activeSucceeded = batch?.active != nil
        let waitingSucceeded = batch?.waiting != nil
        let stoppedSucceeded = batch?.stopped != nil
        if let d = batch?.active { active = d }
        if let d = batch?.waiting { waiting = d }
        if let d = batch?.stopped { stopped = d }

        if stoppedSucceeded {
          self.lastStoppedPollAt = Date()
        } else if shouldPollStopped {
          self.stoppedPollRequested = true
        }
        guard activeSucceeded || waitingSucceeded || stoppedSucceeded else {
          self.consecutivePollFailures += 1
          if self.consecutivePollFailures >= 2, self.daemonState == .running {
            self.setDaemonState(.error("Lost connection to aria2c."))
          }
          return
        }
        self.consecutivePollFailures = 0
        let stateChanged = self.daemonState != .running
        if stateChanged { self.daemonState = .running }

        let successfulGIDs = Set(
          (activeSucceeded ? active : []).map(\.gid)
            + (waitingSucceeded ? waiting : []).map(\.gid)
            + (stoppedSucceeded ? stopped : []).map(\.gid)
        )
        if !activeSucceeded { active.removeAll { successfulGIDs.contains($0.gid) } }
        if !waitingSucceeded { waiting.removeAll { successfulGIDs.contains($0.gid) } }
        if !stoppedSucceeded { stopped.removeAll { successfulGIDs.contains($0.gid) } }

        let currentGIDs = Set(active.map(\.gid) + stopped.map(\.gid))
        let needsTransitionRefresh =
          activeSucceeded
          && !previousActiveGIDs.subtracting(currentGIDs).isEmpty
        if needsTransitionRefresh { self.stoppedPollRequested = true }

        var seenGIDs = Set<String>()
        let updatedDownloads = Array(
          (active + waiting + stopped).reversed().filter {
            seenGIDs.insert($0.gid).inserted
          }.reversed())
        let changed =
          !self.hasDeliveredInitialUpdate || stateChanged || updatedDownloads != self.downloads
        self.downloads = updatedDownloads
        self.hasDeliveredInitialUpdate = true
        self.updatePollCadence()
        self.runDueOnDoneScripts()
        if changed { self.onUpdate?() }
        if needsTransitionRefresh && !shouldPollStopped { self.pollOnce() }
      }
    }
  }

  // MARK: - on_done scripts

  private func runDueOnDoneScripts() {
    for (download, script) in Self.onDoneStore.takeDue(for: downloads) {
      runOnDoneScript(script, for: download)
    }
  }

  private func runOnDoneScript(_ path: String, for download: Download) {
    let expandedPath = (path as NSString).expandingTildeInPath
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: expandedPath)
    proc.arguments = [
      download.status.rawValue, download.primaryFilePath ?? "", download.gid,
      download.primaryURI ?? "",
    ]
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = pipe

    do {
      try proc.run()
    } catch {
      let message = "Failed to launch on_done script '\(path)': \(error.localizedDescription)"
      DispatchQueue.main.async { [weak self] in
        self?.onScriptFailure?(download.displayName, message)
      }
      return
    }

    DispatchQueue.global().async { [weak self] in
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      proc.waitUntilExit()
      guard proc.terminationStatus != 0 else { return }
      let output = String(data: data, encoding: .utf8) ?? ""
      DispatchQueue.main.async {
        self?.onScriptFailure?(download.displayName, output.isEmpty ? "(no output)" : output)
      }
    }
  }

  // MARK: - Actions

  func addDownload(
    urls: [String], options: [String: Any] = [:], onDone: String? = nil,
    completion: @escaping (String?, Error?) -> Void
  ) {
    rpc?.addUri(urls: urls, options: options) { [weak self] gid, err in
      DispatchQueue.main.async {
        if let gid, let onDone { Self.onDoneStore.register(gid: gid, script: onDone) }
        self?.persistSession()
        self?.pollOnce()
        completion(gid, err)
      }
    }
  }

  func pause(gid: String) {
    rpc?.pause(gid: gid) { [weak self] _ in
      self?.persistSession()
      DispatchQueue.main.async { self?.pollOnce() }
    }
  }

  func resume(gid: String) {
    rpc?.unpause(gid: gid) { [weak self] _ in
      self?.persistSession()
      DispatchQueue.main.async { self?.pollOnce() }
    }
  }
  func cancel(gid: String) {
    rpc?.remove(gid: gid) { [weak self] error in
      self?.persistSession()
      if error == nil {
        Self.onDoneStore.remove(gid: gid)
        self?.requestStoppedPoll()
      }
    }
  }

  func removeResult(gid: String) {
    guard !retryingGIDs.contains(gid) else { return }
    discardResult(gid: gid)
  }

  private func discardResult(gid: String, completion: (() -> Void)? = nil) {
    rpc?.removeResult(gid: gid) { [weak self] error in
      DispatchQueue.main.async {
        if error == nil {
          Self.onDoneStore.remove(gid: gid)
          self?.persistSession()
        }
        self?.requestStoppedPoll()
        completion?()
      }
    }
  }

  func pauseAll() {
    rpc?.pauseAll { [weak self] _ in
      self?.persistSession()
      DispatchQueue.main.async { self?.pollOnce() }
    }
  }

  func resumeAll() {
    rpc?.unpauseAll { [weak self] _ in
      self?.persistSession()
      DispatchQueue.main.async { self?.pollOnce() }
    }
  }

  func moveInQueue(gid: String, move: QueueMove) {
    let args = move.args
    rpc?.changePosition(gid: gid, pos: args.pos, how: args.how) { [weak self] _ in
      self?.persistSession()
      DispatchQueue.main.async { self?.pollOnce() }
    }
  }

  func setSpeedLimit(_ limit: String) {
    let normalized = limit.trimmingCharacters(in: .whitespaces)
    let effective = normalized.isEmpty ? "0" : normalized
    var cfg = config ?? loadOrCreateConfig()
    cfg.maxDownloadLimit = effective == "0" ? nil : effective
    saveConfig(cfg)
    config = cfg
    rpc?.changeGlobalOption(["max-overall-download-limit": effective]) { _ in }
    onUpdate?()
  }

  func moveToTrash(download: Download) {
    if let path = download.primaryFilePath {
      let fm = FileManager.default
      if fm.fileExists(atPath: path) {
        try? fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
      }
      let controlPath = path + ".aria2"
      if fm.fileExists(atPath: controlPath) {
        try? fm.removeItem(atPath: controlPath)
      }
    }
    switch download.status {
    case .active, .paused, .waiting:
      cancel(gid: download.gid)
    case .complete, .error, .removed:
      removeResult(gid: download.gid)
    }
  }

  func retryDaemon() {
    consecutivePollFailures = 0
    setDaemonState(.starting)
    restartDaemon()
  }

  func clearCompleted() {
    for dl in downloads where dl.status == .complete {
      removeResult(gid: dl.gid)
    }
  }

  // Flush the session so the on-disk state reflects the latest action.
  private func persistSession() { rpc?.saveSession { _ in } }

  private func requestStoppedPoll() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.stoppedPollRequested = true
      self.pollOnce()
    }
  }

  // MARK: - Settings

  // Persist edited settings and apply them: dir + max-concurrent take effect
  // instantly via changeGlobalOption; binary and custom option changes relaunch
  // the daemon (downloads resume via session + --continue).
  func applySettings(
    downloadDir: String?, maxConcurrent: Int, customOptions: String?, aria2cPath: String?
  ) {
    let previousCustom = config?.customOptions ?? ""
    let previousBinary = config?.aria2cPath
    var cfg = config ?? loadOrCreateConfig()
    cfg.downloadDir = downloadDir
    cfg.maxConcurrentDownloads = maxConcurrent
    cfg.customOptions = customOptions
    cfg.aria2cPath = aria2cPath
    saveConfig(cfg)
    config = cfg

    rpc?.changeGlobalOption([
      "dir": cfg.resolvedDownloadDir,
      "max-concurrent-downloads": String(cfg.resolvedMaxConcurrent),
    ]) { _ in }

    if (customOptions ?? "") != previousCustom || aria2cPath != previousBinary {
      restartDaemon()
    }
  }

  private func restartDaemon() {
    guard let cfg = config else { return }
    pollTimer?.invalidate()
    pollTimer = nil
    pollInterval = 0
    pollGeneration += 1
    pollInFlight = false
    rpc?.saveSessionSync()
    let previousProcess = aria2cProcess
    if let previousProcess, previousProcess.isRunning {
      previousProcess.terminate()
    } else {
      // A daemon recovered after an app crash has no Process handle.
      _ = try? rpc?.callSync(method: "aria2.forceShutdown", params: [])
    }
    aria2cProcess = nil
    let currentRPC = rpc
    DispatchQueue.global().async { [weak self] in
      if let previousProcess {
        previousProcess.waitUntilExit()
      } else if let currentRPC {
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline,
          (try? currentRPC.callSync(method: "aria2.getVersion", params: [])) != nil
        {
          Thread.sleep(forTimeInterval: 0.05)
        }
      }
      self?.launchAria2c(cfg) {
        DispatchQueue.main.async { self?.startPolling() }
      }
    }
  }

  func retry(download: Download) {
    guard let rpc, let urls = download.files.first?.uris, !urls.isEmpty,
      retryingGIDs.insert(download.gid).inserted
    else { return }

    let gid = download.gid
    rpc.getRetryOptions(gid: gid) { [weak self] options, error in
      DispatchQueue.main.async {
        guard let self else { return }
        guard let options else {
          self.retryFailed(gid: gid, error: error)
          return
        }

        // Keep the failed result and its callback until aria2 accepts the replacement.
        let script = Self.onDoneStore.script(for: gid)
        self.addDownload(urls: urls, options: options, onDone: script) { newGID, error in
          guard newGID != nil else {
            self.retryFailed(gid: gid, error: error)
            return
          }
          self.discardResult(gid: gid) { self.retryingGIDs.remove(gid) }
        }
      }
    }
  }

  private func retryFailed(gid: String, error: Error?) {
    retryingGIDs.remove(gid)
    let message = (error ?? RPCError.unexpectedResult).localizedDescription
    fputs("tricklebar: could not retry download \(gid): \(message)\n", stderr)
  }
}
