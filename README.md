# Level Maintainer

Automatically maintain item and native fluid levels in your Applied Energistics 2 (AE2) network. Uses direct stock/recipe lookups and limits concurrent crafting calculations to reduce server work.

## Features

- 🚀 **High Performance** - Optimized caching system reduces AE2 API calls
- 🎯 **Threshold Support** - Maintain minimum stock levels (optional)
- 💧 **Fluid Support** - Works with both items and fluids
- 🔄 **Auto-Update** - Automatically checks for updates on startup
- ⚙️ **Easy Configuration** - Simple config format with automatic detection
- 🕒 **Timezone Support** - Configure your local timezone for accurate timestamps

## Scheduler in 0.3.0

- Existing `cfg.items` formats remain supported; configuration is normalized in memory, never migrated on startup.
- Stock is inspected every `cfg.sleep` seconds (10 by default), before resolving a recipe. Stock above the threshold needs no recipe or CPU lookup.
- Explicit `item_id`/`item_meta` and `fluid_tag` entries need no full network scans. Label-only entries share a storage-list scan per required type, retried at most every 60 seconds until resolved. Ambiguous labels require an explicit identity.
- Only one AE2 calculation is pending at a time. Accepted jobs run in parallel and stay tracked until completion or cancellation. Pending calculations are checked once per scheduler wake (normally one second); network calls can delay a wake.
- One CPU snapshot per inspection pass is enough. Idle CPUs need no further callbacks. Busy outputs use registry identity, metadata and available raw NBT, so renamed labels do not cause duplicate requests.
- High priority runs first, rotating between eligible entries. Low priority waits while any CPU crafts an unconfigured or unidentified output.
- Failed planning retries after at least 10, 20, 40 and up to 60 seconds, rounded to the next inspection pass. Missing recipes are negatively cached for 60 seconds. Acceptance resets the backoff.
- Network errors never count as empty stock. An inaccessible configured filter chest suspends new requests until it can be read again; existing jobs continue.
- Messages print on state changes instead of clearing the screen every pass. Q remains available while calculations are pending. No item/fluid event subscriptions are enabled.

Do not restart the program while it reports a pending calculation: OpenComputers cannot enumerate calculations that have not yet reached a CPU. After a restart, accepted jobs can be recognized through the CPUs' Crafting Monitors; pending calculations cannot be recovered from that snapshot.

## Requirements

### Hardware
- **ME Interface** connected to an **Adapter**
- **Crafting Monitors** on your ME CPUs
- **Internet Card** (for auto-updates)
- **Inventory Controller Upgrade** and a chest connected to the Adapter only when using `Pattern`
- Standard OpenComputers components (Computer Case, CPU, RAM, etc.)

The standard ME Interface is sufficient for items and native fluids in GTNH 2.9.
A Dual Interface is not required by OpenComputers.

## Installation

Download and run the installer:
```bash
wget https://raw.githubusercontent.com/Armagedon13/Level-Maintainer/gtnh-2.9/installer.lua && installer
```

The installer will:
- Download all necessary files
- Create required directories
- Preserve your existing `config.lua` if present
- Set up the auto-updater

## Usage

### Starting the Maintainer
```bash
Maintainer
```

This will:
1. Check for updates (silent mode)
2. Start monitoring configured items
3. Auto-craft items when below threshold

**Press Q** to exit the Maintainer.

### Adding Items with Pattern
```bash
Pattern
```

The Pattern tool helps you add items without manually editing the config:

1. Place items or fluid drops/packets in the chest connected to your Adapter
2. Run `Pattern`
3. The script will automatically detect the chest
4. Follow the prompts to set threshold and batch size for each item
5. Items are added to `config.lua` without overwriting existing entries

`Pattern` preserves both positional formats, metadata types and available item NBT. It validates the result and keeps the previous configuration as `/home/config.lua.bak` before replacing it.

**Note:** Computer components (cards, upgrades, etc.) are automatically ignored.

`Pattern` can scan items and legacy fluid drops or packets. Native GTNH 2.9
fluids are not item stacks, so add new native fluid entries manually with a
`fluid_tag`.

## Configuration

Edit `config.lua` to customize the maintainer behavior:

### Basic Format
```lua
cfg["items"] = {
  ["Item Name"] = {threshold, batch_size}
}
```

### Examples
```lua
cfg["items"] = {
  -- With threshold - crafts when stock falls below 128
  ["Iron Ingot"] = {{item_id = "minecraft:iron_ingot", item_meta = 0}, 128, 64},
  
  -- Without threshold - always crafts (better performance!)
  ["Osmium Dust"] = {{item_id = "gregtech:gt.metaitem.01", item_meta = 2083}, nil, 64},
  
  -- GTNH 2.9 native fluids use fluid amounts directly
  ["Molten SpaceTime"] = {{fluid_tag = "molten.spacetime"}, 1000, 1000},
  ["Water"] = {{fluid_tag = "water"}, nil, 1000},
}
```

### GTNH 2.9 Fluid Migration

GTNH 2.9 exposes fluids as native AE2 fluid stacks rather than AE2FC drops.
Keep the exact registry name in `fluid_tag`; it is used for both craftable and
stock lookups. The display key may keep the legacy `drop of ...` name during
migration, but a native display label is clearer for newly added entries.

```lua
-- Legacy key remains compatible when the registry name is present.
["drop of Helium Plasma"] = {{fluid_tag = "plasma.helium"}, 5000000, 1000}

-- Preferred new entry.
["Helium Plasma"] = {{fluid_tag = "plasma.helium"}, 5000000, 1000}
```

Fluid thresholds and batch sizes are measured in mB. Review old drop-based
values before upgrading: the maintainer does not infer or convert their units.

### Settings

#### Sleep Interval
Time between craft checks in seconds:
```lua
cfg["sleep"] = 10  -- Check every 10 seconds
```

#### Timezone
Set your local timezone offset in hours for accurate timestamps:
```lua
cfg["timezone"] = 0  
```

**Common timezones:**
- `-3` - Argentina, Brazil, Chile
- `-5` - USA East Coast (EST)
- `-4` - USA East Coast (EDT - Daylight Saving)
- `0` - UTC/GMT
- `+1` - Central European Time (CET)
- `+2` - Central European Summer Time (CEST)

If not set, defaults to UTC (`0`).

### Performance Tips

Keep registry identities in your configuration. Each eligible threshold needs one direct stock query per inspection pass; it does not require enumerating the network. Active tracked jobs and paused entries skip stock queries.

Use `nil` only when you want continuous production. Removing a threshold changes production behavior; it is not necessary to obtain the direct-lookup optimization. Fluid batches remain mB, including a batch of `1`; the script does not enlarge batches or change recipe output sizes.

Subscriptions to every network change are deliberately unused: on a large network the event stream itself can add load. The inspection interval remains controlled by `cfg.sleep`.

## Auto-Update System

The maintainer automatically checks for updates when started:

- **Silent mode** - No notification if already up to date
- **Interactive mode** - Prompts you to update when a new version is available
- **Config preservation** - Your `config.lua` is NEVER modified during updates

### Manual Update Check
```bash
updater
```

### How It Works

1. Compares local version with GitHub repository
2. If update available, prompts for confirmation
3. Downloads updated files (excludes `config.lua`)
4. Automatically reboots after successful update

## Config Backup and Restore

`send_config.lua` uploads `/home/config.lua` to Pastebin and prints the paste
ID or URL. It does not download or restore configurations automatically.

```bash
send_config
pastebin get <paste-id> /home/config.lua
```

The restore command overwrites the local configuration. Keep the Pastebin ID
and make a backup before restoring a different config.

## Troubleshooting

### "Inventory Controller not found"
- Ensure the Inventory Controller Upgrade is installed in the Adapter
- The Adapter must be adjacent to the chest

### "is not craftable"
- Item doesn't have a crafting pattern in AE2
- Pattern is disabled or blocked
- Check your AE2 crafting patterns
- For GTNH 2.9 fluids, verify the exact `fluid_tag` registry name
- Native fluid labels no longer use the `drop of ...` prefix

### "Failed to request"
- Missing ingredients in AE2 network
- All CPUs are busy
- Pattern configuration issue

### Items not being crafted
- Verify item is in `config.lua`
- Check threshold isn't already met
- Ensure CPUs have Crafting Monitors installed

### Wrong timezone
- Edit `cfg["timezone"]` in `config.lua`
- Use negative numbers for western timezones
- Restart Maintainer after changing

## Advanced Usage

### Batch Format Support

The maintainer supports both old and new config formats:

**New simplified format** (recommended):
```lua
["Item Name"] = {threshold, batch_size}
```

**Old format** (still supported):
```lua
["Item Name"] = {{item_id = "mod:item", item_meta = 0}, threshold, batch_size}
["Fluid Name"] = {{fluid_tag = "molten.metal"}, threshold, batch_size}
```

Label-only entries still work, but the best GTNH 2.9 path is to keep `item_id`
or `fluid_tag` data. That lets the maintainer use OpenComputers'
`getCraftable(detail, "item"|"fluid")` fast path and avoid full storage-list
scans for label resolution. The runtime does not use `getCraftables()`.

## Validation

Run from the project root with Lua 5.2 or 5.3:

```bash
lua tests/run.lua
lua tests/run.lua /path/to/previous/AE2.lua
```

The optional second command compares component-call counts against the previous adapter. Tests mock OpenComputers callbacks as callable tables, time, CPUs and jobs, and exercise the supplied 71-entry configuration. Pattern tests use OpenOS's `serialization` library, either installed or from the adjacent `OpenComputers-master` resource directory. No test submits a real craft or rewrites your configuration.

With two fully stocked passes, the supplied configuration and 80 simulated idle CPUs, the pre-rework adapter made 908 callbacks including 214 full recipe scans; 0.3.0 made 142 callbacks and zero recipe scans. These are mock call counts, not TPS or execution-time measurements.

See [in-game validation](tests/IN_GAME.md) for the outstanding performance and crafting checks on a real network. Copy the complete updated program, including `src/Maintenance.lua`; the GitHub installer can fetch these changes only after this branch has been published.

## Credits

Original concept by difayal, Echoloquate and  Niels1006
Optimizations and improvements by Armagedon13  
Based on the Level Maintainer system for Applied Energistics 2

## License

This project is open source and available for modification and distribution.

## Support

For issues, suggestions, or contributions, please visit:
https://github.com/Armagedon13/Level-Maintainer

---

**Version:** 0.3.0 — GTNH 2.9 branch
