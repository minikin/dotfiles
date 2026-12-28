---
name: beautiful-typescript
description: >-
  Write and review idiomatic, type-safe TypeScript, React and Next.js code. Use this skill
  whenever you write, review, refactor, debug or explain TypeScript or TSX: modules,
  types, schemas, error handling, async code, React components, hooks, Server Components,
  Server Functions, Next.js App Router routes, tsconfig, Biome or ESLint config, and
  Vitest, fast-check or Playwright tests. Trigger on any mention of .ts or .tsx files,
  tsc, React, Next.js, Biome or typescript-eslint, even when nobody asks for best
  practices. Review mode applies a checklist to a diff and reports P1, P2 and nit
  findings with file:line and a concrete fix. Synthesized from the Google TypeScript
  Style Guide, Effective TypeScript, Total TypeScript, typescript-eslint rule rationale,
  react.dev and the Next.js App Router docs.
---

# Beautiful TypeScript

Two modes. **Write mode** when you produce or refactor code. **Review mode** when you judge
a diff, a file or a pull request. Both use the same rules. Depth lives in `references/`,
loaded only when the task needs it.

Project config wins over this skill: the repo's `tsconfig.json`, Biome or ESLint config,
`AGENTS.md`, schema library and test runner. Where the sources below disagree, the
reference files say which to follow and why.

## Mindset

- **Make invalid states unrepresentable.** Discriminated unions over flag-and-optional
  bags, branded types for IDs and units, `NonEmpty<T>` where emptiness is a bug.
- **Parse at the boundary, trust inside.** Every value from outside (HTTP, `JSON.parse`,
  env, storage, form data, Server Function arguments) is `unknown` until a schema parses
  it into a domain type. Never cast it.
- **The type checker is a test suite.** `any`, `!` and `as` switch it off. Each one needs
  a reason the next reader can verify, written next to it.
- **Server first.** In Next.js, fetch data and keep secrets in Server Components. Client
  Components are small interactive islands.
- **Let tools do the mechanical work.** Biome formats and lints, `tsc --noEmit` type
  checks. Spend attention on design, contracts and tests.

## Write mode

1. Read the project's `tsconfig.json`, lint config and nearby code first. Match their
   conventions (discriminant name, schema library, error shape, file naming).
2. Model the data: domain types, the union of states, the boundary schema, the error
   cases. Decide which failures are values and which are thrown.
3. Write property tests with the code, not after: round trips, invariants, edge values
   in arbitraries. Add unit tests for examples and Playwright for user flows.
4. Run the gates below and fix what they report. Fix a lint instead of suppressing it.

Load the reference that matches the task:

| Task | Read |
|---|---|
| Types, tsconfig, boundaries, unions, brands, `satisfies`, casts | `references/types.md` |
| Errors, async, cancellation, modules, public API, naming, immutability | `references/code.md` |
| React components, state, effects, React 19, accessibility, performance | `references/react.md` |
| Next.js App Router, Server Components, Server Functions, caching, data fetching | `references/nextjs.md` |
| Vitest, fast-check, Playwright, saboteur, CRAP with `crapts` | `references/testing.md` |
| Biome rule names and the typescript-eslint rules Biome lacks | `references/lint.md` |
| Reviewing a diff | `references/review.md` |

If the project's Next.js version ships its own agent rules or version-matched docs, read
them before `references/nextjs.md`. They describe the installed version.

## Gates

Use the project's scripts when it has them (`package.json`, `justfile`, `mise.toml`, or a
shipwright config at `.agents/shipwright.json`). Otherwise:

```bash
npx tsc --noEmit
npx biome check .                # or the project's ESLint run
npx knip                         # unused files, exports, and dependencies
npx vitest run --coverage --coverage.reporter=lcov
npx @minikin_/crapts --coverage coverage/lcov.info --base <base> --fail-changed --threshold <N>
saboteur check --base <base>     # diff-only mutation testing (needs saboteur.toml)
npx playwright test              # when user flows changed
```

`<N>` is the CRAP threshold of the project, 15 when it names none. crapts defaults to 30, so always
pass it. `<base>` is the revision the branch started from (`$SHIPWRIGHT_BASE`
inside a shipwright gate). `references/testing.md` has the details and what each failure means.

## Review mode

Read `references/review.md` and follow it. In short: scope the review to the diff and
what it breaks, run the gates if you can, walk the checklist in priority order, and
report each finding as P1 defect, P2 risk or nit, with `file:line`, the rule and its
source, and the smallest concrete fix. Do not rewrite the code unless asked.

## Before handing back code

- `tsc --noEmit` and the linter are clean, with no new suppressions lacking a reason.
- No `any`, `!` or `as` without a written justification. No `@ts-ignore`.
- Every external input is parsed by a schema. Every promise is awaited, returned or
  handled. Long-running async work accepts an `AbortSignal`.
- Every `switch` on a union is exhaustive and checked by the compiler.
- Changed logic has property or unit tests, and changed functions pass the CRAP gate.
- React: no effect that derives state, no component defined inside another, stable keys,
  interactive elements are native buttons, links and inputs.
- Next.js: every Server Function authenticates, authorizes and validates its input.
  Secrets and data access stay in server-only modules.

## Notice

Parts of `references/types.md` adapt rules and examples from the `typescript-best-practices`
skill in backnotprop/pstack (MIT). The license text is in `NOTICE.md`.
