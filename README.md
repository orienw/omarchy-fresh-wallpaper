# Fresh Wallpaper

Fresh Wallpaper is a wallpaper rotation plugin for Omarchy Quattro. It downloads a random unseen image from Bing's recent daily wallpaper collection and applies it through Omarchy's native background command.

Its small bar control opens a native configuration panel. Fresh Wallpaper runs inside `omarchy-shell` and launches temporary helper processes for downloads. The bar control is also the plugin's on-switch, so removing or disabling it stops wallpaper rotation.

![Fresh Wallpaper panel open from the Omarchy bar over a sample mountain lake wallpaper](preview.png)

## Default behavior

- Adds a wallpaper control to the right side of the Omarchy bar.
- Downloads a UHD Bing wallpaper the first time the plugin is enabled.
- Changes the wallpaper daily.
- Schedules Daily, Weekly, and Monthly as elapsed time after the last successful change.
- Checks for changes that came due during sleep within a minute of waking; downloading waits for network connectivity.
- Does not force another change when the Omarchy shell or plugin reloads.
- Recovers a missing cached wallpaper on startup, while preserving an available background selected outside the plugin.
- Chooses an image not used yet from Bing's archive of about the last two weeks, even after a region change.
- Prefers the 3840x2160 image and falls back to 1920x1080 when UHD is unavailable.
- Tries up to three photos per update if both sizes are missing or invalid, favoring unseen photos. A connection failure, rate limit or server outage stops further downloads after curl's retries.
- Retries UHD on later selections when only a 1080p copy is cached.
- Starts a new random pass after all available images have been used, without immediately repeating the current image.
- Keeps the active wallpaper and the Previous history, and caps the download cache at 30 images by default.
- Waits for the network after login instead of treating a connecting link as a wallpaper failure.
- Retries quietly while offline, then shows at most one notification for a real download failure until an update succeeds.

## Why Bing first

Bing is the best first provider for this small plugin: it needs no API key, publishes a curated landscape image every day, supplies attribution metadata, and currently serves a 3840x2160 UHD image. Its homepage archive is not a versioned public API, so a future Bing change may require a plugin update.

Other providers can be added behind the existing `provider` setting without changing the scheduler or Omarchy integration.

## Requirements

- Omarchy 4.0.6 or newer
- `curl`
- `jq`
- `djpeg` (from `libjpeg-turbo` 2.1 or newer)
- GNU core utilities
- `flock` (from `util-linux`)
- Python 3 (standard library only)

These commands are included in a normal Omarchy installation. No sudo or pkexec is required.

## Install

> [!IMPORTANT]
> On older Omarchy releases without the [plugin hot-reload fix](https://github.com/omacom/omarchy/pull/9485), install, update, or edit plugin files only while the session is unlocked. The affected releases can strand or crash an active lock screen when plugin code reloads. Scheduled wallpaper changes are unaffected because they update cache and state files without reloading plugin code.

```sh
omarchy plugin add https://github.com/orienw/omarchy-fresh-wallpaper.git --enable
```

Enabling adds the bar control and downloads the first wallpaper. Later starts respect the Daily schedule instead of forcing another change.

## Use

Click the wallpaper icon to open the panel. The panel shows the current image, its attribution, and when the next change is due. Its info button opens Bing's page about the photo, and the settings let you choose the source, frequency, region, and whether to change the wallpaper when Omarchy starts. Bing Daily is the only source, with more providers planned. Frequency defaults to Daily, with Manual, Hourly, Every 6 hours, Every 12 hours, Weekly, and Monthly choices alongside it.

Daily means 24 hours after the last successful wallpaper change, Weekly means 7 days, and Monthly means 30 days. A successful **Change now** starts that interval again. Choosing a new frequency does not change the wallpaper right away. If the new interval has already passed, Fresh Wallpaper counts from when you chose it and saves that time in `shell.json` so the schedule survives a restart.

Changing the frequency cancels retries for a scheduled change that is no longer due. Selecting Manual cancels all scheduled retries. First-run and Change on start updates can still retry while offline.

Press **Change now** in the panel or middle-click the bar icon to apply another wallpaper immediately. The undo button next to it restores the wallpaper shown before, and pressing it again keeps going back through the last few changes. It skips missing cache files and stays disabled when there's nothing cached to restore.

A theme switch or another tool can replace the background between changes. The panel then shows a placeholder in place of the last Bing image, and the next scheduled change or **Change now** brings Fresh Wallpaper back. With an outside background showing, the undo button brings back the last Fresh Wallpaper image.

The shell commands remain available for shortcuts and automation:

```sh
omarchy-shell fresh-wallpaper refresh
omarchy-shell fresh-wallpaper previous
```

Inspect the schedule, last result, image path, and Bing attribution:

```sh
omarchy-shell fresh-wallpaper status | jq
```

## Configure

Use the bar panel for normal configuration. Its frequency choices are Manual, Hourly, Every 6 hours, Every 12 hours, Daily, Weekly, and Monthly. Every change is saved to Omarchy's native shell configuration.

Use the commands below for scripting or values not offered as presets.

Set the interval in minutes. Use `0` for manual-only rotation or a value from 15 through 525,600. The panel lists a value that is not one of its choices as **Custom**:

```sh
omarchy-shell fresh-wallpaper setIntervalMinutes 90
```

Choose the Bing market used for the image collection and metadata:

```sh
omarchy-shell fresh-wallpaper setMarket en-GB
```

The panel lists a region that is not one of its choices as **Custom**.

Control whether every Omarchy shell or plugin start forces an additional wallpaper change. This is off by default; the plugin still downloads a wallpaper when no prior state exists:

```sh
omarchy-shell fresh-wallpaper setRunOnStart false
```

Advanced users can set the maximum number of downloaded wallpapers retained in the cache. The default is 30, and accepted values are 8 through 100:

```sh
omarchy-shell fresh-wallpaper setCacheLimit 30
```

The provider setting is ready for future sources. Bing is the only supported provider:

```sh
omarchy-shell fresh-wallpaper setProvider bing
```

These commands persist settings in the plugin's existing entry in `~/.config/omarchy/shell.json`. The equivalent entry is:

```json
{
  "id": "io.github.orienw.fresh-wallpaper",
  "provider": "bing",
  "market": "en-US",
  "intervalMinutes": 1440,
  "runOnStart": false,
  "cacheLimit": 30
}
```

## Storage and network behavior

Fresh Wallpaper makes HTTPS requests to `www.bing.com`. Redirects are restricted to HTTPS. Archive responses are capped at 2 MiB and wallpaper downloads at 50 MiB. Automatic updates wait for NetworkManager and a successful headers-only HTTPS probe before downloading, then retry quietly if the machine is still offline. It stores downloaded images under `${XDG_CACHE_HOME:-$HOME/.cache}/omarchy/fresh-wallpaper/` and rotation metadata under `${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/fresh-wallpaper/`.

The helper fully decodes each JPEG before changing the desktop, rejecting incomplete or corrupt downloads and cache entries. Decoding uses libjpeg's 64 MB memory limit and allows at most 64 scans per image. If no valid image can be obtained, the current Omarchy background stays unchanged. A failure saving metadata after Omarchy applies the image can report an error even though the background has changed.

The Omarchy shell asks the helper for saved metadata and preview paths instead of reading state files itself. The helper rejects symlink and non-regular state paths, ignores state files larger than 256 KiB, and only accepts saved wallpaper paths within its own cache directory. A status only names the plugin's own cached wallpaper, checked to be a regular file within the 50 MiB download limit, and never an outside background. The panel also shows a placeholder when that wallpaper has a high-DPI companion such as `name@2x.jpg` beside it, because Qt can load that file in its place on a scaled display. The helper refuses to run if its cache or state directory is a symlink. Shell-launched helpers use a 25-minute update timeout, with up to 10 more seconds before a forced stop, and a 10-second status timeout. The shell also caps how much of the helper's output it keeps.

A failed status read preserves the last known metadata and retries with increasing delays. It does not count as a missing wallpaper or trigger an extra first-run download. If only `current.json` is unreadable, **Change now** can rebuild it from the saved history.

If an update reports `could not read`, check the owner and permissions of the file named in the error. Restore read access for your account, then press **Change now**. If you can't recover the file, move it aside before retrying. Setting aside `recent.json` loses earlier undo steps. Setting aside `history.json` starts a new shuffle pass.

The helper holds the cache and state directories open and verifies their identities before using them. Its lock, state reads and writes, downloads, and cleanup use those open directories, so replacing a directory or one of its parents during an update cannot redirect those operations.

Temporary files are created exclusively and written through the original open file handle. Replacing a temporary filename with a link cannot redirect a state write or download. Interrupted temporary files are removed on cancellation or during the next update under the storage lock.

Parent-directory symlinks remain supported for redirected XDG storage. Omarchy and Qt open applied and previewed images by pathname, so another process running as the same user can still replace an image between validation and display.

Bing images remain copyrighted by their respective owners. Use them as personal desktop wallpapers and inspect the preserved attribution with the status command.

## Update

Update the installed plugin from its Git repository:

```sh
omarchy plugin update io.github.orienw.fresh-wallpaper
```

Omarchy shows the incoming changes before updating and validates the plugin. Then restart the Omarchy shell so the new version runs:

```sh
omarchy restart shell
```

Omarchy also reloads the plugin on its own, but [that reload keeps running the old version's scheduler, panel, and bar code](https://github.com/omacom/omarchy/issues/6981) until the shell restarts. With **Change on start** left at its default Off setting, the plugin resumes the existing schedule. An overdue change or recovery of a missing cached wallpaper can still start an update after the restart.

## Remove

```sh
omarchy plugin remove io.github.orienw.fresh-wallpaper
```

Removal stops rotation and removes the plugin checkout. Downloaded wallpapers and metadata remain so an active background never becomes a broken path. To delete them too, first select another Omarchy background, then remove these two plugin-owned directories:

```sh
rm -r -- "${XDG_CACHE_HOME:-$HOME/.cache}/omarchy/fresh-wallpaper"
rm -r -- "${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/fresh-wallpaper"
```

## Develop

Validate the plugin contract and QML entry points:

```sh
omarchy plugin validate .
tests/lint-qml
```

Run the downloader, scheduler, and offscreen panel input tests without network access or desktop changes:

```sh
tests/test-fetch-wallpaper
tests/test-service
tests/test-ui-input
```

For a focused helper change, run one downloader group directly. The full command runs all seven in parallel, up to four at a time.

```sh
tests/test-rotation
tests/test-previous
tests/test-state
tests/test-downloads
tests/test-storage-races
tests/test-temp-files
tests/test-jpeg-limits
```

While editing `Service.qml`, run a single scenario such as `tests/test-service frequency` or `tests/test-service settings`. For `Panel.qml` input changes, start with `tests/test-ui-input`. Run the full affected suites before committing.

The downloader tests use mocks and read the version from `manifest.json`. A QML-only edit or a different `OMARCHY_PATH` doesn't invalidate a passing downloader run. The service tests also exercise the real helper's status output, so run them when that contract changes.

Smoke-test the real panel and bar widget types from an unlocked Omarchy Wayland session. The panel stays closed and no settings are changed:

```sh
tests/test-ui
```

On a headless machine with Sway installed, run the same smoke test on a private display. This needs permission to create Unix sockets. If your sandbox blocks them, request permission for this command.

```sh
scripts/smoke-headless
```

To check another release, reuse a tag from a sibling Omarchy checkout. This Bash example extracts only the shell and its validator. Use `tests/test-ui` for the last step if you're in an unlocked Wayland session.

```bash
(
  set -euo pipefail
  work="$HOME/.cache/work/omarchy-fresh-wallpaper"
  mkdir -p "$work"
  export OMARCHY_PATH
  OMARCHY_PATH=$(mktemp -d "$work/omarchy.XXXXXX")
  trap 'rm -rf -- "$OMARCHY_PATH"' EXIT
  git -C ../omarchy archive v4.0.6 shell bin/omarchy-plugin-validate | tar -x -C "$OMARCHY_PATH"
  "$OMARCHY_PATH/bin/omarchy-plugin-validate" .
  tests/lint-qml
  tests/test-service
  tests/test-ui-input
  scripts/smoke-headless
)
```

Probe the live Bing source without changing the wallpaper:

```sh
scripts/fetch-wallpaper --provider bing --market en-US --no-apply | jq
```

The probe keeps the image it downloads in the cache. The next new wallpaper prunes the cache back to its limit.

## License

Fresh Wallpaper is released under the MIT License. See [LICENSE](LICENSE).
