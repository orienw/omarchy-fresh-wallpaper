import QtQuick
import Quickshell

ShellRoot {
  id: root

  property bool finished: false
  readonly property string existingWallpaperPath: Quickshell.env("FRESH_WALLPAPER_TEST_IMAGE")

  function fail(message) {
    console.error("TEST FAILURE:", message)
    finished = true
    Qt.quit()
  }

  QtObject {
    id: fakeShell

    property var savedSettings: null
    property bool acceptWrites: true
    property int updateCalls: 0
    property var shellConfig: ({
      bar: {
        layout: {
          left: [],
          center: [],
          right: [{
            id: "io.github.orienw.fresh-wallpaper",
            intervalMinutes: 43200,
            runOnStart: false
          }]
        }
      },
      plugins: []
    })

    function updateEntryInline(pluginId, settings) {
      updateCalls++
      if (!acceptWrites) return false
      savedSettings = settings
      var copy = JSON.parse(JSON.stringify(shellConfig))
      var entry = { id: pluginId }
      for (var key in settings) if (key !== "id") entry[key] = settings[key]
      copy.bar.layout.right[0] = entry
      shellConfig = copy
      return true
    }
  }

  Component.onCompleted: {
    var apiUrl = Quickshell.env("FRESH_WALLPAPER_TEST_SHELL_API")
    if (apiUrl !== "") shellLoader.setSource(apiUrl, {pluginId: "io.github.orienw.fresh-wallpaper"})
    else serviceLoader.active = true
  }

  Loader {
    id: shellLoader
    onLoaded: {
      item.barConfig = Qt.binding(function() { return fakeShell.shellConfig.bar })
      item._updateSettings = function(pluginId, settings) {
        return fakeShell.updateEntryInline(pluginId, settings)
      }
      serviceLoader.active = true
    }
  }

  Loader {
    id: serviceLoader
    active: false
    source: Quickshell.env("FRESH_WALLPAPER_TEST_SERVICE_URL")
    onLoaded: {
      item.currentBackgroundLink = Quickshell.env("FRESH_WALLPAPER_TEST_BACKGROUND")
      item.shell = shellLoader.item || fakeShell
      item.manifest = {id: "io.github.orienw.fresh-wallpaper"}
      checkTimer.start()
    }
  }

  Timer {
    id: checkTimer
    interval: 250
    repeat: false
    onTriggered: {
      var service = serviceLoader.item
      if (!service || !service.initialized) {
        root.fail("service did not initialize")
        return
      }
      if (service.intervalMinutes !== 43200) {
        root.fail("monthly preset was not loaded")
        return
      }
      // A widget that never loads, like one in the tray section with no tray on
      // the bar, leaves the service to find its settings on its own.
      var savedConfig = fakeShell.shellConfig
      var sections = ["centerBegin", "centerEnd", "tray"]
      for (var s = 0; s < sections.length; s++) {
        var movedConfig = {bar: {layout: {left: [], center: [], right: []}}, plugins: []}
        movedConfig.bar.layout[sections[s]] = [{
          id: "io.github.orienw.fresh-wallpaper",
          intervalMinutes: 10080,
          runOnStart: false
        }]
        fakeShell.shellConfig = movedConfig
        if (service.intervalMinutes !== 10080) {
          root.fail("settings were not found in the " + sections[s] + " section")
          return
        }
      }
      fakeShell.shellConfig = savedConfig
      if (service.intervalMinutes !== 43200) {
        root.fail("settings did not follow the widget back to its section")
        return
      }
      if (service.runOnStart || service.lastTrigger !== "") {
        root.fail("change on start was not off by default")
        return
      }
      if (service.currentWallpaper.path !== root.existingWallpaperPath) {
        root.fail("existing wallpaper state was not loaded before startup resolved")
        return
      }
      if (service.initialRefreshTrigger(false, false) !== "first-run"
          || service.initialRefreshTrigger(true, false) !== ""
          || service.initialRefreshTrigger(true, true) !== "startup") {
        root.fail("initial refresh behavior is incorrect")
        return
      }
      if (service.scheduleChunkMs !== 60 * 1000) {
        root.fail("schedule wake interval is not suspend-safe")
        return
      }
      if (service.networkWaitSeconds("first-run") !== 60
          || service.networkWaitSeconds("schedule") !== 60
          || service.networkWaitSeconds("retry") !== 5
          || service.networkWaitSeconds("panel") !== 10) {
        root.fail("network wait is not trigger-specific")
        return
      }

      var remaining = service.scheduledAtMs() - Date.now()
      var monthlyMs = 30 * 24 * 60 * 60000
      if (remaining < monthlyMs - 2000 || remaining > monthlyMs) {
        root.fail("monthly schedule has the wrong duration: " + remaining)
        return
      }

      if (service.nextChangeAtMs !== service.scheduledAtMs()) {
        root.fail("the panel's next change time does not follow the schedule")
        return
      }

      service.lastTrigger = "first-run"
      service.processFailed("synthetic network failure")
      var retryRemaining = service.nextChangeAtMs - Date.now()
      if (retryRemaining < 15 * 60000 - 2000 || retryRemaining > 15 * 60000
          || service.failureNotified || service.shouldNotifyFailure()) {
        root.fail("first-run retry behavior is incorrect: " + retryRemaining)
        return
      }
      service.lastTrigger = "retry"
      if (!service.shouldNotifyFailure()) {
        root.fail("a repeated startup failure would stay silent")
        return
      }
      service.retryAfterMs = 0
      service.consecutiveFailures = 0
      service.failureNotified = false
      service.updateError = ""
      service.currentWallpaper = {changedAt: new Date(Date.now() - monthlyMs).toISOString()}
      service.lastTrigger = "schedule"
      service.processDeferred()
      var deferRemaining = service.scheduledAtMs() - Date.now()
      if (service.lastError !== "" || service.failureNotified
          || deferRemaining < 5000 - 2000 || deferRemaining > 5000) {
        root.fail("an offline automatic update was treated as a visible failure: " + deferRemaining)
        return
      }
      service.pendingStartupTrigger = "first-run"
      service.cancelQueuedFirstRun()
      service.startupResolved = false
      service.currentWallpaper = ({})
      service.resolveStartup(false)
      if (service.pendingStartupTrigger !== "first-run") {
        root.fail("a missing wallpaper did not queue first-run")
        return
      }
      service.statusRead(JSON.stringify({current: {path: root.existingWallpaperPath, changedAt: "2026-08-19T08:22:47Z"}}))
      if (service.pendingStartupTrigger !== "") {
        root.fail("a late wallpaper load did not cancel first-run")
        return
      }
      service.pendingStartupTrigger = "first-run"
      if (service.consumePendingStartupTrigger() !== "") {
        root.fail("first-run still fired after a wallpaper was present")
        return
      }
      service.currentWallpaper = ({})
      service.pendingStartupTrigger = "first-run"
      if (service.consumePendingStartupTrigger() !== "first-run") {
        root.fail("true first-run was cancelled")
        return
      }
      service.retryAfterMs = 0
      service.deferCount = 0
      service.updateError = ""
      service.lastTrigger = ""
      var savedWallpaper = {
        path: root.existingWallpaperPath,
        title: "Saved wallpaper",
        changedAt: new Date().toISOString()
      }
      service.statusRead(JSON.stringify({current: savedWallpaper}))

      service.updateError = "an earlier update failed"
      service.statusRead("{}")
      if (service.statusError === "" || service.lastError !== "an earlier update failed"
          || JSON.stringify(service.currentWallpaper) !== JSON.stringify(savedWallpaper)) {
        root.fail("a failed status hid the update error or discarded the wallpaper")
        return
      }
      service.statusRead(JSON.stringify({current: service.currentWallpaper}))
      if (service.statusError !== "" || service.lastError !== "an earlier update failed") {
        root.fail("status recovery did not preserve the update error")
        return
      }
      service.updateError = ""
      service.statusRead(JSON.stringify({current: null}))
      if (service.statusError !== "" || service.hasCurrentWallpaper()
          || service.currentWallpaper.title !== undefined
          || service.currentWallpaper.changedAt !== undefined) {
        root.fail("a successful empty status retained wallpaper metadata")
        return
      }
      service.statusRead(JSON.stringify({current: savedWallpaper}))

      // A failed read keeps what the panel shows until a status replaces it.
      service.statusRead(JSON.stringify({
        current: savedWallpaper,
        recentCount: 2,
        previousAvailable: true,
        wallpaper: root.existingWallpaperPath,
        hasExternal: true
      }))
      var failedReads = ["", "{}", "not json"]
      for (var f = 0; f < failedReads.length; f++) {
        service.statusRead(failedReads[f])
        if (!service.hasExternalBackground || !service.previousAvailable
            || service.previewWallpaperPath !== root.existingWallpaperPath
            || service.recentCount !== 2) {
          root.fail("a failed status changed what the panel shows")
          return
        }
      }

      service.statusRead(JSON.stringify({current: savedWallpaper, hasExternal: true}))
      if (!service.hasExternalBackground) {
        root.fail("an outside background was not reported")
        return
      }
      // A high-DPI companion hides the preview without making the wallpaper look missing.
      service.statusRead(JSON.stringify({current: savedWallpaper, wallpaper: "", cached: true}))
      if (service.previewWallpaperPath !== "" || !service.hasCurrentWallpaper()) {
        root.fail("a wallpaper with a high-DPI companion was previewed or dropped")
        return
      }
      service.statusRead(JSON.stringify({current: savedWallpaper}))
      if (service.hasExternalBackground) {
        root.fail("a replaced outside background stayed reported")
        return
      }

      if (service.normalizedInterval(525601) !== 525600) {
        root.fail("custom interval maximum was not enforced")
        return
      }
      if (service.setIntervalMinutes("43200") !== "43200"
          || service.setRunOnStart("false") !== "false"
          || fakeShell.updateCalls !== 0) {
        root.fail("idempotent settings were treated as failed writes")
        return
      }

      fakeShell.acceptWrites = false
      if (service.setIntervalMinutes("525600").indexOf("error:") !== 0
          || fakeShell.updateCalls !== 1) {
        root.fail("a rejected setting write was reported as successful")
        return
      }
      fakeShell.acceptWrites = true
      if (service.setIntervalMinutes("525600") !== "525600"
          || !fakeShell.savedSettings
          || fakeShell.savedSettings.intervalMinutes !== 525600) {
        root.fail("custom interval was not persisted")
        return
      }
      if (service.setIntervalMinutes("525601").indexOf("error:") !== 0) {
        root.fail("out-of-range interval was accepted")
        return
      }
      var malformed = ["", " ", "0.5", "525600.9", "1e3", "-15", "0x20", "abc"]
      for (var m = 0; m < malformed.length; m++) {
        if (service.setIntervalMinutes(malformed[m]).indexOf("error:") !== 0
            || fakeShell.savedSettings.intervalMinutes !== 525600) {
          root.fail("malformed interval was accepted: '" + malformed[m] + "'")
          return
        }
      }
      if (service.normalizedInterval("") !== 1440
          || service.normalizedInterval(" ") !== 1440
          || service.normalizedInterval(0.5) !== 0
          || service.normalizedInterval(90.9) !== 90
          || service.normalizedInterval("0") !== 0) {
        root.fail("a malformed saved interval was not normalized")
        return
      }
      if (service.setCacheLimit("8") !== "8"
          || fakeShell.savedSettings.cacheLimit !== 8
          || service.setCacheLimit("7").indexOf("error:") !== 0
          || service.setCacheLimit("100.9").indexOf("error:") !== 0
          || service.setCacheLimit("").indexOf("error:") !== 0) {
        root.fail("cache limit validation or persistence is incorrect")
        return
      }
      service.currentWallpaper = {changedAt: new Date(Date.now() - 525600 * 60000).toISOString()}
      service.lastTrigger = "schedule"
      service.processDeferred()
      service.lastTrigger = "retry"
      service.processDeferred()
      if (service.retryAfterMs <= Date.now()) {
        root.fail("a due scheduled change did not queue a retry")
        return
      }
      if (service.setIntervalMinutes("0") !== "0" || service.intervalMinutes !== 0) {
        root.fail("manual interval was not persisted")
        return
      }
      if (service.scheduledAtMs() !== 0 || service.statusPayload().nextRunAt !== null) {
        root.fail("switching to Manual retained a scheduled retry")
        return
      }
      service.setIntervalMinutes("15")
      service.lastTrigger = "schedule"
      service.setIntervalMinutes("0")
      service.processDeferred()
      if (service.scheduledAtMs() !== 0) {
        root.fail("a scheduled fetch queued a retry after switching to Manual")
        return
      }
      var userTriggers = ["panel", "manual", "bar"]
      for (var u = 0; u < userTriggers.length; u++) {
        service.setIntervalMinutes("15")
        service.lastTrigger = userTriggers[u]
        service.queueRetry(15 * 60000)
        if (service.retryAfterMs <= Date.now()) {
          root.fail("a user-triggered failure did not queue its automatic-mode retry")
          return
        }
        service.setIntervalMinutes("0")
        if (service.retryAfterMs !== 0 || service.statusPayload().nextRunAt !== null) {
          root.fail("Manual retained a retry from " + userTriggers[u])
          return
        }
      }
      var startupTriggers = ["first-run", "startup"]
      for (var t = 0; t < startupTriggers.length; t++) {
        service.setIntervalMinutes("15")
        service.lastTrigger = startupTriggers[t]
        service.retryAfterMs = 0
        service.deferCount = 0
        service.processDeferred()
        service.setIntervalMinutes("0")
        var manualRetryRemaining = service.scheduledAtMs() - Date.now()
        if (manualRetryRemaining < 5000 - 2000 || manualRetryRemaining > 5000
            || service.statusPayload().nextRunAt === null) {
          root.fail("Manual dropped a retry from " + startupTriggers[t])
          return
        }
      }
      service.retryAfterMs = 0
      service.statusRead(JSON.stringify({current: savedWallpaper, recentCount: 0, previousAvailable: false}))
      if (service.previousAvailable || service.startPrevious().indexOf("error:") !== 0) {
        root.fail("Previous started without any history")
        return
      }
      service.lastTrigger = "previous"
      service.failureNotified = false
      service.processExited(66)
      if (service.lastError !== "" || service.retryAfterMs !== 0 || service.failureNotified) {
        root.fail("Previous with nothing earlier to restore asked for attention")
        return
      }
      service.processExited(1)
      if (service.lastError === "" || service.retryAfterMs !== 0 || service.failureNotified) {
        root.fail("a failed Previous queued a retry or notification")
        return
      }
      service.updateError = ""
      service.recentCount = 0
      service.lastTrigger = ""
      service.armSchedule()

      confirmTimer.start()
    }
  }

  Timer {
    id: confirmTimer
    interval: 1300
    repeat: false
    onTriggered: {
      var service = serviceLoader.item
      if (service.lastTrigger !== "" || service.running) {
        root.fail("existing wallpaper triggered an automatic refresh: trigger="
          + service.lastTrigger)
        return
      }

      service.statusRead(JSON.stringify({current: service.currentWallpaper, recentCount: 0,
        hasExternal: true, previousAvailable: false}))
      if (service.previousAvailable) {
        root.fail("an outside background enabled Previous without any history")
        return
      }
      service.statusRead(JSON.stringify({current: service.currentWallpaper, recentCount: 2,
        hasExternal: true, previousAvailable: false}))
      if (service.previousAvailable) {
        root.fail("Previous stayed enabled after the cache was cleared")
        return
      }
      service.statusRead(JSON.stringify({current: service.currentWallpaper, recentCount: 1,
        hasExternal: true, previousAvailable: true}))
      if (!service.previousAvailable) {
        root.fail("an outside background did not enable Previous with one wallpaper")
        return
      }
      // The status can predate an outside background, so the helper decides.
      service.statusRead(JSON.stringify({current: service.currentWallpaper, recentCount: 1,
        hasExternal: false, previousAvailable: false}))
      if (service.startPrevious() !== "started") {
        root.fail("Previous with one wallpaper did not leave the decision to the helper")
        return
      }
      previousTimer.start()
    }
  }

  Timer {
    id: previousTimer
    interval: 25
    repeat: true
    onTriggered: {
      var service = serviceLoader.item
      if (service.running) return
      stop()
      if (service.lastTrigger !== "previous" || service.lastError !== "") {
        root.fail("restoring the last wallpaper from an outside background failed")
        return
      }
      console.log("service schedule tests passed")
      root.finished = true
      Qt.quit()
    }
  }

  Timer {
    interval: 4000
    running: true
    repeat: false
    onTriggered: if (!root.finished) root.fail("test timed out")
  }
}
