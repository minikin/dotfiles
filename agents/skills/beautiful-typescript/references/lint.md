# Lint rules

Read this when you configure linting, suppress a rule, or cite a rule in a review.

Biome first. Rule names below are `group/rule` as Biome 2.6 spells them
(https://biomejs.dev/linter/rules/). Rules in `nursery` may move groups or change in a
minor release, so confirm the name against the installed version's schema.
typescript-eslint (https://typescript-eslint.io/rules) appears only for type-aware checks
Biome lacks or covers partially, since Biome infers types itself and does not run the
TypeScript checker.

## Suppressions

```ts
// biome-ignore lint/suspicious/noExplicitAny: the generated client types this callback as any
```

- A suppression names one rule and gives a reason a reviewer can check.
- Suppress on the narrowest line. Never disable a rule for a whole file to fix one line.
- `@ts-expect-error` with a reason, never `@ts-ignore` (Biome `suspicious/noTsIgnore`).

## Type safety

| Concern | Biome | typescript-eslint, when Biome is not enough |
|---|---|---|
| Explicit `any` | `suspicious/noExplicitAny` | |
| Implicit or evolving `any` | `suspicious/noImplicitAnyLet`, `suspicious/noEvolvingTypes` | |
| `any` flowing from libraries | `nursery/noUnsafeReturn` (partial) | `no-unsafe-assignment`, `no-unsafe-member-access`, `no-unsafe-call`, `no-unsafe-argument`, `no-unsafe-return` |
| Non-null assertion | `style/noNonNullAssertion`, `suspicious/noExtraNonNullAssertion`, `suspicious/noNonNullAssertedOptionalChain` | |
| Unsafe `as` | `nursery/noUnsafeTypeAssertion` | `no-unsafe-type-assertion`, `no-unnecessary-type-assertion` |
| Exhaustive `switch` | `nursery/useExhaustiveSwitchCases` | `switch-exhaustiveness-check` |
| Conditions always true or false | `suspicious/noUnnecessaryConditions` | `no-unnecessary-condition` |
| Non-boolean conditions | `nursery/useStrictBooleanExpressions` | `strict-boolean-expressions` |
| Objects in template strings | `nursery/noBaseToString` | `restrict-template-expressions`, `no-base-to-string` |
| Banned wrapper types, `{}` | `complexity/noBannedTypes` | |
| Enums | `style/noEnum`, `suspicious/noConstEnum` | |
| Namespaces | `style/noNamespace` | |
| `@ts-ignore` | `suspicious/noTsIgnore` | |
| Deprecated APIs | `suspicious/noDeprecatedImports` | `no-deprecated` |

## Errors and async

| Concern | Biome | typescript-eslint, when Biome is not enough |
|---|---|---|
| Floating promises | `nursery/noFloatingPromises` | `no-floating-promises` |
| Promise where `void` or a condition is expected | `nursery/noMisusedPromises` | `no-misused-promises` |
| Awaiting a non-promise | `nursery/useAwaitThenable` | `await-thenable` |
| `return await` in `try` | none | `return-await` (`in-try-catch`) |
| Throwing non-errors | `style/useThrowOnlyError` | `only-throw-error` |
| Rejecting with non-errors | `nursery/usePromiseRejectErrors` | `prefer-promise-reject-errors` |
| `async` without `await` | `suspicious/useAwait` | `require-await` |
| `async` executor | `suspicious/noAsyncPromiseExecutor` | |
| Sequential awaits in loops | `performance/noAwaitInLoops` | |
| Catch that only rethrows | `complexity/noUselessCatch` | |
| `new Error()` without message | `suspicious/useErrorMessage` | |
| `return` or `throw` in `finally` | `correctness/noUnsafeFinally` | |

Biome's promise rules work only where its own inference resolves the type. In a codebase
where unhandled rejections matter (servers, workers, CLIs), also run the type-aware
typescript-eslint rules from the right-hand columns in CI.

## Modules, naming and style

| Concern | Biome |
|---|---|
| Default exports | `style/noDefaultExport`, with an override for framework files |
| Barrel files and `export *` | `performance/noBarrelFile`, `performance/noReExportAll` |
| Namespace imports of large modules | `performance/noNamespaceImport` |
| Import cycles | `suspicious/noImportCycles` |
| Type-only imports and exports | `style/useImportType`, `style/useExportType` |
| Mutable exports | `nursery/noMutableExports` |
| Naming | `style/useNamingConvention`, `style/useFilenamingConvention` |
| `const`, `var` | `style/useConst`, `suspicious/noVar` |
| Parameter reassignment | `style/noParameterAssign` |
| Readonly class fields | `style/useReadonlyClassProperties` |
| Spread accumulator | `performance/noAccumulatingSpread` |
| Array type style | `style/useConsistentArrayType` |
| `type` vs `interface` | `style/useConsistentTypeDefinitions` |
| Unused code | `correctness/noUnusedVariables`, `correctness/noUnusedImports`, `correctness/noUnusedFunctionParameters` |
| Shadowing | `suspicious/noShadow` |
| `console` in shipped code | `suspicious/noConsole` |
| Complexity | `complexity/noExcessiveCognitiveComplexity` |

## React and Next.js

| Concern | Biome |
|---|---|
| Hook placement | `correctness/useHookAtTopLevel` |
| Effect dependencies | `correctness/useExhaustiveDependencies` |
| Nested component definitions | `correctness/noNestedComponentDefinitions`, `correctness/noComponentHookFactories` |
| Prop mutation | `correctness/noReactPropAssignments` |
| Keys | `suspicious/noArrayIndexKey`, `correctness/useJsxKeyInIterable` |
| Leaked `0` in JSX | `suspicious/noLeakedRender` |
| `forwardRef` in React 19 | `suspicious/noReactForwardRef` |
| Raw HTML | `security/noDangerouslySetInnerHtml` |
| Async Client Component | `correctness/noNextAsyncClientComponent` |
| `<img>` and `<head>` in Next.js | `performance/noImgElement`, `style/noHeadElement` |
| Duplicate element IDs | `correctness/useUniqueElementIds` |

## Accessibility

`a11y/useSemanticElements`, `a11y/useKeyWithClickEvents`,
`a11y/noStaticElementInteractions`, `a11y/useButtonType`, `a11y/useAltText`,
`a11y/noLabelWithoutControl`, `a11y/useValidAnchor`, `a11y/useAriaPropsForRole`,
`a11y/noRedundantRoles`, `a11y/noPositiveTabindex`, `a11y/useFocusableInteractive`,
`a11y/noAriaHiddenOnFocusable`, `a11y/useHtmlLang`.

## Tests

`correctness/noPlaywrightMissingAwait` catches an un-awaited Playwright action or
assertion.
