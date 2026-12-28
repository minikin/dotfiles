# Design with EGM

EGM is the [Elephant-Goldfish Model](https://github.com/google/elephant-goldfish-model). You are
the elephant: you know the context and write the design. A goldfish is a fresh agent without your
history. It finds what you assume but did not write down.

## The document

Save it where the repository keeps designs. Else use `docs/design/<topic>.md`. One page is enough
for most changes. It says:

- what changes for a user or a caller, and what stays out of scope
- modules, types and public contracts, with the real paths in the code
- each error case and what happens then
- the rejected alternative, when there was a real one
- the properties, in the form below

```markdown
## Properties

- Decoding an encoded value gives the same value, for any input. Test: `decode_undoes_encode`
- Replaying an event does not change the state. Test: `replay_is_idempotent`
```

Each bullet ends with the name of its test in backticks. `check.py --design <file>` fails when the
name is nowhere in the committed code. It proves only that the test exists. Mutation testing shows
whether the test notices a bug. A change without a property says so in one bullet:
`- None: <reason>`.

Good properties: a round trip, a comparison with a simple model, an order that must hold, an
operation that may run twice, a limit that is never crossed. Not a copy of the implementation.

## The review

1. With the `egm` plugin: `egm-lite` for a change inside one module, `egm-draft` and `egm-review`
   for a contract, a schema, a migration or several modules. If the harness does not let you start
   a skill of the plugin, read its `SKILL.md` and follow it.
2. Without the plugin, start two fresh agents at the same time. Give them the design file and read
   access to the repository, never your reasoning:
   - **Accuracy**: does each claim about the existing code hold? Quote the file and the line.
     Which existing code already does this? What can be cut?
   - **Readiness**: what would an implementer still have to guess? Which error case, limit or
     migration step is missing? Which property would catch the worst bug?
3. Check each finding against the code. Fix it, or write one sentence that says why not.
4. One more look, only at the findings from step 2. Then the review is over. New ideas from that
   second look go into the hand-off, not into a third round.

If no fresh agent can be started, say so in the hand-off. Do not review the design yourself and
call it a review.

After the merge, correct the design documents and READMEs that the change made wrong, with
`egm-drift-report` when the plugin is there.
