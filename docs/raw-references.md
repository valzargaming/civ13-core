# Finding and fixing raw references

`tools/refs/check_refs.py` finds fields that point straight at something elsewhere in the world. It fails CI on new
ones and rewrites them as lazy or weak fields ([lazy-references.md](lazy-references.md)). It reads only the game's
`.dme` include list, so any game can run it.

```sh
python3 core/tools/refs/check_refs.py scan     --dme game.dme --config refs.json
python3 core/tools/refs/check_refs.py baseline --dme game.dme --config refs.json   # once, records today's fields
python3 core/tools/refs/check_refs.py check    --dme game.dme --config refs.json   # CI
python3 core/tools/refs/check_refs.py fix      --dme game.dme --config refs.json --new
```

## What it looks for

A field typed as an `/obj`, `/mob` or `/atom` path that is not:

- a `LAZY_VAR`;
- a typepath default (`= /obj/item/ammo`) or a part made with its holder (`= new ...`);
- marked `// carried` on its line, for something the holder carries in its contents;
- `global`, `static` or `const`.

Each field it finds is one of three kinds:

| Kind | Which fields | Fix |
| --- | --- | --- |
| `lazy` | saved fields | `LAZY_VAR` and `SET_LAZY` |
| `weak` | `tmp` fields, and fields of types the game never saves | `SET_WEAK` |
| `place` | turf fields | Counted by `scan` only, for a later move to places |

`refs.json` holds the game's settings. `unsaved_when` names a type-level variable that marks types the game never
saves, for example `{"unsaved_when": {"should_save": "FALSE"}}`.

## The baseline

`refs-baseline.json` lists the raw references a game had when it started. `check` fails on any raw reference the
baseline doesn't list. It also fails on a baseline entry that is no longer raw, so the file only shrinks. `fix`
drops the fields it fixed from the baseline.

## The fix

The fix makes these rewrites:

- A declaration `var/obj/door/door = null` becomes `LAZY_VAR(/obj/door, door)`.
- A write `door = D` inside the owner's procs becomes `SET_LAZY(door, D)`.
- A write `X.door = D` becomes `SET_LAZY_ON(X, door, D)`, but only when no other type has a field of that name.
- For weak fields, writes become `SET_WEAK`, and the declaration stays as it is.

Some writes are listed for a person instead of rewritten:

- writes inside a larger expression;
- writes through `vars[]`;
- writes to a field name another type also uses;
- declarations inside `var` blocks.

A proc's own local variable or argument of the same name is never touched.

Ways to pick fields:

- `--field /obj/lever.door` fixes one field. Repeat it for several.
- `--prefix code/modules/multiz` fixes every raw field declared in that folder, for conversion batches.
- `--new` fixes every raw field the baseline doesn't list.
- `--from-report data/logs/raw_refs.json` fixes the fields the save guard reported from play. Inherited fields are
  found on the type that declares them.

Use `--dry-run` to change nothing and `--json` for machine-readable output.

## In a game's CI

Run `check` on every pull request. When it fails:

1. CI runs `fix --new --json`, compiles, and pushes the rewrite to the pull request branch as a commit.
2. If the fix can't be pushed, the problem goes on the pull request as a review comment on the line that declares
   the field, with the rewrite to apply. This happens for a pull request from a fork, or when the fixed code doesn't
   compile.
3. Writes the fixer lists for a person (its `manual` list) also become review comments, on their own lines.

The `--json` output gives everything those steps need: `fixed` holds the field keys, `files` the changed files, and
`manual` holds `file:line: what to do`.
