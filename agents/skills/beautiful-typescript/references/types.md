# Types

Read this when you design types, configure the compiler, handle external data, or meet
`any`, `!` or `as` in code.

Sources:

- Google TypeScript Style Guide, https://google.github.io/styleguide/tsguide.html
- Effective TypeScript, 2nd edition, Dan Vanderkam (O'Reilly, 2024), https://effectivetypescript.com
- Total TypeScript, Matt Pocock, https://www.totaltypescript.com (TSConfig cheat sheet,
  articles on `satisfies`, branded types, enums, type vs interface)
- TypeScript handbook and TSConfig reference, https://www.typescriptlang.org/tsconfig
- typescript-eslint rule docs, https://typescript-eslint.io/rules
- pstack `typescript-best-practices` (MIT), https://github.com/backnotprop/pstack, for the
  constructive modeling, simplest total type and narrowing order rules

## Compiler settings

Set these explicitly in `tsconfig.json`, whatever the compiler version defaults to. They
follow the Total TypeScript TSConfig cheat sheet and the TSConfig reference.

```jsonc
{
  "compilerOptions": {
    "strict": true,                          // includes strictNullChecks, noImplicitAny, useUnknownInCatchVariables
    "noUncheckedIndexedAccess": true,        // arr[i] and record[key] are T | undefined
    "exactOptionalPropertyTypes": true,      // `x?: T` does not accept an explicit undefined
    "noImplicitOverride": true,
    "noImplicitReturns": true,
    "noFallthroughCasesInSwitch": true,
    "noPropertyAccessFromIndexSignature": true,
    "verbatimModuleSyntax": true,            // type-only imports must say `import type`
    "isolatedModules": true,
    "moduleDetection": "force",
    "skipLibCheck": true,
    "erasableSyntaxOnly": true               // TS 5.8+: no enums, namespaces or parameter properties
  }
}
```

- Pick `module` by runtime: `"NodeNext"` for code Node runs directly, `"Preserve"` with
  `"moduleResolution": "bundler"` for code a bundler or Next.js builds.
- `exactOptionalPropertyTypes` and `noPropertyAccessFromIndexSignature` are noisy to
  adopt in an old codebase. Turn them on for new projects, and propose them for old ones
  as a separate change.
- `erasableSyntaxOnly` keeps code runnable by Node's type stripping and other
  transpile-only tools. Drop it only when the project already relies on enums.
- Effective TypeScript: know which options you are using. A strict flag turned off is a
  class of bugs turned back on.

## Types at boundaries: parse, do not cast

External data is `unknown`: `JSON.parse`, `await res.json()`, `process.env`,
`localStorage`, `postMessage`, `FormData`, URL search params, file contents, database
rows, message queue payloads, and arguments of Server Functions and Route Handlers.

```ts
import { z } from "zod";

const User = z.object({
  id: z.uuid(),
  role: z.enum(["admin", "member"]),
});
type User = z.infer<typeof User>;

export async function fetchUser(id: string, signal?: AbortSignal): Promise<User> {
  const res = await fetch(`/api/users/${encodeURIComponent(id)}`, { signal });
  if (!res.ok) throw new Error(`GET /api/users/${id} failed: ${res.status}`);
  const body: unknown = await res.json();
  return User.parse(body);
}
```

- Use the schema library the project already has (Zod, Valibot, ArkType, Effect Schema,
  or any Standard Schema implementation). Do not add one for a single guard.
- Derive the type from the schema (`z.infer`). One source of truth cannot drift. When the
  type must come first, annotate the schema with it (`const user: z.ZodType<User> = ...`)
  so the compiler rejects a schema that proves less than the type.
- Use `safeParse` when failure is an expected branch (form input), `parse` when it is a
  bug or an outage (a response from your own backend).
- Parse environment variables once, at startup, into a typed config object. Fail fast
  with the name of the missing variable.
- Effective TypeScript: be liberal in what you accept and strict in what you produce.
  Accept wide input types, return precise ones.

## Model states with discriminated unions

```ts
// Contradictory states are representable: loading with an error, ready with no data.
type Fetch = { loading: boolean; data?: Report; error?: string };

// Only valid states exist.
type Fetch =
  | { status: "loading" }
  | { status: "ready"; data: Report }
  | { status: "error"; error: Error };
```

- Effective TypeScript: prefer types that always represent valid states, and prefer
  unions of interfaces to interfaces of unions.
- One discriminant name per codebase (`kind`, `type`, `status`, `tag`). Match the code
  around you.
- Push `null` to the perimeter: a function either returns a whole object or `null`, not
  an object with nullable fields that depend on each other.

## Exhaustiveness

```ts
function label(s: Fetch): string {
  switch (s.status) {
    case "loading":
      return "Loading";
    case "ready":
      return s.data.title;
    case "error":
      return s.error.message;
    default:
      return assertNever(s);
  }
}

export function assertNever(value: never): never {
  throw new Error(`Unhandled variant: ${JSON.stringify(value)}`);
}
```

Adding a variant now fails to compile at every switch that forgot it. `s satisfies never`
in the default arm works too when no runtime throw is wanted. Biome
`nursery/useExhaustiveSwitchCases` and typescript-eslint `switch-exhaustiveness-check`
catch a missing case even without the default arm.

## Constructive modeling

Build the type from parts that are all legal instead of checking a loose type at runtime.

```ts
type NonEmpty<T> = readonly [T, ...T[]];
const isNonEmpty = <T>(xs: readonly T[]): xs is NonEmpty<T> => xs.length > 0;

type TimeRange = { start: Date; durationMs: number }; // a negative range cannot be written
```

Simplest total type: keep `T[]` while every operation on it is total (`sum([])` is `0`).
Strengthen to `NonEmpty<T>` only where the loose type forces a `!`, an `as`, or a
"cannot happen" throw at a use site.

## Branded types

Brand primitives that must not be mixed up: IDs of different entities, units, validated
strings.

```ts
declare const brand: unique symbol;
type Brand<T, B extends string> = T & { readonly [brand]: B };

export type UserId = Brand<string, "UserId">;
export type OrgId = Brand<string, "OrgId">;

export function parseUserId(raw: string): UserId {
  if (!/^usr_[a-z0-9]{12}$/.test(raw)) throw new Error(`Invalid user id: ${raw}`);
  return raw as UserId; // the only cast, inside the function that verified the claim
}
```

- A brand comes only from a function that verifies it, never from `as` at a call site.
  This is the "hide unsafe assertions in well-typed functions" item of Effective
  TypeScript.
- Schema libraries brand too (`z.string().brand<"UserId">()`). Use that when the value
  arrives through a schema.
- Match an existing brand convention in the codebase rather than adding a second one.

## `satisfies`, `as const` and literal types

```ts
const routes = {
  home: "/",
  settings: "/settings",
} as const satisfies Record<string, `/${string}`>;
// routes.home is "/", not string, and a typo in a path fails to compile.
```

- `satisfies` checks a value against a type without widening it. `as` silences the check.
  A config object written with `as Config` accepts a missing required key.
- `as const` keeps literals. Combine with `satisfies` for checked literal tables.
- Prefer a union of string literals, or an `as const` object plus `keyof typeof`, over
  `enum` (Total TypeScript on enums, Biome `style/noEnum`). Never `const enum`
  (Google style guide, Biome `suspicious/noConstEnum`).
- `const` type parameters (TS 5.0) infer literals at call sites without `as const`.
  `NoInfer<T>` (TS 5.4) stops a parameter from widening an inferred type.

## `any`, non-null assertions and `as`

Each switches off the checker for one value. Allowed only with a written reason a reader
can verify, on the narrowest scope.

| Escape hatch | Replace with | Biome rule |
|---|---|---|
| `any` | `unknown` plus narrowing or a schema, or a generic | `suspicious/noExplicitAny`, `suspicious/noImplicitAnyLet`, `suspicious/noEvolvingTypes` |
| `x!` | a narrowing check, a stronger input type, or `?? fallback` | `style/noNonNullAssertion`, `suspicious/noExtraNonNullAssertion`, `suspicious/noNonNullAssertedOptionalChain` |
| `x as T` | a schema parse, a verifying type guard, `satisfies`, or a better source type | `nursery/noUnsafeTypeAssertion` |
| `@ts-ignore` | a fix, or `@ts-expect-error` with a reason | `suspicious/noTsIgnore` |

When one is justified, the suppression carries the reason:

```ts
// biome-ignore lint/style/noNonNullAssertion: the map was filled from `ids` two lines above
const row = byId.get(id)!;
```

`any` also leaks in from libraries (`JSON.parse`, `res.json()`, untyped packages). Biome
cannot follow it. typescript-eslint's type-aware `no-unsafe-assignment`,
`no-unsafe-member-access`, `no-unsafe-call`, `no-unsafe-argument` and `no-unsafe-return`
can, so enable them where the project runs typed linting. Effective TypeScript: use the
narrowest possible scope for `any`, and never return it from a function.

## Narrowing order

From best to last resort:

1. A discriminant check (`switch (s.kind)`, `if (s.kind === "x")`).
2. The `in` operator (`"radius" in shape`).
3. `typeof` and `instanceof`.
4. A user-defined type guard (`x is T`). It must verify every property it claims. A
   guard that lies is worse than `as`, because the name says it is safe.
5. `as`, only after validation, inside a function whose signature is honest.

## Declarations and style

- Object shapes: follow the project. Google prefers `interface` for object types. Total
  TypeScript prefers `type` by default and `interface` when you `extends`. Both agree an
  `interface ... extends` checks faster and reports clearer errors than a large `&`
  intersection. Biome `style/useConsistentTypeDefinitions` enforces whichever you pick.
- Annotate exported functions' parameters and return types. Let inference handle locals
  and private helpers (Effective TypeScript: avoid cluttering code with inferable types).
- `T[]` for simple element types, `Array<T>` for complex ones (Google). Biome
  `style/useConsistentArrayType`.
- Prefer optional properties (`x?: T`) to `x: T | undefined` unless the key must be
  present (Google).
- Never the wrapper types `String`, `Number`, `Boolean`, `Object` or `{}` as "anything"
  (Biome `complexity/noBannedTypes`).
- No `namespace` (Biome `style/noNamespace`). Use modules.
- Reuse types with `Pick`, `Omit`, `Parameters`, `ReturnType`, `Awaited` and `typeof`
  before declaring a parallel interface that can drift.
- Test tricky types with Vitest `expectTypeOf` or `@ts-expect-error` lines in a test file.
