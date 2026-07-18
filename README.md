# Peculiarity

A UE4SS Lua mod for Palworld 1.0, built around a small framework rather than a
pile of scripts.

## Layout

```
Peculiarity/
    Info.json            official mod-loader manifest (inert under manual UE4SS)
    thumbnail.png
    enabled.txt          how UE4SS knows to start the mod
    scripts/
        main.lua         entry point; never needs editing to add a unit
        settings.lua     the only file you edit to configure anything
        core/
            loader.lua   discovery, dependency resolution, lifecycle
            context.lua  per-unit context construction
            settings.lua settings loading, merging, validation
            logger.lua   levelled, namespaced logging
        services/        shared capability, always available to dependents
        modules/         the things you actually turn on and off
        data/            reference data
```

## Units

A unit is a table. Services and modules are mechanically identical; the only
differences are the folder and whether you would normally disable one.

```lua
return {
    name     = "kit",                -- taken from the filename
    service  = false,
    requires = { "utils" },          -- hard dependencies
    optional = { "playerhooks" },    -- absence is not an error
    defaults = { count = 75 },       -- this declaration IS the schema
    setup    = function(ctx) end,
    teardown = function(ctx) end,
}
```

`ctx` gives you `log`, `settings` (your slice only), `state` (yours to mutate),
`use(name)` and `has(name)`. `use()` only resolves names you declared, so the
dependency graph stays honest and the load order stays derivable.

Adding a unit means adding a file and one line in `settings.lua`. It never
means editing the loader.

## Rules the loader enforces

- Settings problems degrade: unknown keys are ignored with a warning, wrong
  types fall back to the default, the unit still runs.
- Unit problems isolate: a unit that fails to load or throws during setup is
  reported, and anything hard-depending on it is skipped rather than run
  against a half-built dependency.
- The summary tells the truth: `N loaded, M failed`, then a line per failure.
- Top-level settings keys that match no unit are flagged as probable typos,
  while blocks for real-but-disabled units are noted at debug.

## What we learned about writing to Palworld 1.0

Three mechanisms, all different. Getting these confused costs hours.

**World option clamps** live on `PalOptionSubsystem` in the
`OptionWorldStaticSettings` struct, as nested `{ Min, Max }` per field. Acquire
via `NotifyOnNewObject("/Script/Pal.PalOptionSubsystem", ...)`. Write by plain
assignment, `entry.Max = 100`. The settings screen reads them when it opens, so
a screen already open shows stale values. Struct member access returns nil for
a missing name, which is honest. See `services/worldoptions.lua`.

**Global tuning constants** live on `PalGameSetting`, roughly 673 of them,
reachable through the live `BP_PalGameSetting_C` under the game instance.
Writes work. Reads do NOT: any property name returns an opaque `TrivialObject`,
real or invented, so you cannot verify a write or detect a typo. The service
therefore enumerates the class at runtime and refuses to write a name that is
not declared. See `services/gamesettings.lua`.

**Per-instance state** lives on live objects like `PalBaseCampModel`. Here
reads DO return plain numbers, so before/after comparison works. Values persist
into the save. See `services/basecamps.lua`.

Other notes:

- `GetPropertyClass()` is unavailable; `GetStruct()` works. To learn what class
  an `ObjectProperty` points at you must read the value and ask the object.
- Dereferencing many properties in a loop can hard-crash the game, and `pcall`
  will not save you from a native fault. Read named properties one at a time,
  and flush your log before each read.
- Base camp radius is `AreaRange` on `PalBaseCampModel`, not
  `BaseCampAreaRange` on `PalGameSetting`. Vanilla is 3500.
- The blue ring is two `StaticMeshComponent`s, `AreaRange` and `AreaRange1`,
  authored for 3500 and scaled by `target / 3500`.

## Modules

| Unit | What it does |
|---|---|
| `optionlimits` | Widens the Min/Max on Palworld's own World Settings sliders, never narrows below vanilla |
| `basecamp` | Sets base camp radius, fixed or scaled with base level |
| `basecampvisuals` | Scales the ring meshes and in-base UI to match |
| `probe` | Investigation only: enumerates classes and properties to a file |

## Compatibility

Built against Palworld 1.0 and the Okaetsu Palworld fork of UE4SS. Property
names and class layouts move between game versions; the loader reports refusals
rather than failing silently, so a patch that renames something shows up as an
explicit error rather than a mod that quietly does nothing.