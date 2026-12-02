local component = require("component")
local computer = require("computer")
local AE2 = {}
local craftables = {}
local nextResolve = 0

local function finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

function AE2.key(stack)
  local kind = stack.type or (stack.damage ~= nil and "item" or "fluid")
  if kind == "fluid" then return "fluid\0" .. stack.name end
  return "item\0" .. stack.name .. "\0" .. string.format("%.0f", stack.damage or 0) .. "\0" .. (stack.tag or "")
end

local function identity(stack)
  if not stack or not stack.name then return nil end
  -- An unavailable NBT tag cannot safely be treated as an untagged item.
  if stack.damage ~= nil and stack.hasTag and stack.tag == nil then return nil end
  return {type = stack.damage ~= nil and "item" or "fluid",
    name = stack.name, damage = stack.damage, tag = stack.tag}
end

function AE2.normalize(cfg)
  assert(type(cfg.items) == "table", "config.items must be a table")
  local entries, seen = {}, {}
  for label, value in pairs(cfg.items) do
    assert(type(label) == "string" and label ~= "" and type(value) == "table", "Invalid config entry")
    local data, threshold, batch, priority
    if type(value[1]) == "table" then
      data, threshold, batch, priority = value[1], value[2], value[3], value[4]
    else threshold, batch, priority = value[1], value[2], value[3] end
    assert(threshold == nil or (finite(threshold) and threshold >= 0), label .. ": invalid threshold")
    assert(finite(batch) and batch > 0 and batch % 1 == 0 and batch <= 9007199254740991,
      label .. ": batch must be a positive, exactly representable integer")
    priority = priority or "high"
    assert(priority == "high" or priority == "low", label .. ": invalid priority")
    local id, kind
    if data and (data.fluid_tag or data.fluid_name or data.type == "fluid") then
      kind = "fluid"
      local name = data.fluid_tag or data.fluid_name or data.name
      if name then id = {type = kind, name = name} end
    elseif data and data.item_id then
      kind = "item"
      local damage = data.item_meta == nil and 0 or tonumber(data.item_meta)
      assert(finite(damage) and damage >= 0 and damage % 1 == 0, label .. ": invalid metadata")
      assert(data.tag == nil or type(data.tag) == "string", label .. ": invalid NBT bytes")
      id = {type = kind, name = data.item_id, damage = damage, tag = data.tag}
    else
      kind = label:lower():match("^drop of ") or label:lower():match("^molten ")
      kind = kind and "fluid" or "item"
    end
    local entry = {label = label, id = id, kind = kind, threshold = threshold,
      batch = batch, priority = priority, retryAt = 0}
    if id then
      assert(type(id.name) == "string" and id.name ~= "", label .. ": invalid registry name")
      entry.key = AE2.key(id)
      assert(not seen[entry.key], label .. ": duplicate identity (" .. tostring(seen[entry.key]) .. ")")
      seen[entry.key] = label
    end
    entries[#entries + 1] = entry
  end
  table.sort(entries, function(a, b)
    if a.priority ~= b.priority then return a.priority == "high" end
    return a.label < b.label
  end)
  return entries
end

-- Only label-only entries need a shared scan. Storage lists include craftable
-- stacks, avoiding one getStack() server callback for every recipe in the network.
function AE2.resolve(entries, now)
  local needed = {}
  for _, entry in ipairs(entries) do
    if not entry.id then needed[entry.kind] = true end
  end
  if not next(needed) or now < nextResolve then return end
  for _, kind in ipairs({"item", "fluid"}) do
    if needed[kind] then
      local me = component.me_interface
      local stacks, reason
      if kind == "item" then stacks, reason = me.getItemsInNetwork()
      else stacks, reason = me.getFluidsInNetwork() end
      assert(type(stacks) == "table" and reason == nil, reason or "Could not resolve " .. kind .. " labels")
      local labels = {}
      for _, stack in pairs(stacks) do
        if stack.isCraftable and stack.label then
          local id = identity(stack)
          if id and id.type == kind then
            local previous = labels[stack.label]
            if previous == nil then labels[stack.label] = id
            elseif previous == false or AE2.key(previous) ~= AE2.key(id) then labels[stack.label] = false end
          end
        end
      end
      for _, entry in ipairs(entries) do
        if not entry.id and entry.kind == kind then
          local label = kind == "fluid" and entry.label:gsub("^[Dd]rop [Oo]f ", "") or entry.label
          local id = labels[label]
          if id then entry.id, entry.key = id, AE2.key(id) end
          entry.resolveError = id == false and "ambiguous label; configure its registry identity"
            or "no identifiable crafting pattern; retrying in 60 seconds"
        end
      end
    end
  end
  nextResolve = now + 60
end

function AE2.getStock(entry)
  local me, id = component.me_interface, entry.id
  local stack, reason
  if id.type == "fluid" then stack, reason = me.getFluidInNetwork(id.name)
  else stack, reason = me.getItemInNetwork(id) end
  assert(reason == nil, tostring(reason))
  if stack == nil then return 0 end
  local amount = id.type == "fluid" and (stack.size or stack.amount) or stack.size
  assert(finite(amount) and amount >= 0, "Invalid stock response for " .. entry.label)
  return amount
end

-- Returns a tracking handle immediately. Computing is not a successful submission.
function AE2.requestItem(entry)
  local me, now = component.me_interface, computer.uptime()
  assert(me.getCraftable ~= nil, "GTNH 2.9 getCraftable API is required")
  local cached = craftables[entry.key]
  if cached and cached.address ~= me.address then cached = nil end
  if not cached or (not cached.handle and now >= cached.retryAt) then
    local handle, reason = me.getCraftable(entry.id, entry.id.type)
    assert(reason == nil, tostring(reason))
    cached = {handle = handle or false, retryAt = now + 60, address = me.address}
    craftables[entry.key] = cached
  end
  if not cached.handle then return nil, "is not craftable" end
  local ok, job, reason = pcall(cached.handle.request, entry.batch)
  if not ok or job == nil then
    craftables[entry.key] = nil
    if not ok then error(job, 0) end
    return nil, reason or "no job handle returned"
  end
  return job
end

function AE2.forget(entry)
  local cached = craftables[entry.key]
  if cached and cached.handle then craftables[entry.key] = nil end
end

function AE2.getCpuAndCraftingStatus(entries)
  local configured, outputs = {}, {}
  for _, entry in ipairs(entries) do
    if entry.key then configured[entry.key] = true end
  end
  local free, allowLow, unknown = 0, true, false
  local cpus, reason = component.me_interface.getCpus()
  assert(type(cpus) == "table", reason or "Could not query CPUs")
  for _, cpu in pairs(cpus) do
    assert(type(cpu.busy) == "boolean", "CPU response has no busy flag")
    if not cpu.busy then free = free + 1
    else
      local output = identity(cpu.cpu.finalOutput())
      if output then
        local key = AE2.key(output)
        outputs[key] = true
        if not configured[key] then allowLow = false end
      else allowLow, unknown = false, true end
    end
  end
  return {free = free, outputs = outputs, allowLow = allowLow, unknown = unknown}
end

return AE2
