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

Switching a unit off means either removing it from `core.enabled` or adding
`enabled = false` to its own settings block. The block toggle keeps the
settings in place while the module is off. Because services are pulled in by
the modules that `require` them, not listed by hand, switching off a module
never disables a service another module still needs: disable `basetasks` and
`datatables` stays up for `awakening`. The dependency graph decides what loads,
so you cannot accidentally disable an underlying reliance by turning off one
mod.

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

Four mechanisms, all different. Getting these confused costs hours.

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

**DataTable rows** live on loaded *assets* like
`DT_ItemRecipeDataTable_Common`, not on live gameplay objects. UE4SS exposes
`FindRow` / `ForEachRow`, which are reference-based: edit the returned struct
(`row.Material1_Count = 1`) and the change lands on the table. Three things
that make this its own mechanism: (1) the asset loads once per launch and is
shared, so you apply once when it first appears, not per world load; (2) the
edit is in-memory only and is NOT save data, so it re-applies clean each launch
and never needs undoing, the opposite of base camp radius; (3) it needs a UE4SS
that actually ships the DataTable API, so the service feature-detects `FindRow`
and refuses a table it cannot write rather than failing later. See
`services/datatables.lua` and `modules/awakening.lua`. This is why awakening
costs are Lua, not a PalSchema blueprint: the gem is an existing item id and
only its count changes, so there is nothing new to author.

Numeric fields only, though. Assigning an FName field on a row struct
(`row.Material1_Id = "None"`) crashes the game natively in `push_nameproperty`
on this UE4SS build, and `pcall` cannot catch a native fault. So both DataTable
modules remove a requirement by zeroing its *count*, never by blanking its
*id*: same result, no FName write. Editing counts and work amounts is safe;
editing ids is not.

Two ways to reach a table, since not every asset's folder is known: a full
`StaticFindObject` path when we have it, and a `FindAllOf("DataTable")` sweep
plus the class watcher, both matching on the leaf name, when we only have the
bare asset name. A wildcard patch (all rows) walks `GetRowNames()` rather than
a fixed list. See `modules/basetasks.lua`, the port of the
`NoTaskBaseRequeriments` PalSchema mod.

`modules/pouchslots.lua` is that same numeric-edit shape once more, porting the
"More Pouch Slots" PalSchema mod: four existing `AdditionalInventory_*` rows in
`DT_ItemDataTable_Common`, one float each. Where it differs is the guard.
optionlimits and awakening compare a requested value against committed vanilla
data; there is no honest export of these four numbers to commit, so pouchslots
reads each row's value the first time it sees it and guards against that, the
way `basecampvisuals` caches a component's original scale before scaling it.
Capturing the original also matters on reload: the asset stays patched in
memory, so comparing against the *current* value would refuse every subsequent
lowering.

There is a second boundary here, and it is not about what Lua may write but
about WHEN. **A DataTable edit is only as good as whether the game still reads
that table afterwards.** `pouchslots` proved the distinction. Its edit is
provably correct: vanilla `FloatValue1` on the four `AdditionalInventory_*`
rows is 3.0, which matches the observed +3 slots per pouch exactly, and after
writing, the field reads back as 6.0 and 12.0 and holds. Yet the pouches still
grant 3, and forcing a fresh write once the world is loaded changes nothing.
The usmap names the likely reason: `PalStaticItemDataManager` holds a
`StaticItemDataMap`, so static item data is cached, and the cache is built
before the mod ever sees the asset. PalSchema patches the asset in C++ at load
time, ahead of any such cache, which is the obvious explanation for why the
JSON version of that mod works where the Lua one does not (untested here: the
PalSchema mods folder on this install is empty).

So the mechanism splits by table, not by write. `DT_ItemRecipeDataTable_Common`
and `DT_BaseCampTask` are read when a bench or a task is evaluated, so
`awakening` and `basetasks` take effect. `DT_ItemDataTable_Common` is cached,
so `pouchslots` does not. That run was also the first time this codebase
verified a DataTable write at all, since awakening and basetasks only ever
write and never read back, so it retroactively confirms their mechanism while
ruling out their table for item data.

`probe` found where it does read. `DA_StaticItemDataAsset`, a
`PalStaticItemDataAsset`, holds a `StaticItemDataMap` of roughly 1250
`PalStaticItemDataBase` objects (2466 counting the Armor, Consume and Weapon
subclasses), each declaring the same fields as the row it came from,
`FloatValue1` and `ID` among them. `PalStaticItemDataManager` resolved to a
class default object only, so the asset rather than the manager is the thing
to reach.

So there is a **fifth surface**, and mechanically it is the third one over
again: plain UObjects, scalar writes, reads that come back honest. That is
what `services/staticitemdata.lua` indexes, by reading `ID` off each object
once and bucketing by id (an id can resolve to more than one object, so it
writes all of them rather than picking one), and it is what
`modules/pouchslots.lua` writes. The DataTable write is kept alongside, because what
was proven is that the slot calculation ignores that table, not that nothing
reads it, and a source that disagrees with its own cache is a trap for the
next person.

The general lesson is worth stating on its own: **when a DataTable edit
verifiably lands and nothing happens, look for a cache built from that table
at load time, and check whether the thing you want is a UObject rather than a
row.**

Confirmed in game: 42 base slots plus 6/6/12/12 gives 78, on both a loaded
save and a new character. Indexing cost one property read on each of 2466
objects, about 11ms, with every one naming itself.

Where the mechanism stops: **you cannot write an FName from Lua on this build,
by any route.** Two independent crash sites, one cause, both faulting at the
same address inside `push_nameproperty`:

- a struct `__newindex` write, `row.Material1_Id = "None"` (awakening); and
- `UDataTable::AddRow(name, luaTable)`, whose `convert_lua_table_to_struct`
  calls `push_nameproperty` for each FName field (craftables `addRecipes`).

That caps the DataTable mechanism at **numeric edits to rows that already
exist.** Adding a row is impossible, because a new row must set `Product_Id`
and `Material*_Id`, which are FNames. This is the hard boundary with PalSchema:
PalSchema patches the asset at load time in C++ and can add rows, set ids, and
rewire enums safely; the Lua mechanism cannot. The `craftables` module (the
`CraftAncientCoreAndHolyWater` port) is where this was proven; its `addRecipes`
part now refuses rather than crashing, and the mod stays on PalSchema. Its
`fixItems` (enum write) and `patchBenches` (Blueprint array append) parts are
left as optional probes of two different code paths, in case a future port
needs to know whether those survive.

The line is specifically about *writing* an FName. *Passing* an FName as a
function argument is fine: `itemspawner` calls `GetItem`, `CountItemNum` and
`AddItem` with item-name FNames all day without a fault. Calling game functions
and reading live objects is the safe majority of what Lua does here; it is only
storing an FName into a struct or row field that this build cannot do.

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
| `awakening` | Discounts the nine Pal awakening recipes, never inflates above vanilla |
| `basetasks` | Clears build and worker requirements from every base-camp task |
| `pouchslots` | Widens the four inventory pouches, writing both the DataTable row and the cached item data the game actually reads |
| `buildlimits` | Raises the global building constants: float allowance, lean angle, ceiling, object cap |
| `buildplacement` | Relaxes overlap, slope and sink limits on build objects and their class defaults |
| `buildzones` | Clears prohibited-zone limit volumes and the palbox overlap box |
| `craftables` | Experimental: proved Lua cannot add rows on this build; recipe part refuses, stays on PalSchema |
| `itemspawner` | Opens the debug item search window and grants the hovered item (default Alt+F9 / Alt+F10) |
| `probe` | Investigation only: enumerates classes and properties to a file |

## Services

Pulled in by whatever `requires` them, so they never appear in `core.enabled`.
Switching a module off therefore cannot take a service down that another
module still needs.

| Unit | What it provides |
|---|---|
| `worldoptions` | `PalOptionSubsystem`, replayed to subscribers that register late |
| `gamesettings` | Validated writes to the ~673 `PalGameSetting` constants, refusing names the live class does not declare |
| `basecamps` | Live `PalBaseCampModel` instances, and event-driven notice of when to re-evaluate them |
| `datatables` | Named DataTable assets, refusing any this build cannot write |
| `staticitemdata` | Item id to the cached `PalStaticItemDataBase` objects the game reads item stats from |
| `worldready` | Notice that the local player has entered a world, replayed to late subscribers |

## Compatibility

Built against Palworld 1.0 and the Okaetsu Palworld fork of UE4SS. Property
names and class layouts move between game versions; the loader reports refusals
rather than failing silently, so a patch that renames something shows up as an
explicit error rather than a mod that quietly does nothing.
