# terraform-skill provenance

- [Upstream repository](https://github.com/antonbabenko/terraform-skill)
- Default branch `master` at `f5a195992d84c8fb075b0176d666967cd07d2081`
- Fetched 2026-12-03
- License `Apache-2.0`
- Upstream skill directory `skills/terraform-skill/`

## Files kept

- The root `LICENSE` is a byte-for-byte copy. Upstream has no `NOTICE`.
- `SKILL.md`
- `references/ci-cd-workflows.md`
- `references/code-intelligence-lsp.md`
- `references/code-patterns.md`
- `references/module-patterns.md`
- `references/quick-reference.md`
- `references/security-compliance.md`
- `references/state-management.md`
- `references/testing-frameworks.md`

## Files dropped

- The `mcp.json` configuration is omitted. The project owns tool configuration.
- Upstream CI, repository metadata, documentation, marketing assets, and evaluation fixtures are omitted. The CI reference is part of the skill.

## Local changes

- `SKILL.md` adds a pointer to the local policy immediately after the upstream frontmatter. Existing license notices are preserved.
- `LOCAL-POLICY.md` records this repository's approval and toolchain rules.
- `references/security-compliance.md` uses the project toolchain in place of standalone Trivy install commands.
- `references/ci-cd-workflows.md` leaves Terraform provisioning to the pinned toolchain in both Azure Pipelines jobs.
