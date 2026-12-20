# Storey maps from z-level maps

Mappers draw buildings, station decks, maintenance storeys and caves as separate z-levels. The game then runs each map as storeys of a single level. `tools/storeys/build_storeys.py` folds every authored map into a runtime storey map, using byond-devtools' `storeys` converter. It does this the same way everywhere: in CI, on a developer's PC and in the host's update step.

## Declaring a game's maps

Put a `storeys.json` at the game's root:

```json
{
  "devtools": "<byond-devtools commit, 40 hex digits>",
  "dme": "game.dme",
  "maps": [
    {"map": "maps/station.dmm", "out": "maps/station.storeys.dmm", "surface": 1,
     "profile_file": "maps/station.storeys-profile.json"},
    {"map": "maps/fort.dmm", "out": "maps/fort.storeys.dmm", "surface": 6, "profile": "ps13"}
  ]
}
```

Each map entry:

- Names the authored `map` and the `out` file to write. Gitignore every `out` file.
- Gives its `surface` level: the level the storeys fold onto.
- Gives either a built-in `profile` (`civ13` or `ps13`) or the game's own `profile_file`. A profile file is JSON that extends a built-in profile with the game's own types (see byond-devtools `storeys --profile-file`). It may list more hide levels to allow more storeys.
- May add `levels` (which levels above the surface to fold) and `below` (which levels under it to fold, for rock profiles).

## Building

```sh
python3 core/tools/storeys/build_storeys.py --byond-bin <BYOND bin> [--root .] [--config storeys.json] [--only maps/station.storeys.dmm]
```

The script fetches byond-devtools at the pinned commit into `.cache/` (gitignore it) and needs git and Node. For each map it:

1. copies the map to `out`;
2. plans the storeys;
3. applies the plan;
4. drops the folded levels;
5. lints the result against the game's code.

The build fails, and leaves no output, when the converter cannot read a type or when the storey map names a type or var the code lacks. The authored map is never changed.

Run it in three places:

- **Game CI:** run it after checking out the submodule, so a map change that no longer folds fails the PR.
- **Host update:** run it after `git submodule update --init --recursive` and before the compile.
- **Locally:** run it before playing a map you changed.

The core's own CI runs only the tool's offline tests (`tools/storeys/test_build_storeys.py`). Real maps belong to each game's CI.
