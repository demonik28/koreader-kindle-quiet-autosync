# Quiet auto sync for KOReader on Kindle

A KOReader [user patch](https://koreader.rocks/user_guide/#L2-userpatches) for Kindle. Automatic progress sync becomes **silent**, and **Wi-Fi stays off between syncs**.

It works with:
- KOReader's built-in **Progress sync** plugin (`kosync`)
- the **CWA Progress Sync** plugin from [Calibre-Web-Automated](https://github.com/crocodilestick/Calibre-Web-Automated) (`cwasync`)
- the **BookOrbit Sync** plugin from [BookOrbit](https://github.com/bookorbit/bookorbit) (`bookorbit`), added in v1.4; working for [@MikeVensel](https://github.com/MikeVensel) in [#1](https://github.com/demonik28/koreader-kindle-quiet-autosync/issues/1).

## Why

With auto sync on, the stock plugins sync when you open a book, when the Kindle goes to sleep and when it wakes up. Each of those:
- shows a stack of Wi-Fi pop-ups ("Connecting to Wi-Fi…", "Scanning for networks…", "Connecting to network …");
- leaves Wi-Fi on afterwards, which costs battery;
- shows a network error on every wake/open/sleep when you're away from a known network;
- on wake-up often fails with **"Connection failed"**, until you toggle Wi-Fi by hand. The stock plugins pull 1 s after wake-up, while the Kindle's Wi-Fi service (`wifid`) isn't answering yet (see [koreader/koreader#12834](https://github.com/koreader/koreader/issues/12834)).

## What the patch does

Automatic syncs with `kosync` and `cwasync` (open book = pull, sleep = push, wake = pull; with `cwasync` also close book = push, see below) run as one quiet sequence:

1. **Wake-up only:** wait until `lipc-get-prop com.lab126.wifid cmState` answers, plus 3 s.
2. If Wi-Fi is off, switch it on. If Wi-Fi is up but KOReader never asked for it, restart it first. After a hibernation wake-up or a `wifid` restart, the Kindle reconnects to a known network by itself, and that connection may not work until Wi-Fi is switched on properly.
   Wi-Fi is first switched on *without* a scan (like KOReader's Wi-Fi restore), and the Kindle gets up to 40 s to connect to a known network by itself; only then it scans as usual. Right after Wi-Fi-on the Kindle needs a few seconds to load the Wi-Fi driver; KOReader's scan comes too early, finds nothing, and KOReader switches Wi-Fi off again within a second. That stops the driver from loading, and right after a hibernation wake-up it can crash the Kindle's Wi-Fi service (`wifid`), which then needs about 30 s more.
   A failed attempt is retried up to 4 times, with growing pauses (10, 15, 20, 30 s). After an attempt that found **no network at all**, the next one is again a scan-free switch-on, a few seconds later (at most 3 of those per sync).
   If 2 attempts in a row find **no network at all** (not even unknown ones), the Kindle's Wi-Fi service is probably stuck. The patch then restarts it (`restart wifid`, at most once every 10 minutes), waits 20 s and tries again.
3. Wait until the sync server answers. `curl` runs in the background, any HTTP status counts, for up to 60 s. This helps with servers behind a VPN (Tailscale etc.) or a slow DNS.
4. Pull or push. With `kosync` and `cwasync` the request gets socket timeouts of at least 5 s / 10 s instead of the plugins' 2 s / 5 s. If the server didn't answer at all, the patch tries once more after 5 s. The result goes to `crash.log` (`pull OK`, `push FAILED, no answer from the server …`); the plugins themselves log failures only at debug level. Seen in practice: after a long sleep the tunnel to the server (Tailscale) was still coming up, and the first request needed about 3 s and failed without a trace.
   The request blocks KOReader, because KOReader's Turbo looper is off by default. Normally that's well under a second, but in that bad case KOReader stops responding for up to 5–10 s.
5. **Switch Wi-Fi off again**, unless *you* switched it on yourself, with the Wi-Fi toggle in the menu or a gesture (e.g. for SSH). Anything else that brought Wi-Fi up gets switched off at the end. That covers overlapping syncs and the Kindle reconnecting by itself during a wake-up.

**Closing a book (`cwasync`).** The plugin then pushes through `NetworkMgr:goOnlineToRun`, which switches Wi-Fi on at once with the pop-ups and blocks KOReader until it's connected; on a Kindle that often ends in "Connection failed". KOReader also closes and reopens a book by itself, without any sign on screen, after it has re-rendered the book in the background. With the patch: Wi-Fi connected = the plugin's own push; the server already has this position (from the last push or pull the patch saw) = nothing to do, Wi-Fi stays off; otherwise the position of that moment is sent by a quiet sequence (steps 2–5), or by whichever sync reaches the server first, if within 10 minutes. Exit or restart from the menu or a gesture still goes the plugin's own way (a background push wouldn't get through before KOReader quits). `kosync` already keeps such a position for its next sync by itself.

During these background syncs the routine Wi-Fi pop-ups and network errors are hidden and written to `crash.log`. Manual `kosync` and `cwasync` syncs (menu or gesture) behave as usual, except that Wi-Fi they had to switch on goes off afterwards. The "jump to the newer position?" question is not touched.

The patch waits for Wi-Fi and server reachability in the background. The actual `kosync` and `cwasync` requests can briefly block the UI, as noted in step 4.

## Requirements

- A **Kindle**. On other devices the patch does nothing, because it relies on Kindle's `wifid` and `curl`.
- KOReader with `kosync`, `cwasync` or `bookorbit`, **auto sync ON in one of them only**.
- *Settings → Network*:
  - "Action when Wi-Fi is off" = **turn on**
  - "Action when done with Wi-Fi" = **turn off**

## Install

1. Copy `2-autosync-quiet-wifi.lua` to `koreader/patches/` on the Kindle (create the folder if needed).
2. Restart KOReader.
3. Check that it's active:
   ```sh
   grep autosync-quiet /mnt/us/koreader/crash.log
   ```
   - `patched kosync (v1.4)` / `patched cwasync (v1.4, close)` / `patched bookorbit (v1.4)` means it's active.
   - `NOT patching …` means KOReader or the plugin changed, so the patch stays out of the way.

A typical wake-up then looks like this:
```
autosync-quiet: wake pull: Wi-Fi service ready after 5 s
autosync-quiet: wake pull: switching Wi-Fi on without a scan and giving the Kindle up to 40 s to connect by itself
autosync-quiet: wake pull: the Kindle connected by itself after 12 s
autosync-quiet: wake pull: server reachable after 23 s
autosync-quiet: wake pull: pull OK
autosync-quiet: wake pull: Wi-Fi switched off
autosync-quiet: wake pull: done in 25 s
```
After a long sleep (hibernation) the whole sequence usually takes 25–50 s: the Kindle has to load its Wi-Fi driver and reconnect, and a VPN to the server (if you use one) has to come back up.

## BookOrbit

Support for the [BookOrbit](https://bookorbit.app/koreader-plugin/) plugin was written from its source code (plugin v2.6.0) and checked in a simulation. [@MikeVensel](https://github.com/MikeVensel) tested it on a Kindle and [reported that it was working](https://github.com/demonik28/koreader-kindle-quiet-autosync/issues/1#issuecomment-8137130680). Further feedback from other devices and setups is welcome. If you run into an issue, please include the `autosync-quiet` lines from `crash.log`.

BookOrbit works differently from the other two plugins: on sleep (and on close) it puts what it has to send (progress, highlights, reading time) into a queue, and sends that queue only when Wi-Fi is already on. With the patch:
- **open a book:** once BookOrbit has matched the book, send the queue, then pull;
- **wake-up:** wait for `wifid` and prepare Wi-Fi as above, send the queue, then pull;
- **sleep:** switch Wi-Fi on and send the queue.

BookOrbit runs its syncs as background jobs, so Wi-Fi goes off only when its job queue has been idle for 3 s (at most ~90 s).

Not changed:
- **closing a book** (back to the file browser): the patch doesn't switch Wi-Fi on for it. BookOrbit keeps that progress queued and sends it with the next sync, e.g. when you open the next book;
- **"Skip when offline"** in BookOrbit's sync settings: if it's on, the patch leaves BookOrbit alone and Wi-Fi is never switched on for a sync;
- **manual syncs** from the BookOrbit menu.

Use BookOrbit's own **Auto sync**. Keep KOReader's built-in *Progress sync* auto sync **off**: it needs its own account, otherwise it asks you to "register or login".

## Uninstall

Delete the file and restart KOReader.

## Diagnostics

The Kindle's system log (`/var/log/messages`) is rotated within minutes, so after a failed sync the interesting part is usually gone. When the patch restarts `wifid`, or a sync gives up because Wi-Fi didn't come up (empty scans, or `wifid` not answering), the patch appends a snapshot to `koreader/autosync-quiet-diag.log`:
- the Wi-Fi state from `lipc`;
- the `wifid` / `wpa_supplicant` processes;
- the Wi-Fi and power lines of the system log;
- the end of `dmesg`.

It does this in the background, with at most one give-up snapshot per 10 minutes. Above 256 KB the file is moved to `.old`. The file stays on the device. Please attach it to a bug report, but check it first, because it may contain your network name.

## Safety

- At start-up the patch checks every KOReader/plugin function it relies on, and does nothing if one is missing (e.g. after an update).
- Every step runs under `pcall` and falls back to the stock behaviour on an error.
- It lives in `patches/`, so it survives KOReader updates.

## Limitations

- Tested on a Kindle Paperwhite 4 (FW 5.17.1) with KOReader v2026.07.2 and `cwasync`. The `kosync` path uses the same plugin interface, but feedback is welcome. The `bookorbit` path has a positive report from one Kindle user; broader testing is still welcome (see [BookOrbit](#bookorbit)).
- If you wake the Kindle again while a sleep push is still running, the newer sync takes over. Nothing is lost: the next sync pushes/pulls again.
- With `cwasync`, a book closed with Wi-Fi off is pushed in the background. If KOReader is killed before that push gets through (the Kindle shuts down or reboots), the position of that close is lost; the last sleep push still has the one before. Exit and restart from KOReader's menu or a gesture still push the plugin's own way.
- Away from known networks every automatic sync still tries for about 2.5 minutes (the scan-free switch-on, then 5 attempts), quietly.
- Kindle system status bar (clock, Wi-Fi icon) drawn over KOReader when Wi-Fi changes state: that's a different issue, fixed in KOReader itself by [koreader/koreader#15846](https://github.com/koreader/koreader/pull/15846). It's in nightlies and in the next stable release after v2026.07.2.

## Changes

- **1.4:**
  - Every automatic sync first switches Wi-Fi on *without* a scan and gives the Kindle up to 40 s to connect to a known network by itself; only then KOReader scans as usual. Seen on a PW4: KOReader's scan right after Wi-Fi-on came back empty while the Kindle was still loading its Wi-Fi driver (2–4 s), and KOReader switched Wi-Fi off again within a second. That stopped the driver from loading, and right after a hibernation wake-up it crashed `wifid`, which then needed about 30 s more.
  - A failed Wi-Fi connection is retried up to 4 times, with growing pauses (10, 15, 20, 30 s), instead of 2 times about 10 s apart.
  - When the Kindle's Wi-Fi service is stuck (2 attempts in a row find no network at all), the patch restarts it, at most once every 10 minutes, and saves a diagnostics snapshot (see [Diagnostics](#diagnostics)). Seen on a PW4: every scan came back empty for 100 minutes, until `wifid` crashed and the system restarted it.
  - `kosync`/`cwasync`: the background syncs' requests get socket timeouts of at least 5 s / 10 s (the plugins use 2 s / 5 s), and one more try after 5 s if the server didn't answer at all. After a hibernation wake-up the tunnel to the server (Tailscale) was still settling, and the pull failed without a trace. Every pull/push result is now logged in `crash.log`, manual ones too.
  - `cwasync`: closing a book no longer switches Wi-Fi on with pop-ups (which on a Kindle often ended in "Connection failed"). This also covers KOReader's silent close + reopen after it has re-rendered a book in the background. The position goes out quietly, or not at all if the server already has it (see [What the patch does](#what-the-patch-does)).
  - Opening a book while another sync is still running takes that sync over, instead of KOReader connecting on its own next to it.
  - New: support for the BookOrbit Sync plugin (`bookorbit`); subsequently reported working on a Kindle (see [BookOrbit](#bookorbit)).
  - Tested in daily use on a PW4 with `cwasync`, on the real KOReader v2026.07 code in an emulator (with the Kindle's network code and a simulated `wifid` using the timings from the Kindle's system log), and in the patch's own simulation (134 checks).
- **1.3:** retries a failed Wi-Fi connection up to 2 more times, once the Kindle's Wi-Fi service answers again. Right after Wi-Fi is switched on, or after a wake-up, wifid sometimes restarts and doesn't answer for a few seconds. The first scan then comes back empty, and KOReader reports `Connection failed` within a second, even at home.
- **1.2:** fixes automatic syncs being skipped after some wake-ups, with `Wi-Fi didn't connect within 60 s` in the log every time. On a Kindle, `NetworkMgr:isWifiOn()` is also true when the Wi-Fi module is loaded but idle, so v1.1 waited for a connection nobody was making. The patch now decides by "connected" (`isConnected()`) and by KOReader's own pending connection attempt.
- **1.1:** restarts a connection that the Kindle made on its own (after a hibernation wake-up), because that connection may not work.
- **1.0:** first release.

## License

MIT © 2026 [demonik28](https://github.com/demonik28), see [LICENSE](LICENSE).
