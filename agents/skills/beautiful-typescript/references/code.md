# Errors, async, modules, naming and immutability

Read this when you design error handling, write async code, shape a module's public API,
name things, or decide what may mutate.

Sources: Google TypeScript Style Guide (https://google.github.io/styleguide/tsguide.html),
Effective TypeScript 2nd edition, Total TypeScript, typescript-eslint rule docs
(https://typescript-eslint.io/rules), MDN on `AbortController`, `AbortSignal` and
`Error.cause` (https://developer.mozilla.org).

## Errors: values or exceptions

Decide per failure, not per codebase.

- **Throw** for bugs and for failures the caller cannot handle locally: a broken
  invariant, a misconfigured environment, an outage. Let them reach a boundary (a
  request handler, an error boundary, `main`) that logs and reports.
- **Return a value** for expected domain outcomes the caller must handle: validation
  failed, not found, conflict, insufficient funds. Put them in the return type so the
  compiler forces the caller to look.

```ts
type Result<T, E> = { ok: true; value: T } | { ok: false; error: E };

type TransferError =
  | { kind: "insufficient-funds"; available: Cents }
  | { kind: "account-frozen"; accountId: AccountId };

function transfer(from: Account, amount: Cents): Result<Receipt, TransferError> {
  if (from.frozen) return { ok: false, error: { kind: "account-frozen", accountId: from.id } };
  if (from.balance < amount) {
    return { ok: false, error: { kind: "insufficient-funds", available: from.balance } };
  }
  return { ok: true, value: post(from, amount) };
}
```

- Use the project's result type or library (neverthrow, Effect) when it has one. Do not
  introduce a library for one module. A plain union like the one above is enough.
- Throw only `Error` instances, never strings or plain objects (Google, Biome
  `style/useThrowOnlyError`, typescript-eslint `only-throw-error`). Reject promises with
  errors too (Biome `nursery/usePromiseRejectErrors`).
- Chain causes: `throw new Error("load config failed", { cause: err })`. Do not flatten a
  cause into a string and lose its stack.
- Catch variables are `unknown` under `strict`. Narrow before use
  (`err instanceof Error ? err.message : String(err)`).
- Never swallow: no empty `catch`, no `catch { return null }` that hides an outage as
  "not found". Biome `complexity/noUselessCatch` flags a catch that only rethrows.
- Error messages name the operation and the value that failed. Biome
  `suspicious/useErrorMessage` flags `new Error()` with no message.
- Custom error classes set `name` and carry typed fields, not data parsed back out of
  the message.

## Async correctness

Every promise is awaited, returned, or handed to something that handles its rejection.

```ts
// Floating: a rejection becomes an unhandled rejection, which ends a Node process.
saveDraft(draft);

// Handled.
await saveDraft(draft);
void saveDraft(draft).catch(reportError); // fire and forget, on purpose
```

- Biome `nursery/noFloatingPromises` and `nursery/noMisusedPromises` catch these with
  Biome's own type inference, which does not see every type. Where the project runs
  typed linting, typescript-eslint `no-floating-promises` and `no-misused-promises` are
  the complete check. `no-misused-promises` also catches an async function passed where
  a `void` callback is expected (`array.forEach(async ...)`, an event listener).
- `return await` inside `try` so the `catch` and `finally` see the rejection
  (typescript-eslint `return-await` with `in-try-catch`, which Biome lacks).
- Independent work runs concurrently: `Promise.all` when all must succeed,
  `Promise.allSettled` when partial success is fine. Sequential `await` in a loop over
  independent items is a slowdown (Biome `performance/noAwaitInLoops`).
- Never `async` in a `Promise` executor (Biome `suspicious/noAsyncPromiseExecutor`).
- Do not mark a function `async` that never awaits (Biome `suspicious/useAwait`).

### Cancellation with `AbortSignal`

Any async API that does I/O or can run long takes an optional `signal` and passes it
down.

```ts
export async function search(
  query: string,
  { signal }: { signal?: AbortSignal } = {},
): Promise<Hit[]> {
  const res = await fetch(`/api/search?q=${encodeURIComponent(query)}`, { signal });
  signal?.throwIfAborted();
  return Hits.parse(await res.json());
}

const signal = AbortSignal.any([userCancel.signal, AbortSignal.timeout(5_000)]);
await search("crap score", { signal });
```

- Pass the signal to `fetch`, to child calls, and to event listeners
  (`addEventListener(type, fn, { signal })` removes them on abort).
- Check `signal.throwIfAborted()` between expensive steps of a loop.
- Treat an `AbortError` as cancellation, not failure: do not log it as an error or show
  an error state.
- In React effects, abort in the cleanup function. See `react.md`.

## Module boundaries and public API

- **Named exports** (Google). Default exports only where a framework requires them
  (Next.js `page.tsx`, `layout.tsx`, config files). Biome `style/noDefaultExport` with an
  override for those paths.
- **No barrel files inside an app.** `index.ts` files that re-export everything slow
  bundlers, test runners and type checking, and hide cycles (Biome
  `performance/noBarrelFile`, `performance/noReExportAll`). A package's single public
  entry point, declared in `package.json` `exports`, is the exception.
- **No import cycles** (Biome `suspicious/noImportCycles`).
- **Type-only imports** say so: `import type { User } from "./user"` (Biome
  `style/useImportType`, `style/useExportType`). Required by `verbatimModuleSyntax`.
- **Small surface.** Export what callers need and nothing for tests only. Hide internals
  behind the package `exports` map rather than by convention.
- **Annotate the contract.** Exported functions declare parameter and return types, so
  an implementation change cannot silently change the API.
- **Options objects over positional booleans.** `render(tree, { hydrate: true })`, not
  `render(tree, true)`. Two or more parameters of the same type also go in an object.
  Hot paths (parsers, per-frame code) may stay positional.
- **No mutable exports.** `export let` lets any importer observe changing state (Biome
  `nursery/noMutableExports`). Export a function or a store.
- **No static-only classes for namespacing.** Export functions from a module (Google).

## Naming

Google TypeScript Style Guide:

| Kind | Style |
|---|---|
| Classes, interfaces, types, enums, type parameters, React components | `UpperCamelCase` |
| Variables, parameters, functions, methods, properties | `lowerCamelCase` |
| Module-level constants that never change, enum members | `CONSTANT_CASE` |

- Acronyms are words: `loadHttpUrl`, `UserId`, not `loadHTTPURL`.
- No `I` prefix on interfaces, no `_` prefix for private members, no `Impl` suffix.
- Booleans read as predicates: `isOpen`, `hasAccess`, `canRetry`.
- Name by meaning, not type: `retryDelayMs`, not `num`. Units go in the name or a brand.
- Avoid `Manager`, `Helper`, `Util` and `Data` in names. They say nothing.
- Biome `style/useNamingConvention` and `style/useFilenamingConvention` enforce the
  project's choice. Follow the existing file naming (kebab-case is common).

## Immutability

- `const` by default (Biome `style/useConst`), never `var` (`suspicious/noVar`).
- `readonly` on properties and `readonly T[]` (or `ReadonlyArray<T>`) on parameters a
  function must not change (Effective TypeScript on `readonly`). Biome
  `style/useReadonlyClassProperties` for class fields.
- Do not reassign parameters (Biome `style/noParameterAssign`).
- Non-mutating array methods: `toSorted`, `toReversed`, `toSpliced`, `with` (ES2023)
  instead of `sort` and `reverse` on shared arrays.
- Spreading into an accumulator inside a loop is quadratic (Biome
  `performance/noAccumulatingSpread`). Build locally with `push` and freeze the result
  behind a `readonly` type.
- Never mutate props, state, or objects held by React (Biome
  `correctness/noReactPropAssignments`).
