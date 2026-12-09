# LSR signage Player for LG webOS

Lightweight native webOS signage player. It supports:

- device pairing and enrollment;
- persistent credentials and last-known manifest;
- scheduled playlists and takeover/override selection;
- images, videos, and website items;
- player heartbeat and automatic manifest reconciliation;
- packaging as an LG webOS `.ipk`;
- Studio live preview and **Watch live**;
- in-memory media cache with next-item preloading, so playlist loops do not download media again;
- item changes without a black frame: the next item replaces the current one only after it is ready;
- skipping of failed items, a video stall watchdog, and a page reload after five minutes without healthy playback;
- Studio commands: sync now, reload playback, skip item, clear media cache, restart the player, show the service overlay, volume, mute, and, where the panel allows it, brightness and screen power.

Layouts, widgets, plugins, remote self-update, and persistent offline media caching are not supported. A command the panel cannot perform is answered as unsupported, so Studio does not wait for it.

## Live preview and Watch live

On LG Signage panels the player captures the panel's real output through the signage storage service (`captureScreen`), so Studio shows exactly what viewers see, including websites and video on the hardware plane. Where that service is missing, as on consumer TVs, the player stops asking for ten minutes after three failures and falls back to drawing the visible image or video frame onto a canvas. A web page cannot read the pixels of a website frame, and some panels show video on a hardware plane that a canvas cannot read. In those cases the preview shows a status card with the playlist, the current item, the video position, and the last error. The player sends live frames over HTTP to `POST /api/v1/player/live-stream-frame`, because a browser cannot send a device credential header on a WebSocket.

A disabled screen shows a notice and keeps its pairing. Playback continues when the screen is enabled again.

## Package locally

Install the official webOS CLI, then run:

```bash
npm install --global @webos-tools/cli
ares-package apps/player-webos
```

## Install on LG webOS Signage

For commercial panels such as LG 55UH5N-E/EP running webOS Signage 6, use the panel's **SI Server Setting**. Host the `.ipk` on an HTTP(S) server reachable by the panel, select the IPK application type, enter the package URL, download it, and set it as the local application. The exact menu labels depend on the firmware and installer menu configuration.

The package can also be loaded from USB when USB application installation is enabled by the signage administrator.

## Install on a consumer LG TV

Enable Developer Mode on the TV (Developer Mode app: Dev Mode Status ON, Key Server ON) and register it with the CLI:

```bash
ares-setup-device --add tv -i "host=<TV IP>" -i "port=9922" -i "username=prisoner"
ares-novacom --device tv --getkey
ares-install --device tv ./org.tilecast.player.webos_<version>_all.ipk
ares-launch --device tv org.tilecast.player.webos
```

On Windows, `scripts/Install-LgTv.ps1` does these steps (see `docs/lsr/05-televizory-lg.md`, in Russian). Developer Mode is time limited: when the session ends, the apps installed in it are removed, and a third-party app cannot start itself at power on. The app renders at 1920x1080 because webOS TV does not support UHD resolution for web apps.

On first launch, enter the externally reachable LSR signage server URL and approve the pairing code in Studio. Press the red remote key to clear pairing. Press Back to reopen server setup. Press Up to show or hide the service overlay (see below).

### LG Content Store build

`scripts/Build-LgStorePackage.ps1` builds a separate IPK for the LG Content Store: it adds `store.js` (sets `window.LSR_STORE`, or open the page with `?store=1` in a browser), which turns on the store behaviour required by LG's UX rules. Back returns to the TV Home screen, OK or a pointer click opens a menu (service information, change server, reset pairing, exit), the arrow keys move focus on the setup screen, the red key no longer clears pairing, and a built-in demonstration mode lets a reviewer see the player without a server. Without `store.js` nothing changes. Submission steps and documents are in `docs/lsr/lg-store/` (in Russian).

## Service overlay

Press Up on the remote to show faint service information in the lower-left corner. Press Up again to hide it; it also hides after 30 seconds. The overlay shows the screen name, server connection, round-trip time to the server, the most recent download speed, the current playlist and item, the next scheduled change, the media held in player memory, and a progress bar while content downloads. The player finds the next change from the cached manifest for the next 48 hours.
