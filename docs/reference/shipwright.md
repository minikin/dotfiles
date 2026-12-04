# Shipwright

Shipwright applies a project's engineering workflow in Claude Code and Codex.
It reads `.agents/shipwright.json` at the Git worktree root. The CLI is
installed at `~/.local/bin/shipwright`. Task metadata and evidence live
under `shipwright/` in the directory returned by `git rev-parse --git-dir`.
Linked Git worktrees have separate state.

## Owner commands

The trust store lives in the owner's config directory, which the agent can
write. The terminal prompt and shell hook guard against accidental use
and casual bypass. The commit-range audit and owner review are the controls
for the resulting changes.

- `shipwright trust` shows the configured commands and asks for confirmation
  on `/dev/tty`. It records one SHA-256 over the exact config bytes and every
  file under `.agents/shipwright/`, keyed by the repository's physical Git
  common directory, under `${XDG_CONFIG_HOME:-$HOME/.config}/shipwright/trusted`.
  Every worktree of the repository shares the entry. A separate clone does not.
  Any edit to the config or a file under `.agents/shipwright/` invalidates
  trust, including a whitespace change. Trust refuses a symlink or other
  special file there. Formatters and gate commands require current trust.
- `shipwright trust --status` reports `trusted`, `untrusted` or
  `changed since trust`. `shipwright trust --revoke` removes the repository's
  trust entry.
- `shipwright approve <path>` asks for terminal confirmation of the exact
  blob Git will stage, including attribute-driven normalization, for a path
  matching `protected.owner_approval`. It stores
  the approval with the owner trust state. For a deletion, remove the file
  first and approve while the former blob is still in HEAD. A later content
  change or deletion of a different blob needs its own approval.

## Task commands

- `shipwright start <task-id> [--stack <name> ...]` records the current HEAD,
  config SHA-256 and selected gate list. Repeat `--stack` to select a subset.
  The default is every declared stack. Restarting the same active task keeps
  its base and starts fresh evidence.
- `shipwright start --rebase [<base>]` refreshes an active task's base after a
  rebase. With no argument, it uses the merge base of HEAD and the target
  branch tip. The config's `target_branch` names that branch, for example a
  long-lived integration branch. Without it, the tip comes from `origin/HEAD`,
  another unambiguous remote HEAD, or the local default branch. The new base
  must be an ancestor of
  both HEAD and that tip and differ from HEAD. A base change keeps design
  approval and clears tree-bound evidence.
- `shipwright run fast|crap|mutants [--stack <name>]` uses the recorded
  commands for the selected stacks, or one selected stack. Commands run in
  the repo root with stdin from `/dev/null`. An untrusted config or one
  changed since start prevents the run. `fast` runs commands in order and
  stops on the first failure for each stack. The CLI returns the first
  nonzero gate exit code and records the result and summary.
- `shipwright record <step> --status pass|fail|blocked --note "<reason>"`
  records manual evidence. To pass `design`, add `--artifact <path>` and name
  the approver in the note. Design approval follows the local artifact's content
  hash. `style`, `panel` and gate passes follow the clean Git tree hash.
- `shipwright status` lists the task, base, stacks and evidence, marking
  records that are stale or dirty, and reports config trust even before start.
- `shipwright check` requires current config trust, design approval, clean
  tree passes for `style`, `panel` and each required gate, and a passing
  audit of `BASE..HEAD`. It exits 0 when complete, 1 when incomplete or
  inactive, 3 when a step has a nonblank blocker, and 2 for a usage,
  repository or task-state error.
- `shipwright stop` clears the active marker. Task files stay in the Git
  directory.

Gate commands receive `SHIPWRIGHT_BASE`, `SHIPWRIGHT_ROOT`,
`SHIPWRIGHT_STACK` and `SHIPWRIGHT_CRAP_THRESHOLD`. The early commit hook
uses HEAD as the base when no task is active. Tree-bound evidence records
`HEAD^{tree}` and whether the Git index or working tree was dirty.
A gate run also counts as dirty if the HEAD tree changes during the run.
Ignored files are excluded from the dirty check.

The final audit examines task commits since the base, including changes
that later commits reverted. It excludes history brought in by a merge's
second and later parents. For merges, it checks the merge's own message
and changes relative to Git's automatic merge result. If Git cannot
reconstruct that result, the audit reports that it skipped merge content.
The audit reports commit-message attribution, forbidden added lines,
changes or deletions to existing append-only files, changes to paths in
`never_edit`, and owner-approval changes whose blobs lack approval.

## Project config

Set `version` to `1`. Every stack selected at start must explicitly declare
`fast_gates`, `crap` and `mutants`. Use `null` for an inapplicable gate.
Stack references provide example commands to adapt and put in the config.

| Key | Value |
| --- | --- |
| `stacks` | Object keyed by stack name. Use letters, digits, dots, underscores or hyphens, starting with a letter or digit. |
| `stacks.<name>.paths` | Patterns matching repo-relative paths. Default `["*"]`. An empty list matches no files. |
| `stacks.<name>.format` | Bash command run after a matching edit. Use an unquoted `{file}` for the hook to substitute a shell-quoted repo-relative path. |
| `stacks.<name>.fast_gates` | Nonempty list of Bash commands, or `null`. |
| `stacks.<name>.crap` | Bash command that enforces the threshold for every new or edited function, or `null`. |
| `stacks.<name>.crap_threshold` | Nonnegative number, default `15`. |
| `stacks.<name>.mutants` | Bash command that tests mutations on changed lines, or `null`. |
| `stacks.<name>.property_tests` | Property testing library for the agent to use. |
| `protected.append_only` | Patterns for files agents may create. Existing files, including paths present in HEAD, are protected. |
| `protected.never_edit` | Patterns for paths agents must leave alone, for example generated files. |
| `protected.owner_approval` | Patterns for files the owner edits and approves. |
| `forbidden_added_patterns` | List of objects with `paths`, a jq-compatible `regex` and a `reason`. Omitted `paths` matches all paths. |
| `review.security` | `always` (the workflow default) or `risk-based`. |
| `review.council` | Optional skill name for a multi-provider review council, or `null`. |

Patterns use case-sensitive Bash string matching. `*` can span directory
separators and matches dotfiles. A formatter or fast gate runs for each
matching stack. The skill uses `property_tests` and `review` to guide the
agent.

## Hooks

Both clients call `~/.config/dotfiles/shipwright-hook.sh` on JSON events.

| Event | Timeout | Behavior |
| --- | --- | --- |
| `SessionStart` | 10 seconds | Adds a three-line reminder with the workflow, stacks and task command. An untrusted config reminder tells the owner to run `shipwright trust`. |
| `PreToolUse` on file tools | 30 seconds | Checks protected paths in the file's own worktree, including symlink targets and patch move destinations. Blocks edits to task and owner state. The config is editable even when invalid. |
| `PostToolUse` on file tools | 30 seconds | Runs trusted formatters on matching files. Formatter failures allow the tool result through. |
| `PreToolUse` on `Bash` | 30 seconds | Checks visible commit messages, path-limited or staged Git changes, and colocated jj working-copy changes. It checks forbidden additions and runs trusted fast gates on touched stacks. It also blocks shell calls to `shipwright trust` and `shipwright approve`. An invalid config blocks only commit commands. |
| `Stop` | 60 seconds | Runs `shipwright check` for an active task. Exit 0 or 3 allows stopping. Other results block once with a reason. The hook allows stopping if `stop_hook_active` is true. |

The configured PreToolUse timeout is 30 seconds in Claude Code and
30 seconds in Codex. All matching `fast_gates` together must fit within
the smaller budget. The early commit check reads literal inline messages and message
files. For Git, it examines the index by default, tracked working-tree
changes for `--all` or `-a`, and the named paths for a path-limited commit
using `--`. It recognizes `jj commit`, `ci`, `describe`, `desc`, `new`,
`squash` and `split` with a message. The final range audit covers commits
made through wrappers and indirect shell expansion.

The installer merges Claude hooks into `~/.claude/settings.json` and Codex
hooks into `~/.codex/hooks.json`. Codex 0.173.0 supports all four events.
In Codex, run `/hooks` to review and trust the Shipwright hook definitions.
This trust is separate from the project config trust. The installer leaves
`config.toml` alone. agy gets the shared skill through `~/.agents/skills`.
