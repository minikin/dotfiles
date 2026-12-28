# Shipwright

The skill is `agents/skills/shipwright/`. `scripts/check.py` in it needs
Python 3.9 and git, and keeps no state in the repository.

## Command

| Call | Effect |
| --- | --- |
| `check.py` | Path rules, then the gates in order, on the commits between the target branch and `HEAD`. Needs a clean tree. |
| `check.py --design <file>` | Also checks that every test named under `## Properties` exists in the committed code. |
| `check.py --only <gate>` | One gate while you work, also with uncommitted files. Never the check. |
| `check.py --base <rev>` | Another start than the target branch, for example in CI. |
| `check.py --json <file>` | Also writes the result as JSON. |

| Exit | Last line | Meaning |
| --- | --- | --- |
| 0 | `passed: <commit>` | Every rule and gate passed. |
| 1 | `failed: <commit>` | A rule is broken or a gate failed. |
| 2 | `noAnswer` | No commits, uncommitted files, a timeout, a killed gate or a broken config. |
| 3 | `needsOwner: <commit>` | Passed, but a guarded file changed. |

The config keys, the globs and the recipes are in
`agents/skills/shipwright/references/gates.md`.

## Limits

- It compares the start and the end of the branch. A file that was changed and
  changed back in between is not reported.
- Gates run with the rights of the user, without a container.
- An agent on the same machine can skip the check or choose another `--base`.
  CI cannot be skipped, so run it there too.
- Logs and the mutation plan are in `shipwright-<uid>` in the temporary folder
  of the system, one folder for each worktree.
