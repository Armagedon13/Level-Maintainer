local component = require("component")
local ae2 = require("src.AE2")
local Maintenance = {}
Maintenance.__index = Maintenance

function Maintenance.new(cfg, report)
  local interval = cfg.sleep or 10
  assert(type(interval) == "number" and interval > 0 and interval < math.huge, "Invalid inspection interval")
  local side = cfg.filterChestSide or nil
  assert(side == nil or (type(side) == "number" and side >= 0 and side <= 5 and side % 1 == 0),
    "Invalid filterChestSide")
  local self = setmetatable({entries = ae2.normalize(cfg), report = report, interval = interval,
    side = side, jobs = {}, queue = {}, free = 0, nextCycle = 0, nextPoll = 0,
    lastStarted = {high = 0, low = 0}, groups = {high = {}, low = {}}}, Maintenance)
  for _, entry in ipairs(self.entries) do
    local group = self.groups[entry.priority]
    group[#group + 1], entry.order = entry, #group + 1
  end
  return self
end

function Maintenance:status(entry, state, message)
  if entry.state ~= state then
    entry.state = state
    self.report(entry.label, state, message)
  end
end

function Maintenance:failed(job, reason, now)
  local entry = job.entry
  self.jobs[entry.key] = nil
  if self.computing == job then self.computing = nil end
  entry.delay = math.min((entry.delay or 5) * 2, 60)
  entry.retryAt = now + entry.delay
  ae2.forget(entry)
  self:status(entry, "failed:" .. tostring(reason), "Failed: " .. tostring(reason)
    .. "; retrying in " .. entry.delay .. " seconds")
end

function Maintenance:pollComputing(now)
  local job = self.computing
  if not job then return end
  local ok, computing, failed, reason = pcall(function()
    local pending = job.handle.isComputing()
    assert(type(pending) == "boolean", "Invalid computing status")
    if pending then return true end
    local failure, why = job.handle.hasFailed()
    assert(type(failure) == "boolean", "Invalid planning status")
    return false, failure, why
  end)
  if not ok then
    self.nextPoll = now + 10
    self:status(job.entry, "error:" .. tostring(computing), "Cannot inspect pending job: " .. tostring(computing))
  elseif computing then
    if now - job.started >= 60 then
      self:status(job.entry, "slow", "Still computing; keeping the request reserved")
    end
  elseif failed then self:failed(job, reason or "planning failed", now)
  else
    self.computing = nil
    job.entry.delay, job.entry.retryAt = nil, 0
    self:status(job.entry, "active", "Requested " .. tostring(job.entry.batch))
  end
end

function Maintenance:pollActive(now)
  for _, job in pairs(self.jobs) do
    if job ~= self.computing then
      local ok, canceled, done = pcall(function()
        local canceled, done = job.handle.isCanceled(), job.handle.isDone()
        assert(type(canceled) == "boolean" and type(done) == "boolean", "Invalid active job status")
        return canceled, done
      end)
      if not ok then
        self:status(job.entry, "error:" .. tostring(canceled), "Cannot inspect active job: " .. tostring(canceled))
      elseif canceled then self:failed(job, "canceled", now)
      elseif done then
        self.jobs[job.entry.key] = nil
        self:status(job.entry, "done", "Crafting finished")
      end
    end
  end
end

function Maintenance:pausedItems()
  local paused = {}
  if self.side == nil then return paused end
  assert(component.isAvailable("inventory_controller"), "Filter chest inventory controller unavailable")
  local stacks, reason = component.inventory_controller.getAllStacks(self.side)
  assert(stacks ~= nil, reason or "Filter chest unavailable")
  for _, stack in pairs(stacks.getAll()) do
    if stack and stack.size and stack.size > 0 then
      local fluid = stack.fluidDrop or stack.fluidPacket or stack.fluid
      if type(fluid) == "table" and fluid.name then paused["fluid\0" .. fluid.name] = true end
      if stack.name then paused[ae2.key(stack)] = true end
      if stack.label then
        paused[stack.label] = true
        paused[stack.label:gsub("^[Dd]rop [Oo]f ", "")] = true
      end
    end
  end
  return paused
end

function Maintenance:cycle(now)
  self.queue, self.free = {}, 0
  self:pollActive(now)
  local ok, paused = pcall(self.pausedItems, self)
  if not ok then
    self:status(self, "error:" .. tostring(paused), tostring(paused) .. "; requests suspended")
    return
  end
  local resolved, err = pcall(ae2.resolve, self.entries, now)
  if not resolved then
    self:status(self, "error:" .. tostring(err), "Label resolution failed: " .. tostring(err))
    return
  end
  for _, priority in ipairs({"high", "low"}) do
    local group = self.groups[priority]
    for offset = 1, #group do
      local entry = group[(self.lastStarted[priority] + offset - 1) % #group + 1]
      local bare = entry.label:gsub("^[Dd]rop [Oo]f ", "")
      if paused[entry.key] or paused[entry.label] or paused[bare] then
        self:status(entry, "paused", "Paused by filter chest (existing jobs continue)")
      elseif self.jobs[entry.key] then
        -- The handle remains authoritative until completion, failure or cancellation.
        if entry.state == "paused" then
          self:status(entry, "active", "Existing crafting request continues")
        end
      elseif not entry.id then
        self:status(entry, "unresolved:" .. tostring(entry.resolveError), entry.resolveError)
      elseif now >= entry.retryAt then
        local stockOk, stock = true, 0
        if entry.threshold and entry.threshold > 0 then stockOk, stock = pcall(ae2.getStock, entry) end
        if not stockOk then
          self:status(entry, "error:" .. tostring(stock), "Stock query failed: " .. tostring(stock))
        elseif entry.threshold and entry.threshold > 0 and stock >= entry.threshold then
          self:status(entry, "stocked", "Stock " .. tostring(stock) .. " >= " .. tostring(entry.threshold))
        else self.queue[#self.queue + 1] = entry end
      end
    end
  end
  if #self.queue == 0 then
    self:status(self, "ready", "Monitoring " .. #self.entries .. " entries")
    return
  end
  local cpuOk, snapshot = pcall(ae2.getCpuAndCraftingStatus, self.entries)
  if not cpuOk then
    self.queue = {}
    self:status(self, "error:" .. tostring(snapshot), "CPU query failed: " .. tostring(snapshot))
    return
  end
  self:status(self, snapshot.unknown and "unknown" or "ready", snapshot.unknown
    and "Busy CPU without identifiable output; low priority suspended"
    or "Monitoring " .. #self.entries .. " entries")
  self.free = math.max(0, snapshot.free - (self.computing and 1 or 0))
  local candidates = {}
  for _, entry in ipairs(self.queue) do
    if snapshot.outputs[entry.key] then self:status(entry, "external", "Already crafting on a CPU")
    elseif entry.priority == "low" and not snapshot.allowLow then
      self:status(entry, "low", "Low priority: external or unidentified CPU job")
    else
      candidates[#candidates + 1] = entry
      if self.free == 0 then self:status(entry, "capacity", "Waiting for a free crafting CPU") end
    end
  end
  self.queue = candidates
end

function Maintenance:dispatch(now)
  if self.computing or self.free <= 0 then return end
  while #self.queue > 0 do
    local entry = table.remove(self.queue, 1)
    if not self.jobs[entry.key] then
      self.lastStarted[entry.priority] = entry.order
      local ok, handle, reason = pcall(ae2.requestItem, entry)
      if not ok or handle == nil then
        self:failed({entry = entry}, ok and reason or handle, now)
      else
        local job = {entry = entry, handle = handle, started = now}
        self.jobs[entry.key], self.computing = job, job
        self.free = self.free - 1
        self:status(entry, "computing", "Computing request for " .. tostring(entry.batch))
      end
      return
    end
  end
end

function Maintenance:tick(now)
  if now >= self.nextPoll then
    self.nextPoll = now + 1
    self:pollComputing(now)
  end
  if now >= self.nextCycle then
    self.nextCycle = now + self.interval
    self:cycle(now)
  end
  self:dispatch(now)
end

return Maintenance
