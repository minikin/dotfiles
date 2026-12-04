# Add Shipwright to a project

Install the dotfiles links on the machine that runs the agent. In Codex,
run `/hooks` and review and trust the Shipwright hooks.

Add `.agents/shipwright.json` at the project root. Declare all three gate
keys for each stack, using `null` when a gate does not apply. Review the
configured commands and the scripts they invoke. From your terminal, run
`shipwright trust` and confirm the config after reviewing the preview.
Trust applies to the repository, so every worktree that shares its Git
directory shares it, and to the config bytes plus every file under
`.agents/shipwright/`. Keep local gate scripts there. The agent can
write this store in the owner's config directory. The terminal prompt and
shell hook guard against accidents and casual bypass. Use the final
commit-range audit and owner review to verify the changes.

For a TypeScript project with scripts for lint, CRAP and changed-line
mutation tests, start with this config. Replace each command with the
project's actual gate before enabling it.

```json
{
  "version": 1,
  "stacks": {
    "typescript": {
      "paths": ["src/*", "test/*", "package.json"],
      "format": "npm exec --offline -- prettier --write -- {file}",
      "fast_gates": ["npm run lint"],
      "crap": "npm run crap:changed",
      "crap_threshold": 15,
      "mutants": "npm run mutants:changed",
      "property_tests": "fast-check"
    }
  },
  "protected": {
    "append_only": ["migrations/*"],
    "never_edit": ["src/generated/*"],
    "owner_approval": [".agents/crap-allowlist.json"]
  },
  "review": {
    "security": "always",
    "council": null
  }
}
```

The example formatter assumes Prettier is already installed in the project.
The commit hook has a 30-second timeout in both Claude Code and Codex.
The fast gates together must fit within the smaller hook budget.
Have the CRAP script use `SHIPWRIGHT_BASE` to select new and edited functions
and enforce `SHIPWRIGHT_CRAP_THRESHOLD` on all of them. Have the mutation
script use the same base to select changed lines.

1. Open a new agent session. The reminder should list `typescript`.
   Run `shipwright start <task-id>`.
2. Approve the design. Record the approval with
   `shipwright record design --status pass --artifact <design-path> --note "approved by <owner>"`.
   An unchanged design artifact keeps its approval through implementation.
3. Implement and review the change with the Shipwright skill. On an
   infrastructure task, record the plan review in the style note and run
   the policy checks as configured gates.
4. Commit the final change with the project's signing setup. Run
   `shipwright run fast`, `shipwright run crap` and `shipwright run mutants`
   on the clean tree. Run the final narrow style and panel re-check on
   that tree, then record passing `style` and `panel` notes.
5. Run `shipwright check`. Report `DONE` when it exits 0. If owner input
   prevents completion, record the blocked step with
   `shipwright record <step> --status blocked --note "<reason>"`. The check
   exits 3 and the Stop hook allows a `BLOCKED` report. When work resumes,
   replace the blocker with a passing record for that step.

When the config changes during a task, the owner reviews and trusts the
new config, and the agent starts the same task again. After rebasing onto
the default branch, run `shipwright start --rebase` before refreshing the
gate and review evidence. When an approval-only
file changes, the owner edits it and runs `shipwright approve <path>` to
approve the exact blob.

See the [Shipwright reference](../reference/shipwright.md) for the schema,
command exit codes and hook coverage.
