---
name: shipwright
description: Gated engineering workflow for feature work, bug fixes and refactors. Use in any repository that has `.agents/shipwright.json`, or when the user asks for the shipwright workflow. Covers an approved design before code, property tests during implementation, a CRAP gate on new and touched functions, a bounded stack style review loop, mutation testing on changed lines, an independent review panel, and evidence recorded with the `shipwright` CLI.
---

# shipwright

One workflow for every stack. The project config `.agents/shipwright.json` names the stacks, their
gate commands and the protected paths. The `shipwright` CLI records evidence in the worktree's git
directory. Hooks format edited files, block protected paths, check commits and refuse to stop
before `shipwright check` passes.

Roles: the owner is the user. You are the implementing agent. Fresh agents review your work.

## Before you start

1. Read `.agents/shipwright.json`. If it is missing, load
   [references/project-config.md](references/project-config.md), draft a config for this
   repository, show it to the owner and write it only after approval. Every hook is a no-op until it
   exists.
2. Run `shipwright status`. It shows config trust even before `start`. If the config is untrusted or changed since trust, ask the
   owner to run `shipwright trust` in a terminal. Until then hooks skip formatting and fast gates,
   and `shipwright run` exits 2. Never run `trust` or `approve` yourself.
3. Read the project's own `AGENTS.md`, `CLAUDE.md` and `CONTRIBUTING.md`. Project gates and rules
   add to this skill. Where they conflict, the project wins and you tell the owner.
4. Load the reference for each stack the change touches:
   [rust](references/rust.md), [typescript](references/typescript.md),
   [infra](references/infra.md). A custom stack uses the commands in its config entry.
5. Run `shipwright start <task-id>`. It selects every stack the config declares. Repeat
   `--stack <name>` to scope the task. It records the base revision and snapshots the config, and
   fails when a selected stack lacks `fast_gates`, `crap` or `mutants` (a command or `null`).
   After you rebase onto or merge the target branch, `shipwright start --rebase` records the new
   base, which must be an ancestor of that branch's tip. The target is the config's
   `target_branch`, or the default branch when it has none.

## Procedure

0. **Design.** Load [references/egm.md](references/egm.md). Write a short implementation design
   against the current default branch: modules and types, public contracts, error cases,
   invariants that become property tests, and the test plan. Run the architect reviewer
   ([reviewers/architect.md](reviewers/architect.md)) and the EGM goldfish review on it. Resolve
   the findings. Send trade-offs that change a contract, a recorded decision or the task scope to
   the owner. Write no production code until the owner approves the design, then record it:
   `shipwright record design --status pass --artifact <design path> --note "approved by <approver>"`.
1. **Implement.** Follow the stack style skill from the stack reference. Write property tests
   while you write the code, not after: `proptest` for Rust, `fast-check` for TypeScript, the
   config's `property_tests` library elsewhere. Put edge values in the strategies. Commit
   regression seeds. Run `shipwright run fast` before each commit.
2. **CRAP gate.** `shipwright run crap`. Every new or edited function must score at most the
   stack's `crap_threshold` (default 15). Untouched old code is ignored. An old function you edit
   must pass too. Fix by adding tests or splitting the function. Loop until it passes.
3. **Style review loop.** Spawn a fresh agent that runs the stack review skill on the diff from
   the base revision. Fix confirmed findings, rerun `shipwright run crap`, then review again with a
   new fresh agent. Classify each round's findings as original or fix-induced. Stop by the stop
   rules below.
4. **Mutation testing.** `shipwright run mutants` covers changed lines only. Kill each reachable
   survivor with a test. When a survivor shows a missing invariant, prefer a property test. Rerun
   `shipwright run crap` after the fixes. Equivalent or unreachable mutants need an exclusion with
   a reason and owner approval.
5. **Review panel.** Load [references/review-panel.md](references/review-panel.md) and run it on
   the diff. Fix every P1 and P2 by its rules.
6. **Final evidence.** Commit the final change and leave the working copy clean. Run
   `shipwright run fast`, `shipwright run crap` and `shipwright run mutants` on that tree. Run the
   final narrow style and panel re-checks on the same tree, then record both:
   `shipwright record style --status pass --note "<rounds>, <findings and dispositions>"` and
   `shipwright record panel --status pass --note "<rounds>, <findings and dispositions>"`.
   Run `shipwright check` and hand off.

Infra stacks skip steps 2 and 4: their config sets `crap` and `mutants` to `null`, and plan and
policy evidence replaces them. See [references/infra.md](references/infra.md).

## Evidence

- Run gates only through `shipwright run fast|crap|mutants`. The tool records the exit code, a
  summary and the `HEAD^{tree}` hash. Never type a gate result into `record`.
- Gate commands get `SHIPWRIGHT_BASE`, `SHIPWRIGHT_ROOT`, `SHIPWRIGHT_STACK` and
  `SHIPWRIGHT_CRAP_THRESHOLD`, with stdin from `/dev/null`.
- `design` binds to the design file's content hash and stays valid while that file is unchanged.
  `style`, `panel` and every gate bind to the clean tree. Any later edit invalidates them, so step
  6 always runs last. `shipwright status` shows what is current.
- `shipwright check` also inspects every commit from the base revision to `HEAD`: attribution
  trailers, `forbidden_added_patterns` in added lines, changed or deleted `append_only` files, any
  change under `never_edit`, and `owner_approval` changes the owner has not approved.
- `shipwright check` exits 0 when complete, 3 when a step is recorded `blocked` with a reason, and
  1 when something is missing. The Stop hook lets you stop on 0 and 3.
- `shipwright stop` clears the active task after hand-off.

## Stop rules

- **Review loops** (steps 3 and 5): a finding is original when it points at code as it stood
  before the round's fixes, and fix-induced when a fix created it. Stop when a round has no
  original finding, or after 3 rounds. Fix-induced findings from the last round are fixed and
  re-checked narrowly, not counted as a new round. Leftovers go to the owner.
- **CRAP**: loop until it passes. If a function cannot reach the threshold without a design change,
  ask the owner. Allow-list entries need owner approval.
- **Mutation testing**: one round of fixes. If a second run still has survivors, report them to
  the owner with the reason each one lives.
- **Blocked**: when you need the owner and cannot continue, record the step you are stuck on with
  `shipwright record <step> --status blocked --note "<reason>"` and end with `BLOCKED`. To resume
  once the owner has answered, `shipwright record <step> --status pass --note "<resolution>"`
  replaces the blocker. For `design`, also pass `--artifact <design path>`.

## Owner decisions

Ask the owner, through the choice menu when the harness has one, for:

- design approval and any trade-off that changes a contract, a recorded decision or the scope.
- `shipwright trust` after the config is created or changed.
- every change to an `owner_approval` path: CRAP allow lists, mutation exclusions, gate scripts.
  The PreToolUse hook blocks your edits there. Give the owner the exact change. The owner makes it
  and runs `shipwright approve <path>` in a terminal, or `check` fails.
- review findings left after the stop rule, and reviewer disagreements the synthesizer lists.
- surviving mutants after the second run.

Never edit `never_edit` paths. Never edit or delete existing `append_only` files: add a new file
instead (a new migration, not a changed one).

## Commits

Commits are signed, the author comes from git or jj config, and messages carry no attribution
trailers. The commit hook rejects trailers, checks `forbidden_added_patterns` and runs the fast
gates of the stacks the diff touches. It is an early warning: `shipwright check` checks the whole
range again. Fix the failure it names. Never bypass it. Agents never push. The owner pushes.

## Hand-off report

Lead with the outcome. Keep it short and use real numbers from `shipwright status`.

```text
Task: <task-id>, stacks: <stacks>, base: <revision>
Design: <path>, approved by <approver>
CRAP: max <score> over <n> changed functions (threshold <t>)
Style review: <rounds> rounds, <found> findings: <fixed> fixed, <rejected> rejected with reason,
  <left> left for the owner
Mutants: <caught> caught, <missed> missed, <excluded> excluded (<reasons>)
Infra evidence: <plan, policy and scanner results, when an infra stack changed>
Panel: <reviewers>, <rounds> rounds, P1 <n>, P2 <n>, nits <n>, dispositions
Gates: <each command run with its pass count or failure>
Commits: <ids and subjects>
Open for the owner: <list, or none>
DONE
```

The last line is `DONE` only when `shipwright check` exits 0. It is `BLOCKED` when `check` exits 3,
with the recorded reason on the line before it. Never end with either while `check` exits 1.
