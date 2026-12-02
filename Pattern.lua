local component = require("component")
local sides = require("sides")
local filesystem = require("filesystem")
local serialization = require("serialization")

-- Configuration files
local configPath = "/home/config.lua"
local shrcPath = "/home/.shrc"

-- Default values
local ITEM_BATCH_SIZE = 64
local ITEM_THRESHOLD = 128
local FLUID_BATCH_SIZE = 1000
local FLUID_THRESHOLD = 1000

-- Function to automatically detect the chest, ignoring Computer Cases
local function findChest()
    if not component.isAvailable("inventory_controller") then
        error("Inventory Controller not found!")
    end
    
    local inv = component.inventory_controller
    -- For Adapter: sides are 0-5
    local allSides = {
        {name = "bottom", side = 0},
        {name = "top", side = 1},
        {name = "back", side = 2},
        {name = "front", side = 3},
        {name = "right", side = 4},
        {name = "left", side = 5}
    }
    
    print("Searching for chest on all sides...")
    for _, sideInfo in ipairs(allSides) do
        -- Check if side has an inventory
        local size = inv.getInventorySize(sideInfo.side)
        
        if size and size > 0 then
            -- Get inventory name to filter out the Computer Case/Robot itself
            local invName = inv.getInventoryName(sideInfo.side) or ""
            local lowerName = string.lower(invName)

            -- Filter: If name contains "computer", "case", "robot", "drive", etc. skip it.
            -- This prevents the script from adding your CPU/RAM/HDD to the config.
            if string.find(lowerName, "case") or 
               string.find(lowerName, "computer") or 
               string.find(lowerName, "robot") or 
               string.find(lowerName, "disk") or
               string.find(lowerName, "drive") then
                
                print("Skipping OpenComputers component on side " .. sideInfo.side .. " (" .. invName .. ")")
            else
                -- It's likely a valid chest/crate
                print("Chest found on side: " .. sideInfo.name .. " (side " .. sideInfo.side .. ") - " .. invName)
                return sideInfo.side
            end
        end
    end
    
    -- If no chest found automatically, ask user
    print("\nNo chest detected automatically (or all were filtered out).")
    print("Available sides: 0=bottom, 1=top, 2=back, 3=front, 4=right, 5=left")
    io.write("Enter side number manually: ")
    local input = io.read()
    local sideNum = tonumber(input)
    
    if sideNum and sideNum >= 0 and sideNum <= 5 then
        local size = inv.getInventorySize(sideNum)
        if size and size > 0 then
            print("Using side: " .. sideNum)
            return sideNum
        else
            error("No valid inventory found on side " .. sideNum)
        end
    end
    
    error("Invalid side number or no chest found connected to the Adapter")
end

local function parseExpression(str)
    if type(str) ~= "string" then return nil, "not a string" end

    -- Support for 1k, 1m, 1g, 1t, 1p suffix
    str = str:gsub("([0-9%.]+)%s*[kK]", "%1*1000")
    str = str:gsub("([0-9%.]+)%s*[mM]", "%1*1000000")
    str = str:gsub("([0-9%.]+)%s*[gG]", "%1*1000000000")
    str = str:gsub("([0-9%.]+)%s*[tT]", "%1*1000000000000")
    str = str:gsub("([0-9%.]+)%s*[pP]", "%1*1000000000000000")

    str = str:gsub("%s+", "")

    if str:match("[^0-9%+%-%*/%.%(%)]+") then
        return nil, "invalid characters"
    end

    local f, err = load("return " .. str)
    if not f then return nil, err end

    local ok, result = pcall(f)
    if not ok or type(result) ~= "number" then
        return nil, "invalid expression"
    end

    return math.floor(result)
end

local function loadConfig()
    local cfg = {}
    if filesystem.exists(configPath) then
        local ok, chunk = pcall(loadfile, configPath)
        if ok and chunk then
            local status, result = pcall(chunk)
            if status and type(result) == "table" then
                cfg = result
            end
        end
    end
    if not cfg.items then cfg.items = {} end
    if not cfg.sleep then cfg.sleep = 10 end
    return cfg
end

local function askValue(prompt, default)
    io.write(prompt .. " [" .. tostring(default) .. "]: ")
    local input = io.read()
    
    if input == nil or input == "" then
        return default
    end
    
    if input:lower() == "nil" then
        return nil
    end

    local value, err = parseExpression(input)
    if not value then
        print("Error: " .. tostring(err) .. ". Using default value.")
        return default
    end
    return value
end

local function normalizeFluidName(name)
    if not name then return nil end
    return tostring(name)
        :gsub("^[Dd]rop [Oo]f ", "")
        :lower()
        :gsub("%s+", ".")
        :gsub("_", ".")
end

local function getFluidFromStack(stack, itemName)
    local fluid = stack.fluidDrop or stack.fluidPacket or stack.fluid
    if type(fluid) == "table" then
        return fluid.name or normalizeFluidName(fluid.label)
    end

    if itemName and itemName:lower():find("^drop of ") then
        return normalizeFluidName(itemName)
    end

    return nil
end

-- Scan chest contents
local function scanChest(chestSide, existingItems)
    if not component.isAvailable("inventory_controller") then
        error("Inventory Controller not found!")
    end
    local inv = component.inventory_controller
    local size = inv.getInventorySize(chestSide)
    if not size or size < 1 then 
        error("Could not read chest or it is empty") 
    end

    local items = {}
    local addedCount = 0
    
    -- Blacklist for items (double check in case filtering failed)
    local ignorePatterns = {
        "card", "upgrade", "cpu", "memory", "disk", "eeprom", "floppy",
        "hard drive", "graphics", "internet", "redstone", "network",
        "screen", "keyboard", "tablet", "drone", "robot", "computer", "server", "case"
    }
    
    local function shouldIgnoreItem(itemName)
        if not itemName then return true end
        local lowerName = itemName:lower()
        for _, pattern in ipairs(ignorePatterns) do
            if lowerName:find(pattern) then
                return true
            end
        end
        return false
    end

    print("Scanning chest with " .. size .. " slots...")
    
    for slot=1,size do
        local stack = inv.getStackInSlot(chestSide, slot)
        if stack and stack.size and stack.size > 0 then
            local item_name = stack.label or stack.name
            
            if item_name and not existingItems[item_name] and not shouldIgnoreItem(item_name) then
                local threshold = ITEM_THRESHOLD
                local batch_size = ITEM_BATCH_SIZE
                local fluid_name = nil
                local priority = "high"

                -- Check if it is a fluid stack/drop/packet (GTNH 2.9 native fluids or legacy AE2FC)
                fluid_name = getFluidFromStack(stack, item_name)
                if fluid_name then
                    threshold = FLUID_THRESHOLD
                    batch_size = FLUID_BATCH_SIZE
                end

                print("\nNew item found: " .. item_name)
                threshold = askValue(item_name .. " threshold", threshold)
                batch_size = askValue(item_name .. " batch_size", batch_size)
                io.write(item_name .. " priority (high/low) [high]: ")
                local priorityInput = io.read()
                if priorityInput and (priorityInput:lower() == "low" or priorityInput:lower() == "high") then
                    priority = priorityInput:lower()
                end

                -- Note: We only store basic data now as per new simplified format
                if fluid_name then
                    -- Keep minimal info for fluid
                    items[item_name] = {{fluid_tag = fluid_name}, threshold, batch_size, priority}
                else
                    assert(not stack.hasTag or stack.tag ~= nil, "Enable allowItemStackNBTTags to identify " .. item_name)
                    items[item_name] = {{item_id = stack.name, item_meta = stack.damage or 0, tag = stack.tag}, threshold, batch_size, priority}
                end

                addedCount = addedCount + 1
            elseif item_name and shouldIgnoreItem(item_name) then
                print("Ignoring: " .. item_name .. " (blacklisted component)")
            end
        end
    end
    return items, addedCount
end

-- Save to config.lua
local function updateConfigItems(newItems)
    require("src.AE2").normalize({items = newItems})
    local content = ""
    local f = io.open(configPath, "r")
    if f then
        content = f:read("*a")
        f:close()
    else
        error("Config file not found at " .. configPath)
    end

    -- Look for cfg["items"] table start
    local startPos, bracePos = content:find('cfg%["items"%]%s*=%s*{')
    if not startPos then
        error("Array cfg[\"items\"] not found in config.lua")
    end

    -- Find matching closing brace
    local openBraces = 1
    local i = bracePos + 1
    local endPos = nil
    local quote, longEnd
    while i <= #content do
        local c = content:sub(i,i)
        if quote then
            if c == "\\" then i = i + 1
            elseif c == quote then quote = nil end
        elseif longEnd then
            if content:sub(i, i + #longEnd - 1) == longEnd then
                i, longEnd = i + #longEnd - 1, nil
            end
        elseif c == '"' or c == "'" then quote = c
        elseif content:sub(i, i + 1) == "--" then
            local equals = content:sub(i + 2):match("^%[(=*)%[")
            if equals then longEnd, i = "]" .. equals .. "]", i + 3 + #equals
            else i = content:find("\n", i + 2, true) or (#content + 1) end
        elseif c == "[" then
            local equals = content:sub(i):match("^%[(=*)%[")
            if equals then longEnd, i = "]" .. equals .. "]", i + 1 + #equals end
        elseif c == "{" then
            openBraces = openBraces + 1
        elseif c == "}" then
            openBraces = openBraces - 1
            if openBraces == 0 then
                endPos = i
                break
            end
        end
        i = i + 1
    end
    if not endPos then 
        error("Could not determine end of cfg[\"items\"] array") 
    end

    -- No pretty-print line limit: truncating this table would lose configured jobs.
    local serialized = serialization.serialize(newItems, math.huge)
    local updatedContent = content:sub(1, startPos-1) .. "cfg[\"items\"] = " .. serialized .. content:sub(endPos+1)

    local verify = assert(load(updatedContent, configPath, "t", {}))
    assert(serialization.serialize(verify().items, math.huge) == serialized, "Config verification failed")
    local temporary, backup = configPath .. ".new", configPath .. ".bak"
    local output = assert(io.open(temporary, "w"))
    assert(output:write(updatedContent))
    assert(output:flush())
    local _, closeError = output:close() -- OpenOS close succeeds without returning a value.
    assert(closeError == nil, closeError)
    if filesystem.exists(backup) then assert(filesystem.remove(backup)) end
    assert(filesystem.copy(configPath, backup))
    assert(filesystem.remove(configPath))
    local saved, reason = filesystem.rename(temporary, configPath)
    if not saved then
        assert(filesystem.copy(backup, configPath))
        error(reason or "Could not replace config; original restored")
    end
end

local function ensureAutorun()
    local f = io.open(shrcPath, "r")
    if not f then
        print("WARNING: .shrc file not found, skipping autorun setup")
        return
    end
    
    local content = f:read("*a")
    f:close()

    if content:match("Maintainer") then
        return
    end

    io.write("Add Maintainer.lua to autostart? (y/n): ")
    local answer = io.read()
    if answer and answer:lower() == "y" then
        local fw = io.open(shrcPath, "a")
        fw:write("\nMaintainer\n")
        fw:close()
        print("Maintainer.lua added to autostart")
    end
end

-- Main function
local function main()
    print("=== Chest Scanner ===")
    print("Level Maintainer - Pattern Configuration Tool")
    print("")
    
    -- Automatically detect the chest
    local chestSide = findChest()
    
    print("\nScanning items...")
    local cfg = loadConfig()
    local newItems, addedCount = scanChest(chestSide, cfg.items)

    -- Merge new items
    for k,v in pairs(newItems) do
        cfg.items[k] = v
    end

    if addedCount > 0 then
        updateConfigItems(cfg.items)
        print("\n" .. string.rep("=", 50))
        print("config.lua updated successfully!")
        print("Items added: " .. tostring(addedCount))
        print(string.rep("=", 50))
    else
        print("\nNo new items found to add.")
    end

    ensureAutorun()
    
    io.write("\nReboot now? (y/n): ")
    local reboot = io.read()
    if reboot and reboot:lower() == "y" then
        os.execute("reboot")
    end
end

main()
