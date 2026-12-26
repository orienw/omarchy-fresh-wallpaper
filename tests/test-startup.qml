import QtQuick
import Quickshell

ShellRoot {
  id: root

  readonly property string scenario: Quickshell.env("FRESH_WALLPAPER_TEST_STARTUP")
  readonly property bool offline: scenario === "offline"
  readonly property bool overdue: scenario === "startup"
  readonly property string trigger: overdue ? "startup" : "first-run"
  property bool finished: false

  function fail(message) {
    console.error("TEST FAILURE:", message)
    finished = true
    Qt.quit()
  }

  QtObject {
    id: fakeShell

    property var shellConfig: ({bar: {layout: {right: [{
      id: "io.github.orienw.fresh-wallpaper",
      intervalMinutes: root.offline ? 0 : root.overdue ? 15 : 1440,
      runOnStart: root.overdue
    }]}}})
  }

  Loader {
    id: serviceLoader
    source: Quickshell.env("FRESH_WALLPAPER_TEST_SERVICE_URL")
    onLoaded: {
      item.currentBackgroundLink = Quickshell.env("FRESH_WALLPAPER_TEST_BACKGROUND")
      item.shell = fakeShell
      item.manifest = {id: "io.github.orienw.fresh-wallpaper"}
    }
  }

  Timer {
    interval: 25
    running: true
    repeat: true
    onTriggered: {
      var service = serviceLoader.item
      if (!service || !service.initialized || service.pendingStartupTrigger !== "" || service.running) return
      stop()
      if (service.lastTrigger !== root.trigger) {
        root.fail("expected " + root.trigger + ", got " + service.lastTrigger)
        return
      }
      if (root.offline) {
        var remaining = service.scheduledAtMs() - Date.now()
        if (service.lastError !== "" || service.failureNotified
            || remaining < 4000 || remaining > 5000 || service.statusPayload().nextRunAt === null) {
          root.fail("offline first-run was not deferred in manual mode: " + remaining)
          return
        }
      } else if (service.currentWallpaper.path !== Quickshell.env("FRESH_WALLPAPER_TEST_IMAGE")
                 || service.lastError !== "" || service.lastSuccessMs === 0) {
        root.fail("startup wallpaper was not loaded: " + service.lastError)
        return
      }
      service.checkSchedule()
      if (service.running || service.pendingStartupTrigger !== "" || service.lastTrigger !== root.trigger) {
        root.fail("startup launched a second refresh")
        return
      }
      console.log("service startup test passed")
      root.finished = true
      Qt.quit()
    }
  }

  Timer {
    interval: 5000
    running: true
    repeat: false
    onTriggered: if (!root.finished) root.fail(root.scenario + " timed out")
  }
}
