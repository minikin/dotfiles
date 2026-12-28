# Gates and rules of a repository

`.agents/shipwright.json` lists commands and path rules. `check.py` runs them on the difference
between `HEAD` and the point where it left the target branch.

```json
{
  "version": 2,
  "target": "origin/main",
  "gates": [
    { "name": "lint", "paths": ["**/*.rs", "**/Cargo.toml", "Cargo.lock"], "run": "cargo fmt --all --check && cargo clippy --workspace --all-targets -- -D warnings" },
    { "name": "crap", "paths": ["**/*.rs"], "run": "cargo llvm-cov nextest --workspace --lcov --output-path target/lcov.info && cargo crap --workspace --lcov target/lcov.info --base \"$SHIPWRIGHT_BASE\" --fail-changed --threshold 15" },
    { "name": "mutation", "paths": ["**/*.rs"], "seconds": 3600, "run": "saboteur check --base \"$SHIPWRIGHT_BASE\" --plan \"$SHIPWRIGHT_OUT/plan.json\" --out \"$SHIPWRIGHT_OUT/mutation.json\"" }
  ],
  "append_only": ["**/migrations/**"],
  "never_edit": ["vendor/**"],
  "guarded": [".github/workflows/**", ".cargo-crap.toml", "saboteur.toml", "**/proptest-regressions/**"],
  "forbidden": [
    { "paths": ["**/*.rs"], "regex": "mutants::skip", "reason": "no mutation exclusion in the code" }
  ],
  "messages": [
    { "regex": "^(Co-authored-by|Co-Authored-By):", "reason": "no attribution trailer" }
  ]
}
```

| Key | Meaning |
| --- | --- |
| `target` | The remote branch the work goes to, such as `origin/main`. Default: the remote's default branch, when git knows it |
| `gates` | Run in this order, cheapest first. The first one that does not pass ends the run. A gate without a changed file in `paths` does not run |
| `gates[].run` | A bash command, started in the root of the repository. Exit 0 passes, any other exit fails |
| `gates[].seconds` | Time limit, default 1800. Longer is no answer |
| `append_only` | Files can be added, never changed, moved or deleted |
| `never_edit` | No change at all, for vendored or frozen files. For generated files use a gate that regenerates them and compares |
| `guarded` | A change is allowed and ends in exit 3, so that the owner sees it. The config itself is always guarded |
| `forbidden` | Python regex on added lines. Lines that were there before do not count |
| `messages` | Python regex on the messages of the branch's own commits |

- Paths are git globs from the root: `*` stays inside one folder, `**/` also matches no folder.
- An unknown key is an error.
- The rules come from the base commit. A branch that loosens them is still judged by the old ones.
- A gate gets `SHIPWRIGHT_BASE` (a commit) and `SHIPWRIGHT_OUT` (a folder outside the repository
  that stays between runs, for logs and the mutation plan). Everything else a gate writes must be
  in `.gitignore`.
- Guard the files that can make a gate weaker: CI workflows, thresholds, allow lists, exclusions,
  scripts that a gate calls.

## Rust

- **CRAP**: [cargo-crap](https://github.com/minikin/cargo-crap) 0.12.0 or later. `--fail-changed`
  judges the functions whose own lines changed. New and edited ones must stay at or under the
  threshold, untouched old code never fails. `No functions found.` also exits 0, so look at the
  log once when you set it up.
- **Mutation**: [saboteur](https://github.com/minikin/saboteur). It changes only lines of the diff
  and reads `saboteur.toml` from the base commit, so commit that file to the target branch first.
  Start with its `examples/rust.toml`, remove the `narrow_test` line, and keep one job: version
  0.2.0 has open bugs with both. Follow `saboteur guide` for the owner's one yes before
  the first run, because changed lines go to a model.
- **Properties**: `proptest`. Commit `proptest-regressions/`. Put the limits into the strategy: 0,
  1, `MAX`, empty, not ASCII.
- **Dead code and unused deps**: enable `unreachable_pub = "warn"` in `[lints.rust]` alongside
  `cargo clippy --workspace --all-targets -- -D warnings` (catches `pub` items that are unreachable
  inside binaries or private modules), and run `cargo machete` to catch unused crates in
  `Cargo.toml`.
- nextest runs no doctests. Add `cargo test --workspace --doc` when the repository has some.

## TypeScript

- **CRAP**: [crapts](https://www.npmjs.com/package/@minikin_/crapts) 0.2.0 or later:
  `npx vitest run --coverage --coverage.reporter=lcov && npx @minikin_/crapts --coverage coverage/lcov.info --base "$SHIPWRIGHT_BASE" --fail-changed --threshold 15`.
  Set `fail-changed-over = true` in `.crapts.toml` and guard that file. Without it an edited
  function above the threshold passes as long as it does not get more complex.
- **Mutation**: saboteur with `examples/typescript.toml`.
- **Dead code and unused deps**: `npx knip` (catches unused files, exports, types, and
  `package.json` dependencies).
- **Properties**: `fast-check`. Print the seed on a failure and keep the case as a normal test.

## Terraform, Helm and other configuration

CRAP and mutation have nothing to measure here. List what the repository already uses, for example
`terraform fmt -check -recursive`, `terraform validate`, `tflint`, `helm lint`, a policy check. A
gate never changes a live system. `terraform plan` needs credentials, so it belongs in CI.

## In CI

Run the same command on the pull request, with the full history checked out:

```bash
python3 <path to>/check.py --base "origin/$TARGET_BRANCH" --json shipwright.json
```

Copy `check.py` into the repository or fetch it at a fixed commit. Exit 3 fails the step, so
show the guarded files to a person there. CI is the only place where an agent cannot skip it.
