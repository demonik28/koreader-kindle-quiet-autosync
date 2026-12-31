--[[
2-autosync-quiet-wifi.lua: a KOReader user patch for Kindle (version 1.4)

Makes automatic progress sync quiet, and keeps Wi-Fi off between syncs. It works with
KOReader's built-in "Progress sync" plugin (kosync), with the "CWA Progress Sync" plugin
from Calibre-Web-Automated (cwasync), and with the "BookOrbit Sync"
plugin (bookorbit, see "BookOrbit" below).

What it does: with auto sync on, kosync/cwasync automatic syncs (open a book = pull, sleep = push,
wake = pull, and with cwasync also closing a book = push) runs as one quiet sequence:
  1. On wake-up only: wait until the Kindle's Wi-Fi service (wifid) answers lipc queries.
     The stock plugins pull 1 s after wake-up, while wifid may still be unavailable.
     The scan then comes back empty and you get "Connection failed" after a wake-up,
     until you toggle Wi-Fi by hand (cf. koreader/koreader#12834).
  2. If Wi-Fi isn't connected, switch it on: first WITHOUT a scan (like KOReader's Wi-Fi
     restore), and give the Kindle up to 40 s to connect to a known network by itself;
     only then the usual way (NetworkMgr:beforeWifiAction, which scans). Seen in the
     Kindle's system log: KOReader's scan right after switching Wi-Fi on often comes back
     empty while the Kindle loads the Wi-Fi driver (2-4 s; after a hibernation wake-up
     the Kindle has no earlier scan to fall back on). KOReader then switches Wi-Fi off
     within a second, and that crashes the Kindle's Wi-Fi service (wifid), which then
     needs ~30 s before it can connect again. If Wi-Fi is
     connected but KOReader never asked for it, restart it first. After a hibernation
     wake-up (or a wifid restart) the Kindle reconnects to a known network on its own,
     and that connection may not work until Wi-Fi is switched on properly.
     If the attempt fails at once (the Kindle's wifid sometimes restarts just then and
     the scan comes back empty), try again when wifid answers: up to 5 attempts, with
     growing pauses (10, 15, 20, 30 s). After a quick sleep/wake right after a sync, the
     Wi-Fi stack can need about a minute before a scan finds networks again.
     If an attempt finds no network at all (not even unknown ones), the next one starts
     with the same scan-free switch-on, a few seconds later (at most 3 of those per
     sync, the first one included).
     If 2 attempts in a row find no network at all (not even unknown ones), the Kindle's
     Wi-Fi service is probably stuck: restart it (restart wifid, at most once every
     10 minutes), wait 20 s and go on with the next attempt. Seen in practice: wifid got
     stuck, every scan came back empty for 100 minutes, until wifid crashed and was
     restarted by the system; the next attempt connected at once.
  3. Wait until the sync server answers (curl in the background, any HTTP status counts).
     That's useful when the server sits behind a VPN or a slow DNS.
  4. Pull or push. kosync/cwasync: with socket timeouts of at least 5 s / 10 s instead of
     the plugins' 2 s / 5 s, and once more after 5 s if the server didn't answer at all.
     Seen in practice: after a long sleep the tunnel to the server (Tailscale) was still
     coming up, the first request needed ~3 s and failed without a trace. The result
     goes to crash.log ("pull OK", "push FAILED, no answer from the server ..."). The
     request blocks KOReader (its Turbo looper is off by default), so in that bad case
     KOReader stops responding for up to 5-10 s; normally it's well under a second.
  5. Switch Wi-Fi off again, unless YOU switched it on (Wi-Fi toggle in the menu or a
     gesture, e.g. for SSH). Anything else that brought Wi-Fi up gets switched off:
     overlapping syncs, or the Kindle reconnecting by itself during a wake-up.
Closing a book (cwasync): the stock plugin then pushes through NetworkMgr:goOnlineToRun,
which switches Wi-Fi on at once (with the pop-ups) and blocks KOReader until it's
connected; on a Kindle that often ends in "Connection failed". KOReader also closes and
reopens a book by itself, without any sign on screen, when it has re-rendered it in the
background. With the patch: Wi-Fi connected = the stock push; the server already has
this position (from the last push or pull) = nothing to do; otherwise the position is
sent by a quiet sequence (steps 2-5), or by whichever sync reaches the server first
(not after more than 10 minutes). kosync already keeps the position for later by itself.
During these background syncs the routine Wi-Fi pop-ups ("Connecting to Wi-Fi…",
"Scanning for networks…", "Connecting to network <SSID>…") and network errors are
hidden; they're written to crash.log instead. Away from home without a known network you
would otherwise get an error on every wake / open / sleep. Manual kosync/cwasync syncs (menu or gesture)
behave as usual, and Wi-Fi they had to switch on goes off afterwards. The "jump to the
newer position?" question is not touched.

Requirements: a Kindle, KOReader with the kosync, cwasync or bookorbit plugin, auto sync
ON, and Settings -> Network -> "Action when Wi-Fi is off" = turn on; "Action when done
with Wi-Fi" = turn off. Enable auto sync in ONE of these plugins only. On other devices
the patch does nothing (it relies on Kindle's wifid and curl).

BookOrbit (written from the plugin's source, v2.6.0; reported working on a Kindle
by @MikeVensel in issue #1; broader testing is welcome): the
plugin queues what it sends (progress, highlights, reading time) and only sends that
queue when Wi-Fi is already on. With the patch:
  - open a book: send the queue, then pull (after BookOrbit has matched the book);
  - wake: wait for wifid and prepare Wi-Fi as above, send the queue, then pull;
  - sleep: switch Wi-Fi on and send the queue.
Wi-Fi goes off once BookOrbit's sync jobs are done. Closing a book doesn't switch Wi-Fi
on: BookOrbit keeps that progress queued and sends it with the next sync (e.g. when you
open the next book). "Skip when offline" in BookOrbit's sync
settings keeps the stock behaviour (Wi-Fi is never switched on for it). Manual syncs
are not touched.

Install: copy this file to koreader/patches/ and restart KOReader.
Check:   grep autosync-quiet /mnt/us/koreader/crash.log
         "patched kosync" / "patched cwasync" / "patched bookorbit" = active
         "NOT patching ..." = KOReader or the plugin changed, so the patch stays out of the way
Undo:    delete the file and restart KOReader.

Diagnostics: before restarting wifid, and when a sync gives up because Wi-Fi didn't come
up (with empty scans, or wifid not answering), the patch appends the Wi-Fi state and the
Wi-Fi/power lines of the system log to koreader/autosync-quiet-diag.log, in the
background (at most one give-up entry per 10 minutes; over 256 KB the file moves to
.old). The system log (/var/log/messages) is rotated within minutes, so otherwise it's
gone by the time you look. The file stays on the device. Attach it to a bug report, but
check it first: it may contain your network name.

Fail-safe: at start-up the patch checks every function it relies on and does nothing if
one is missing. Every step runs under pcall and falls back to the stock behaviour on an
error.

Tested on a Kindle Paperwhite 4 (FW 5.17.1), KOReader v2026.07.2, with cwasync.

Author: demonik28 (https://github.com/demonik28). License: MIT (see LICENSE).
]]

local userpatch = require("userpatch")
local logger = require("logger")
local gettext = require("gettext")
local UIManager = require("ui/uimanager")

local TAG = "autosync-quiet: "

-- ---------------------------------------------------------------- shared state
-- One sequence at a time (across plugins; use auto sync in only one of them).
local seq_token = 0
local seq_active = false
-- Pauses before each retry of a failed connection attempt (see retryWhenWifidReady), so
-- up to #RETRY_DELAYS + 1 attempts. They grow: seen in practice (sleep + wake right after
-- a sync), the Kindle's Wi-Fi stack needed ~70 s before a scan found networks again.
local RETRY_DELAYS = { 10, 15, 20, 30 }
local MAX_ATTEMPTS = #RETRY_DELAYS + 1
-- A whole sequence never runs longer than this (safety net): wifid wait + retries +
-- connection + server probe.
local SEQUENCE_TIMEOUT = 300 -- 240 before the warm-ups (up to 2 x 30 s) came in
-- wifid restart (see "wifid trouble" below)
local WIFID_RESTART_AFTER = 2      -- failed attempts in a row whose scan found no network
local WIFID_RESTART_COOLDOWN = 600 -- at most one restart (and one give-up log) per 10 min
local WIFID_RESTART_SETTLE = 20    -- after the restart wifid reloads the Wi-Fi driver
-- Warm-up (see switchOn): switch Wi-Fi on without scanning and wait up to WARMUP_WAIT s
-- for the Kindle to connect by itself. First in every sequence, and again after an attempt
-- whose scan found no network (then after WARMUP_DELAY s instead of RETRY_DELAYS).
-- 40 s: after a wifid crash the Kindle connected 33 s after the crash (log 12-11 19:36).
local WARMUP_WAIT = 40
local WARMUP_DELAY = 3
local MAX_WARMUPS = 3              -- per sequence: the first one + up to 2 after empty scans
local quiet_until = 0
local function setQuiet(seconds) quiet_until = os.time() + seconds end
local function clearQuiet() quiet_until = 0 end

local function resetState(why)
    seq_active = false
    clearQuiet()
    if why then logger.warn(TAG .. why) end
end

-- Run fn under pcall; on an error log it and reset our state (stock behaviour resumes).
local function guarded(label, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then resetState("error in " .. label .. ": " .. tostring(err)) end
    return ok
end

local function later(delay, label, fn)
    UIManager:scheduleIn(delay, function() guarded(label, fn) end)
end

-- ---------------------------------------------------------------- quiet pop-ups
local QUIET_MSGIDS = {
    -- routine progress pop-ups
    "Connecting to Wi-Fi…",
    "Waiting for network connectivity…",
    "Scanning for networks…",
    -- network errors (background syncs only)
    "Connection failed",
    "Error connecting to the network",
    "Unable to communicate with the Wi-Fi backend",
    "Scanning for Wi-Fi networks timed out",
}

local function isRoutinePopup(widget)
    if type(widget) ~= "table" then return false end
    -- "Connecting to network <SSID>…" (NetworkMgr tags it)
    if widget.tag == "NetworkMgr" then return true end
    if type(widget.text) ~= "string" then return false end
    for i = 1, #QUIET_MSGIDS do
        local id = QUIET_MSGIDS[i]
        if widget.text == id or widget.text == gettext(id) then return true end
    end
    return false
end

local orig_show = UIManager.show
if type(orig_show) == "function" then
    UIManager.show = function(self, widget, ...)
        local hide = false
        if quiet_until > os.time() then
            local ok, res = pcall(isRoutinePopup, widget)
            hide = ok and res
        end
        if hide then
            logger.info(TAG .. "hid message: " .. tostring(widget.text))
            return
        end
        return orig_show(self, widget, ...)
    end
else
    logger.warn(TAG .. "UIManager.show not found, pop-ups won't be hidden")
end

-- ---------------------------------------------------------------- probes
local function shellOk(cmd)
    local r = os.execute(cmd)
    return r == 0 or r == true
end

local function wifidReady()
    return shellOk("lipc-get-prop com.lab126.wifid cmState >/dev/null 2>&1")
end

local have_curl = nil
local function curlAvailable()
    if have_curl == nil then have_curl = shellOk("command -v curl >/dev/null 2>&1") end
    return have_curl
end

-- The sync server to probe: cwasync keeps it in settings.server, kosync in
-- settings.custom_server, bookorbit in settings.server_url, else kosync's default from
-- the plugin's api.json.
local function syncServerUrl(plugin)
    local s = type(plugin.settings) == "table" and plugin.settings or {}
    local url = s.server or s.custom_server or s.server_url
    if type(url) == "string" and url ~= "" then return url end
    if type(plugin.path) == "string" then
        local f = io.open(plugin.path .. "/api.json", "r")
        if f then
            local json = f:read("*a") or ""
            f:close()
            return json:match('"base_url"%s*:%s*"([^"]+)"')
        end
    end
    return nil
end

-- The probe runs curl detached: it writes the HTTP code to a file, which we check every
-- second, so KOReader never freezes while the network comes up.
local PROBE_PREFIX = "/tmp/autosync-quiet-probe-"
local probe_counter = 0
-- Returns the result file to poll, or nil when there's nothing sensible to probe (then
-- the caller treats the server as reachable).
local function probeStart(url)
    if not curlAvailable() then return nil end
    if type(url) ~= "string" or not url:match("^https?://[%w%.%-:/_]+$") then return nil end
    probe_counter = probe_counter + 1
    local out = PROBE_PREFIX .. probe_counter
    os.remove(out)
    os.execute("(curl -s -k -o /dev/null -m 3 -w '%{http_code}' '" .. url .. "' > " .. out ..
        ".tmp 2>/dev/null; mv -f " .. out .. ".tmp " .. out .. ") >/dev/null 2>&1 </dev/null &")
    return out
end
-- nil = curl still running; true = the server answered (any HTTP status); false = no answer.
local function probeResult(out)
    local f = io.open(out, "r")
    if not f then return nil end
    local code = f:read("*a") or ""
    f:close()
    os.remove(out)
    return code:match("^[1-5]%d%d$") ~= nil
end

-- ---------------------------------------------------------------- wifid trouble
-- Seen 2026-12-09 on a PW4: after a wake-up the Kindle's Wi-Fi service (wifid) got stuck
-- ("driver=unavailable", "Supplicant is not running", "suspend/wakeup already in
-- progress" in /var/log/messages). It still answered lipc, but every scan came back
-- empty, for 100 minutes, until wifid crashed and upstart restarted it; the next attempt
-- connected at once. So after WIFID_RESTART_AFTER failed attempts in a row whose scan
-- found no network at all, the patch restarts wifid itself. Not when the scan found
-- networks: away from home there's simply no known network.

-- Scans (NetworkMgr:getNetworkList, hooked in installNetworkHooks): how many there were,
-- and whether the last one found nothing (or failed).
local scan_count = 0
local last_scan_empty = false
local scan_hook = false
local last_wifid_restart = nil
local last_diag = nil

local DIAG_SCRIPT = "/tmp/autosync-quiet-diag.sh"
local RESTART_MARK = "/tmp/autosync-quiet-wifid-restarted"
-- Runs in the background. Args: log file, reason, "restart" or "-", restart marker.
local DIAG_SH = [=[
f="$1"
[ -f "$f" ] && [ "$(wc -c < "$f")" -gt 262144 ] && mv -f "$f" "$f.old"
{
echo "===== $(date '+%Y-%m-%d %H:%M:%S') $2"
for p in "com.lab126.cmd wirelessEnable" "com.lab126.wifid enable" "com.lab126.wifid cmState" "com.lab126.wifid scanState"; do
    echo "$p = $(timeout 3 lipc-get-prop $p 2>&1)"
done
ps | grep -e wifid -e wpa_supplicant | grep -v -e grep -e autosync
echo "--- /tmp/wifid.err (end)"
tail -n 20 /tmp/wifid.err 2>/dev/null
echo "--- /var/log/messages (Wi-Fi and power lines)"
grep -i -E "wifid|wifim|wpa|cmd\[|dhd|wlan|bcm|brcm|wifi|init.exe|powerd|suspend|resume|hibern" /var/log/messages 2>/dev/null | grep -v -E "batmon|WhisperSync" | tail -n 400
echo "--- dmesg (end)"
dmesg 2>/dev/null | tail -n 40
} >> "$f" 2>&1
if [ "$3" = restart ]; then
    r=$(timeout 30 restart wifid 2>&1 || timeout 30 start wifid 2>&1)
    echo "--- restart wifid: $r" >> "$f"
    touch "$4"
fi
]=]

local diag_file = nil
local function diagFile()
    if diag_file then return diag_file end
    local dir = "."
    pcall(function()
        local ds = require("datastorage")
        if type(ds.getFullDataDir) == "function" then dir = ds:getFullDataDir() else dir = ds:getDataDir() end
    end)
    if type(dir) ~= "string" or dir:sub(1, 1) ~= "/" then -- getDataDir() is "." on a Kindle
        pcall(function()
            local cwd = require("libs/libkoreader-lfs").currentdir()
            if type(cwd) == "string" and cwd:sub(1, 1) == "/" then dir = cwd end
        end)
    end
    diag_file = dir .. "/autosync-quiet-diag.log"
    return diag_file
end

-- Append a snapshot to the diag file in the background; with restart, then restart wifid
-- and create RESTART_MARK. Returns false if it couldn't be started.
local function runDiag(why, restart)
    local f = io.open(DIAG_SCRIPT, "w")
    if not f then return false end
    f:write(DIAG_SH)
    f:close()
    local file = diagFile()
    if file:find("'", 1, true) then return false end
    local reason = tostring(why):gsub("[^%w %.,:%-%(%)]", "")
    if restart then os.remove(RESTART_MARK) end
    return shellOk("sh " .. DIAG_SCRIPT .. " '" .. file .. "' '" .. reason .. "' " ..
        (restart and "restart" or "-") .. " '" .. RESTART_MARK .. "' >/dev/null 2>&1 </dev/null &")
end

-- A sync gives up with Wi-Fi trouble: save a snapshot, at most one per 10 minutes.
local function saveDiag(why)
    if last_diag and os.time() - last_diag < WIFID_RESTART_COOLDOWN then return end
    last_diag = os.time()
    if runDiag(why, false) then
        logger.info(TAG .. "Wi-Fi state and system log saved to " .. diagFile())
    end
end

local function mayRestartWifid()
    return scan_hook and (last_wifid_restart == nil
        or os.time() - last_wifid_restart >= WIFID_RESTART_COOLDOWN)
end

-- ---------------------------------------------------------------- positions on the server
-- cwasync, closing a book: what the server has per document, as last seen by the patch
-- (any push or pull through CWASyncClient, also the plugin's own), so a close without a
-- new position doesn't switch Wi-Fi on. Argument positions in CWASyncClient's
-- update_progress(user, password, document, progress, ...) / get_progress(user, password,
-- document, callback).
local POSITION_ARGS = { CWASyncClient = { doc = 3, progress = 4 } }
local server_pos = {}
local function notePosition(pos, what, args, body)
    local doc = args[pos.doc]
    if type(doc) ~= "string" then return end
    if what == "push" and args[pos.progress] ~= nil then
        server_pos[doc] = tostring(args[pos.progress])
    elseif what == "pull" and type(body) == "table" and body.progress ~= nil then
        server_pos[doc] = tostring(body.progress)
    end
end
-- A position saved when a book was closed with Wi-Fi off; the next sequence that reaches
-- the server sends it first (see sendPendingClose).
local pending_close = nil
local PENDING_MAX_AGE = 600
-- Exit or restart from the menu or a gesture (ReaderMenu:exitOrRestart closes the book, then
-- quits): a background push wouldn't get through before KOReader is gone, so closing then
-- goes the plugin's own way.
local exiting = false
do
    local ok, ReaderMenu = pcall(require, "apps/reader/modules/readermenu")
    if ok and type(ReaderMenu) == "table" and type(ReaderMenu.exitOrRestart) == "function" then
        local orig_exit = ReaderMenu.exitOrRestart
        ReaderMenu.exitOrRestart = function(...)
            exiting = true
            return orig_exit(...)
        end
    end
end

-- ---------------------------------------------------------------- the sync request
-- kosync/cwasync send the request through their client module (KOSyncClient,
-- CWASyncClient) with socketutil timeouts of 2 s / 5 s, and log failures at debug
-- level only. For the sequence's own request the patch raises the timeouts to at least
-- SYNC_*_TIMEOUT and logs the result; with no answer at all, the sequence tries once more.
local SYNC_BLOCK_TIMEOUT = 5
local SYNC_TOTAL_TIMEOUT = 10
local SYNC_RETRY_DELAY = 5
local CLIENT_MODULES = { kosync = "KOSyncClient", cwasync = "CWASyncClient" }
local current_call = nil -- { label, result } while a sequence's action runs
local client_hooked = {}

local function logResult(call, what, res_ok, a)
    local who = call and (call.label .. ": ") or ""
    local tail = call and "" or " (plugin's own sync)"
    local result
    if res_ok then
        result = "ok"
        logger.info(TAG .. who .. what .. " OK" .. tail)
    elseif a == nil then
        result = "no_answer"
        logger.warn(TAG .. who .. what .. " FAILED, no answer from the server (timeout or connection error)" .. tail)
    else
        result = "error"
        logger.warn(TAG .. who .. what .. " FAILED, server error" .. (type(a) == "number" and " (HTTP " .. a .. ")" or "") .. tail)
    end
    if call then call.result = result end
end

-- Wrap get_progress/update_progress of the plugin's client module, once. The plugins
-- create clients with Client:new{} (metatable __index = module), so this covers them.
local function hookClient(name)
    local mod = CLIENT_MODULES[name]
    if not mod or client_hooked[mod] ~= nil then return end
    local ok, Client = pcall(require, mod)
    client_hooked[mod] = ok and type(Client) == "table"
    if not client_hooked[mod] or Client._autosync_quiet_hooked then return end
    Client._autosync_quiet_hooked = true
    local unpack_ = table.unpack or unpack
    for method, what in pairs({ get_progress = "pull", update_progress = "push" }) do
        local orig = Client[method]
        if type(orig) == "function" then
            Client[method] = function(client, ...)
                local n = select("#", ...)
                local args = { ... }
                local cb = args[n]
                if type(cb) == "function" then
                    local call = current_call
                    local pos = POSITION_ARGS[mod]
                    args[n] = function(res_ok, a, ...)
                        pcall(logResult, call, what, res_ok, a)
                        if res_ok and pos then pcall(notePosition, pos, what, args, a) end
                        return cb(res_ok, a, ...)
                    end
                end
                return orig(client, unpack_(args, 1, n))
            end
        end
    end
end

-- Run fn with socket timeouts of at least SYNC_*_TIMEOUT: the client sets its own just
-- before the request; they're raised, never lowered.
local function withSyncTimeouts(fn)
    local ok, socketutil = pcall(require, "socketutil")
    if not ok or type(socketutil) ~= "table" or type(socketutil.set_timeout) ~= "function" then
        return fn()
    end
    local orig = socketutil.set_timeout
    socketutil.set_timeout = function(su, block, total)
        if type(block) == "number" and block >= 0 and block < SYNC_BLOCK_TIMEOUT then block = SYNC_BLOCK_TIMEOUT end
        if type(total) == "number" and total >= 0 and total < SYNC_TOTAL_TIMEOUT then total = SYNC_TOTAL_TIMEOUT end
        return orig(su, block, total)
    end
    local res_ok, err = pcall(fn)
    socketutil.set_timeout = orig
    if not res_ok then error(err, 0) end
end

-- Send the position saved at close (pending_close), inside a sequence's action, so it
-- gets the longer timeouts and its result is logged. Kept for the next sequence if the
-- server didn't take it.
local function sendPendingClose(label)
    local p = pending_close
    if not p then return end
    pending_close = nil
    if os.time() - p.t > PENDING_MAX_AGE then
        logger.info(TAG .. label .. ": dropping the position saved at close (older than 10 min)")
        return
    end
    logger.info(TAG .. label .. ": sending the position saved when the book was closed")
    local call = current_call
    p.plugin.push_timestamp = 0 -- the plugin skips a push within 25 s of the last one
    p.update(p.plugin, false, false)
    if call and call.result ~= "ok" and pending_close == nil then pending_close = p end
end

-- ---------------------------------------------------------------- whose Wi-Fi is it
-- Wi-Fi stays on after a background sync only if YOU switched it on
-- (NetworkMgr:enableWifi(..., interactive) = menu toggle or gesture). Not "did this sync
-- switch it on": NetworkMgr's beforeWifiAction flag is cleared on every suspend
-- (NetworkListener:onSuspend), and the Kindle can reconnect by itself during a wake-up.
local user_wifi = false
-- true = KOReader asked for Wi-Fi (any path: menu, a sync, another plugin) and it hasn't
-- been switched off since. Wi-Fi that is up while this is false was brought up by the
-- Kindle itself: after a hibernation wake-up or a wifid restart, wifid reconnects to a
-- known network on its own, and that connection may not be usable until Wi-Fi is
-- switched on properly. Seen in practice: the server stayed unreachable until a manual
-- Wi-Fi toggle.
local koreader_wifi = false
local net_hooks_installed = false
local function installNetworkHooks(NetworkMgr)
    if net_hooks_installed then return end
    net_hooks_installed = true
    -- connected at start: assume yours (isWifiOn() would also be true with Wi-Fi idle, see backgroundSync)
    pcall(function() user_wifi = NetworkMgr:isConnected() and true or false end)
    koreader_wifi = user_wifi
    local orig_enable = NetworkMgr.enableWifi
    NetworkMgr.enableWifi = function(mgr, wifi_cb, interactive, ...)
        if interactive then user_wifi = true end
        return orig_enable(mgr, wifi_cb, interactive, ...)
    end
    local orig_request = NetworkMgr.requestToTurnOnWifi -- every KOReader turn-on path ends here
    NetworkMgr.requestToTurnOnWifi = function(...)
        koreader_wifi = true
        return orig_request(...)
    end
    local orig_disable = NetworkMgr.disableWifi
    NetworkMgr.disableWifi = function(...)
        user_wifi = false
        koreader_wifi = false
        return orig_disable(...)
    end
    -- Optional (Kindle with lipc bindings): without it the patch never restarts wifid.
    local orig_list = NetworkMgr.getNetworkList
    if type(orig_list) == "function" then
        NetworkMgr.getNetworkList = function(...)
            local list, err = orig_list(...)
            scan_count = scan_count + 1
            last_scan_empty = type(list) ~= "table" or #list == 0
            return list, err
        end
        scan_hook = true
    end
end

-- ---------------------------------------------------------------- the patch
local function patchSyncPlugin(Plugin, name)
    if Plugin._autosync_quiet_patched then return end
    Plugin._autosync_quiet_patched = true

    local Device = require("device")
    local NetworkMgr = require("ui/network/manager")

    if not (Device.isKindle and Device:isKindle()) then
        logger.info(TAG .. "not a Kindle, not patching " .. name)
        return
    end

    -- Everything this patch relies on; if an update renamed something, stay out of the way.
    -- Note: PluginLoader wraps a plugin's on* handlers (e.g. onReaderReady) in a
    -- HandlerSandbox, a callable table, so "callable" is what counts, not type "function".
    local function isCallable(v)
        if type(v) == "function" then return true end
        local mt = type(v) == "table" and getmetatable(v)
        return mt and mt.__call ~= nil or false
    end
    local missing = {}
    local function need(tbl, field, what)
        if type(tbl) ~= "table" or not isCallable(tbl[field]) then table.insert(missing, what) end
    end
    need(Plugin, "getProgress", name .. ".getProgress")
    need(Plugin, "updateProgress", name .. ".updateProgress")
    need(Plugin, "onReaderReady", name .. ".onReaderReady")
    need(Plugin, "_onResume", name .. "._onResume")
    need(Plugin, "_onSuspend", name .. "._onSuspend")
    need(Plugin, "_onNetworkConnected", name .. "._onNetworkConnected")
    need(NetworkMgr, "beforeWifiAction", "NetworkMgr.beforeWifiAction")
    need(NetworkMgr, "afterWifiAction", "NetworkMgr.afterWifiAction")
    need(NetworkMgr, "getBeforeActionFlag", "NetworkMgr.getBeforeActionFlag")
    need(NetworkMgr, "setBeforeActionFlag", "NetworkMgr.setBeforeActionFlag")
    need(NetworkMgr, "enableWifi", "NetworkMgr.enableWifi")
    need(NetworkMgr, "disableWifi", "NetworkMgr.disableWifi")
    need(NetworkMgr, "requestToTurnOnWifi", "NetworkMgr.requestToTurnOnWifi")
    need(NetworkMgr, "isConnected", "NetworkMgr.isConnected")
    need(NetworkMgr, "isOnline", "NetworkMgr.isOnline")
    need(NetworkMgr, "isWifiOn", "NetworkMgr.isWifiOn")
    need(UIManager, "scheduleIn", "UIManager.scheduleIn")
    if name == "bookorbit" then
        need(Plugin, "requestProgressPull", name .. ".requestProgressPull")
        need(Plugin, "requestLifecycleOutboxDrain", name .. ".requestLifecycleOutboxDrain")
        need(Plugin, "getSyncCoordinator", name .. ".getSyncCoordinator")
        need(Plugin, "isLoggedIn", name .. ".isLoggedIn")
    end
    if #missing > 0 then
        logger.warn(TAG .. "NOT patching " .. name .. ", KOReader/plugin changed, missing: " .. table.concat(missing, ", "))
        return
    end

    installNetworkHooks(NetworkMgr)

    local orig_get = Plugin.getProgress
    local orig_update = Plugin.updateProgress
    local orig_ready = Plugin.onReaderReady
    local orig_resume = Plugin._onResume
    local orig_suspend = Plugin._onSuspend
    local orig_connected = Plugin._onNetworkConnected

    local function turnOffUnlessYours(label)
        if user_wifi or not NetworkMgr:isWifiOn() then return end
        NetworkMgr:setBeforeActionFlag()  -- so afterWifiAction acts, even after a suspend
        NetworkMgr:afterWifiAction()      -- "Action when done with Wi-Fi" (turn off)
        logger.info(TAG .. label .. ": Wi-Fi switched off")
    end

    -- ---- the sequence (steps 1-5)
    -- is_done (optional): for plugins whose action only starts background jobs
    -- (bookorbit); Wi-Fi then stays on until is_done() has been true for 3 s in a row.
    local function backgroundSync(self, label, action, wait_wifid, is_done)
        seq_token = seq_token + 1
        local my = seq_token
        seq_active = true
        setQuiet(SEQUENCE_TIMEOUT)
        local t0 = os.time()

        later(SEQUENCE_TIMEOUT, label .. " safety net", function()
            if my == seq_token and seq_active then
                turnOffUnlessYours(label)
                resetState(label .. ": gave up after " .. SEQUENCE_TIMEOUT .. " s")
                saveDiag(label .. ": gave up after " .. SEQUENCE_TIMEOUT .. " s")
            end
        end)

        local function finish()
            later(2, label .. " finish", function()
                if my ~= seq_token then return end -- a newer sync took over (it turns Wi-Fi off)
                turnOffUnlessYours(label)
                seq_active = false
                clearQuiet()
                logger.info(TAG .. label .. ": done in " .. (os.time() - t0) .. " s")
            end)
        end

        -- Wait for the plugin's background jobs (see is_done), at most ~90 s; the
        -- safety net ends the sequence at SEQUENCE_TIMEOUT anyway.
        local function finishWhenDone()
            if not is_done then return finish() end
            local idle, polls = 0, 0
            local function poll()
                if my ~= seq_token then return end
                local ok, done = pcall(is_done)
                if not ok then done = true end
                idle = done and idle + 1 or 0
                polls = polls + 1
                if idle >= 3 or polls >= 90 then
                    if idle < 3 then logger.warn(TAG .. label .. ": sync jobs still running after 90 s") end
                    return finish()
                end
                later(1, label .. " jobs wait", poll)
            end
            later(1, label .. " jobs wait", poll)
        end

        -- Probe the server every ~1-4 s for up to 60 s, then run the action.
        local function whenReachable()
            local p0 = os.time()
            local url = syncServerUrl(self)
            local out, waited
            -- The action; for kosync/cwasync with longer timeouts and its result logged
            -- (see "the sync request"), and once more if the server didn't answer.
            local function runAction(is_retry)
                if not CLIENT_MODULES[name] then
                    guarded(label .. " action", action)
                    return finishWhenDone()
                end
                hookClient(name)
                local call = { label = label }
                current_call = call
                guarded(label .. " action", withSyncTimeouts, function()
                    local ok, err = pcall(sendPendingClose, label)
                    if not ok then logger.warn(TAG .. label .. ": error sending the close position: " .. tostring(err)) end
                    action()
                end)
                current_call = nil
                if call.result == "no_answer" and not is_retry then
                    logger.warn(TAG .. label .. ": trying once more in " .. SYNC_RETRY_DELAY .. " s")
                    return later(SYNC_RETRY_DELAY, label .. " retry", function()
                        if my ~= seq_token then return end
                        -- the plugins skip a pull/push within 25 s of the last one
                        self.pull_timestamp = 0
                        self.push_timestamp = 0
                        runAction(true)
                    end)
                end
                finishWhenDone()
            end
            local function reachable()
                logger.info(TAG .. label .. ": server reachable after " .. (os.time() - t0) .. " s")
                -- kosync keeps progress updates that failed earlier in a queue
                if type(self.drainQueue) == "function" then pcall(self.drainQueue, self) end
                runAction(false)
            end
            local function check()
                if my ~= seq_token then return end
                if not out then
                    out = probeStart(url)
                    if not out then return reachable() end -- nothing to probe
                    waited = 0
                    return later(1, label .. " probe", check)
                end
                local res = probeResult(out)
                if res == nil and waited < 5 then -- curl still running (-m 3)
                    waited = waited + 1
                    return later(1, label .. " probe", check)
                end
                out = nil
                if res then
                    reachable()
                elseif os.time() - p0 < 60 then
                    later(1, label .. " probe", check)
                else
                    logger.warn(TAG .. label .. ": server unreachable, skipping")
                    finish()
                end
            end
            guarded(label .. " probe", check)
        end

        -- whenReachable must run once per sequence, whether NetworkMgr's callback or our
        -- own connection poll gets there first.
        local reached = false
        local function whenReachableOnce()
            if reached or my ~= seq_token then return end
            reached = true
            whenReachable()
        end

        -- Poll until connected. Needed when a connection attempt is already running:
        -- NetworkMgr then answers "A previous connection attempt is still ongoing!" and
        -- drops our callback.
        local function waitUntilConnected(first_delay)
            local tries = 0
            local function check()
                if my ~= seq_token or reached then return end
                if NetworkMgr:isConnected() then
                    whenReachableOnce()
                elseif tries < 30 then
                    tries = tries + 1
                    later(2, label .. " connect wait", check)
                else
                    turnOffUnlessYours(label)
                    resetState(label .. ": Wi-Fi didn't connect within 60 s, skipping")
                    saveDiag(label .. ": Wi-Fi didn't connect within 60 s")
                end
            end
            later(first_delay, label .. " connect wait", check)
        end

        -- Note: on a Kindle, NetworkMgr:isWifiOn() only means "the wlan0 interface exists"
        -- (the Wi-Fi module is loaded). That is also true right after a wake-up and after
        -- Wi-Fi was switched off, while nothing is trying to connect. So the decisions
        -- below use isConnected() (wlan0 has an address) and NetworkMgr.pending_connection
        -- (KOReader's own attempt is running), never isWifiOn(). v1.1 waited for "Wi-Fi
        -- that is on" to connect by itself and skipped every sync after 60 s.
        local restarted = false
        local switchOn
        local attempts = 0
        local empty_fails = 0    -- failed attempts in a row whose scan found no network
        local saw_empty = false  -- any such attempt in this sequence
        local warm_next = true   -- warm up first (see WARMUP_WAIT), and after an attempt that found no network
        local warmups = 0

        -- Retry after a failed attempt, once wifid answers again. Seen in practice: right
        -- after Wi-Fi is switched on (or after a wake-up) the Kindle's wifid restarts and
        -- doesn't answer lipc for a few seconds, so the scan comes back empty and KOReader
        -- gives up within a second ("Initial Wi-Fi scan yielded no results" -> "Connection
        -- failed"). A few seconds later the same attempt works.
        local function retryWhenWifidReady(delay)
            local tries = 0
            local function poll()
                if my ~= seq_token then return end
                if wifidReady() or tries >= 20 then
                    return later(2, label .. " connect", switchOn)
                end
                tries = tries + 1
                later(1, label .. " wifid poll", poll)
            end
            later(delay or RETRY_DELAYS[attempts] or RETRY_DELAYS[#RETRY_DELAYS], label .. " wifid poll", poll)
        end

        -- wifid stuck (see "wifid trouble"): save the system log, restart wifid, wait for
        -- the restart and WIFID_RESTART_SETTLE s more, then the next attempt.
        local function restartWifid()
            last_wifid_restart = os.time()
            empty_fails = 0
            logger.warn(TAG .. label .. ": " .. WIFID_RESTART_AFTER .. " scans in a row found no network at all,"
                .. " restarting the Wi-Fi service (wifid); Wi-Fi state and system log saved to " .. diagFile())
            if not runDiag(label .. ": no network found " .. WIFID_RESTART_AFTER .. " times, restarting wifid", true) then
                logger.warn(TAG .. label .. ": couldn't start the wifid restart")
                return retryWhenWifidReady()
            end
            local waited = 0
            local function waitRestart()
                if my ~= seq_token then return end
                local f = io.open(RESTART_MARK, "r")
                if f then f:close() end
                if f or waited >= 30 then
                    if f then
                        logger.info(TAG .. label .. ": wifid restarted")
                    else
                        logger.warn(TAG .. label .. ": wifid restart not done after 30 s, trying anyway")
                    end
                    return retryWhenWifidReady(WIFID_RESTART_SETTLE)
                end
                waited = waited + 1
                later(1, label .. " wifid restart wait", waitRestart)
            end
            later(1, label .. " wifid restart wait", waitRestart)
        end

        -- Warm-up: first in every sequence, and after an attempt whose scan found no network
        -- at all. Seen 2026-12-11 on
        -- a PW4 (/var/log/messages): on every connection request wifid answered "wakeup
        -- action=delayed, driver=unavailable" and needed 2-4 s to load the Wi-Fi driver.
        -- KOReader scans at once, gets an empty list and switches Wi-Fi off again
        -- (_abortWifiConnection) within a second, which unloads the driver. 9 attempts in
        -- 4 minutes failed like that. A manual Wi-Fi-on from the menu then worked: with
        -- interactive set, KOReader leaves Wi-Fi on after an empty scan, and wifid
        -- connected to the known network by itself 8 s later. And 12-11 19:35, after a
        -- hibernation wake-up: the scan came back empty, KOReader switched Wi-Fi off while
        -- the driver was loading, and wifid crashed (connected only 33 s later). So: switch Wi-Fi on the
        -- way KOReader's Wi-Fi restore does (no scan), and wait for that connection.
        -- Not connected after WARMUP_WAIT s: go on with a normal attempt (by then the
        -- driver is up, so its scan sees the networks).
        local function warmUp()
            warmups = warmups + 1
            logger.info(TAG .. label .. ": " .. (attempts > 0 and "no network found last time, " or "")
                .. "switching Wi-Fi on without a scan and giving the Kindle up to " .. WARMUP_WAIT
                .. " s to connect by itself")
            koreader_wifi = true -- we asked for it: not a connection the Kindle made on its own
            local ok, err = pcall(NetworkMgr.restoreWifiAsync, NetworkMgr)
            if not ok then
                logger.warn(TAG .. label .. ": couldn't switch Wi-Fi on: " .. tostring(err))
                return later(1, label .. " connect", switchOn)
            end
            local w0 = os.time()
            local function poll()
                if my ~= seq_token or reached then return end
                if NetworkMgr:isConnected() then
                    logger.info(TAG .. label .. ": the Kindle connected by itself after " .. (os.time() - w0) .. " s")
                    return whenReachableOnce()
                end
                if NetworkMgr.pending_connection then -- you started a connection meanwhile
                    logger.info(TAG .. label .. ": a connection attempt is already running, waiting for it")
                    return waitUntilConnected(0)
                end
                if os.time() - w0 >= WARMUP_WAIT then
                    logger.warn(TAG .. label .. ": not connected after " .. WARMUP_WAIT .. " s, scanning")
                    return switchOn()
                end
                later(1, label .. " warm-up", poll)
            end
            later(1, label .. " warm-up", poll)
        end

        -- Switch Wi-Fi on the normal way (beforeWifiAction). If KOReader is already
        -- connecting (an earlier sync, or you), don't start a second attempt: it would get
        -- "A previous connection attempt is still ongoing!" and drop our callback.
        switchOn = function()
            if my ~= seq_token then return end
            if NetworkMgr.pending_connection then
                logger.info(TAG .. label .. ": a connection attempt is already running, waiting for it")
                return waitUntilConnected(0)
            end
            if warm_next and warmups < MAX_WARMUPS and type(NetworkMgr.restoreWifiAsync) == "function" then
                warm_next = false
                return warmUp()
            end
            warm_next = false
            attempts = attempts + 1
            local scans_before = scan_count
            local r = NetworkMgr:beforeWifiAction(whenReachableOnce)
            if r == false then
                -- the scan of this attempt found no network at all (not even unknown ones)
                local empty = scan_count > scans_before and last_scan_empty
                empty_fails = empty and empty_fails + 1 or 0
                saw_empty = saw_empty or empty
                warm_next = empty
                if attempts < MAX_ATTEMPTS then
                    logger.warn(TAG .. label .. ": Wi-Fi connection failed (attempt " .. attempts .. "), retrying"
                        .. (empty and " (no network found)" or ""))
                    if empty_fails >= WIFID_RESTART_AFTER and mayRestartWifid() then
                        return restartWifid()
                    end
                    -- the next attempt is a warm-up: no point waiting with Wi-Fi off
                    return retryWhenWifidReady((empty and warmups < MAX_WARMUPS) and WARMUP_DELAY or nil)
                end
                logger.warn(TAG .. label .. ": Wi-Fi connection failed " .. attempts .. " times ("
                    .. (empty and "no network found" or "no known network?") .. "), skipping")
                turnOffUnlessYours(label) -- normally the backend already did
                seq_active = false
                setQuiet(5) -- the error pop-up may come just after
                if saw_empty then saveDiag(label .. ": Wi-Fi connection failed " .. attempts .. " times") end
            else
                waitUntilConnected(4) -- fallback, in case the callback gets dropped
            end
        end

        -- A connection the Kindle made by itself (see koreader_wifi): switch Wi-Fi off,
        -- wait until the address is gone, then switch it on properly. Once per sequence.
        local function restartStrayWifi()
            restarted = true
            logger.info(TAG .. label .. ": Wi-Fi was connected by the Kindle itself, restarting it")
            NetworkMgr:disableWifi()
            local tries = 0
            local function waitOff()
                if my ~= seq_token then return end
                if NetworkMgr:isConnected() and tries < 10 then
                    tries = tries + 1
                    return later(1, label .. " Wi-Fi off wait", waitOff)
                end
                later(2, label .. " connect", switchOn)
            end
            later(1, label .. " Wi-Fi off wait", waitOff)
        end

        local function connect()
            if my ~= seq_token then return end
            if NetworkMgr:isConnected() then
                if not restarted and not koreader_wifi and not user_wifi then
                    return restartStrayWifi()
                end
                logger.info(TAG .. label .. ": Wi-Fi already connected")
                return whenReachableOnce()
            end
            switchOn()
        end

        if not wait_wifid then
            return connect()
        end
        local tries = 0
        local function poll()
            if my ~= seq_token then return end
            if wifidReady() then
                logger.info(TAG .. label .. ": Wi-Fi service ready after " .. (os.time() - t0) .. " s")
                later(3, label .. " connect", connect) -- give wifid a moment more
            elseif tries < 30 then
                tries = tries + 1
                later(2, label .. " wifid poll", poll)
            else
                resetState(label .. ": Wi-Fi service not ready after 60 s, skipping")
                saveDiag(label .. ": Wi-Fi service not ready after 60 s")
            end
        end
        poll()
    end

    -- ---- bookorbit: its own entry points (the kosync/cwasync hooks below don't apply)
    -- BookOrbit runs every sync as a job in its sync coordinator (a Trapper coroutine,
    -- HTTP in a subprocess), so the actions below only start jobs, and the sequence
    -- waits until the coordinator is idle before Wi-Fi goes off.
    if name == "bookorbit" then
        local orig_pull = Plugin.requestProgressPull
        local orig_drain = Plugin.requestLifecycleOutboxDrain
        local orig_disconnecting = Plugin._onNetworkDisconnecting

        local function jobsIdle(self)
            if self._checking_update then return false end -- runs outside the coordinator
            local c = self:getSyncCoordinator()
            return not c:isBusy() and (c:queuedCount() or 0) == 0
        end
        -- Logged in, and "Skip when offline" (never wake Wi-Fi just to sync) is off.
        local function mayWakeWifi(self)
            return self:isLoggedIn()
                and not (type(self.settings) == "table" and self.settings.skip_sync_when_offline)
        end
        local function run(self, label, wait_wifid, fn)
            return guarded(label, backgroundSync, self, label, fn, wait_wifid,
                function() return jobsIdle(self) end)
        end

        -- Book open (BookOrbit pulls once it has matched the book) and wake-up (the
        -- stock _onResume pulls 1 s after wake-up, which is what fails on a Kindle):
        -- send the queue first, then pull.
        Plugin.requestProgressPull = function(self, ensure_networking, interactive, source, ...)
            if interactive or not ensure_networking
                    or (source ~= "reader_ready" and source ~= "resume")
                    or not mayWakeWifi(self) then
                return orig_pull(self, ensure_networking, interactive, source, ...)
            end
            local wake = source == "resume"
            local label = wake and "wake pull" or "open pull"
            local ok = run(self, label, wake, function()
                orig_drain(self, wake and "resume" or "book_open")
                if not (self.ui and self.ui.document) then return end -- book closed meanwhile
                self.pull_timestamp = 0
                orig_pull(self, false, false, source)
            end)
            if not ok then return orig_pull(self, ensure_networking, interactive, source, ...) end
        end

        -- Sleep: _onSuspend has queued the snapshot; stock sends it only if Wi-Fi is
        -- already on. ("close" isn't handled: the queue is sent with the next sync.)
        Plugin.requestLifecycleOutboxDrain = function(self, source, interactive, ...)
            if interactive or source ~= "suspend" or not mayWakeWifi(self) then
                return orig_drain(self, source, interactive, ...)
            end
            local ok = run(self, "sleep push", false, function()
                orig_drain(self, "suspend")
            end)
            if not ok then return orig_drain(self, source, interactive, ...) end
            return false
        end

        Plugin._onNetworkConnected = function(self, ...)
            if seq_active then return end -- the sequence sends and pulls itself
            return orig_connected(self, ...)
        end

        -- BookOrbit pushes the position when Wi-Fi is about to go off. Not when this
        -- patch switches it off: the sequence has just synced, and the push would race
        -- the radio going down.
        if isCallable(orig_disconnecting) then
            Plugin._onNetworkDisconnecting = function(self, ...)
                if seq_active then return end
                return orig_disconnecting(self, ...)
            end
        end

        logger.info(TAG .. "patched " .. name .. " (v1.4)")
        return
    end

    -- ---- manual (and other) calls: as usual, then Wi-Fi off if it had to be switched on
    local function runAndTurnOff(orig, self, ...)
        local online = false
        pcall(function() online = NetworkMgr:isOnline() end)
        local r1, r2, r3 = orig(self, ...)
        if online then
            later(2, "manual turn-off", function()
                if not seq_active and NetworkMgr:getBeforeActionFlag() then
                    NetworkMgr:afterWifiAction()
                end
            end)
        end
        return r1, r2, r3
    end

    Plugin.getProgress = function(self, ensure_networking, interactive, ...)
        pcall(hookClient, name) -- result logging for every pull, also manual ones
        if self._autosync_quiet_open_pull and not interactive then
            -- the stock book-open pull (onReaderReady) -> run it as a quiet sequence. It takes
            -- over a sync still running, e.g. the close push of the book just closed (whose
            -- position it sends first); the stock pull would scan and connect on its own,
            -- next to that sequence. Seen on the test bench: KOReader's silent reload.
            self._autosync_quiet_open_pull = nil
            local ok = guarded("open pull", backgroundSync, self, "open pull", function()
                self.pull_timestamp = 0
                orig_get(self, false, false)
            end, false)
            if ok then return end
            -- our code failed: fall through to the stock pull
        end
        if seq_active then
            return orig_get(self, ensure_networking, interactive, ...)
        end
        return runAndTurnOff(orig_get, self, ensure_networking, interactive, ...)
    end

    Plugin.updateProgress = function(self, ensure_networking, interactive, ...)
        pcall(hookClient, name) -- result logging for every push, also manual ones
        if seq_active then
            return orig_update(self, ensure_networking, interactive, ...)
        end
        return runAndTurnOff(orig_update, self, ensure_networking, interactive, ...)
    end

    -- registerEvents() runs in onReaderReady, i.e. after this patch, so it hooks the
    -- replaced handlers below.
    Plugin.onReaderReady = function(self, ...)
        if self.settings and self.settings.auto_sync then
            self._autosync_quiet_open_pull = true
        end
        return orig_ready(self, ...)
    end

    Plugin._onResume = function(self, ...)
        -- Same exception as the stock plugins: auto_restore_wifi handles it itself.
        local restore = false
        pcall(function()
            restore = Device:hasWifiRestore() and NetworkMgr.wifi_was_on
                and G_reader_settings:isTrue("auto_restore_wifi") and true or false
        end)
        if restore then return end
        local ok = guarded("wake pull", backgroundSync, self, "wake pull", function()
            if not (self.ui and self.ui.document) then return end -- book closed meanwhile
            self.pull_timestamp = 0
            orig_get(self, false, false)
        end, true)
        if not ok then return orig_resume(self, ...) end
    end

    Plugin._onSuspend = function(self, ...)
        local ok = guarded("sleep push", backgroundSync, self, "sleep push", function()
            if not (self.ui and self.ui.document) then return end
            orig_update(self, false, false, true)
        end, false)
        if not ok then return orig_suspend(self, ...) end
    end

    Plugin._onNetworkConnected = function(self, ...)
        if seq_active then return end -- the sequence pulls itself, once the server answers
        return orig_connected(self, ...)
    end

    -- ---- closing a book (cwasync; see "Closing a book" at the top). kosync queues the
    -- position at close by itself and sends it with the next sync (drainQueue).
    local orig_close = Plugin._onCloseDocument
    local close_hooked = false
    if name == "cwasync" and isCallable(orig_close) and isCallable(Plugin.getDocumentDigest)
            and isCallable(Plugin.getLastProgress) and isCallable(Plugin.getLastPercent) then
        local function closePush(self)
            -- as the stock handler: Android's Wi-Fi settings would trigger these
            self.onResume = nil
            self.onSuspend = nil
            local digest = self:getDocumentDigest()
            if not digest then return end
            local progress = self:getLastProgress()
            local percentage = self:getLastPercent()
            if server_pos[digest] ~= nil and server_pos[digest] == tostring(progress) then
                logger.info(TAG .. "close push: the server already has this position, Wi-Fi stays off")
                return
            end
            -- The book is gone by the time this is sent: a stand-in for the plugin with
            -- the position of this moment (updateProgress reads it through these).
            local file = self.view and self.view.document and self.view.document.file
            local snap = setmetatable({
                getDocumentDigest = function() return digest end,
                getLastProgress = function() return progress end,
                getLastPercent = function() return percentage end,
                view = { document = { file = file } },
                push_timestamp = 0,
                pull_timestamp = 0,
            }, { __index = self })
            pending_close = { plugin = snap, update = orig_update, t = os.time() }
            logger.info(TAG .. "close push: Wi-Fi is off, sending the position in the background")
            backgroundSync(snap, "close push", function() end, false)
        end
        Plugin._onCloseDocument = function(self, ...)
            local online = false
            pcall(function() online = NetworkMgr:isOnline() end)
            if online or exiting then return orig_close(self, ...) end
            if not guarded("close push", closePush, self) then return orig_close(self, ...) end
        end
        close_hooked = true
    end

    logger.info(TAG .. "patched " .. name .. " (v1.4" .. (close_hooked and ", close" or "") .. ")")
end

userpatch.registerPatchPluginFunc("kosync", function(Plugin) patchSyncPlugin(Plugin, "kosync") end)
userpatch.registerPatchPluginFunc("cwasync", function(Plugin) patchSyncPlugin(Plugin, "cwasync") end)
userpatch.registerPatchPluginFunc("bookorbit", function(Plugin) patchSyncPlugin(Plugin, "bookorbit") end)
