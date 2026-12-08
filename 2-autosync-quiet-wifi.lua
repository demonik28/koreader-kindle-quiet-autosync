--[[
2-autosync-quiet-wifi.lua: a KOReader user patch for Kindle (version 1.3)

Makes automatic progress sync quiet, and keeps Wi-Fi off between syncs. It works with
KOReader's built-in "Progress sync" plugin (kosync) and with the "CWA Progress Sync" plugin
from Calibre-Web-Automated (cwasync).

What it does: with auto sync on, every automatic sync (open a book = pull, sleep = push,
wake = pull) runs as one quiet sequence:
  1. On wake-up only: wait until the Kindle's Wi-Fi service (wifid) answers lipc queries.
     The stock plugins pull 1 s after wake-up, while wifid may still be unavailable.
     The scan then comes back empty and you get "Connection failed" after a wake-up,
     until you toggle Wi-Fi by hand (cf. koreader/koreader#12834).
  2. If Wi-Fi isn't connected, switch it on (NetworkMgr:beforeWifiAction). If it is
     connected but KOReader never asked for it, restart it first. After a hibernation
     wake-up (or a wifid restart) the Kindle reconnects to a known network on its own,
     and that connection may not work until Wi-Fi is switched on properly.
     If the attempt fails at once (the Kindle's wifid sometimes restarts just then and
     the scan comes back empty), try again when wifid answers, up to 3 attempts.
  3. Wait until the sync server answers (curl in the background, any HTTP status counts).
     That's useful when the server sits behind a VPN or a slow DNS.
  4. Pull or push.
  5. Switch Wi-Fi off again, unless YOU switched it on (Wi-Fi toggle in the menu or a
     gesture, e.g. for SSH). Anything else that brought Wi-Fi up gets switched off:
     overlapping syncs, or the Kindle reconnecting by itself during a wake-up.
During these background syncs the routine Wi-Fi pop-ups ("Connecting to Wi-Fi…",
"Scanning for networks…", "Connecting to network <SSID>…") and network errors are
hidden; they're written to crash.log instead. Away from home without a known network you
would otherwise get an error on every wake / open / sleep. Manual syncs (menu or gesture)
behave as usual, and Wi-Fi they had to switch on goes off afterwards. The "jump to the
newer position?" question is not touched.

Requirements: a Kindle, KOReader with the kosync or cwasync plugin, auto sync ON, and
Settings -> Network -> "Action when Wi-Fi is off" = turn on; "Action when done with
Wi-Fi" = turn off. Enable auto sync in ONE of the two plugins only. On other devices
the patch does nothing (it relies on Kindle's wifid and curl).

Install: copy this file to koreader/patches/ and restart KOReader.
Check:   grep autosync-quiet /mnt/us/koreader/crash.log
         "patched kosync" / "patched cwasync" = active
         "NOT patching ..." = KOReader or the plugin changed, so the patch stays out of the way
Undo:    delete the file and restart KOReader.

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
-- Connection attempts per sync, and the pause before a retry (see retryWhenWifidReady).
local MAX_ATTEMPTS = 3
local RETRY_DELAY = 5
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
-- settings.custom_server, else kosync's default from the plugin's api.json.
local function syncServerUrl(plugin)
    local s = type(plugin.settings) == "table" and plugin.settings or {}
    local url = s.server or s.custom_server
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
    local function backgroundSync(self, label, action, wait_wifid)
        seq_token = seq_token + 1
        local my = seq_token
        seq_active = true
        setQuiet(150)
        local t0 = os.time()

        later(150, label .. " safety net", function()
            if my == seq_token and seq_active then
                turnOffUnlessYours(label)
                resetState(label .. ": gave up after 150 s")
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

        -- Probe the server every ~1-4 s for up to 60 s, then run the action.
        local function whenReachable()
            local p0 = os.time()
            local url = syncServerUrl(self)
            local out, waited
            local function reachable()
                logger.info(TAG .. label .. ": server reachable after " .. (os.time() - t0) .. " s")
                -- kosync keeps progress updates that failed earlier in a queue
                if type(self.drainQueue) == "function" then pcall(self.drainQueue, self) end
                guarded(label .. " action", action)
                finish()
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

        -- Retry after a failed attempt, once wifid answers again. Seen in practice: right
        -- after Wi-Fi is switched on (or after a wake-up) the Kindle's wifid restarts and
        -- doesn't answer lipc for a few seconds, so the scan comes back empty and KOReader
        -- gives up within a second ("Initial Wi-Fi scan yielded no results" -> "Connection
        -- failed"). A few seconds later the same attempt works.
        local function retryWhenWifidReady()
            local tries = 0
            local function poll()
                if my ~= seq_token then return end
                if wifidReady() or tries >= 20 then
                    return later(2, label .. " connect", switchOn)
                end
                tries = tries + 1
                later(1, label .. " wifid poll", poll)
            end
            later(RETRY_DELAY, label .. " wifid poll", poll)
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
            attempts = attempts + 1
            local r = NetworkMgr:beforeWifiAction(whenReachableOnce)
            if r == false then
                if attempts < MAX_ATTEMPTS then
                    logger.warn(TAG .. label .. ": Wi-Fi connection failed (attempt " .. attempts .. "), retrying")
                    return retryWhenWifidReady()
                end
                logger.warn(TAG .. label .. ": Wi-Fi connection failed " .. attempts .. " times (no known network?), skipping")
                turnOffUnlessYours(label) -- normally the backend already did
                seq_active = false
                setQuiet(5) -- the error pop-up may come just after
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
            end
        end
        poll()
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
        if seq_active then
            return orig_get(self, ensure_networking, interactive, ...)
        end
        if self._autosync_quiet_open_pull and not interactive then
            -- the stock book-open pull (onReaderReady) -> run it as a quiet sequence
            self._autosync_quiet_open_pull = nil
            local ok = guarded("open pull", backgroundSync, self, "open pull", function()
                self.pull_timestamp = 0
                orig_get(self, false, false)
            end, false)
            if ok then return end
            -- our code failed: fall through to the stock pull
        end
        return runAndTurnOff(orig_get, self, ensure_networking, interactive, ...)
    end

    Plugin.updateProgress = function(self, ensure_networking, interactive, ...)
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

    logger.info(TAG .. "patched " .. name .. " (v1.3)")
end

userpatch.registerPatchPluginFunc("kosync", function(Plugin) patchSyncPlugin(Plugin, "kosync") end)
userpatch.registerPatchPluginFunc("cwasync", function(Plugin) patchSyncPlugin(Plugin, "cwasync") end)
