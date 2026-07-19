local term = require("term")
local event = require("event")
local component = require("component")
local gpu = component.gpu
local filesystem = require("filesystem")
local ae2 = require("src.AE2")
local cfg = require("config")

local items = cfg.items
local sleepInterval = cfg.sleep
local timezone = cfg.timezone or 0
local filterChestSide = cfg.filterChestSide or nil 
local showTime = cfg.showTime

local cpuStatusCache = {}
local itemsCraftingCache = {}
local cpuStatusCacheTime = 0
local CPU_CACHE_DURATION = 2

-- Auto-update check
pcall(function()
  local shell = require("shell")
  shell.execute("updater silent")
end)

local function getRealTime()
  local tempfile = "/tmp/timefile"
  local file = filesystem.open(tempfile, "a")
  if file then
    file:close()
    local timestamp = filesystem.lastModified(tempfile) / 1000
    filesystem.remove(tempfile)
    return timestamp
  else
    return os.time()
  end
end

local function getLocalTime()
  local realTime = getRealTime()
  local offsetTime = realTime + (timezone * 3600)
  
  local timetable = os.date("*t", offsetTime)
  
  local min = timetable.min
  if min < 10 then min = "0" .. min end
  
  local sec = timetable.sec
  if sec < 10 then sec = "0" .. sec end
  
  return timetable.hour .. ":" .. min .. ":" .. sec
end

local function logInfoColoredAfterColon(msg, color)
    if type(msg) ~= "string" then msg = tostring(msg) end
    
    local prefix = ""
    if showTime then
        prefix = "[" .. getLocalTime() .. "] "
    end
    
    local before, after = msg:match("^(.-):%s*(.+)$")
    if not before then
        print(prefix .. msg)
        return
    end

    local old = gpu.getForeground()
    io.write(prefix .. before .. ": ")
    if color then gpu.setForeground(color) end
    io.write(after .. "\n")
    gpu.setForeground(old)
end

local function exitMaintainer()
  term.clear()
  term.setCursor(1, 1)
  print("Exit from Maintainer...")
  os.exit(0.5)
end

local function logInfo(msg)
    if showTime then
        print("[" .. getLocalTime() .. "] " .. msg)
    else
        print(msg)
    end
end

-- Function to scan filter chest and get paused items
local function getPausedItems()
  local pausedItems = {}
  
  if not filterChestSide then
    return pausedItems
  end
  
  if not component.isAvailable("inventory_controller") then
    logInfo("Warning: Inventory Controller not available, filter chest disabled")
    return pausedItems
  end
  
  local inv = component.inventory_controller
  local size = inv.getInventorySize(filterChestSide)
  
  if not size or size < 1 then
    logInfo("Warning: Filter chest not accessible on configured side")
    return pausedItems
  end
  
  for slot = 1, size do
    local stack = inv.getStackInSlot(filterChestSide, slot)
    if stack and stack.size and stack.size > 0 then
      local item_name = stack.label or stack.name
      if item_name then
        pausedItems[item_name] = true
      end
    end
  end
  
  return pausedItems
end

-- Both CPU state and active crafting outputs come from the same ME.getCpus()
-- snapshot. Keeping them together avoids a second network call each cycle.
local function getCraftingStatusCached()
  local currentTime = os.time()
  
  if currentTime - cpuStatusCacheTime >= CPU_CACHE_DURATION then
    if ae2.getCpuAndCraftingStatus then
      cpuStatusCache, itemsCraftingCache = ae2.getCpuAndCraftingStatus()
    else
      cpuStatusCache = ae2.getCpuStatus and ae2.getCpuStatus() or {}
      itemsCraftingCache = ae2.checkIfCrafting()
    end
    cpuStatusCacheTime = currentTime
  end
  
  return cpuStatusCache, itemsCraftingCache
end

local function isConfiguredItem(name)
  if not name then return false end
  return items[name] or items["drop of " .. name] or false
end

local function isPausedItem(pausedItems, name)
  if not name then return false end
  local withoutDrop = name:gsub("^[Dd]rop [Oo]f ", "")
  return pausedItems[name] or pausedItems["drop of " .. name] or pausedItems[withoutDrop] or false
end

while true do
  term.clear()
  term.setCursor(1, 1)
  print("Press Q to exit. Item inspection interval: " .. sleepInterval .. " sec.\n")

  -- Scan filter chest for paused items
  local pausedItems = getPausedItems()
  
  if filterChestSide and next(pausedItems) then
    local count = 0
    for _ in pairs(pausedItems) do count = count + 1 end
    logInfo("Filter chest active - " .. tostring(count) .. " items paused")
  end

  local cpus, itemsCrafting = getCraftingStatusCached()

  -- Allow Crafting of low priority items only if all CPUs are either idle or crafting other stocked items
  local allowLow = true

  for _, cpu in ipairs(cpus) do
    if cpu.isBusy then
      local crafting = cpu.craftingLabel
      if crafting and not isConfiguredItem(crafting) then
        allowLow = false
        break
      end
    end
  end

  local highPriorityItems = {}
  local lowPriorityItems = {}
  
  for item, cfgItem in pairs(items) do
    local priority = cfgItem[4] or cfgItem[3]
    if type(priority) == "string" and priority == "low" then
      table.insert(lowPriorityItems, {name = item, config = cfgItem})
    else
      table.insert(highPriorityItems, {name = item, config = cfgItem})
    end
  end

  for _, itemData in ipairs(highPriorityItems) do
    local item = itemData.name
    local cfgItem = itemData.config
    
    if isPausedItem(pausedItems, item) then
      logInfoColoredAfterColon(item .. ": paused by filter chest", 0x808080)
    elseif itemsCrafting[item] then
      logInfoColoredAfterColon(item .. ": is already being crafted, skipping...", 0x00FF00)
    else
      local data, threshold, batch_size

      if type(cfgItem[1]) == "table" then
        data = cfgItem[1]
        threshold = cfgItem[2]
        batch_size = cfgItem[3]
      else
        data = nil
        threshold = cfgItem[1]
        batch_size = cfgItem[2]
      end

      local success, msg = ae2.requestItem(item, data, threshold, batch_size)
      local color = nil
      if msg:find("^Failed to request") or msg:find("is not craftable") then
        color = 0xFF0000
      elseif msg:find("The amount %(") and msg:find("Aborting request%.$") then
        color = 0xFFFF00
      elseif msg:find("^Requested") then
        color = 0x00FF00
      end
      logInfoColoredAfterColon(item .. ": " .. msg, color)
    end
  end
  
  if allowLow then
    for _, itemData in ipairs(lowPriorityItems) do
      local item = itemData.name
      local cfgItem = itemData.config
      
      if isPausedItem(pausedItems, item) then
        logInfoColoredAfterColon(item .. ": paused by filter chest", 0x808080)
      elseif itemsCrafting[item] then
        logInfoColoredAfterColon(item .. ": is already being crafted, skipping...", 0x00FF00)
      else
        local data, threshold, batch_size

        if type(cfgItem[1]) == "table" then
          data = cfgItem[1]
          threshold = cfgItem[2]
          batch_size = cfgItem[3]
        else
          data = nil
          threshold = cfgItem[1]
          batch_size = cfgItem[2]
        end

        local success, msg = ae2.requestItem(item, data, threshold, batch_size)
        local color = nil
        if msg:find("^Failed to request") or msg:find("is not craftable") then
          color = 0xFF0000
        elseif msg:find("The amount %(") and msg:find("Aborting request%.$") then
          color = 0xFFFF00
        elseif msg:find("^Requested") then
          color = 0x00FF00
        end
        logInfoColoredAfterColon(item .. ": " .. msg, color)
      end
    end
  else
    for _, itemData in ipairs(lowPriorityItems) do
      local item = itemData.name
      logInfoColoredAfterColon(item .. ": Low priority, CPUs busy with non-stocked jobs, skipping...", 0x808080)
    end
  end

  local _, _, _, code = event.pull(sleepInterval, "key_down")
  if code == 0x10 then -- Q key
    exitMaintainer()
  end
end
