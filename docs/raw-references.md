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
- marked on its line as something that comes and goes with the holder: `// carried` (it sits in the holder's contents),
  `// owned` (the holder makes and deletes it, such as a HUD panel) or `// holder` (it carries or made this one);
- `global`, `static` or `const`.

Each field it finds is one of three kinds:

| Kind | Which fields | Fix |
| --- | --- | --- |
| `lazy` | saved fields | `LAZY_VAR` and `SET_LAZY` |
| `weak` | `tmp` fields, and fields of types the game never saves | `SET_WEAK` |
| `place` | turf fields | Counted by `scan` only, for a later move to places |

`check` also reports a plain write to a field that is already a `LAZY_VAR`, such as `engine = E`: it compiles and works
until the next save, which then loses the link. `fix --new` rewrites it as `SET_LAZY`. Writes inside an expression,
through `vars[]` or on a receiver whose type the tool can't confirm are not reported.

`fix --new`, `--prefix` and `--from-report` convert only `lazy` fields. A `weak` field they find is listed for a
person, because `SET_WEAK` forgets a value that is being deleted: a field that holds a unit while it is removed would
lose it. Convert one after checking its uses with `fix --field owner.name`.

`refs.json` holds the game's settings. `unsaved_when` names a type-level variable that marks types the game never
saves, for example `{"unsaved_when": {"should_save": "FALSE"}}`.

## The baseline

`refs-baseline.json` lists the raw references a game had when it started. `check` fails on any raw reference the
baseline doesn't list. A baseline entry that is no longer raw is printed as a note and still returns 0 (two merges
that cross can leave one behind). `fix` drops the fields it fixed from the baseline, and `fix --new` also drops
entries that are no longer raw.

In CI, pass the base branch's baseline as `--allowed-baseline`: only entries in both files count, so a pull request
can't hide a new raw reference by adding it to the baseline.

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

Run `check` on every pull request, with the base branch's copy of the tool, settings and baseline. When it fails:

1. CI runs `fix --new --json`, compiles, and pushes the rewrite to the pull request branch as a commit. Pushes made
   with the workflow's own token start no new run; a token in a secret does.
2. If the fix can't be pushed, the problems go on the pull request as a review. This happens for a pull request
   from a fork, when the fixed code doesn't compile, or when the tool can't make the rewrite itself.
3. Writes the fixer lists for a person (its `manual` list) also become review comments, on their own lines.

`tools/refs/ci_review.py` does the review half with the standard library only:

```sh
# in the pull request job, which may be a fork's with a read-only token
check_refs.py check ... --allowed-baseline base-baseline.json --json > check.json
check_refs.py fix --new ... --allowed-baseline base-baseline.json --json > fix.json
git diff -U0 > fix.diff
ci_review.py report --check check.json --fix fix.json --diff fix.diff --pr N --head SHA \
    [--pushed SHA] --not-pushed-reason "this pull request comes from a fork" --out report.json
# upload report.json as an artifact

# in a workflow_run job on the default branch, with pull-requests: write
ci_review.py post --report report.json --repo owner/name --run-head SHA --fix-command "<the game's fix command>"
```

`report` turns each `-U0` hunk of the fix into a suggestion on the lines it replaces. `post` reads the report as
data only, posts nothing when the pull request's head has moved, puts comments only on lines the pull request
changed, and puts everything else in the review's body. Civ13's `.github/workflows/raw-refs.yml` and
`raw-refs-review.yml` are a working pair to copy.

The `--json` outputs give everything those steps need. `check --json` gives `problems` with `file`, `line`, `key`,
`kind` and `message`. `fix --json` gives `fixed` (field keys), `files` (changed files) and `manual`
(`file:line: what to do`).

Tests: `tools/refs/test_check_refs.py` and `tools/refs/test_ci_review.py` (CI runs both).
