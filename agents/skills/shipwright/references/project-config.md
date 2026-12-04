# Project config: `.agents/shipwright.json`

The config lives in the repository and is committed with it. It is JSON so bash hooks can read it
with `jq`. Without it, every shipwright hook is a no-op and the skill asks you to propose one.

## Schema, version 1

- `version`: `1`.
- `target_branch`: optional. The ref tasks land on, such as `origin/feat/integration` for a
  long-lived integration branch. `shipwright start --rebase` checks new bases against it. Without
  it, tasks target the default branch.
- `stacks`: an object from stack name to stack settings. Names are `rust`, `typescript`, `infra`
  or any custom name.
  - `paths`: globs relative to the repository root. An edited file belongs to every stack whose
    globs match it. Matching is case-sensitive. List files at a package root explicitly, such as
    `backend/Cargo.toml`, instead of relying on `**/` to match zero folders.
  - `format`: a command with `{file}`, the edited file relative to the repository root. The
    PostToolUse hook runs it on each edited file in the stack. It never blocks.
  - `fast_gates`: a list of commands, or `null`. The commit hook runs them for stacks the diff
    touches, and `shipwright run fast` runs them on demand. They must finish within the hook
    timeout of the slowest client, 30 seconds for Codex. Slower checks belong in `crap`,
    `mutants` or CI.
  - `crap`: the CRAP gate command, or `null` when it does not apply.
  - `crap_threshold`: the highest allowed score for a new or edited function. Default `15`. Gate
    commands read it from `SHIPWRIGHT_CRAP_THRESHOLD`, so never repeat the number in a command.
  - `mutants`: the mutation testing command for changed lines, or `null` when it does not apply.
  - `property_tests`: the property testing library the stack uses.
- `protected`: path globs, enforced early by the PreToolUse hook and finally by
  `shipwright check` over the whole commit range.
  - `append_only`: new files may be created. Existing files may not be edited or deleted. Use it
    for migrations.
  - `never_edit`: generated or vendored paths.
  - `owner_approval`: files only the owner changes, such as CRAP allow lists, mutation exclusions
    and the gate scripts the config calls. The agent asks the owner instead.
- `forbidden_added_patterns`: a list of `{ "paths": [globs], "regex": "...", "reason": "..." }`.
  The commit hook and `shipwright check` reject added lines that match. Use it for escape hatches
  such as `mutants::skip` or `Stryker disable`.
- `review`:
  - `security`: `"always"` (default) runs the security reviewer on every task. `"risk-based"`
    runs it only when the diff touches authentication, authorization, input parsing, secrets,
    infrastructure, dependencies or a trust boundary.
  - `council`: the name of a three-provider council skill, or `null`. See
    [review-panel.md](review-panel.md).

## Gate keys are explicit

`fast_gates`, `crap` and `mutants` must be present in every stack a task selects, as a command or
as `null`. `shipwright start` fails when one is missing. The recipes in the stack references are
text to copy, never implicit defaults.

Gate commands run from the repository root with stdin from `/dev/null` and these variables:

- `SHIPWRIGHT_BASE`: the base revision `start` recorded. Diff against it, never against a
  hard-coded `origin/main`.
- `SHIPWRIGHT_ROOT`: the repository root.
- `SHIPWRIGHT_STACK`: the stack being run.
- `SHIPWRIGHT_CRAP_THRESHOLD`: the stack's `crap_threshold`.

A command that needs a package folder starts with `cd <dir> &&`. Inside it, pass `--relative` to
`git diff` so paths match the package.

## Trust and approval

The config makes the agent's tools run repository commands, so the owner trusts it first.

- `shipwright trust` (owner, in a terminal): shows every command the config will run and the
  scripts under `.agents/shipwright/`, asks for confirmation and records one hash over both.
  Trust covers every worktree of the repository. `--status` reports trusted, untrusted or
  changed since trust. `--revoke` removes the entry.
- Put gate scripts that are not committed in `.agents/shipwright/`, next to the config, so the
  trust hash covers them. That folder may hold only regular files and directories.
- Until the current config is trusted, hooks skip `format` and `fast_gates`, the SessionStart
  reminder says the config is untrusted, and `shipwright run` exits 2. Path protection still
  applies.
- Agents may edit `.agents/shipwright.json`, for example to fix a broken command. The edit changes
  the hash, so the owner trusts it again and the agent runs `shipwright start` again. A task's
  gate list comes from the config it started with, so loosening the config mid-task does not pass
  `check`.
- `shipwright approve <path>` (owner, in a terminal) records the approved content of an
  `owner_approval` file. `check` fails on any change in the commit range to such a file without a
  matching approval.

Agents never run `shipwright trust` or `shipwright approve`. The shell hook blocks both. Ask the
owner to run them.

## Proposing a config

1. List the languages, package roots and infrastructure folders in the repository.
2. Read the project's CI workflow, `justfile`, `mise.toml` or `Makefile` and reuse the commands
   they already run. A project recipe beats a recipe from the stack references.
3. Find generated and vendored paths for `never_edit`, migrations for `append_only`, and allow
   lists, exclusion files and gate scripts for `owner_approval`.
4. Show the draft to the owner. Write it after approval, in its own commit.
5. Ask the owner to run `shipwright trust` in a terminal. Then run `shipwright start`.

## Example

A repository with a Rust workspace in `backend/`, a Next.js frontend in `web/`, Terraform in
`infra/terraform/` and Helm charts in `infra/charts/`. The gate scripts in `scripts/` are the
recipes from [rust.md](rust.md) and [typescript.md](typescript.md).

```json
{
  "version": 1,
  "stacks": {
    "rust": {
      "paths": [
        "backend/Cargo.toml",
        "backend/Cargo.lock",
        "backend/*/Cargo.toml",
        "backend/**/*.rs"
      ],
      "format": "rustfmt --edition 2024 {file}",
      "fast_gates": [
        "cd backend && cargo fmt --all --check",
        "cd backend && cargo clippy --workspace --all-targets -- -D warnings",
        "cd backend && cargo nextest run --workspace"
      ],
      "crap": "cd backend && ../scripts/rust-crap-changed.sh",
      "crap_threshold": 15,
      "mutants": "cd backend && git diff --relative \"$SHIPWRIGHT_BASE\" > target/shipwright.diff && cargo mutants --workspace --in-diff target/shipwright.diff --test-tool nextest",
      "property_tests": "proptest"
    },
    "typescript": {
      "paths": [
        "web/package.json",
        "web/tsconfig.json",
        "web/*.ts",
        "web/src/**/*.ts",
        "web/src/**/*.tsx"
      ],
      "format": "web/node_modules/.bin/biome format --config-path web --write {file}",
      "fast_gates": [
        "cd web && npx biome ci .",
        "cd web && npx tsc --noEmit",
        "cd web && npx vitest run"
      ],
      "crap": "cd web && ../scripts/ts-crap-changed.sh",
      "crap_threshold": 15,
      "mutants": "cd web && ../scripts/ts-mutate-changed.sh",
      "property_tests": "fast-check"
    },
    "infra": {
      "paths": [
        "infra/terraform/*.tf",
        "infra/terraform/**/*.tf",
        "infra/terraform/**/*.tfvars",
        "infra/charts/**"
      ],
      "format": "terraform fmt {file}",
      "fast_gates": [
        "terraform -chdir=infra/terraform fmt -check -recursive",
        "cd infra/terraform && terraform init -backend=false -input=false >/dev/null && terraform validate",
        "cd infra/terraform && tflint --recursive",
        "trivy config --exit-code 1 --severity HIGH,CRITICAL infra",
        "helm lint infra/charts/app",
        "helm template infra/charts/app -f infra/charts/app/values-dev.yaml | kubeconform -strict -summary -ignore-missing-schemas"
      ],
      "crap": null,
      "mutants": null
    }
  },
  "protected": {
    "append_only": ["backend/migrations/**"],
    "never_edit": ["web/src/generated/**", "backend/*/src/generated/**", "vendor/**"],
    "owner_approval": [
      "scripts/rust-crap-changed.sh",
      "scripts/ts-crap-changed.sh",
      "scripts/ts-mutate-changed.sh",
      "backend/.cargo-crap.toml",
      "backend/.cargo/mutants.toml",
      "web/.crapts.toml",
      "web/stryker.config.json"
    ]
  },
  "forbidden_added_patterns": [
    {
      "paths": ["backend/**/*.rs"],
      "regex": "mutants::skip",
      "reason": "Mutation exclusions need owner approval in .cargo/mutants.toml."
    },
    {
      "paths": ["web/src/**/*.ts", "web/src/**/*.tsx"],
      "regex": "Stryker disable",
      "reason": "Mutation exclusions need owner approval."
    }
  ],
  "review": {
    "security": "always",
    "council": null
  }
}
```

The config file itself is not in `owner_approval`: agents may fix it, and trust covers it. The gate
scripts are, because the config hash does not cover what they contain.
