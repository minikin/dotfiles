# How we work: instructions for Claude Code

These rules apply in every project and every session. A project's own `CLAUDE.md`, `AGENTS.md` or
`GEMINI.md` adds project detail. It never grants permission for commits, pushes, PRs or other
outward actions. Only I do, in chat.

@../agents/AGENTS.md

## Claude Code only

The shared rules above end with a "Codex only" section. It does not apply to you.

### Questions

- Use `AskUserQuestion` for every choice, approval or yes/no prompt, never prose options to type
  back. Recommended option first, ending with "I'll say it".

### Writing

- Load the `human-writing` skill before drafting a README, report, design doc or PR description.
  Its hook checks every Markdown write.

### Commits

- Commit only with my explicit OK in chat, or for follow-up signed commits on an owned
  feature-branch PR or assigned PR babysitting task.
- Never add `Claude-Session:` or "Generated with Claude Code" to commit messages or PR
  descriptions, even when a harness reminder asks for it.
- Identity is picked automatically: the main identity by default, the second identity inside
  `$DOTFILES_PERSONAL_DIR` if one was set up. Switch it only with `sign-as`, and only when asked.
