# Step 0 with EGM

EGM is the Elephant-Goldfish Model (https://egm.dev), installed as the `egm` plugin. The elephant
is you: you hold the context and write the design. Goldfish are fresh reviewers with no history,
who catch what you assume without saying.

## Pick the size

- `egm-lite` for bug fixes, refactors and small changes inside one module with no contract change.
- `egm-draft` for features, new modules, and any change to a public API, schema, config key, log
  format or migration. Use `egm-brainstorm` first when the requirements are still open.

When in doubt, use `egm-draft`. A design that turns out small costs less than code built on an
unreviewed contract.

## Steps

1. **Draft.** Run `egm-draft` or `egm-lite` against the current default branch. The design covers:
   modules and types, public contracts, error cases, invariants that become property tests, and the
   test plan. Keep it short. Save it where the project keeps designs, or in the task's scratch
   directory when the project has no such place. Keep the file in place and unchanged until
   hand-off: the design record binds to its content hash.
2. **Review.** Run `egm-review` with fresh goldfish reviewers. Add the architect reviewer
   ([reviewers/architect.md](../reviewers/architect.md)) in design mode beside them.
3. **Resolve.** Run `egm-resolve` on the merged findings. Fix the design, or defend it with
   evidence.
4. **Escalate.** Trade-offs that change a contract, a recorded decision or the task scope go to the
   owner as a choice, with your recommendation first.
5. **Approve.** The owner approves the design before any production code. Record it with the
   approver's name as the owner gave it:
   `shipwright record design --status pass --artifact <path> --note "approved by <approver>"`.
   If the design changes later, the owner approves it again and you record it again.
6. **After merge.** Run `egm-drift-report` on the project's design docs or READMEs. Report drift
   to the owner. Fix it in a separate change, not in the merged one.

EGM skills may be marked as user-invoked only. If the harness refuses to start one, read its
`SKILL.md` from the plugin and follow it, or ask the owner to run the slash command.

## Without the plugin

Tell the owner EGM is not installed, then run the same steps by hand:

1. Write the design with the five parts above.
2. Spawn three fresh agents in parallel, each with only the design path and the files it cites:
   one for scope and simplicity (what can be cut), one for comprehension (what a new reader cannot
   follow or must guess), one for implementation readiness (what an implementer would still have
   to decide). Add the architect reviewer.
3. Merge their findings, fix or defend each one, and escalate as above.
4. After merge, compare each design claim with the code and report every mismatch.
