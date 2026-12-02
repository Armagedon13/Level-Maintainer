local term = require("term")
local event = require("event")
local component = require("component")
local computer = require("computer")
local filesystem = require("filesystem")
local cfg = require("config")
local Maintenance = require("src.Maintenance")
local gpu = component.gpu

pcall(function() require("shell").execute("updater silent") end)

-- Read wall time once; uptime handles subsequent timestamps without disk I/O.
local wallTime, clockStart = nil, computer.uptime()
if cfg.showTime then
  local path = os.tmpname()
  local file = path and filesystem.open(path, "w")
  if file then
    file:close()
    wallTime = filesystem.lastModified(path) / 1000
    filesystem.remove(path)
  end
end

local function report(label, state, message)
  local prefix = ""
  if wallTime then
    local seconds = math.floor(wallTime + computer.uptime() - clockStart + (cfg.timezone or 0) * 3600)
    prefix = string.format("[%02d:%02d:%02d] ", math.floor(seconds / 3600) % 24,
      math.floor(seconds / 60) % 60, seconds % 60)
  end
  local color = 0x808080
  if state == "active" or state == "done" or state == "external" then color = 0x00FF00
  elseif state == "stocked" then color = 0xFFFF00
  elseif state:match("^failed") or state:match("^error") or state:match("^unresolved") then color = 0xFF0000 end
  local old = gpu.getForeground()
  io.write(prefix .. (label or "Maintainer") .. ": ")
  gpu.setForeground(color)
  io.write(tostring(message) .. "\n")
  gpu.setForeground(old)
end

local maintainer = Maintenance.new(cfg, report)
term.clear()
term.setCursor(1, 1)
print("Press Q to exit. Item inspection interval: " .. maintainer.interval .. " sec.")
while true do
  maintainer:tick(computer.uptime())
  local deadline = computer.uptime() + 1
  repeat
    local _, _, _, code = event.pull(math.max(0, deadline - computer.uptime()), "key_down")
    if code == 0x10 then
      print("Exit from Maintainer. Accepted jobs continue on AE2.")
      return
    end
  until computer.uptime() >= deadline
end
