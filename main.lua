require "import"
import "android.widget.*"
import "android.view.*"
import "android.app.*"
import "android.content.*"
import "android.media.MediaPlayer"
import "android.os.*"
import "java.lang.Runnable"
import "java.lang.Thread"
import "java.lang.System"
import "android.net.Uri"
import "java.io.File"
import "java.util.Calendar"
import "com.androlua.Http"
import "com.androlua.LuaDialog"
import "android.speech.tts.TextToSpeech"
import "java.util.Locale"
import "android.media.ToneGenerator"
import "android.media.AudioManager"
import "android.os.Vibrator"
import "android.os.Build"
import "android.os.VibrationEffect"

-- ========= VERSION & REMOTE CONFIG =========
local CURRENT_VERSION = "1.2"
local VERSION_URL = "https://raw.githubusercontent.com/blindpowerhub-hash/Battery-speak-assistant/main/virgin.txt"
local UPDATE_CODE_URL = "https://raw.githubusercontent.com/blindpowerhub-hash/Battery-speak-assistant/main/main.lua"
local NOTES_URL = "https://raw.githubusercontent.com/blindpowerhub-hash/Battery-speak-assistant/main/note.txt"
local ENCRYPT_HEADER = "BTPENC1:"
local DECRYPT_KEY = "" -- Set your key if uploading encrypted payloads

local PLUGIN_PATH = (function()
  local ok, info = pcall(function() return debug.getinfo(1, "S") end)
  if ok and info and info.source then
    local p = info.source:match("^@?(.*)$")
    if p and p ~= "" then return p end
  end
  return "/storage/emulated/0/解说/Plugins/Battery speak assistant/main.lua"
end)()

local updateInProgress = false
local remoteNotesCache = "Loading notes..."

local ctxRoot = service or activity

-- ========= PREFS =========
local prefs = ctxRoot.getSharedPreferences("BatterySpeak", 0)
local editor = prefs.edit()
local autoUpdatePrefs = ctxRoot.getSharedPreferences("AutoUpdatePrefs", Context.MODE_PRIVATE)

local function trim(s)
  if s == nil then return "" end
  return tostring(s):gsub("^%s*(.-)%s*$", "%1")
end

local function normalizeVersionString(v)
  v = trim(v):gsub("^v", ""):gsub("^V", "")
  return v
end

local function parseVersionTuple(v)
  v = normalizeVersionString(v)
  local major, minor, patch = v:match("^(%d+)%.?(%d*)%.?(%d*)$")
  if not major then return nil end
  return {
    tonumber(major) or 0,
    tonumber(minor) or 0,
    tonumber(patch) or 0
  }
end

local function isNewerVersion(remoteVer, localVer)
  local r = parseVersionTuple(remoteVer)
  local l = parseVersionTuple(localVer)
  if r and l then
    for i = 1, 3 do
      if r[i] > l[i] then return true end
      if r[i] < l[i] then return false end
    end
    return false
  end
  local rn = normalizeVersionString(remoteVer)
  local ln = normalizeVersionString(localVer)
  return rn ~= "" and rn ~= ln
end

local function getSpeakEnabled()
  return prefs.getBoolean("speakEnabled", false)
end

local function setSpeakEnabled(v)
  editor.putBoolean("speakEnabled", v)
  editor.apply()
end

local function getBgEnabled()
  return prefs.getBoolean("bgEnabled", true)
end

local function setBgEnabled(v)
  editor.putBoolean("bgEnabled", v)
  editor.apply()
end

local function getNightModeEnabled()
  return prefs.getBoolean("nightModeEnabled", false)
end

local function setNightModeEnabled(v)
  editor.putBoolean("nightModeEnabled", v)
  editor.apply()
end

local function getRepeat()
  local r = prefs.getInt("repeat", 1)
  if r < 1 or r > 5 then return 1 end
  return r
end

local function setRepeat(v)
  editor.putInt("repeat", v)
  editor.apply()
end

-- "audio" = Assistant Voice (12 MP3 files), "tts" = Device TTS
local function getVoiceMode()
  return prefs.getString("voiceMode", "audio")
end

local function setVoiceMode(mode)
  editor.putString("voiceMode", mode)
  editor.apply()
end

-- ========= AUDIO (CLEAN 12-FILE OFFLINE MAPPING) =========
local folder = "/storage/emulated/0/解说/Plugins/Battery speak assistant/Batteryspeakassistant/"

local audio = {
  sample = folder .. "sample_081645067.mp3",
  connected = folder .. "charger-connected-2_081833220.mp3",
  disconnected = folder .. "charger-disconnected-2_081932304.mp3",
  [10] = folder .. "battery-en-10_005437472.mp3",
  [20] = folder .. "battery-en-20_005607327.mp3",
  [30] = folder .. "battery-en-30_010019154.mp3",
  [40] = folder .. "battery-en-40_010159530.mp3",
  [50] = folder .. "battery-en-50_010256445.mp3",
  [60] = folder .. "battery-en-60_010354447.mp3",
  [70] = folder .. "battery-en-70_080809587.mp3",
  [90] = folder .. "battery-en-90_081106004.mp3",
  [100] = folder .. "battery-en-100_081212915.mp3"
}

local player = MediaPlayer()
local playToken = 0
local ttsEngine = nil
local ttsReady = false

local function initTts()
  if ttsEngine then return end
  pcall(function()
    ttsEngine = TextToSpeech(ctxRoot, luajava.createProxy("android.speech.tts.TextToSpeech$OnInitListener", {
      onInit = function(status)
        if status == TextToSpeech.SUCCESS then
          pcall(function()
            ttsEngine.setLanguage(Locale.getDefault())
          end)
          ttsReady = true
        end
      end
    }))
  end)
end

local function speakWithTts(text, repeatCount)
  initTts()
  if not ttsEngine or not ttsReady then return false end
  local ok = pcall(function()
    for i = 1, repeatCount do
      local mode = (i == 1) and TextToSpeech.QUEUE_FLUSH or TextToSpeech.QUEUE_ADD
      ttsEngine.speak(tostring(text), mode, nil, "btp_tts_" .. tostring(i))
    end
  end)
  return ok
end

local function openDeviceTtsSettings()
  pcall(function()
    local intent = Intent("com.android.settings.TTS_SETTINGS")
    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    ctxRoot.startActivity(intent)
  end)
end

local function fileExists(path)
  if not path then return false end
  local ok, exists = pcall(function()
    return File(path).exists()
  end)
  return ok and exists
end

local function countMissingAudios()
  local missing = 0
  for _, path in pairs(audio) do
    if not fileExists(path) then
      missing = missing + 1
    end
  end
  return missing
end

function playAudio(path, repeatCount, forcePlay, ttsFallbackText)
  if not forcePlay and not getSpeakEnabled() then return end

  repeatCount = repeatCount or getRepeat()
  if repeatCount < 1 then repeatCount = 1 end

  if getVoiceMode() == "tts" and ttsFallbackText then
    if speakWithTts(ttsFallbackText, repeatCount) then
      return
    end
  end

  if not fileExists(path) then return end

  playToken = playToken + 1
  local currentToken = playToken

  pcall(function()
    local count = 0

    local function playOnce()
      if currentToken ~= playToken then return end
      if count >= repeatCount then return end
      count = count + 1

      player.stop()
      player.reset()
      player.setDataSource(path)
      player.setOnPreparedListener{
        onPrepared = function(mp)
          if currentToken ~= playToken then return end
          mp.start()
        end
      }
      player.setOnCompletionListener{
        onCompletion = function()
          if currentToken ~= playToken then return end
          playOnce()
        end
      }
      player.prepareAsync()
    end

    playOnce()
  end)
end

-- ========= BATTERY & NIGHT MODE =========
local lastCharging = nil
local lastPowerEventTime = 0
local POWER_DEBOUNCE_MS = 1200
local lastAnnouncedCharging = -1
local lastAnnouncedDischarging = -1
local currentLevel = 0
local currentCharging = false

local function isNightQuietTime()
  if not getNightModeEnabled() then return false end
  local cal = Calendar.getInstance()
  local hour = cal.get(Calendar.HOUR_OF_DAY)
  return (hour >= 22) or (hour < 6)
end

local function parseBatteryIntent(intent)
  if not intent then
    return currentLevel, currentCharging
  end
  local level = intent.getIntExtra("level", currentLevel)
  local scale = intent.getIntExtra("scale", 100)
  if scale and scale > 0 and scale ~= 100 then
    level = math.floor((level * 100) / scale)
  end
  local status = intent.getIntExtra("status", -1)
  local plugged = intent.getIntExtra("plugged", 0)
  local isCharging = (status == BatteryManager.BATTERY_STATUS_CHARGING)
    or (status == BatteryManager.BATTERY_STATUS_FULL)
    or (plugged > 0)
  return level, isCharging
end

local function triggerPowerSound(nowCharging)
  if not getSpeakEnabled() then
    lastCharging = nowCharging
    return
  end

  local now = SystemClock.elapsedRealtime()
  if (now - lastPowerEventTime) < POWER_DEBOUNCE_MS then
    return
  end

  if lastCharging == nil then
    lastCharging = nowCharging
    return
  end

  if nowCharging ~= lastCharging then
    lastCharging = nowCharging
    lastPowerEventTime = now
    if nowCharging then
      playAudio(audio.connected, 1, false, "Charger connected")
    else
      playAudio(audio.disconnected, 1, false, "Charger disconnected")
    end
  end
end

local function processBatteryState(level, isCharging, fromPowerAction)
  currentLevel = level
  currentCharging = isCharging

  if fromPowerAction ~= nil then
    triggerPowerSound(fromPowerAction)
  else
    triggerPowerSound(isCharging)
  end

  if not getSpeakEnabled() then return end

  if isNightQuietTime() then
    if level == 10 and lastAnnouncedDischarging ~= 10 then
      lastAnnouncedDischarging = 10
      playAudio(audio[10], getRepeat(), false, "Battery 10 percent")
    end
    return
  end

  if audio[level] then
    if isCharging then
      if level ~= lastAnnouncedCharging then
        lastAnnouncedCharging = level
        lastAnnouncedDischarging = -1
        playAudio(audio[level], getRepeat(), false, "Battery " .. level .. " percent")
      end
    else
      if level ~= lastAnnouncedDischarging then
        lastAnnouncedDischarging = level
        lastAnnouncedCharging = -1
        playAudio(audio[level], getRepeat(), false, "Battery " .. level .. " percent")
      end
    end
  end
end

-- ========= INSTANT BROADCAST RECEIVER (NO POLLING DELAY) =========
local batteryReceiver = nil
local receiverRegistered = false

local function registerBatteryReceivers()
  if receiverRegistered then return end
  pcall(function()
    batteryReceiver = luajava.createProxy("android.content.BroadcastReceiver", {
      onReceive = function(ctx, intent)
        if not intent then return end
        local action = intent.getAction()
        if action == Intent.ACTION_POWER_CONNECTED then
          local sticky = ctxRoot.registerReceiver(nil, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
          local lvl, _ = parseBatteryIntent(sticky)
          processBatteryState(lvl, true, true)
        elseif action == Intent.ACTION_POWER_DISCONNECTED then
          local sticky = ctxRoot.registerReceiver(nil, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
          local lvl, _ = parseBatteryIntent(sticky)
          processBatteryState(lvl, false, false)
        elseif action == Intent.ACTION_BATTERY_CHANGED then
          local lvl, chg = parseBatteryIntent(intent)
          processBatteryState(lvl, chg, nil)
        end
      end
    })

    local filter = IntentFilter()
    filter.addAction(Intent.ACTION_BATTERY_CHANGED)
    filter.addAction(Intent.ACTION_POWER_CONNECTED)
    filter.addAction(Intent.ACTION_POWER_DISCONNECTED)
    ctxRoot.registerReceiver(batteryReceiver, filter)
    receiverRegistered = true
  end)
end

local function unregisterBatteryReceivers()
  if not receiverRegistered or not batteryReceiver then return end
  pcall(function()
    ctxRoot.unregisterReceiver(batteryReceiver)
  end)
  receiverRegistered = false
  batteryReceiver = nil
end

function startBg()
  registerBatteryReceivers()
  local sticky = ctxRoot.registerReceiver(nil, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
  local lvl, chg = parseBatteryIntent(sticky)
  lastCharging = chg
  currentLevel = lvl
  currentCharging = chg
end

function stopBg()
  unregisterBatteryReceivers()
end

-- ========= UI STATUS UPDATER =========
local uiHandler = Handler(Looper.getMainLooper())
local batteryText = nil
local uiActive = false

local function refreshBatteryLabel()
  if not batteryText then return end
  local stateLabel = currentCharging and "Charging" or "Discharging"
  local nightLabel = isNightQuietTime() and " | Night Quiet" or ""
  batteryText.setText("Current Battery: " .. currentLevel .. "% (" .. stateLabel .. ")" .. nightLabel)
end

local updateRunnable
updateRunnable = Runnable({
  run = function()
    if not uiActive then return end
    refreshBatteryLabel()
    uiHandler.postDelayed(updateRunnable, 3000)
  end
})

local function startUiUpdates()
  uiActive = true
  uiHandler.removeCallbacks(updateRunnable)
  refreshBatteryLabel()
  uiHandler.postDelayed(updateRunnable, 3000)
end

local function stopUiUpdates()
  uiActive = false
  uiHandler.removeCallbacks(updateRunnable)
end

-- ========= ONE-TIME NEW YEAR GREETING (2027-01-01 ONLY) =========
local function showOneTimeNewYearGreeting()
  local cal = Calendar.getInstance()
  local year = cal.get(Calendar.YEAR)
  local month = cal.get(Calendar.MONTH) -- 0 = January
  local day = cal.get(Calendar.DAY_OF_MONTH)

  if year ~= 2027 or month ~= 0 or day ~= 1 then
    return
  end

  local dateKey = "ny_greeting_shown_2027_01_01"
  if prefs.getBoolean(dateKey, false) then
    return
  end

  editor.putBoolean(dateKey, true)
  editor.apply()

  local dismissed = false
  local autoDismissHandler = Handler(Looper.getMainLooper())
  local greetingDlg = nil

  local autoDismissRunnable = Runnable({
    run = function()
      if not dismissed and greetingDlg then
        dismissed = true
        pcall(function() greetingDlg.dismiss() end)
      end
    end
  })

  local function closeGreeting()
    if dismissed then return end
    dismissed = true
    pcall(function() autoDismissHandler.removeCallbacks(autoDismissRunnable) end)
    if greetingDlg then
      pcall(function() greetingDlg.dismiss() end)
    end
  end

  greetingDlg = LuaDialog(ctxRoot)
  greetingDlg.setTitle("Happy New Year 2027")
  greetingDlg.setMessage("Wishing you a productive, safe, and prosperous 2027. Thank you for using BTP Battery Assistant.")
  greetingDlg.setCancelable(true)
  greetingDlg.setButton("Same to You", function()
    closeGreeting()
  end)
  greetingDlg.setButton2("OK", function()
    closeGreeting()
  end)
  greetingDlg.setOnDismissListener{
    onDismiss = function()
      dismissed = true
      pcall(function() autoDismissHandler.removeCallbacks(autoDismissRunnable) end)
    end
  }
  greetingDlg.show()

  autoDismissHandler.postDelayed(autoDismissRunnable, 12000)
end

-- ========= AUTO-UPDATE (NO-REPEAT + ENCRYPT HOOK) & REMOTE NOTES =========
local function playNotification()
  pcall(function()
    local tone = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 100)
    tone.startTone(ToneGenerator.TONE_PROP_ACK, 100)
    local vibrator = ctxRoot.getSystemService(Context.VIBRATOR_SERVICE)
    if vibrator then
      if Build.VERSION.SDK_INT >= 26 then
        vibrator.vibrate(VibrationEffect.createOneShot(200, VibrationEffect.DEFAULT_AMPLITUDE))
      else
        vibrator.vibrate(200)
      end
    end
  end)
end

local function showUpdateErrorDialog(title, message)
  Handler(Looper.getMainLooper()).post(Runnable({
    run = function()
      local errorDialog = LuaDialog(ctxRoot)
      errorDialog.setTitle(title)
      errorDialog.setMessage(message)
      errorDialog.setButton("OK", function()
        errorDialog.dismiss()
      end)
      errorDialog.show()
    end
  }))
end

local function decodeUpdatePayload(rawCode)
  rawCode = tostring(rawCode or "")
  if rawCode:sub(1, #ENCRYPT_HEADER) == ENCRYPT_HEADER then
    local body = rawCode:sub(#ENCRYPT_HEADER + 1)
    if DECRYPT_KEY == "" then
      return nil, "Encrypted update received without DECRYPT_KEY."
    end
    -- Simple XOR-hex hook; replace with your real decryptor if using AES/custom cipher
    local out = {}
    local klen = #DECRYPT_KEY
    local idx = 1
    for hexByte in body:gmatch("%x%x") do
      local b = tonumber(hexByte, 16)
      local k = DECRYPT_KEY:byte(((idx - 1) % klen) + 1)
      table.insert(out, string.char(b ~ k))
      idx = idx + 1
    end
    return table.concat(out), nil
  end
  return rawCode, nil
end

local function fetchRemoteNotes(onDone)
  local ts = tostring(System.currentTimeMillis())
  pcall(function()
    Http.get(NOTES_URL .. "?t=" .. ts, function(code, response)
      if code == 200 and response and trim(response) ~= "" then
        remoteNotesCache = response
      else
        remoteNotesCache = "Notes unavailable offline."
      end
      if onDone then
        Handler(Looper.getMainLooper()).post(Runnable({
          run = function() onDone(remoteNotesCache) end
        }))
      end
    end)
  end)
end

local function performUpdate(rawMainCode, onlineVersion)
  local mainCode, decodeErr = decodeUpdatePayload(rawMainCode)
  if decodeErr then
    showUpdateErrorDialog("Update Failed", decodeErr)
    return
  end
  if not mainCode or trim(mainCode) == "" then
    showUpdateErrorDialog("Update Failed", "Main plugin code is empty.")
    return
  end

  updateInProgress = true

  local function updateProcess()
    local targetPath = PLUGIN_PATH
    local success = false
    local tempPath = targetPath .. ".temp_update"
    local f = io.open(tempPath, "w")
    if f then
      f:write(mainCode)
      f:close()

      local fileExistsCheck = io.open(targetPath, "r")
      if fileExistsCheck then
        fileExistsCheck:close()
        local delSuccess = pcall(function() os.remove(targetPath) end)
        if delSuccess then
          local renameSuccess = pcall(function() os.rename(tempPath, targetPath) end)
          if renameSuccess then success = true end
        end
      else
        local renameSuccess = pcall(function() os.rename(tempPath, targetPath) end)
        if renameSuccess then success = true end
      end

      if not success then
        pcall(function() os.remove(tempPath) end)
      end
    end

    if success then
      updateInProgress = false
      autoUpdatePrefs.edit()
        .putString("lastUpdatedVersion", normalizeVersionString(onlineVersion))
        .putString("lastPromptedVersion", normalizeVersionString(onlineVersion))
        .apply()

      Handler(Looper.getMainLooper()).post(Runnable({
        run = function()
          playNotification()
          local successDialog = LuaDialog(ctxRoot)
          successDialog.setTitle("Update Successful")
          successDialog.setMessage("Updated to version " .. tostring(onlineVersion) .. ".\n\nClick OK to reload.")
          successDialog.setButton("OK", function()
            successDialog.dismiss()
            Handler(Looper.getMainLooper()).postDelayed(Runnable({
              run = function()
                local func, err = loadfile(targetPath)
                if func then
                  pcall(func)
                else
                  Toast.makeText(ctxRoot, "Error reloading plugin: " .. tostring(err), Toast.LENGTH_SHORT).show()
                end
              end
            }), 1200)
          end)
          successDialog.show()
        end
      }))
    else
      updateInProgress = false
      showUpdateErrorDialog("Update Failed", "Update failed. Please try again.")
    end
  end

  Thread(Runnable{ run = updateProcess }).start()
end

local function checkUpdate()
  if updateInProgress then return end
  local timestamp = tostring(System.currentTimeMillis())
  pcall(function()
    Http.get(VERSION_URL .. "?t=" .. timestamp, function(code, response)
      if code ~= 200 or not response then return end
      local onlineVersion = normalizeVersionString(response)
      if onlineVersion == "" then return end

      if not isNewerVersion(onlineVersion, CURRENT_VERSION) then
        return
      end

      -- Show dialog only once per new remote version
      local lastPrompted = normalizeVersionString(autoUpdatePrefs.getString("lastPromptedVersion", ""))
      if lastPrompted == onlineVersion then
        return
      end

      Http.get(UPDATE_CODE_URL .. "?t=" .. timestamp, function(code2, mainCode)
        if code2 ~= 200 or not mainCode or trim(mainCode) == "" then return end

        autoUpdatePrefs.edit().putString("lastPromptedVersion", onlineVersion).apply()

        Handler(Looper.getMainLooper()).post(Runnable({
          run = function()
            playNotification()
            local updateAlertDlg = LuaDialog(ctxRoot)
            updateAlertDlg.setTitle("Update Available!")
            updateAlertDlg.setMessage("A new version (" .. onlineVersion .. ") is available.\nCurrent version: " .. CURRENT_VERSION .. "\n\nWould you like to update now?")
            updateAlertDlg.setButton("Update Now", function()
              updateAlertDlg.dismiss()
              Toast.makeText(ctxRoot, "Downloading update...", Toast.LENGTH_SHORT).show()
              performUpdate(mainCode, onlineVersion)
            end)
            updateAlertDlg.setButton2("Later", function()
              updateAlertDlg.dismiss()
            end)
            updateAlertDlg.show()
          end
        }))
      end)
    end)
  end)
end

-- ========= ABOUT DIALOG (WITH DESCRIPTION, USAGE & NOTES) =========
function openAbout()
  local missing = countMissingAudios()
  local descriptionText = "BTP Battery Assistant announces battery milestones, charger connect/disconnect events, and Night Quiet Mode alerts for offline and TalkBack-friendly use."
  local usageText = "How to use:\n1. Turn on Battery Speak Enable.\n2. Tap Listen (Sample Audio) to test voice.\n3. In Settings, choose Assistant Voice (MP3) or Device TTS, Night Quiet Mode (10 PM - 6 AM), and Repeat Count."

  local aboutLayout = {
    ScrollView,
    {
      LinearLayout,
      orientation = "vertical",
      padding = "16dp",

      {
        TextView,
        text = "BTP Battery Assistant",
        textSize = "20sp"
      },
      {
        TextView,
        text = "Version: " .. CURRENT_VERSION
      },
      {
        TextView,
        text = "Developed by Blind Tech Power Hub"
      },
      {
        TextView,
        text = "Developer: Ibrahim Ansari"
      },
      {
        TextView,
        text = "\n" .. descriptionText
      },
      {
        TextView,
        text = "\n" .. usageText
      },
      {
        TextView,
        text = "\nAudio Slots Loaded: 12 (Missing files: " .. missing .. ")"
      },
      {
        TextView,
        id = "notesView",
        text = "\nNotes:\n" .. remoteNotesCache
      },
      {
        Button,
        text = "Refresh Notes",
        onClick = function()
          if notesView then notesView.setText("\nNotes:\nLoading notes...") end
          fetchRemoteNotes(function(txt)
            if notesView then notesView.setText("\nNotes:\n" .. txt) end
          end)
        end
      },
      {
        Button,
        text = "Contact Developer (WhatsApp)",
        onClick = function()
          local i = Intent(Intent.ACTION_VIEW)
          i.setData(Uri.parse("https://wa.me/917481878723"))
          ctxRoot.startActivity(i)
        end
      },
      {
        Button,
        text = "Back",
        onClick = function()
          aboutDlg.dismiss()
        end
      }
    }
  }

  aboutDlg = LuaDialog(ctxRoot)
  aboutDlg.setTitle("About")
  aboutDlg.setView(loadlayout(aboutLayout))
  aboutDlg.show()

  fetchRemoteNotes(function(txt)
    if notesView then notesView.setText("\nNotes:\n" .. txt) end
  end)
end

-- ========= SETTINGS DIALOG (NO ABOUT HERE, HAS VOICE & TTS) =========
function openSettings()
  local layout = {
    LinearLayout,
    orientation = "vertical",
    padding = "16dp",

    {
      CheckBox,
      id = "chkBg",
      text = "Run in Background"
    },
    {
      CheckBox,
      id = "chkNight",
      text = "Night Quiet Mode (10 PM - 6 AM: 10% & Charger only)"
    },
    {
      TextView,
      text = "Voice Source"
    },
    {
      Spinner,
      id = "voiceSpinner"
    },
    {
      Button,
      text = "Open Device TTS Settings",
      onClick = function()
        openDeviceTtsSettings()
      end
    },
    {
      TextView,
      text = "Repeat Count"
    },
    {
      Spinner,
      id = "repeatSpinner"
    },
    {
      Button,
      text = "Back",
      onClick = function()
        dlg.dismiss()
      end
    }
  }

  dlg = LuaDialog(ctxRoot)
  dlg.setTitle("Settings")
  dlg.setView(loadlayout(layout))
  dlg.show()

  local repeatItems = {"1", "2", "3", "4", "5"}
  local repeatAdapter = ArrayAdapter(ctxRoot, android.R.layout.simple_list_item_1, repeatItems)
  repeatSpinner.setAdapter(repeatAdapter)
  repeatSpinner.setSelection(getRepeat() - 1)

  local voiceItems = {"Assistant Voice (Original Audio)", "Device TTS"}
  local voiceAdapter = ArrayAdapter(ctxRoot, android.R.layout.simple_list_item_1, voiceItems)
  voiceSpinner.setAdapter(voiceAdapter)
  voiceSpinner.setSelection(getVoiceMode() == "tts" and 1 or 0)

  chkBg.setChecked(getBgEnabled())
  chkNight.setChecked(getNightModeEnabled())

  chkBg.setOnCheckedChangeListener{
    onCheckedChanged = function(v, c)
      setBgEnabled(c)
      if c then startBg() else stopBg() end
    end
  }

  chkNight.setOnCheckedChangeListener{
    onCheckedChanged = function(v, c)
      setNightModeEnabled(c)
      refreshBatteryLabel()
    end
  }

  voiceSpinner.setOnItemSelectedListener{
    onItemSelected = function(p, v, pos, id)
      if pos == 1 then
        setVoiceMode("tts")
        initTts()
      else
        setVoiceMode("audio")
      end
    end
  }

  repeatSpinner.setOnItemSelectedListener{
    onItemSelected = function(p, v, pos, id)
      setRepeat(pos + 1)
    end
  }
end

-- ========= MAIN UI (ACCESSIBILITY-FIRST ORDER) =========
local layout = {
  LinearLayout,
  orientation = "vertical",
  padding = "16dp",

  {
    TextView,
    id = "batteryText",
    text = "Current Battery: --%",
    textSize = "18sp"
  },
  {
    CheckBox,
    id = "chkSpeak",
    text = "Battery Speak Enable"
  },
  {
    Button,
    text = "Listen (Sample Audio)",
    onClick = function()
      playAudio(audio.sample, 1, true, "Sample battery assistant voice")
    end
  },
  {
    Button,
    text = "Settings",
    onClick = function()
      openSettings()
    end
  },
  {
    Button,
    text = "About",
    onClick = function()
      openAbout()
    end
  },
  {
    Button,
    text = "Apply & Exit",
    onClick = function()
      stopUiUpdates()
      dialog.dismiss()
    end
  },
  {
    TextView,
    text = "BTP Battery Assistant • Blind Tech Power Hub"
  }
}

dialog = LuaDialog(ctxRoot)
_G.mainDialog = dialog
dialog.setTitle("BTP Battery Assistant")
dialog.setView(loadlayout(layout))
dialog.setOnDismissListener{
  onDismiss = function()
    stopUiUpdates()
  end
}
dialog.show()

showOneTimeNewYearGreeting()

chkSpeak.setChecked(getSpeakEnabled())
chkSpeak.setOnCheckedChangeListener{
  onCheckedChanged = function(v, c)
    setSpeakEnabled(c)
    if c then
      local sticky = ctxRoot.registerReceiver(nil, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
      local lvl, chg = parseBatteryIntent(sticky)
      lastCharging = chg
      currentLevel = lvl
      currentCharging = chg
      refreshBatteryLabel()
    end
  end
}

if getBgEnabled() then
  startBg()
else
  local sticky = ctxRoot.registerReceiver(nil, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
  local lvl, chg = parseBatteryIntent(sticky)
  lastCharging = chg
  currentLevel = lvl
  currentCharging = chg
end

startUiUpdates()
fetchRemoteNotes()

Handler(Looper.getMainLooper()).postDelayed(Runnable({
  run = function()
    checkUpdate()
  end
}), 3000)
