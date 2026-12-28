# Add Shipwright to a project

Shipwright is a skill for Claude Code, Codex and agy: a short design that
fresh reviewers have read, then one command that runs the project's gates on
the committed work. The installer links it, there is nothing to trust or to
start.

1. Add `.agents/shipwright.json`. Start with the gates the project already
   has:

   ```json
   {
     "version": 2,
     "target": "origin/main",
     "gates": [
       { "name": "lint", "paths": ["src/**", "test/**"], "run": "npm run lint" },
       { "name": "test", "paths": ["src/**", "test/**"], "run": "npm test" }
     ],
     "append_only": ["**/migrations/**"],
     "guarded": [".github/workflows/**"]
   }
   ```

2. Add a CRAP gate and a mutation gate. Recipes for Rust and TypeScript are in
   `agents/skills/shipwright/references/gates.md`.
3. Commit the file and run the check:

   ```bash
   python3 ~/.agents/skills/shipwright/scripts/check.py
   ```

   The first run ends with exit 3, because the rules themselves are new. After
   the file is on the target branch, later branches are judged by it.
4. Run the same command in CI for every rule that must hold.

To move a config from version 1, write a new one. Commands from `fast_gates`,
`crap` and `mutants` become `gates`, `owner_approval` becomes `guarded`, and
`forbidden_added_patterns` becomes `forbidden`. In version 1 a `*` also
matched `/`, so `src/*` is now `src/**`. Formatters and `review` have no
successor.

See the [Shipwright reference](../reference/shipwright.md).
