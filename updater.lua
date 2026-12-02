local component = require("component")
local shell = require("shell")
local filesystem = require("filesystem")
local term = require("term")

local Updater = {}

function Updater.new()
  local obj = {}
  obj.repository = "Armagedon13/Level-Maintainer"
  obj.branch = "gtnh-2.9"
  obj.currentVersion = Updater.getCurrentVersion()
  
  setmetatable(obj, {__index = Updater})
  return obj
end

-- Get current local version
function Updater.getCurrentVersion()
  local versionPath = shell.getWorkingDirectory() .. "/version.lua"
  if not filesystem.exists(versionPath) then
    return {programVersion = "0.0.0"}
  end
  
  local success, version = pcall(dofile, versionPath)
  if success and version then
    return version
  end
  return {programVersion = "0.0.0"}
end

-- Get latest version from GitHub
function Updater:getLatestVersion()
  if not component.isAvailable("internet") then
    return nil, "Internet card not found"
  end
  
  local internet = require("internet")
  local url = "https://raw.githubusercontent.com/" .. self.repository .. "/refs/heads/" .. self.branch .. "/version.lua"
  
  local request = internet.request(url)
  if not request then
    return nil, "Failed to connect to GitHub"
  end
  
  local result = ""
  for chunk in request do
    result = result .. chunk
  end
  
  local success, remoteVersion = pcall(load(result))
  if not success or not remoteVersion then
    return nil, "Failed to parse remote version"
  end
  
  return remoteVersion
end

-- Check if update is needed
function Updater:isUpdateNeeded()
  local remoteVersion, err = self:getLatestVersion()
  if not remoteVersion then
    return false, nil, err
  end
  
  -- Compare program versions (remove non-digits for comparison)
  local currentProgramVersion = self.currentVersion.programVersion:gsub("[%D]", "")
  local latestProgramVersion = remoteVersion.programVersion:gsub("[%D]", "")
  
  local isProgramUpdateNeeded = tonumber(latestProgramVersion) > tonumber(currentProgramVersion)
  
  return isProgramUpdateNeeded, remoteVersion
end

-- Download and update files (NEVER touches config.lua)
function Updater:downloadFiles()
  local repo = "https://raw.githubusercontent.com/" .. self.repository .. "/" .. self.branch .. "/"
  
  -- Files to update - config.lua is NEVER included
  local files = {
    "src/AE2.lua",
    "src/Maintenance.lua",
    "src/Utility.lua",
    "Maintainer.lua",
    "Pattern.lua",
    "updater.lua",
    "version.lua"
  }
  
  print("Downloading files...")
  for _, file in ipairs(files) do
    local url = repo .. file
    local path = shell.getWorkingDirectory() .. "/" .. file
    
    -- Remove old file
    if filesystem.exists(path) then
      filesystem.remove(path)
    end
    
    -- Download new file
    local success = shell.execute("wget -fq " .. url .. " " .. path)
    if success then
      print("  ✓ " .. file)
    else
      print("  ✗ " .. file .. " (failed)")
    end
  end
end

-- Backup config
function Updater:backupConfig()
  -- We don't backup anymore - config.lua is NEVER touched
  return true
end

-- Restore config
function Updater:restoreConfig()
  -- We don't restore anymore - config.lua is NEVER touched
  return true
end

-- Main update function
function Updater:checkAndUpdate(silent)
  local isProgramUpdate, remoteVersion, err = self:isUpdateNeeded()
  
  if err then
    if not silent then
      print("Update check failed: " .. err)
    end
    return false
  end
  
  if not isProgramUpdate then
    if not silent then
      print("Already up to date (v" .. self.currentVersion.programVersion .. ")")
    end
    return false
  end
  
  -- New version available
  term.clear()
  term.setCursor(1, 1)
  print("===========================================")
  print("  New version available!")
  print("===========================================")
  print("Current version: " .. self.currentVersion.programVersion)
  print("Latest version:  " .. remoteVersion.programVersion)
  print("")
  
  io.write("Do you want to update? (y/n): ")
  local answer = io.read()
  
  if not answer or answer:lower() ~= "y" then
    print("Update cancelled")
    return false
  end
  
  -- Download files (config.lua is NEVER touched)
  print("\nDownloading updates...")
  self:downloadFiles()
  
  print("\n✓ Update complete!")
  print("✓ Your config.lua was NOT modified")
  print("\nRebooting...")
  os.sleep(2)
  shell.execute("reboot")
  
  return true
end

-- Run updater when executed directly
local args = {...}
local silent = false

-- Check if running with arguments
if args and #args > 0 then
  silent = args[1] == "silent" or args[1] == "-s"
end

-- Execute update check
local updater = Updater.new()
updater:checkAndUpdate(silent)
