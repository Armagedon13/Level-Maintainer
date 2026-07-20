local component = require("component")
local ME = component.me_interface
local gpu = component.gpu

local AE2 = {}

local itemCache = {}
local cacheTimestamp = 0
local CACHE_DURATION = 600 -- 10 minutes

-- Returns a table of CPU statuses: {isBusy=true/false, name=string, craftingLabel=string|nil}
function AE2.getCpuStatus()
  local cpus = {}
  for _, cpu in pairs(ME.getCpus()) do
    local status = {}
    status.name = cpu.cpu.name and cpu.cpu.name() or "CPU"
    status.isBusy = cpu.cpu.isBusy and cpu.cpu.isBusy() or false
    local final = cpu.cpu.finalOutput and cpu.cpu.finalOutput()
    status.craftingLabel = final and final.label or nil
    table.insert(cpus, status)
  end
  return cpus
end

function AE2.printColoredAfterColon(line, color)
  if type(line) ~= "string" then line = tostring(line) end
  local before, after = line:match("^(.-):%s*(.+)$")
  if not before then
    io.write(line .. "\n")
    return
  end

  local old = gpu.getForeground()
  io.write(before .. ": ")
  if color then gpu.setForeground(color) end
  io.write(after .. "\n")
  gpu.setForeground(old)
end

local function formatNumber(num)
  if type(num) ~= "number" then return tostring(num) end
  local str = tostring(num)
  local parts = {}
  local len = #str
  local firstGroup = len % 3
  if firstGroup == 0 then firstGroup = 3 end
  table.insert(parts, str:sub(1, firstGroup))
  local i = firstGroup + 1
  while i <= len do
    table.insert(parts, str:sub(i, i + 2))
    i = i + 3
  end
  return table.concat(parts, "_")
end

local function safeCall(fn, ...)
  -- OpenComputers exposes component callbacks as callable userdata, not Lua
  -- functions. pcall() supports them; a type(fn) == "function" guard does not.
  if fn == nil then
    return nil
  end

  local ok, result = pcall(fn, ...)
  if ok then
    return result
  end

  return nil
end

-- Helper function to detect if an item is a fluid drop or a native fluid config entry.
local function isFluidTarget(name, data)
  if data and (data.fluid_tag or data.fluid_name or data.type == "fluid") then
    return true
  end

  local lowerName = tostring(name):lower()
  return lowerName:find("^drop of ") or lowerName:find("^molten ")
end

-- Helper function to extract fluid registry name from a display name.
local function extractFluidName(name, data)
  if data then
    if data.fluid_tag then return data.fluid_tag end
    if data.fluid_name then return data.fluid_name end
    if data.name and data.type == "fluid" then return data.name end
  end

  local cleaned = tostring(name)
  cleaned = cleaned:gsub("^[Dd]rop [Oo]f ", "")
  cleaned = cleaned:lower():gsub("%s+", "."):gsub("_", ".")
  return cleaned
end

local function getFluidLabel(name)
  local label = tostring(name):gsub("^[Dd]rop [Oo]f ", "")
  return label
end

local function addUnique(list, value)
  if value == nil or value == "" then return end
  for _, existing in ipairs(list) do
    if existing == value then return end
  end
  table.insert(list, value)
end

local function getCraftableFilters(name, data)
  local filters = {}
  if isFluidTarget(name, data) then
    local label = getFluidLabel(name)
    -- This path scans the craftables list. Prefer the direct getCraftable()
    -- lookup above; for legacy label-only entries, try display labels only.
    addUnique(filters, {label = name})
    if label ~= name then
      addUnique(filters, {label = label})
    end
  else
    addUnique(filters, {label = name})
  end
  return filters
end

local function getDirectCraftableForTarget(name, data)
  if type(ME.getCraftable) ~= "function" then
    return nil
  end

  local detail = nil
  local stackTypes = nil

  if isFluidTarget(name, data) then
    detail = {
      name = extractFluidName(name, data),
      amount = 1,
      size = 1
    }
    stackTypes = {"fluid"}
  elseif data and data.item_id then
    detail = {
      name = data.item_id,
      damage = tonumber(data.item_meta) or 0,
      size = 1
    }
    stackTypes = {"item"}
  else
    return nil
  end

  for _, stackType in ipairs(stackTypes) do
    local craftable = safeCall(ME.getCraftable, detail, stackType)
    if craftable then
      return craftable
    end
  end

  return nil
end

-- Function to get or cache a specific craftable item/fluid.
local function getCraftableForTarget(name, data)
  local currentTime = os.time()
  local cacheKey = name
  if data and (data.fluid_tag or data.fluid_name or data.item_id) then
    cacheKey = name .. ":" .. tostring(data.fluid_tag or data.fluid_name or data.item_id)
  end
  
  -- Check if we have a cached version of this specific item and it's still valid
  local cached = itemCache[cacheKey]
  if cached ~= nil and currentTime - cacheTimestamp < CACHE_DURATION then
    if cached == false then
      return nil
    end
    return cached
  end
  
  -- If cache is too old, clear it completely to save memory
  if currentTime - cacheTimestamp >= CACHE_DURATION then
    itemCache = {}
    cacheTimestamp = currentTime
  end

  local directCraftable = getDirectCraftableForTarget(name, data)
  if directCraftable then
    itemCache[cacheKey] = directCraftable
    return directCraftable
  end
  
  -- Look for this specific item/fluid in craftables. GTNH 2.9 native fluids
  -- expose fluid fields (name/label) instead of ae2fc:fluid_drop item stacks.
  for _, filter in ipairs(getCraftableFilters(name, data)) do
    local craftables = safeCall(ME.getCraftables, filter)
    if craftables and #craftables >= 1 then
      itemCache[cacheKey] = craftables[1] -- Cache only this one target
      return craftables[1]
    end
  end
  
  itemCache[cacheKey] = false -- Cache negative lookups as well as hits.
  return nil
end

local function getNativeFluidStock(name, data)
  local fluidName = extractFluidName(name, data)
  local fluidInSystem = safeCall(ME.getFluidInNetwork, {name = fluidName})
  if not fluidInSystem then
    fluidInSystem = safeCall(ME.getFluidInNetwork, fluidName)
  end

  if fluidInSystem then
    return fluidInSystem.size or fluidInSystem.amount or 0
  end

  return nil
end

local function getLegacyFluidDropStock(name, data)
  local fluidName = extractFluidName(name, data)
  local fluidTag = '{Fluid:' .. fluidName .. '}'
  local itemInSystem = safeCall(ME.getItemInNetwork, "ae2fc:fluid_drop", 0, fluidTag)
  if itemInSystem then
    return itemInSystem.size or 0
  end

  return nil
end

-- Returns: success:boolean, message:string
function AE2.requestItem(name, data, threshold, count)
  local craftable = getCraftableForTarget(name, data)
  if not craftable then
    return false, "is not craftable!"
  end

  -- Check Thresholds
  if threshold and threshold > 0 then
    local currentStock = 0
    local itemInSystem = nil
    
    -- Detect if this is a native fluid or legacy AE2FC fluid drop
    local isFluid = isFluidTarget(name, data)
    
    if isFluid then
      currentStock = getNativeFluidStock(name, data) or getLegacyFluidDropStock(name, data) or 0
    else
      -- OC's current Craftable API exposes getStack(); older builds used
      -- getItemStack(). Both return the item stack representation here.
      local item = safeCall(craftable.getStack or craftable.getItemStack)
      
      if item and item.name then
        if data and data.item_id then
          local itemName = data.item_id
          local itemDamage = tonumber(data.item_meta) or 0
          itemInSystem = ME.getItemInNetwork(itemName, itemDamage)
        else
          local damage = tonumber(item.damage) or 0
          
          if item.tag then
            itemInSystem = ME.getItemInNetwork(item.name, damage, item.tag)
          end
          
          if itemInSystem == nil then
            itemInSystem = ME.getItemInNetwork(item.name, damage)
          end
        end
        
        if itemInSystem then
          currentStock = itemInSystem.size or 0
        end
      end
    end

    -- Check if threshold is met
    if currentStock >= threshold then
      local currentFmt = formatNumber(currentStock)
      local thresholdFmt = formatNumber(threshold)
      return false, "The amount (" .. currentFmt .. ") >= threshold (" .. thresholdFmt .. ")! Aborting request."
    end
  end

  -- Execute Crafting Request
  if craftable then
    local craft = craftable.request(count)
    
    local timeout = 5 
    while craft.isComputing() and timeout > 0 do 
        os.sleep(0.1) 
        timeout = timeout - 1
    end

    if craft.hasFailed() then
      return false, "Failed to request " .. formatNumber(count)
    else
      return true, "Requested " .. formatNumber(count)
    end
  end

  return false, "is not craftable!"
end

function AE2.getCpuAndCraftingStatus()
  local cpus = {}
  local items = {}
  for _, cpu in pairs(ME.getCpus()) do
    local status = {}
    status.name = cpu.cpu.name and cpu.cpu.name() or "CPU"
    status.isBusy = cpu.cpu.isBusy and cpu.cpu.isBusy() or false
    local final = cpu.cpu.finalOutput and cpu.cpu.finalOutput()
    status.craftingLabel = final and final.label or nil
    table.insert(cpus, status)

    if final then
      if final.label then
        items[final.label] = true
        items["drop of " .. final.label] = true
      end
      if final.name then
        items[final.name] = true
      end
    end
  end
  return cpus, items
end

function AE2.checkIfCrafting()
  local _, items = AE2.getCpuAndCraftingStatus()
  return items
end

-- Function to manually clear the cache if needed
function AE2.clearCache()
  itemCache = {}
  cacheTimestamp = 0
end

return AE2
