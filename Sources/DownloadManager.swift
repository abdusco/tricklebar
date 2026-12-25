import Combine
import Foundation

@MainActor
final class DownloadManager: ObservableObject {
  @Published private(set) var downloads: [Download] = []
  @Published private(set) var daemonState: DaemonState = .starting
  @Published private(set) var speedLimit: String = "0"

  private(set) var config: TrickleBarConfig?
  var aria2cBinaryPath: String? { daemon.binaryPath }

  // Called on the main thread with (download display name, combined stdout+stderr)
  // when an on_done script exits non-zero.
  var onScriptFailure: ((String, String) -> Void)?

  private let daemon = Aria2Daemon()
  private var rpc: Aria2RPC?
  private var lifecycleTask: Task<Void, Never>?
  private var lifecycleGeneration = 0
  private var pollTimer: Timer?
  private var pollInterval: TimeInterval = 0
  private var popoverOpen = false
  private var hasDeliveredInitialUpdate = false
  private var pollInFlight = false
  private var pollPending = false
  private var pollGeneration = 0
  private var consecutivePollFailures = 0
  private var stoppedPollRequested = true
  private var lastStoppedPollAt = Date.distantPast
  private var retryingGIDs = Set<String>()

  private static let activePollInterval: TimeInterval = 1.0
  private static let idlePollInterval: TimeInterval = 5.0
  private static let stoppedPollInterval: TimeInterval = 15

  static let onDoneStore = OnDoneStore(
    file: Aria2Daemon.dataDir.appendingPathComponent("on_done.json"))
  nonisolated static var logFile: URL { Aria2Daemon.logFile }
  nonisolated static func readConfig() -> TrickleBarConfig? { Aria2Daemon.readConfig() }

  // MARK: - Derived state

  var hasActiveDownloads: Bool { downloads.contains { $0.status == .active } }
  var hasPausedDownloads: Bool { downloads.contains { $0.status == .paused } }
  var isSpeedLimited: Bool { speedLimit != "0" && !speedLimit.isEmpty }
  var defaultDownloadDir: String {
    config?.resolvedDownloadDir ?? TrickleBarConfig.defaultDownloadDir
  }

  // MARK: - State machine helpers

  nonisolated static func shouldPoll(for state: DaemonState) -> Bool {
    switch state {
    case .missingBinary: return false
    case .starting, .running, .error: return true
    }
  }

  nonisolated static func shouldRestartDaemon(
    previousCustom: String,
    newCustom: String,
    previousBinary: String?,
    newBinary: String?,
    daemonState: DaemonState
  ) -> Bool {
    newCustom != previousCustom || newBinary != previousBinary || daemonState != .running
  }

  nonisolated static func needsStoppedTransitionRefresh(
    previousActiveGIDs: Set<String>,
    activeOK: Bool,
    active: [Download],
    waiting: [Download],
    stopped: [Download]
  ) -> Bool {
    guard activeOK else { return false }
    let currentGIDs = Set(active.map(\.gid) + waiting.map(\.gid) + stopped.map(\.gid))
    return !previousActiveGIDs.subtracting(currentGIDs).isEmpty
  }

  // MARK: - Lifecycle

  func start() {
    lifecycleTask?.cancel()
    lifecycleGeneration += 1
    let gen = lifecycleGeneration
    stopPolling()

    Aria2Daemon.ensureDirectories()
    let cfg = Aria2Daemon.loadOrCreateConfig()
    config = cfg
    speedLimit = cfg.resolvedSpeedLimit
    daemon.refreshResolvedBinary(customPath: cfg.aria2cPath)
    setDaemonState(.starting)

    let rpc = Aria2RPC(port: cfg.port, secret: cfg.secret)
    self.rpc = rpc

    lifecycleTask = Task { [weak self] in
      guard let self else { return }
      let state: DaemonState
      if await rpc.isAlive() {
        state = .running
      } else {
        guard self.lifecycleGeneration == gen, !Task.isCancelled else { return }
        state = await self.daemon.launch(config: cfg, rpc: rpc)
      }
      guard self.lifecycleGeneration == gen, !Task.isCancelled else { return }
      self.setDaemonState(state)
      if Self.shouldPoll(for: state) {
        self.startPolling()
      }
    }
  }

  func stop() {
    lifecycleTask?.cancel()
    lifecycleTask = nil
    lifecycleGeneration += 1
    stopPolling()
    daemon.beginShutdownSync(rpc: rpc)
  }

  private func setDaemonState(_ state: DaemonState) {
    guard daemonState != state else { return }
    daemonState = state
  }

  // MARK: - Polling

  func setPopoverOpen(_ open: Bool) {
    guard popoverOpen != open else { return }
    popoverOpen = open
    guard pollTimer != nil else { return }
    updatePollCadence()
    if open { pollOnce() }
  }

  private func stopPolling() {
    pollTimer?.invalidate()
    pollTimer = nil
    pollInterval = 0
    pollGeneration += 1
    pollInFlight = false
    pollPending = false
  }

  private func startPolling() {
    pollGeneration += 1
    pollInFlight = false
    pollPending = false
    stoppedPollRequested = true
    pollOnce()
    updatePollCadence()
  }

  private func updatePollCadence() {
    let desired = (hasActiveDownloads || popoverOpen) ? Self.activePollInterval : Self.idlePollInterval
    guard pollTimer == nil || pollInterval != desired else { return }
    pollTimer?.invalidate()
    pollInterval = desired
    let timer = Timer.scheduledTimer(withTimeInterval: desired, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in self?.pollOnce() }
    }
    timer.tolerance = desired * 0.2
    pollTimer = timer
  }

  private func pollOnce() {
    guard let rpc else { return }
    if pollInFlight {
      pollPending = true
      return
    }
    pollInFlight = true
    pollPending = false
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

    Task { [weak self] in
      let batch = try? await rpc.pollBatch(includeStopped: shouldPollStopped)
      guard let self, self.pollGeneration == generation, self.rpc === rpc else { return }
      self.pollInFlight = false

      let activeOK = batch?.active != nil
      let waitingOK = batch?.waiting != nil
      let stoppedOK = batch?.stopped != nil
      if let d = batch?.active { active = d }
      if let d = batch?.waiting { waiting = d }
      if let d = batch?.stopped { stopped = d }

      if stoppedOK {
        self.lastStoppedPollAt = Date()
      } else if shouldPollStopped {
        self.stoppedPollRequested = true
      }

      guard activeOK || waitingOK || stoppedOK else {
        self.consecutivePollFailures += 1
        if self.consecutivePollFailures >= 2, self.daemonState == .running {
          self.setDaemonState(.error("Lost connection to aria2c."))
        }
        return
      }
      self.consecutivePollFailures = 0
      if self.daemonState != .running { self.daemonState = .running }

      let freshGIDs = Set(
        (activeOK ? active : []).map(\.gid)
          + (waitingOK ? waiting : []).map(\.gid)
          + (stoppedOK ? stopped : []).map(\.gid)
      )
      if !activeOK { active.removeAll { freshGIDs.contains($0.gid) } }
      if !waitingOK { waiting.removeAll { freshGIDs.contains($0.gid) } }
      if !stoppedOK { stopped.removeAll { freshGIDs.contains($0.gid) } }

      let needsTransitionRefresh = Self.needsStoppedTransitionRefresh(
        previousActiveGIDs: previousActiveGIDs,
        activeOK: activeOK,
        active: active,
        waiting: waiting,
        stopped: stopped
      )
      if needsTransitionRefresh { self.stoppedPollRequested = true }

      var seenGIDs = Set<String>()
      let updated = Array(
        (active + waiting + stopped).reversed().filter { seenGIDs.insert($0.gid).inserted }
          .reversed()
      )
      if !self.hasDeliveredInitialUpdate || updated != self.downloads {
        self.downloads = updated
      }
      self.hasDeliveredInitialUpdate = true
      self.updatePollCadence()
      self.runDueOnDoneScripts()
      let shouldFollowUp = self.pollPending || (needsTransitionRefresh && !shouldPollStopped)
      self.pollPending = false
      if shouldFollowUp { self.pollOnce() }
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
      onScriptFailure?(
        download.displayName,
        "Failed to launch on_done script '\(path)': \(error.localizedDescription)")
      return
    }

    DispatchQueue.global().async { [weak self] in
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      proc.waitUntilExit()
      guard proc.terminationStatus != 0 else { return }
      let output = String(data: data, encoding: .utf8) ?? ""
      Task { @MainActor [weak self] in
        self?.onScriptFailure?(download.displayName, output.isEmpty ? "(no output)" : output)
      }
    }
  }

  // MARK: - Actions

  private func performRPCAction(_ action: @escaping (Aria2RPC) async throws -> Void) {
    guard let rpc else { return }
    Task { [weak self] in
      _ = try? await action(rpc)
      await rpc.saveSession()
      self?.pollOnce()
    }
  }

  func addDownload(
    urls: [String], options: [String: Any] = [:], onDone: String? = nil
  ) async throws -> String {
    guard let rpc else { throw RPCError.noConfig }
    let gid = try await rpc.addUri(urls: urls, options: options)
    if let onDone { Self.onDoneStore.register(gid: gid, script: onDone) }
    await rpc.saveSession()
    pollOnce()
    return gid
  }

  func pause(gid: String) { performRPCAction { try await $0.pause(gid: gid) } }
  func resume(gid: String) { performRPCAction { try await $0.unpause(gid: gid) } }
  func pauseAll() { performRPCAction { try await $0.pauseAll() } }
  func resumeAll() { performRPCAction { try await $0.unpauseAll() } }

  func moveInQueue(gid: String, move: QueueMove) {
    let args = move.args
    performRPCAction { try await $0.changePosition(gid: gid, pos: args.pos, how: args.how) }
  }

  func cancel(gid: String) {
    guard let rpc else { return }
    Task { [weak self] in
      do {
        try await rpc.remove(gid: gid)
        Self.onDoneStore.remove(gid: gid)
        await rpc.saveSession()
        self?.requestStoppedPoll()
      } catch {
        await rpc.saveSession()
      }
    }
  }

  func removeResult(gid: String) {
    guard !retryingGIDs.contains(gid) else { return }
    Task { [weak self] in await self?.discardResult(gid: gid) }
  }

  private func discardResult(gid: String) async {
    guard let rpc else { return }
    if (try? await rpc.removeResult(gid: gid)) != nil {
      Self.onDoneStore.remove(gid: gid)
      await rpc.saveSession()
    }
    requestStoppedPoll()
  }

  func setSpeedLimit(_ limit: String) {
    let normalized = limit.trimmingCharacters(in: .whitespaces)
    let effective = normalized.isEmpty ? "0" : normalized
    var cfg = config ?? Aria2Daemon.loadOrCreateConfig()
    cfg.maxDownloadLimit = effective == "0" ? nil : effective
    Aria2Daemon.saveConfig(cfg)
    config = cfg
    speedLimit = effective
    if let rpc {
      Task { _ = try? await rpc.changeGlobalOption(["max-overall-download-limit": effective]) }
    }
  }

  func moveToTrash(download: Download) {
    guard !retryingGIDs.contains(download.gid) else { return }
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

  func clearCompleted() {
    for dl in downloads where dl.status == .complete { removeResult(gid: dl.gid) }
  }

  func clearFailed() {
    for dl in downloads where dl.status == .error { removeResult(gid: dl.gid) }
  }

  func retryDaemon() {
    consecutivePollFailures = 0
    setDaemonState(.starting)
    restartDaemon()
  }

  func retry(download: Download) {
    guard let rpc, let urls = download.files.first?.uris, !urls.isEmpty,
      retryingGIDs.insert(download.gid).inserted
    else { return }

    let gid = download.gid
    Task { [weak self] in
      guard let self else { return }
      defer { self.retryingGIDs.remove(gid) }
      do {
        let options = try await rpc.getRetryOptions(gid: gid)
        // Keep the failed result and its callback until aria2 accepts the replacement.
        let script = Self.onDoneStore.script(for: gid)
        let newGID = try await rpc.addUri(urls: urls, options: options)
        if let script { Self.onDoneStore.register(gid: newGID, script: script) }
        await rpc.saveSession()
        await self.discardResult(gid: gid)
      } catch {
        fputs(
          "tricklebar: could not retry download \(gid): \(error.localizedDescription)\n", stderr)
      }
    }
  }

  private func requestStoppedPoll() {
    stoppedPollRequested = true
    pollOnce()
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
    var cfg = config ?? Aria2Daemon.loadOrCreateConfig()
    cfg.downloadDir = downloadDir
    cfg.maxConcurrentDownloads = maxConcurrent
    cfg.customOptions = customOptions
    cfg.aria2cPath = aria2cPath
    Aria2Daemon.saveConfig(cfg)
    config = cfg

    if let rpc {
      Task {
        _ = try? await rpc.changeGlobalOption([
          "dir": cfg.resolvedDownloadDir,
          "max-concurrent-downloads": String(cfg.resolvedMaxConcurrent),
        ])
      }
    }

    if Self.shouldRestartDaemon(
      previousCustom: previousCustom,
      newCustom: customOptions ?? "",
      previousBinary: previousBinary,
      newBinary: aria2cPath,
      daemonState: daemonState
    ) {
      restartDaemon()
    }
  }

  private func restartDaemon() {
    guard let cfg = config else { return }
    lifecycleTask?.cancel()
    lifecycleGeneration += 1
    let gen = lifecycleGeneration
    stopPolling()
    setDaemonState(.starting)
    let currentRPC = rpc
    lifecycleTask = Task { [weak self] in
      guard let self else { return }
      await self.daemon.shutdownAndWait(rpc: currentRPC)
      guard self.lifecycleGeneration == gen, !Task.isCancelled, let rpc = self.rpc else { return }
      let state = await self.daemon.launch(config: cfg, rpc: rpc)
      guard self.lifecycleGeneration == gen, !Task.isCancelled else { return }
      self.setDaemonState(state)
      if Self.shouldPoll(for: state) {
        self.startPolling()
      }
    }
  }
}
