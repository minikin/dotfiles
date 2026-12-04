# TypeScript stack

Load this when the change touches a path in the `typescript` stack.

## Skills

- `beautiful-typescript`: write mode in step 1, review mode for the fresh agent in step 3.
- `vercel-react-best-practices`: React and Next.js components, data fetching, rendering and bundle
  size. Load it with `beautiful-typescript` when the diff touches components or routes.
- `typescript-magician`: advanced types, generics, inference and type errors. Load it when a
  public type is hard to express or the compiler fights you.
- `property-based-testing` for fast-check work, `mutation-testing` for survivor follow-up.

When the project's Next.js version generates agent rules or bundled docs during `next dev`, read
them before writing Next.js code. They describe the installed version, which beats what any model
remembers.

## Property tests with fast-check

- Each invariant named in the design becomes an `fc.assert(fc.property(...))` test in the Vitest
  suite.
- Put edge values in the arbitraries: empty strings and arrays, `0`, `-0`, `NaN`,
  `Number.MAX_SAFE_INTEGER`, very long and non-ASCII strings, `undefined` for optional fields.
  `fc.constantFrom` adds them beside the general range.
- Prefer round trips (parse then serialize), model comparisons and ordering laws.
- When fast-check reports a counterexample, keep its `seed` and `path` in a regression test with
  `{ seed, path, endOnFailure: true }`, or as a plain example test.

## Tools

- [`crapts`](https://github.com/minikin/cargo-crap) (npm `@minikin_/crapts`) scores JavaScript and
  TypeScript functions from complexity and Istanbul or LCOV coverage. It is the default CRAP tool.
  Run it as `npx @minikin_/crapts`: no npm package is named plain `crapts`, so a bare
  `npx crapts` fails unless the project installed the scoped package.
- Vitest runs unit and property tests and writes coverage.
- [Stryker](https://stryker-mutator.io/) runs mutation testing. `--mutate` takes a comma-separated
  list of files and line ranges (`src/a.ts:10-24`).
- Playwright covers browser flows. It belongs in CI or an explicit recipe, not in `fast_gates`.
- Lint and format with Biome first. When the project already uses ESLint and Prettier, follow the
  project and do not migrate it as part of a feature.

## Recipes for the config

The CLI has no implicit defaults. Copy these into the `typescript` stack of
`.agents/shipwright.json` and adapt them. Gate commands run from the repository root with stdin
from `/dev/null` and get `SHIPWRIGHT_BASE`, `SHIPWRIGHT_ROOT`, `SHIPWRIGHT_STACK` and
`SHIPWRIGHT_CRAP_THRESHOLD`. In a monorepo, prefix each gate with `cd <package> &&`.

- `format`: `npx biome format --write {file}`. The hook passes `{file}` relative to the
  repository root, so in a monorepo use `<package>/node_modules/.bin/biome format --config-path
  <package> --write {file}` without the `cd`.
- `fast_gates`:
  - `npx biome ci .`
  - `npx tsc --noEmit`
  - `npx vitest run`
- `crap`: the first script below, saved in the repository, for example as
  `scripts/ts-crap-changed.sh`.
- `crap_threshold`: `15`.
- `mutants`: the second script below, for example as `scripts/ts-mutate-changed.sh`.
- `property_tests`: `fast-check`

`git diff` ignores untracked files, so both scripts see only committed or staged work. The
workflow commits before its final gate runs, which covers this.

## CRAP on new and edited functions

`crapts --base <rev> --fail-changed` fails a new function above the threshold and an edit that
makes a function worse. It passes an edited function that stays above the threshold without
getting worse (verdict `over`). The shipwright gate fails on that too, so the script reads the
`changed` block of the JSON report and fails on verdicts `fail` and `over`:

```bash
#!/usr/bin/env bash
# Fails when a function that the diff from SHIPWRIGHT_BASE adds or edits scores above
# SHIPWRIGHT_CRAP_THRESHOLD. Run from the package root.
set -euo pipefail
: "${SHIPWRIGHT_BASE:?}" "${SHIPWRIGHT_CRAP_THRESHOLD:?}"
npx vitest run --coverage --coverage.reporter=lcov
npx @minikin_/crapts src --coverage coverage/lcov.info --threshold "$SHIPWRIGHT_CRAP_THRESHOLD" \
  --base "$SHIPWRIGHT_BASE" --format json --output coverage/crapts.json
jq -r '.changed.entries[] | select(.verdict == "fail" or .verdict == "over")
  | "\(.file):\(.line) \(.function) CRAP \(.crap): \(.reason)"' coverage/crapts.json \
  > coverage/crapts-failures.txt
cat coverage/crapts-failures.txt
[ ! -s coverage/crapts-failures.txt ]
```

Fix a failing function with tests for its uncovered branches first, then by splitting it. Allow
entries (`--allow` or `.crapts.toml`) need owner approval.

## Mutation testing on changed lines

The script lists changed files with `git diff -z --name-only`, reads each file's hunks with
`git diff -U0`, turns them into `file:start-end` ranges, skips test files, and exits 0 when no
TypeScript line changed. It never parses header lines, so paths with spaces work:

```bash
#!/usr/bin/env bash
# Runs Stryker on the TypeScript lines changed since SHIPWRIGHT_BASE. Run from the package root.
set -euo pipefail
: "${SHIPWRIGHT_BASE:?}"
ranges=""
while IFS= read -r -d '' file; do
  case "$file" in *.test.ts | *.test.tsx | *.spec.ts | *.spec.tsx) continue ;; esac
  for range in $(git diff -U0 --no-color --relative "$SHIPWRIGHT_BASE" -- ":(literal)$file" | awk '
    /^@@ / {
      split($3, r, ","); start = substr(r[1], 2) + 0; n = (2 in r) ? r[2] + 0 : 1
      if (n > 0) print start "-" (start + n - 1)
    }'); do
    ranges="${ranges:+$ranges,}$file:$range"
  done
done < <(git diff -z --name-only --relative --diff-filter=AM "$SHIPWRIGHT_BASE" -- 'src/*.ts' 'src/*.tsx')
if [ -z "$ranges" ]; then
  echo "no changed TypeScript lines to mutate"
  exit 0
fi
exec npx stryker run --mutate "$ranges"
```

- Kill a survivor with the smallest test that observes the change. Several survivors in one
  function usually mean a missing invariant, so write a fast-check property.
- Stryker's `// Stryker disable` comments are exclusions. They need a reason on the same line and
  owner approval. Projects usually forbid them with a `forbidden_added_patterns` entry.
- A survivor in pure UI markup or styling is often equivalent. Say so with the mutant id instead
  of writing a snapshot test that pins markup.
