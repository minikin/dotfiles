# Review panel

Step 5 runs the panel on the final diff. The architect reviewer also runs on the design in step 0.

## Who reviews

- **Architect** ([reviewers/architect.md](../reviewers/architect.md)): boundaries, contracts,
  migrations, drift from the approved design, scope creep.
- **Security** ([reviewers/security.md](../reviewers/security.md)): every task when the config
  says `"security": "always"` (the default). With `"risk-based"`, only when the diff touches
  authentication, authorization, input parsing, secrets, infrastructure, dependencies or a trust
  boundary. Say in the report why it was skipped.
- **Generic** ([reviewers/generic.md](../reviewers/generic.md)): correctness and bugs, run by the
  model family that did not write the code.
- **Stack style**: the step 3 reviewers already ran. Add one to the panel only when fixes after
  step 3 changed the stack's code in a way the style loop did not see.
- **Synthesizer** ([reviewers/synthesizer.md](../reviewers/synthesizer.md)): merges the reports.

## How to run it

1. Commit the change. Every reviewer reviews the same commit range, from the base revision in
   `shipwright status` to `HEAD`.
2. Spawn each reviewer as a fresh agent with no conversation history, all in parallel. Give each
   one only its brief file, the diff range, the approved design path and the task card (the task id
   and the owner's request in a few lines). Never pass your own conclusions or another reviewer's
   findings. A reviewer that knows what you expect tends to confirm it.
3. Assign families across the boundary. Work written by Claude gets its generic review from Codex,
   and work written by Codex gets it from Claude. Prefer a delegated fresh agent of the other
   family, given the brief like any other reviewer. Without delegation, write the brief, the exact
   range `<base>..<head>`, the design path and the task card into one prompt file and run a
   prompt-only review:
   - Codex: `env -u OPENAI_API_KEY -u CODEX_API_KEY -u CODEX_HOME codex review - < <prompt file>`.
     `codex review` takes either `--base` or a prompt, not both, and `--base` alone would drop the
     brief.
   - Claude: `env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN claude -p < <prompt file>`.

   Architect and security may run in either family. Prefer the other family when it is available.
4. Pass every report, unedited, to the synthesizer as a fresh agent. Act on its merged list, not on
   the raw reports.

## Severity

- **P1**: a defect. Wrong behaviour, data loss, a security hole, a broken contract or migration.
- **P2**: a risk worth fixing now. Missing test for a reachable path, an unhandled error case, a
  design drift that will cost more later.
- **nit**: optional. Naming, wording, small style points the style loop missed.

Only P1 and P2 block. Fix each one or reject it with evidence (a test, a citation, a spec line).
Nits are optional. Never reject a finding by saying another reviewer did not raise it.

## Re-checks

Re-checks are narrow. After fixing, rerun only the reviewers whose findings you touched, and only
on the fix commits, with the earlier finding attached. Each re-check classifies every finding as
original (present before the fixes) or fix-induced (created by a fix). Rerun the CRAP gate and the
fast gates after every fix, through `shipwright run`.

## Stop rule

The same rule as the style loop. Stop when a round has no original P1 or P2, or after 3 rounds.
Fix-induced P1 and P2 findings from the last round still get fixed and one narrow re-check.
Everything left goes to the owner with the synthesizer's disagreement list.

## Three-provider council

For large or contract-changing work, recommend a council of Claude, Codex and Gemini reviewing
the same commit when the config names one in `review.council`. Large means a new service or
crate, a change to a public API, schema, wire format or migration, or a diff the owner calls
risky. Run the council skill instead of a single generic reviewer, and still pass its output
through the synthesizer. Agreement among models is not evidence. Each finding needs its own.

## Record

Record the panel only after the final narrow re-check on the committed, clean tree (SKILL.md step
6), since the record binds to that tree:
`shipwright record panel --status pass --note "<reviewers>, <rounds> rounds, P1 <n> fixed, P2 <n> fixed, <n> rejected, <n> for the owner"`.
Use `--status blocked` with the reason when an open P1 or P2 needs the owner.
