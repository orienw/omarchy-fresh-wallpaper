import QtQuick
import Quickshell
import Quickshell.Io

Item {
  id: root

  property var shell: null
  property var manifest: null

  readonly property string pluginId: manifest && manifest.id
    ? String(manifest.id)
    : "io.github.orienw.fresh-wallpaper"
  readonly property string sourceDir: decodeURIComponent(String(Qt.resolvedUrl("."))
    .replace(/^file:\/\//, "")).replace(/\/$/, "")
  readonly property string home: Quickshell.env("HOME")
  readonly property string helperPath: sourceDir + "/scripts/fetch-wallpaper"
  // Bound the whole update, including any alternate images the helper tries.
  property int fetchTimeoutSeconds: 1500
  property int statusTimeoutSeconds: 10
  property int statusRetrySeconds: 30
  // A status holds current.json, which the helper keeps under 256 KiB, a path
  // that JSON escaping can grow to six times PATH_MAX, and a few short fields.
  // The rest is room for escaping to grow the saved metadata too.
  readonly property int statusMaxBytes: 262144 + 2 * 6 * 4096 + 4096
  property string currentBackgroundLink: home + "/.local/state/omarchy/current/background"
  // Comes from the helper's status, which only names a file it can preview.
  property string previewWallpaperPath: ""
  // Covers any other background. The panel never previews one.
  property bool hasExternalBackground: false

  readonly property var shellSettings: findSettings()
  // The bar widget's copy, which is current while the shell's is one change behind.
  property var widgetSettings: null
  // The last settings saved here. They count until either of the others changes.
  property var savedSettings: null
  readonly property var settings: savedSettings || widgetSettings || shellSettings

  function findSettings() {
    var config = shell && shell.shellConfig ? shell.shellConfig : null
    var barConfig = shell && shell.barConfig ? shell.barConfig : (config ? config.bar : null)
    var layout = barConfig ? barConfig.layout : null
    // Omarchy releases differ in which bar sections they have.
    var sections = layout ? Object.keys(layout) : []
    for (let s = 0; s < sections.length; s++) {
      const widgets = layout && Array.isArray(layout[sections[s]]) ? layout[sections[s]] : []
      for (let w = 0; w < widgets.length; w++) {
        if (widgets[w] && String(widgets[w].id || "") === pluginId) return widgets[w]
      }
    }

    var entries = config && Array.isArray(config.plugins) ? config.plugins : []
    for (let i = 0; i < entries.length; i++) {
      if (entries[i] && String(entries[i].id || "") === pluginId) return entries[i]
    }
    return ({})
  }

  readonly property string provider: String(setting("provider", "bing")).trim().toLowerCase()
  // A malformed region stays as written, so the helper's error can name it.
  readonly property string market: normalizeMarket(setting("market", "en-US"))
    || String(setting("market", "en-US")).trim()
  readonly property int intervalMinutes: normalizedInterval(setting("intervalMinutes", 1440))
  readonly property bool runOnStart: boolSetting("runOnStart", false)
  readonly property int cacheLimit: intSetting("cacheLimit", 30, 8, 100)

  property bool initialized: false
  property bool initializing: false
  property var currentWallpaper: ({})
  property string updateError: ""
  property string statusError: ""
  property int statusFailures: 0
  readonly property string lastError: updateError || statusError
  property string lastTrigger: ""
  property int consecutiveFailures: 0
  property bool failureNotified: false
  property double scheduleOriginMs: 0
  property double retryAfterMs: 0
  property string retryOrigin: ""
  property bool startupResolved: false
  property string pendingStartupTrigger: ""
  property int deferCount: 0
  property bool awaitingInitialState: false
  property double lastSuccessMs: 0
  property string fetchError: ""
  property int recentCount: 0
  // The history can outlive the files in the download cache.
  property bool previousAvailable: false
  // A run counts until its status lands, so the panel never flashes the old wallpaper.
  property bool fetchSettling: false
  readonly property bool running: fetchProcess.running || fetchSettling
  readonly property double nextChangeAtMs: scheduledAtMs()
  readonly property double scheduleChunkMs: 60000

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  // Number("") is 0, which would read a blank setting as a real value.
  function settingNumber(value) {
    return String(value).trim() === "" ? NaN : Number(value)
  }

  function wholeNumber(value) {
    return /^\d+$/.test(String(value).trim()) ? Number(value) : NaN
  }

  function intSetting(name, fallback, minimum, maximum) {
    var value = Math.floor(settingNumber(setting(name, fallback)))
    if (!isFinite(value)) value = fallback
    return Math.max(minimum, Math.min(maximum, value))
  }

  function boolSetting(name, fallback) {
    var value = setting(name, fallback)
    if (typeof value === "boolean") return value
    var normalized = String(value).trim().toLowerCase()
    if (["true", "1", "on", "yes"].indexOf(normalized) !== -1) return true
    if (["false", "0", "off", "no"].indexOf(normalized) !== -1) return false
    return fallback
  }

  function normalizedInterval(value) {
    var minutes = Math.floor(settingNumber(value))
    if (!isFinite(minutes)) return 1440
    if (minutes === 0) return 0
    return Math.max(15, Math.min(525600, minutes))
  }

  function initialize() {
    if (initialized || initializing || !shell || sourceDir === "") return
    initializing = true
    awaitingInitialState = true
    scheduleOriginMs = Date.now()
    refreshStatus()
  }

  // Asks the helper for everything the service shows, so the shell never reads a
  // state file or a path one names. head caps what the shell collects. A request
  // while one runs queues a fresh one, so a result that predates a change is
  // never applied.
  function refreshStatus() {
    if (sourceDir === "") return
    statusRetryTimer.stop()
    statusProcess.command = [
      "timeout", String(statusTimeoutSeconds), "bash", "-c",
      'set -o pipefail; bash "$1" --status --background "$2" | head -c "$3"',
      "fresh-wallpaper", helperPath, currentBackgroundLink, String(statusMaxBytes + 1)
    ]
    if (statusProcess.running) statusProcess.queued = true
    else statusProcess.running = true
  }

  // Only a successful status can establish that there is no saved wallpaper.
  function statusRead(raw) {
    var status
    try {
      status = JSON.parse(String(raw || ""))
      if (!status || typeof status !== "object"
          || !(status.current === null || (status.current && typeof status.current === "object"
            && !Array.isArray(status.current)))) throw new Error("invalid wallpaper status")
    } catch (error) {
      if (statusFailures === 0) console.warn("fresh-wallpaper: could not read the wallpaper status")
      statusFailures++
      statusError = "Could not read wallpaper status"
      statusRetryTimer.restart()
      fetchSettling = false
      if (awaitingInitialState) {
        awaitingInitialState = false
        finishInitialization(null)
      }
      return
    }
    statusError = ""
    statusFailures = 0
    var current = status.current
    currentWallpaper = current || ({})
    recentCount = Math.max(0, Math.floor(Number(status.recentCount)) || 0)
    previousAvailable = status.previousAvailable === true
    previewWallpaperPath = String(status.wallpaper || "")
    hasExternalBackground = status.hasExternal === true
    fetchSettling = false

    // A saved wallpaper whose file is gone still counts while the desktop has a
    // background, which may have been chosen outside the plugin. The file can be
    // cached without being safe to preview, so the status reports that apart.
    var hasWallpaper = current !== null
      && (runOnStart || status.cached === true || status.hasBackground === true)
    if (awaitingInitialState || !startupResolved) {
      awaitingInitialState = false
      finishInitialization(hasWallpaper)
    } else {
      resolveStartup(hasCurrentWallpaper())
    }
  }

  function finishInitialization(hasWallpaper) {
    if (hasWallpaper === false) currentWallpaper = ({})
    initialized = true
    initializing = false
    resolveStartup(hasWallpaper)
  }

  function initialRefreshTrigger(hasWallpaper, changeOnStart) {
    if (changeOnStart) return "startup"
    return hasWallpaper === false ? "first-run" : ""
  }

  function hasCurrentWallpaper() {
    return String((currentWallpaper && currentWallpaper.path) || "").trim() !== ""
  }

  function cancelPendingStartupTrigger() {
    startupTimer.stop()
    pendingStartupTrigger = ""
  }

  function cancelQueuedFirstRun() {
    if (pendingStartupTrigger !== "first-run") return
    cancelPendingStartupTrigger()
  }

  function consumePendingStartupTrigger() {
    var trigger = pendingStartupTrigger
    pendingStartupTrigger = ""
    if (trigger === "first-run" && hasCurrentWallpaper()) return ""
    return trigger
  }

  function isUserTrigger(trigger) {
    return trigger === "manual" || trigger === "panel" || trigger === "bar"
  }

  function networkWaitSeconds(trigger) {
    if (trigger === "retry") return 5
    if (isUserTrigger(trigger)) return 10
    return 60
  }

  function resolveStartup(hasWallpaper) {
    if (!initialized) return
    if (startupResolved) {
      if (hasWallpaper) cancelQueuedFirstRun()
      if (pendingStartupTrigger === "") armSchedule()
      return
    }
    if (hasWallpaper === null && !runOnStart) {
      armSchedule()
      return
    }
    startupResolved = true

    pendingStartupTrigger = initialRefreshTrigger(hasWallpaper, runOnStart)
    if (pendingStartupTrigger !== "") {
      startupTimer.start()
      return
    }
    armSchedule()
  }

  // A success counts as a change even before current.json is read back, so the
  // schedule never fires again on the previous wallpaper's time.
  function lastChangeMs() {
    var changed = currentWallpaper ? Date.parse(String(currentWallpaper.changedAt || "")) : NaN
    return Math.max(isFinite(changed) ? changed : scheduleOriginMs, lastSuccessMs)
  }

  function intervalDueMs() {
    if (intervalMinutes <= 0) return 0
    const origin = setting("intervalOrigin", null)
    const chosenAt = origin && origin.minutes === intervalMinutes
      && Number.isFinite(origin.chosenAtMs) && origin.chosenAtMs <= Date.now() ? origin.chosenAtMs : 0
    return Math.max(lastChangeMs(), chosenAt) + intervalMinutes * 60000
  }

  function scheduledAtMs() {
    return retryAfterMs > 0 ? retryAfterMs : intervalDueMs()
  }

  function armSchedule() {
    scheduleTimer.stop()
    if (!initialized || pendingStartupTrigger !== "") return

    var scheduled = scheduledAtMs()
    if (scheduled <= 0) return
    var remaining = scheduled - Date.now()
    scheduleTimer.interval = Math.max(1, Math.min(scheduleChunkMs, Math.ceil(remaining)))
    scheduleTimer.start()
  }

  function checkSchedule() {
    if (!initialized) return
    var scheduled = scheduledAtMs()
    if (scheduled <= 0) return
    if (fetchProcess.running) {
      scheduleTimer.interval = 60000
      scheduleTimer.start()
      return
    }
    if (Date.now() >= scheduled) startRefresh(retryAfterMs > 0 ? "retry" : "schedule")
    else armSchedule()
  }

  function startRefresh(trigger) {
    if (!initialized || sourceDir === "") return "not ready"
    if (fetchProcess.running) return "already running"

    startupResolved = true
    cancelPendingStartupTrigger()
    return runHelper(trigger, [
      "--provider", provider,
      "--market", market,
      "--cache-limit", String(cacheLimit),
      "--network-wait-seconds", String(networkWaitSeconds(trigger))
    ])
  }

  function startPrevious() {
    if (!initialized || sourceDir === "") return "not ready"
    if (fetchProcess.running) return "already running"
    // Only an empty history settles it here. The desktop can move to another
    // background without the service hearing of it, so the helper decides the rest.
    if (recentCount === 0) return "error: no previous wallpaper is available"
    return runHelper("previous", ["--previous", "--background", currentBackgroundLink])
  }

  function runHelper(trigger, args) {
    lastTrigger = trigger
    updateError = ""
    fetchError = ""
    fetchProcess.command = [
      "timeout", "--kill-after=10", String(fetchTimeoutSeconds), "bash", helperPath
    ].concat(args)
    fetchProcess.running = true
    return "started"
  }

  function processSucceeded() {
    lastSuccessMs = Date.now()
    updateError = ""
    consecutiveFailures = 0
    failureNotified = false
    deferCount = 0
    retryAfterMs = 0
    retryOrigin = ""
    armSchedule()
  }

  function shouldNotifyFailure() {
    var quietInitialFailure = consecutiveFailures === 1
      && (lastTrigger === "first-run" || lastTrigger === "startup")
    return !quietInitialFailure && !failureNotified
  }

  function processDeferred() {
    deferCount++
    queueRetry(Math.min(15 * 60000, 5000 * Math.pow(2, deferCount - 1)))
    if (deferCount === 1) console.warn("fresh-wallpaper: waiting for network")
  }

  function queueRetry(delayMs) {
    if (lastTrigger !== "retry") retryOrigin = lastTrigger
    retryAfterMs = Date.now() + delayMs
    rescheduleForInterval()
  }

  function processExited(exitCode) {
    if (exitCode === 124) fetchError = "Wallpaper update timed out"
    if (exitCode === 0) processSucceeded()
    // 66 means Previous had nothing earlier to restore, which needs no attention.
    else if (lastTrigger === "previous") updateError = exitCode === 66 ? "" : errorDetail(fetchError)
    else if (exitCode === 75 && !isUserTrigger(lastTrigger)) processDeferred()
    else processFailed(fetchError || "Wallpaper update failed with exit code " + exitCode)
    // Even a failed run may have saved state before it stopped.
    fetchSettling = true
    refreshStatus()
  }

  // Keeps only the start of the helper's stderr, which is all errorDetail shows.
  function appendFetchError(data) {
    if (fetchError.length < 4096) fetchError += String(data).substring(0, 4096 - fetchError.length)
  }

  function errorDetail(message) {
    var detail = String(message || "Fresh Wallpaper could not update the background.")
      .replace(/\s+/g, " ").trim()
    return detail.length > 240 ? detail.substring(0, 237) + "..." : detail
  }

  function processFailed(message) {
    var detail = errorDetail(message)
    updateError = detail
    consecutiveFailures++
    queueRetry(15 * 60000)
    console.warn("fresh-wallpaper:", detail)

    if (shouldNotifyFailure() && !notificationProcess.running) {
      notificationProcess.command = [
        "timeout", "10", "omarchy-notification-send",
        "Fresh Wallpaper",
        detail
      ]
      failureNotified = true
      notificationProcess.running = true
    }
  }

  function persistSetting(name, value) {
    if (!shell || typeof shell.updateEntryInline !== "function") return false
    if (settings && settings[name] !== undefined
        && JSON.stringify(settings[name]) === JSON.stringify(value)) return true
    var next = ({})
    for (const key in settings) if (key !== "id") next[key] = settings[key]
    next[name] = value
    // Save an overdue choice with its interval so a reload keeps the delay.
    // Each new choice still measures from the actual last change.
    if (name === "intervalMinutes" && value !== intervalMinutes) {
      const now = Date.now()
      if (value > 0 && lastChangeMs() + value * 60000 <= now)
        next.intervalOrigin = {minutes: value, chosenAtMs: now}
      else delete next.intervalOrigin
    }
    if (shell.updateEntryInline(pluginId, next) !== true) return false
    savedSettings = next
    return true
  }

  function setProvider(value) {
    var normalized = String(value || "").trim().toLowerCase()
    if (normalized !== "bing") return "error: supported providers: bing"
    if (!persistSetting("provider", normalized)) return "error: setting could not be saved"
    return normalized
  }

  function setIntervalMinutes(value) {
    var minutes = wholeNumber(value)
    if (!isFinite(minutes) || (minutes > 0 && minutes < 15) || minutes > 525600)
      return "error: interval must be 0 or 15-525600 minutes"
    if (!persistSetting("intervalMinutes", minutes)) return "error: setting could not be saved"
    return String(minutes)
  }

  // The frequency can change before the helper exits or after it queues a retry.
  function rescheduleForInterval() {
    const manual = intervalMinutes === 0
    if ((retryOrigin === "schedule" && (manual || intervalDueMs() > Date.now()))
        || (manual && isUserTrigger(retryOrigin))) {
      retryAfterMs = 0
      deferCount = 0
    }
    armSchedule()
  }

  function setMarket(value) {
    var normalized = normalizeMarket(value)
    if (normalized === "") return "error: market must look like en-US"
    if (!persistSetting("market", normalized)) return "error: setting could not be saved"
    return normalized
  }

  function setRunOnStart(value) {
    var normalized = String(value || "").trim().toLowerCase()
    var enabled
    if (["true", "1", "on", "yes"].indexOf(normalized) !== -1) enabled = true
    else if (["false", "0", "off", "no"].indexOf(normalized) !== -1) enabled = false
    else return "error: run-on-start must be true or false"
    if (!persistSetting("runOnStart", enabled)) return "error: setting could not be saved"
    return enabled ? "true" : "false"
  }

  function setCacheLimit(value) {
    var limit = wholeNumber(value)
    if (!isFinite(limit) || limit < 8 || limit > 100)
      return "error: cache limit must be 8-100 wallpapers"
    if (!persistSetting("cacheLimit", limit)) return "error: setting could not be saved"
    return String(limit)
  }

  function normalizeMarket(value) {
    var parts = String(value || "").trim().split("-")
    if (parts.length !== 2) return ""
    if (!/^[A-Za-z]{2,3}$/.test(parts[0]) || !/^[A-Za-z]{2}$/.test(parts[1])) return ""
    return parts[0].toLowerCase() + "-" + parts[1].toUpperCase()
  }

  function statusPayload() {
    var scheduled = scheduledAtMs()
    var nextRunAt = scheduled > 0 ? new Date(scheduled).toISOString() : null
    return {
      provider: provider,
      market: market,
      intervalMinutes: intervalMinutes,
      runOnStart: runOnStart,
      cacheLimit: cacheLimit,
      running: running,
      nextRunAt: nextRunAt,
      lastTrigger: lastTrigger,
      lastError: lastError,
      current: currentWallpaper
    }
  }

  onManifestChanged: Qt.callLater(initialize)
  onShellChanged: Qt.callLater(initialize)
  onShellSettingsChanged: savedSettings = null
  onWidgetSettingsChanged: savedSettings = null
  onIntervalMinutesChanged: rescheduleForInterval()
  Component.onCompleted: Qt.callLater(initialize)

  Timer {
    id: statusRetryTimer
    interval: Math.min(15 * 60, root.statusRetrySeconds * Math.pow(2, root.statusFailures - 1)) * 1000
    onTriggered: root.refreshStatus()
  }

  Timer {
    id: startupTimer
    interval: 1
    repeat: false
    onTriggered: {
      var trigger = root.consumePendingStartupTrigger()
      if (trigger !== "") root.startRefresh(trigger)
    }
  }

  Timer {
    id: scheduleTimer
    repeat: false
    onTriggered: root.checkSchedule()
  }

  Process {
    id: statusProcess
    property bool queued: false

    stdout: StdioCollector {
      id: statusStdout
      waitForEnd: true
    }

    // qmllint disable signal-handler-parameters
    onExited: function(exitCode) {
      if (queued) {
        queued = false
        running = true
        return
      }
      root.statusRead(exitCode === 0 && statusStdout.data.byteLength <= root.statusMaxBytes
        ? statusStdout.text : "")
    }
    // qmllint enable signal-handler-parameters
  }

  // The helper saves its result to current.json, which its status reports back,
  // so its stdout is discarded.
  Process {
    id: fetchProcess

    stderr: SplitParser {
      splitMarker: ""
      onRead: function(data) { root.appendFetchError(data) }
    }

    // qmllint disable signal-handler-parameters
    onExited: function(exitCode, exitStatus) {
      root.processExited(exitCode)
    }
    // qmllint enable signal-handler-parameters
  }

  Process { id: notificationProcess }

  IpcHandler {
    target: "fresh-wallpaper"

    function status(): string {
      return JSON.stringify(root.statusPayload())
    }

    function refresh(): string {
      return root.startRefresh("manual")
    }

    function previous(): string {
      return root.startPrevious()
    }

    function setProvider(value: string): string {
      return root.setProvider(value)
    }

    function setIntervalMinutes(value: string): string {
      return root.setIntervalMinutes(value)
    }

    function setMarket(value: string): string {
      return root.setMarket(value)
    }

    function setRunOnStart(value: string): string {
      return root.setRunOnStart(value)
    }

    function setCacheLimit(value: string): string {
      return root.setCacheLimit(value)
    }
  }
}
