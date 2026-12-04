# Review mode

Review TypeScript, React and Next.js changes against the rules in this skill and report
what to change. The output is a review, not a rewrite. Rewrite code only when asked.

## 1. Scope

- Review the diff and anything it breaks: callers of a changed signature, consumers of a
  changed type or schema, tests that no longer cover the behavior. Do not review
  untouched code, except to show that the change breaks it.
- Read the approved design or task description when one exists. Flag drift from it.
- Note the context at the top of the report: library or application code, React and
  Next.js versions from `package.json`, the strictness flags in `tsconfig.json`, the
  lint tool. Do not recommend APIs the installed versions lack.

## 2. Run the tools first, if you can

```bash
npx tsc --noEmit
npx biome check <changed files>      # or the project's lint script
npx vitest run --coverage --coverage.reporter=lcov
npx @minikin_/crapts --coverage coverage/lcov.info --base <base> --fail-changed --threshold <N>
```

Fold the results into findings. Group repeated diagnostics into one finding. If the tools
are not available, say so and review by reading.

## 3. Checklist, in priority order

The first three groups are where defects live.

**Correctness**

- Logic errors, off-by-one, wrong operator, inverted condition, wrong unit.
- Unchecked index access or `!` on a value that can be missing.
- `switch` over a union without an exhaustiveness check, or a default arm that hides a
  new variant.
- Mutation of shared data, props or state. Stale closures over old state.
- `redirect()` or `notFound()` inside a `try` that swallows them.

**Trust boundaries and security**

- External input used without a schema parse: `res.json()`, `JSON.parse`, env, form data,
  search params, Server Function and Route Handler arguments.
- `as` on external data, or a type guard that does not check what it claims.
- A Server Function or Route Handler without authentication, authorization or input
  validation, or authorization that lives only in middleware.
- Secrets or server-only modules reachable from client code, a secret behind
  `NEXT_PUBLIC_`, a database row returned whole to the client.
- `dangerouslySetInnerHTML` with unsanitized data, string-built SQL, shell or URLs.
- Per-user data cached under a shared key.

**Async and errors**

- Floating promises, async callbacks where `void` is expected, `return` without `await`
  inside `try`.
- Missing cancellation: a fetch in an effect without abort on cleanup, a long-running
  API without an `AbortSignal` parameter.
- Swallowed errors, `catch` that turns an outage into "not found", thrown strings,
  causes dropped instead of chained.
- Expected domain failures thrown where the caller should get a typed result, or
  exceptions used for control flow.

**Types and API design**

- `any`, `!`, `as`, `@ts-ignore` or a lint suppression without a verifiable reason.
- Flag-and-optional bags where a discriminated union fits, unbranded IDs that can be
  swapped, `enum` where a literal union fits.
- `as Config` where `satisfies Config` checks the value.
- Exported functions without parameter and return types, positional booleans, mutable
  exports, new barrel files, default exports outside framework files, import cycles.
- Strictness flags turned off in `tsconfig.json` without a reason.

**React and Next.js**

- An effect that derives state, mirrors props, handles an event, or fetches data a
  Server Component could fetch. Missing effect cleanup. Dependencies silenced.
- Components defined inside components, index keys on dynamic lists, `{count && ...}`.
- `"use client"` on a page or layout when a leaf would do. Request waterfalls where
  `Promise.all` or Suspense fits.
- New `forwardRef`, `Context.Provider`, hand-rolled pending state where an Action fits.
- Manual `useMemo` or `useCallback` with the React Compiler on, or without a measurement.
- Accessibility: clickable `div`s, missing labels or `alt`, missing button `type`, focus
  not managed for dialogs, async results not announced.

**Tests**

- Changed behavior without a test. Changed pure logic without a property test where a
  round trip or invariant exists.
- Property tests without domain edge values, or a fixed counterexample not committed as
  an example.
- Tests that mock the code under test, assert on implementation calls, or sleep.
- Changed functions above the CRAP threshold. Surviving mutants on changed lines.
- Playwright tests that locate by CSS class or wait with `waitForTimeout`.

**Clarity**

- Names that do not say what a thing is, units missing from names, `Manager` and `Util`.
- Comments that restate the code. Missing comments where a choice is not obvious.

When a finding needs a rule's full reasoning, read the matching reference
(`types.md`, `code.md`, `react.md`, `nextjs.md`, `testing.md`, `lint.md`).

## 4. Severity

- **P1 defect**: wrong behavior, a crash or unhandled rejection on a reachable path, a
  security hole, data loss or exposure, a broken contract, a failing gate.
- **P2 risk worth fixing now**: correct today but likely to break or mislead. An unsound
  cast on internal data, missing cancellation, a missing test for changed behavior, a
  surviving mutant, an accessibility barrier, an API shape that is costly to change once
  published.
- **nit**: style, naming, polish. Optional.

Only P1 and P2 block. When unsure between two levels, pick the lower one and say why.

## 5. Report

```markdown
# TypeScript review: <what was reviewed>

<One paragraph: what the change does, the context assumed, the verdict, the single most
important fix. Say which tools ran and their results.>

## Findings

### [P1] <short title> (`src/billing/transfer.ts:42`)
**Rule:** <rule and source, e.g. "Parse external data, do not cast (Effective
TypeScript, Biome nursery/noUnsafeTypeAssertion)">
**Problem:** <what is wrong and the concrete consequence, one or two sentences>
**Fix:**
    <the smallest code change that fixes it>

### [P2] ...

### [nit] ...

## What is already good
- <two to four specific things the change does well>
```

Rules for each finding:

- Cite `file:line` for every finding, or `whole change` when there is no single
  location (missing tests).
- Cite the rule and its source: a Biome rule as `group/rule`, a typescript-eslint rule
  name, a style guide or book, or a react.dev or Next.js docs page.
- Show the fix as code, kept to the lines that change.
- Group repeats into one finding that lists the lines.
- Respect intent. Something documented as deliberate gets at most a nit with the
  trade-off.
- Keep it proportionate. Do not pad the list, and do not hide a defect among nits.
- On a re-check after fixes, tag each finding `original` (present in the code before the
  fixes) or `fix-induced` (introduced by a fix), and review only the fixed lines and what
  they touch.
