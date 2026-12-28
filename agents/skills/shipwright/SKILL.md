---
name: shipwright
description: Reviewed design plus mechanical gates for feature work, bug fixes and refactors. Use in any repository that has `.agents/shipwright.json`, or when the user asks for shipwright, an EGM design, or gates such as CRAP, mutation testing, property tests, append-only or protected paths.
---

# shipwright

Two parts: a short design that fresh reviewers have read, and one command that runs the
repository's own gates on your commits. There is no task to start, no approval to record and no
hook. The exit code of `check.py` is the only evidence.

`check.py` is `scripts/check.py` in this skill's folder. It needs Python 3.9 and git. The path
`~/.agents/skills/shipwright/scripts/check.py` works in every harness.

## 1. Design

Skip this step for a typo, a small doc change or a fix inside one function.

Else follow [references/design.md](references/design.md): write the design, let fresh reviewers
read it once, fix what they found. Then write code. Do not wait for approval, except when the
design changes a public contract, a recorded decision, the scope of the task, or something that
cannot be undone. For those, ask the owner one question with your recommendation.

## 2. Code

- Write each property test of the design together with the code. Use the `property-based-testing`
  skill.
- While you work, run one gate at a time: `check.py --only <gate>`.
- Commit. The check looks at commits only. In a jj repository, `jj commit` does it.

## 3. Check

```bash
python3 ~/.agents/skills/shipwright/scripts/check.py --design <design file>
```

Leave out `--design` when step 1 was skipped.

| Exit | Meaning | What you do |
| --- | --- | --- |
| 0 | Every rule and gate passed on this commit | Hand off |
| 1 | A rule is broken or a gate failed | Fix the cause, commit, run again |
| 2 | No answer: nothing to check, uncommitted files, a timeout, broken rules | Fix the setup. It is not a pass |
| 3 | Passed, but a guarded file changed | Hand off and name each guarded file |

A new commit makes an older result worthless. Run the check last.

Stop after three failed runs with the same cause and report it. Do not make a gate pass by
changing its command, its threshold, an allow list or an exclusion, by skipping or loosening a
test, or by deleting the mutation plan. If such a change is right, make it a commit of its own and
say why. The check then ends with exit 3 and the owner decides.

No `.agents/shipwright.json` in the repository: read [references/gates.md](references/gates.md),
propose one, and commit it only when the owner agrees.

## 4. Hand off

Lead with the outcome. Give the last line of the check, the guarded and uncovered files it named,
the design file, and what is open. Never call an exit code other than 0 a pass.

The check does not replace the independent review that your general rules ask for, and it does not
replace CI. An agent on the same machine can get around anything that runs there, so a rule that
must hold also runs in CI, with the same command.
