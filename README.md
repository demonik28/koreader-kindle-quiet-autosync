# Quiet auto sync for KOReader on Kindle

A KOReader [user patch](https://koreader.rocks/user_guide/#L2-userpatches) for Kindle. Automatic progress sync becomes **silent**, and **Wi-Fi stays off between syncs**.

It works with:
- KOReader's built-in **Progress sync** plugin (`kosync`)
- the **CWA Progress Sync** plugin from [Calibre-Web-Automated](https://github.com/crocodilestick/Calibre-Web-Automated) (`cwasync`)

## Why

With auto sync on, the stock plugins sync when you open a book, when the Kindle goes to sleep and when it wakes up. Each of those:
- shows a stack of Wi-Fi pop-ups ("Connecting to Wi-Fi…", "Scanning for networks…", "Connecting to network …");
- leaves Wi-Fi on afterwards, which costs battery;
- shows a network error on every wake/open/sleep when you're away from a known network;
- on wake-up often fails with **"Connection failed"**, until you toggle Wi-Fi by hand. The stock plugins pull 1 s after wake-up, while the Kindle's Wi-Fi service (`wifid`) isn't answering yet (see [koreader/koreader#12834](https://github.com/koreader/koreader/issues/12834)).

## What the patch does

Every automatic sync (open book = pull, sleep = push, wake = pull) runs as one quiet sequence:

1. **Wake-up only:** wait until `lipc-get-prop com.lab126.wifid cmState` answers, plus 3 s.
2. If Wi-Fi is off, switch it on. If Wi-Fi is up but KOReader never asked for it, restart it first. After a hibernation wake-up or a `wifid` restart, the Kindle reconnects to a known network by itself, and that connection may not work until Wi-Fi is switched on properly.
3. Wait until the sync server answers. `curl` runs in the background, any HTTP status counts, for up to 60 s. This helps with servers behind a VPN (Tailscale etc.) or a slow DNS.
4. Pull or push.
5. **Switch Wi-Fi off again**, unless *you* switched it on yourself, with the Wi-Fi toggle in the menu or a gesture (e.g. for SSH). Anything else that brought Wi-Fi up gets switched off at the end. That covers overlapping syncs and the Kindle reconnecting by itself during a wake-up.

During these background syncs the routine Wi-Fi pop-ups and network errors are hidden and written to `crash.log`. Manual syncs (menu or gesture) behave as usual, except that Wi-Fi they had to switch on goes off afterwards. The "jump to the newer position?" question is not touched.

KOReader stays responsive the whole time: nothing blocks the UI while waiting.

## Requirements

- A **Kindle**. On other devices the patch does nothing, because it relies on Kindle's `wifid` and `curl`.
- KOReader with `kosync` or `cwasync`, **auto sync ON in one of them only**.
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
   - `patched kosync (v1.1)` / `patched cwasync (v1.1)` means it's active.
   - `NOT patching …` means KOReader or the plugin changed, so the patch stays out of the way.

A typical wake-up then looks like this:
```
autosync-quiet: wake pull: Wi-Fi service ready after 0 s
autosync-quiet: hid message: Connecting to Wi-Fi…
autosync-quiet: wake pull: server reachable after 4 s
autosync-quiet: wake pull: Wi-Fi switched off
autosync-quiet: wake pull: done in 9 s
```

## Uninstall

Delete the file and restart KOReader.

## Safety

- At start-up the patch checks every KOReader/plugin function it relies on, and does nothing if one is missing (e.g. after an update).
- Every step runs under `pcall` and falls back to the stock behaviour on an error.
- It lives in `patches/`, so it survives KOReader updates.

## Limitations

- Tested on a Kindle Paperwhite 4 (FW 5.17.1) with KOReader v2026.07.2 and `cwasync`. The `kosync` path uses the same plugin interface, but feedback is welcome.
- If you wake the Kindle again while a sleep push is still running, the newer sync takes over. Nothing is lost: the next sync pushes/pulls again.
- Kindle system status bar (clock, Wi-Fi icon) drawn over KOReader when Wi-Fi changes state: that's a different issue, fixed in KOReader itself by [koreader/koreader#15846](https://github.com/koreader/koreader/pull/15846). It's in nightlies and in the next stable release after v2026.07.2.

## License

MIT © 2026 [demonik28](https://github.com/demonik28), see [LICENSE](LICENSE).
