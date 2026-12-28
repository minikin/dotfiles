---
name: eng-writing
description: Concise engineer-to-engineer writing rules using BLUF and ASD-STE100 for GitHub issues, pull requests, review replies, and technical docs. Use when drafting any outward-facing engineering text.
---

# Engineering writing (ASD-STE100 + BLUF)

Project rules (`AGENTS.md`, PR templates) take precedence where they are more specific.

## BLUF

- Lead with the result, change, or problem in the first sentence.
- Follow with only the context, evidence, or trade-off the reader needs.
- Cut every sentence that does not change what the reader knows or does.

## ASD-STE100

- Use active voice and simple present tense.
- Keep sentences short: 20 words or fewer for steps, 25 words or fewer for descriptions.
- Write steps in the imperative, one action per sentence ("Run the migration.").
- Use one term per concept and plain verbs ("start", not "fire up").
- Avoid em dashes, curly quotes, ellipsis characters, and semicolons.

## Formats

- **Issue (~150 words max):** Problem with concrete evidence, expected behavior, and acceptance criteria.
- **PR (~100 words max):** What changes and why in 2 to 4 sentences. No verification walls, command dumps, or local `/Users/` or `/home/` paths.
- **Review reply:** State the fix or evidence-based reason in 1 to 3 sentences. Link to code instead of pasting blocks.

## Checks

- If the local `human-writing` checker is installed, run it offline on Markdown drafts before handoff.
- Pass `--assignee @me` on `gh issue create` and `gh pr create`. Never post without explicit approval.
