---
name: bombadil
description: Autonomous property-based UI testing for web apps and terminal UIs with Antithesis Bombadil. Use when writing LTL UI specifications, custom action generators, shrinking failing UI traces, or integrating Bombadil into local dev or CI.
---

# Bombadil (autonomous property-based UI testing)

Bombadil explores web apps (CDP or WebDriver BiDi) and terminal UIs autonomously while checking
Linear Temporal Logic (LTL) properties written in TypeScript or JavaScript. Use it alongside
unit and property tests to catch state-machine, race, and UI invariant bugs that scripted
Playwright tests miss.

## Setup

```bash
npm install --save-dev @antithesishq/bombadil
# Or install the native binary (macOS arm64 / Linux x86_64) into ~/.local/bin/bombadil
```

## CLI workflows

| Task | Browser (web UI) | Terminal (TUI / CLI) |
| --- | --- | --- |
| Run test | `bombadil browser test --time-limit=1m <url> [spec.ts]` | `bombadil terminal test --time-limit=1m --specification=spec.ts <cmd>` |
| Fuzz campaign | `bombadil browser fuzz --output-path=run.bin <url> [spec.ts]` | `bombadil terminal fuzz --output-path=run.bin --specification=spec.ts <cmd>` |
| Shrink failing trace | `bombadil browser shrink --output-path=shrunk.bin <trace> <url> [spec.ts]` | `bombadil terminal shrink --output-path=shrunk.bin --specification=spec.ts <trace> <cmd>` |
| Inspect trace | `bombadil browser inspect <trace>` or `bombadil trace <trace> --screenshots dir` | `bombadil trace <trace> --screen --color` (add `--json` for `jq`) |

Exit codes: `0` completed cleanly, `1` CLI or runtime error, `2` property violation found.
Pass the exact same options to `shrink` as to `test` or `fuzz`. Trace inputs and `--output-path`
are always files, never directories (use `--output-path-overwrite` to replace an existing file).

## Writing TypeScript specifications

A specification is an ES module that exports properties (`Formula`) and optional action generators.
Re-export the defaults when you want Bombadil's built-in exploration and invariants:

```typescript
export * from "@antithesishq/bombadil/browser/defaults";
// Terminal specs: export * from "@antithesishq/bombadil/terminal/defaults";
import { extract, always, now, eventually } from "@antithesishq/bombadil";
import { actions } from "@antithesishq/bombadil/browser";

const spinnerVisible = extract((state) => Boolean(state.document.querySelector(".spinner")));
const errorBanner = extract((state) => state.document.querySelector(".error")?.textContent ?? "");

export const noUnhandledError = always(now(() => !errorBanner.current.includes("TypeError")));

export const spinnerAlwaysResolves = always(
  now(() => spinnerVisible.current).implies(eventually(() => !spinnerVisible.current)),
);
```

- **Extractors (`extract`)**: read pure observations from `state.document` (browser) or
  `state.grid` (terminal, imported from `@antithesishq/bombadil/terminal`). Keep extractors fast
  and side-effect free.
- **Temporal operators**: `always`, `eventually`, `now`, `next`, `not`, `time`, `.and(...)`,
  `.implies(...)`. Express invariants (no uncaught errors, loading states terminate, totals match
  items, navigation stays valid) rather than scripted step sequences.
- **Custom action generators (`actions`, `weighted`, `branch`, `leaf`)**: add domain-specific
  interactions (canvas clicks, auth flows, valid form inputs) when default DOM/key exploration
  cannot reach deep states.
- **Extras**: import built-in browser checks such as `noResourceLeak` from
  `@antithesishq/bombadil/browser/extras/resources`.

## CI integration

Use `antithesishq/bombadil-action@v2` with `driver: browser` (or `terminal`), `specification`,
`time-limit`, `exit-on-violation: true`, and `output-path` to upload failing trace artifacts.
Keep local runs short (`--time-limit=30s` to `2m`) and run longer fuzzing campaigns in CI.
