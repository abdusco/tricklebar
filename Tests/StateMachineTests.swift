import AppKit
import Foundation

// Regression tests for TrickleBar's state machines (Issues 1-5 in STATE_MACHINES.md).
@main
struct StateMachineTests {
  @MainActor
  static func main() {
    testDaemonRestartAndPollingRules()
    testStoppedTransitionRefresh()
    testURLRequestQueueAcrossRestarts()
    testPopoverTooltipAndAddSession()
    print("Passed all state machine regression tests.")
  }

  private static func testDaemonRestartAndPollingRules() {
    // Issue 1B: saving Settings while daemon is missingBinary or error must restart
    // even if aria2cPath (nil) and customOptions ("") did not change.
    precondition(
      DownloadManager.shouldRestartDaemon(
        previousCustom: "", newCustom: "", previousBinary: nil, newBinary: nil,
        daemonState: .missingBinary))
    precondition(
      DownloadManager.shouldRestartDaemon(
        previousCustom: "", newCustom: "", previousBinary: nil, newBinary: nil,
        daemonState: .error("Lost connection")))
    precondition(
      !DownloadManager.shouldRestartDaemon(
        previousCustom: "", newCustom: "", previousBinary: nil, newBinary: nil,
        daemonState: .running))
    precondition(
      DownloadManager.shouldRestartDaemon(
        previousCustom: "", newCustom: "--split=8", previousBinary: nil, newBinary: nil,
        daemonState: .running))
    precondition(
      DownloadManager.shouldRestartDaemon(
        previousCustom: "", newCustom: "", previousBinary: nil, newBinary: "/custom/aria2c",
        daemonState: .running))

    // Issue 1C: never poll when binary is missing.
    precondition(!DownloadManager.shouldPoll(for: .missingBinary))
    precondition(DownloadManager.shouldPoll(for: .running))
    precondition(DownloadManager.shouldPoll(for: .error("transient")))
  }

  private static func testStoppedTransitionRefresh() {
    let dl1Active = makeDownload(gid: "1", status: .active, name: "a.zip")
    let dl1Paused = makeDownload(gid: "1", status: .paused, name: "a.zip")
    let dl1Done = makeDownload(gid: "1", status: .complete, name: "a.zip")

    // Issue 2B: active -> paused (in waiting list) must NOT trigger a stopped refresh.
    precondition(
      !DownloadManager.needsStoppedTransitionRefresh(
        previousActiveGIDs: ["1"], activeOK: true, active: [], waiting: [dl1Paused], stopped: []))

    // Active download still active -> no refresh.
    precondition(
      !DownloadManager.needsStoppedTransitionRefresh(
        previousActiveGIDs: ["1"], activeOK: true, active: [dl1Active], waiting: [], stopped: []))

    // Active download already present in stopped -> no extra refresh.
    precondition(
      !DownloadManager.needsStoppedTransitionRefresh(
        previousActiveGIDs: ["1"], activeOK: true, active: [], waiting: [], stopped: [dl1Done]))

    // Active download vanished from active/waiting/stopped -> needs stopped refresh.
    precondition(
      DownloadManager.needsStoppedTransitionRefresh(
        previousActiveGIDs: ["1"], activeOK: true, active: [], waiting: [], stopped: []))

    // Failed active poll -> no transition refresh.
    precondition(
      !DownloadManager.needsStoppedTransitionRefresh(
        previousActiveGIDs: ["1"], activeOK: false, active: [], waiting: [], stopped: []))
  }

  private static func testURLRequestQueueAcrossRestarts() {
    var queue = URLRequestQueue()
    let req1 = DownloadURLRequest(url: URL(string: "tricklebar://add-download?url=https://a.test/1")!)!
    let req2 = DownloadURLRequest(url: URL(string: "tricklebar://add-download?url=https://a.test/2")!)!
    let req3 = DownloadURLRequest(url: URL(string: "tricklebar://add-download?url=https://a.test/3")!)!

    // Cold launch: queued until daemon is running.
    precondition(queue.receive(req1).isEmpty)
    precondition(queue.pending.count == 1)

    let flushed1 = queue.setDaemonRunning(true)
    precondition(flushed1.map(\.urls) == [req1.urls])
    precondition(queue.pending.isEmpty)

    // While running: dispatched immediately.
    precondition(queue.receive(req2).map(\.urls) == [req2.urls])

    // Issue 3A: daemon restarts or errors -> must queue again instead of dropping.
    precondition(queue.setDaemonRunning(false).isEmpty)
    precondition(queue.receive(req3).isEmpty)
    precondition(queue.pending.count == 1)

    let flushed2 = queue.setDaemonRunning(true)
    precondition(flushed2.map(\.urls) == [req3.urls])
    precondition(queue.pending.isEmpty)
  }

  @MainActor
  private static func testPopoverTooltipAndAddSession() {
    let state = PopoverState()
    let initialSession = state.addPanelSession

    // Issue 5A: opening and closing increments session so stale submits cannot mutate UI.
    state.toggleAddDownload()
    precondition(state.isAddingDownload)
    precondition(state.addPanelSession == initialSession + 1)
    let openSession = state.addPanelSession
    state.closeAddDownload()
    precondition(!state.isAddingDownload)
    precondition(state.addPanelSession == openSession + 1)

    // Issue 5B: resize and download removal clear hoveredTooltip.
    let dl = makeDownload(gid: "1", status: .active, name: "very-long-filename.tar.gz")
    state.hoveredTooltip = (text: dl.displayName, frame: CGRect(x: 0, y: 100, width: 200, height: 16))
    state.pruneTooltip(for: [dl])
    precondition(state.hoveredTooltip != nil)
    state.pruneTooltip(for: [])
    precondition(state.hoveredTooltip == nil)

    state.hoveredTooltip = (text: dl.displayName, frame: CGRect(x: 0, y: 100, width: 200, height: 16))
    state.setCustomSize(width: 500, height: 400, persist: false)
    precondition(state.hoveredTooltip == nil)

    state.hoveredTooltip = (text: dl.displayName, frame: CGRect(x: 0, y: 100, width: 200, height: 16))
    state.resetCustomSize()
    precondition(state.hoveredTooltip == nil)
  }

  private static func makeDownload(gid: String, status: DownloadStatus, name: String) -> Download {
    Download(
      gid: gid, status: status, totalLength: 100, completedLength: 50, downloadSpeed: 10,
      dir: "/tmp",
      files: [DownloadFile(path: "/tmp/\(name)", length: 100, completedLength: 50, uris: [])],
      errorCode: nil, errorMessage: nil, torrentName: nil)
  }
}
