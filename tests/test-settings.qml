import QtQuick
import Quickshell

ShellRoot {
  id: root

  readonly property string pluginId: "io.github.orienw.fresh-wallpaper"
  property bool finished: false

  function fail(message) {
    console.error("TEST FAILURE:", message)
    finished = true
    Qt.quit()
  }

  // Omarchy hands services the bar config from before each change.
  QtObject {
    id: fakeShell
    property var barConfig: configFor({intervalMinutes: 1440, runOnStart: false})
    property var savedConfig: barConfig

    function configFor(settings) {
      var entry = {id: root.pluginId}
      for (var key in settings) if (key !== "id") entry[key] = settings[key]
      return {layout: {right: [entry]}}
    }
    function savedSettings() { return savedConfig.layout.right[0] }
    function write(settings) {
      var previous = savedConfig
      savedConfig = configFor(settings)
      barConfig = JSON.parse(JSON.stringify(previous))
    }
    function updateEntryInline(pluginId, settings) {
      write(settings)
      return true
    }
  }

  Loader {
    id: serviceLoader
    source: Quickshell.env("FRESH_WALLPAPER_TEST_SERVICE_URL")
    onLoaded: {
      item.currentBackgroundLink = Quickshell.env("FRESH_WALLPAPER_TEST_BACKGROUND")
      item.shell = fakeShell
      item.manifest = {id: root.pluginId}
      checkTimer.start()
    }
  }

  Timer {
    id: checkTimer
    interval: 25
    repeat: true
    onTriggered: {
      var service = serviceLoader.item
      if (!service.initialized) return
      stop()

      // No bar widget has loaded, so nothing corrects the config Omarchy hands over.
      service.setMarket("en-GB")
      service.setIntervalMinutes("10080")
      service.setCacheLimit("40")
      var saved = fakeShell.savedSettings()
      if (saved.market !== "en-GB" || saved.intervalMinutes !== 10080 || saved.cacheLimit !== 40) {
        root.fail("a setting was dropped by the next one: " + JSON.stringify(saved))
        return
      }
      if (service.market !== "en-GB" || service.intervalMinutes !== 10080 || service.cacheLimit !== 40) {
        root.fail("saved settings did not take effect without a bar widget")
        return
      }

      // A loaded widget passes on every change, including edits to shell.json.
      service.widgetSettings = fakeShell.savedSettings()
      fakeShell.write({market: "de-DE", intervalMinutes: 720})
      service.widgetSettings = fakeShell.savedSettings()
      if (service.market !== "de-DE" || service.intervalMinutes !== 720) {
        root.fail("the bar widget's settings did not replace saved ones")
        return
      }

      // An edited region gets its usual casing. A malformed one reaches the helper, which names it.
      service.widgetSettings = {market: " en-us "}
      if (service.market !== "en-US") {
        root.fail("the region's casing was not corrected: " + service.market)
        return
      }
      service.widgetSettings = {market: "english"}
      if (service.market !== "english") {
        root.fail("a malformed region was hidden: " + service.market)
        return
      }
      service.widgetSettings = fakeShell.savedSettings()

      // The widget can unload while the service keeps running.
      service.setIntervalMinutes("360")
      service.setMarket("fr-FR")
      saved = fakeShell.savedSettings()
      if (service.intervalMinutes !== 360 || service.market !== "fr-FR"
          || saved.intervalMinutes !== 360 || saved.market !== "fr-FR") {
        root.fail("settings were ignored after the bar widget unloaded")
        return
      }

      console.log("service settings tests passed")
      root.finished = true
      Qt.quit()
    }
  }

  Timer {
    interval: 4000
    running: true
    onTriggered: if (!root.finished) root.fail("test timed out")
  }
}
