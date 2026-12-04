# Rust stack

Load this when the change touches a path in the `rust` stack.

## Skills

- Write mode: `rust-best-practices` (Beautiful Rust). Load it before writing Rust, in step 1.
- Review mode: `rust-review` (Beautiful Rust). The fresh agent in step 3 loads it and reviews the
  diff from the base revision. Pass it the approved design path so it can tell intent from accident.
- Property tests: `property-based-testing`. Mutation follow-up: `mutation-testing`.

## Property tests with proptest

- Each invariant named in the design becomes a `proptest!` test next to the unit tests.
- Strategies include edge values on purpose: `0`, `1`, `MAX`, `MIN`, empty collections, empty and
  non-ASCII strings, and boundary lengths. Use `prop_oneof!` to weight them in beside the general
  range.
- Prefer round trips (encode then decode), oracles (compare with a simple model), and
  idempotence or ordering laws over restating the implementation.
- Commit the `proptest-regressions/` files. A failure seed found once must be replayed forever.

## Tools

- [`cargo-crap`](https://github.com/minikin/cargo-crap) scores each function from cyclomatic
  complexity and LCOV coverage. It is the default CRAP tool.
- [`cargo-llvm-cov`](https://github.com/taiki-e/cargo-llvm-cov) produces the LCOV file.
- [`cargo-mutants`](https://mutants.rs/) mutates code and runs the tests. `--in-diff` limits it to
  changed lines.
- [`cargo-nextest`](https://nexte.st/) runs the tests. Use `cargo test --doc` for doctests, which
  nextest does not run.

## Recipes for the config

The CLI has no implicit defaults. Copy these into the `rust` stack of `.agents/shipwright.json`
and adapt them. Gate commands run from the repository root with stdin from `/dev/null` and get
`SHIPWRIGHT_BASE`, `SHIPWRIGHT_ROOT`, `SHIPWRIGHT_STACK` and `SHIPWRIGHT_CRAP_THRESHOLD`. In a
repository whose Cargo workspace sits in a subfolder, prefix each command with `cd <dir> &&`.

- `format`: `rustfmt --edition 2024 {file}`. Match `--edition` to the crate, or drop it when
  `rustfmt.toml` sets `edition`.
- `fast_gates`:
  - `cargo fmt --all --check`
  - `cargo clippy --workspace --all-targets -- -D warnings`
  - `cargo nextest run --workspace`
- `crap`: the script below, saved in the repository, for example as
  `scripts/rust-crap-changed.sh`.
- `crap_threshold`: `15`.
- `mutants`: `git diff --relative "$SHIPWRIGHT_BASE" > target/shipwright.diff && cargo mutants --workspace --in-diff target/shipwright.diff --test-tool nextest`
- `property_tests`: `proptest`

The commit hook runs `fast_gates` on every commit that touches the stack. They must finish within
the hook timeout of the slowest client: 30 seconds for Codex. A test suite that takes longer
belongs in `crap` (which runs the tests for coverage), `mutants` or CI, not in `fast_gates`.

`git diff` ignores untracked files, so the CRAP and mutation recipes see only committed or staged
work. The workflow commits before its final gate runs, which covers this.

## CRAP on new and edited functions

The gate scores every function the diff adds or edits against `SHIPWRIGHT_CRAP_THRESHOLD`.
Untouched functions never fail it. An old function the diff edits must pass, even when its score
improved.

`cargo-crap` 0.10.0 has no git-base filter, and its `--baseline` with `--fail-regression` only
catches scores that rose. It misses an edited function that improved but still sits above the
threshold. So the project wraps the tool in a script that selects functions by diff overlap:

1. Write LCOV coverage and a full JSON report. `--all-rows` keeps the report from dropping rows.
2. List added and modified files with `git diff -z --name-only`, then read each file's hunks
   with `git diff -U0` and that file's literal path. Header lines are never parsed, so paths with
   spaces or quotes work. Blank and comment-only added lines do not count. A pure deletion counts
   at the line where it happened.
3. A function's span runs from its `line` in the report to the line before the next function in
   the same file. Fail on every function above the threshold whose span holds a changed line.

```bash
#!/usr/bin/env bash
# Fails when a function that the diff from SHIPWRIGHT_BASE adds or edits scores above
# SHIPWRIGHT_CRAP_THRESHOLD. Run from the Cargo workspace root.
set -euo pipefail
: "${SHIPWRIGHT_BASE:?}" "${SHIPWRIGHT_CRAP_THRESHOLD:?}"
mkdir -p target
cargo llvm-cov nextest --workspace --lcov --output-path target/lcov.info
cargo crap --workspace --lcov target/lcov.info --all-rows --format json --output target/crap.json
git diff -z --name-only --relative --diff-filter=AM "$SHIPWRIGHT_BASE" -- '*.rs' |
  while IFS= read -r -d '' file; do
    git diff -U0 --no-color --relative "$SHIPWRIGHT_BASE" -- ":(literal)$file" | FILE="$file" awk '
      /^@@ / {
        hunk = 1; split($3, r, ","); line = substr(r[1], 2) + 0
        if ((2 in r) && r[2] == 0) print ENVIRON["FILE"] "\t" line "\t" line + 1
        next
      }
      hunk && /^\+/ {
        if ($0 !~ /^\+[[:space:]]*(\/\/.*)?$/) print ENVIRON["FILE"] "\t" line "\t" line
        line++
      }'
  done > target/crap-hunks.tsv
jq -r '.entries[] | [(.file | ltrimstr("./")), .line, .crap, .function] | @tsv' target/crap.json |
  sort -t "$(printf '\t')" -k1,1 -k2,2n |
  awk -F '\t' -v t="$SHIPWRIGHT_CRAP_THRESHOLD" '
    NR == FNR { n[$1]++; hs[$1, n[$1]] = $2; he[$1, n[$1]] = $3; next }
    function judge(end,    i) {
      if (pf == "" || pc + 0 <= t + 0) return
      for (i = 1; i <= n[pf]; i++)
        if (hs[pf, i] <= end && he[pf, i] >= pl) {
          printf "%s:%d %s CRAP %s > %s\n", pf, pl, pn, pc, t; bad = 1; return
        }
    }
    { judge($1 == pf ? $2 - 1 : 1e9); pf = $1; pl = $2; pc = $3; pn = $4 }
    END { judge(1e9); exit bad }
  ' target/crap-hunks.tsv -
```

The span rule is conservative: a code edit between two functions, such as an attribute above the
next one, counts against the function before it. When a hit is a false positive, show the owner
the function and the changed line instead of splitting working code.

The `allow` list in `.cargo-crap.toml` is for justified exceptions only. Put that file in the
config's `owner_approval` list. Every entry carries a comment with the reason, and only the owner
adds one.

Fix a failing function by testing the uncovered branches first. Split it when the complexity
itself is the problem. Never lower coverage expectations or raise the threshold to pass.

## Mutation testing

- Kill a survivor with the smallest test that observes the mutated behaviour. When several
  survivors cluster in one function, look for a missing invariant and write a property test.
- `cargo mutants` reports timeouts separately. A timeout usually means an infinite loop when a
  condition flips. Count it as caught, and say so in the report.
- An equivalent mutant (no observable change) or an unreachable one needs an exclusion in
  `.cargo/mutants.toml` with the reason in a comment. That file is owner-approval only.
- Never add `#[mutants::skip]` without owner approval. Projects usually forbid it with a
  `forbidden_added_patterns` entry.
