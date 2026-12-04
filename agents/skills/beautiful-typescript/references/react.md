# React

Read this when you write or review React components, hooks, state, effects, forms or
accessibility.

Sources: react.dev (Learn, Reference, "Rules of React", "You Might Not Need an Effect",
"Thinking in React"), the React 19 release post (https://react.dev/blog/2024/12/05/react-19),
the React Compiler docs (https://react.dev/learn/react-compiler), WAI-ARIA Authoring
Practices (https://www.w3.org/WAI/ARIA/apg/), WCAG 2.2.

For deep performance patterns, the `vercel-react-best-practices` skill complements this
file when it is installed.

## Components

- **Pure render.** A component returns the same JSX for the same props, state and
  context, and has no side effects during render (Rules of React). StrictMode renders
  twice in development to expose impure renders.
- **Never define a component inside another.** Each render creates a new type, so React
  remounts it and loses its state (Biome `correctness/noNestedComponentDefinitions`).
  Never create hooks inside factories (`correctness/noComponentHookFactories`).
- **Hooks at the top level**, never in conditions or loops (Biome
  `correctness/useHookAtTopLevel`). `use` is the exception: it may be called
  conditionally.
- **Type props directly.** `type ButtonProps = ComponentProps<"button"> & { tone: Tone }`
  to extend a native element. `children: ReactNode`. Model mutually exclusive props as a
  discriminated union, not as optional props with a comment.
- **Keys are stable IDs** from the data, never the array index for lists that reorder,
  insert or delete (Biome `suspicious/noArrayIndexKey`, `correctness/useJsxKeyInIterable`).
- **Conditional rendering**: `{count > 0 && <Badge />}`, not `{count && <Badge />}`,
  which renders `0` (Biome `suspicious/noLeakedRender`).
- **No raw HTML** from data. `dangerouslySetInnerHTML` only with sanitized input and a
  reason (Biome `security/noDangerouslySetInnerHtml`).

## State

- **Keep state minimal.** If a value can be computed from props or other state during
  render, compute it. Do not mirror props into state.
- **One source of truth** per value. Lift state to the closest common parent, and no
  higher.
- **Model status as a union**, not as several booleans (`types.md`). `useReducer` when
  the next state depends on the previous one in several ways.
- **Reset with `key`.** To reset a subtree's state when an identity changes, give it
  `key={id}` instead of an effect that clears state.
- **URL state** (filters, tabs, pagination) belongs in the URL, so it survives reload and
  sharing.
- **Server data** belongs to the server or to a data library (React Server Components,
  TanStack Query, SWR), not to hand-rolled `useState` plus `useEffect`.

## Effects discipline

Effects synchronize a component with an external system: a subscription, a non-React
widget, a timer, the network outside a framework. Everything else does not need one
("You Might Not Need an Effect").

| Instead of an effect that | Do this |
|---|---|
| derives state from props or state | compute it during render, `useMemo` only if measured slow |
| resets state when a prop changes | `key` on the component |
| reacts to a user event | do it in the event handler |
| notifies a parent of a change | call the parent's callback in the same handler |
| fetches data in a framework app | fetch in a Server Component, or use the data library |
| subscribes to an external store | `useSyncExternalStore` |

When an effect is right:

```tsx
useEffect(() => {
  const controller = new AbortController();
  loadProfile(userId, { signal: controller.signal })
    .then(setProfile)
    .catch((err: unknown) => {
      if (!controller.signal.aborted) setError(toError(err));
    });
  return () => controller.abort();
}, [userId]);
```

- Always clean up what the effect starts: abort requests, unsubscribe, clear timers.
  Without it, a slow response for an old `userId` overwrites the new one.
- Dependencies are complete and honest (Biome `correctness/useExhaustiveDependencies`).
  Do not silence the rule to stop a loop. Move the object or function inside the effect,
  or read non-reactive values through `useEffectEvent` (React 19.2).
- Ref callbacks may return a cleanup function (React 19).

## React 19 APIs

- **Actions.** Pass an async function to `<form action={fn}>`, `useActionState`, or
  `startTransition`. React tracks pending state, errors and optimistic updates.
  `useFormStatus` reads the pending state of the enclosing form. `useOptimistic` shows
  the expected result while the action runs. Prefer these to hand-rolled `isSubmitting`
  state.
- **`use`.** Reads a promise (suspending until it resolves) or a context, and may be
  called conditionally. The promise must come from outside render: from a Server
  Component, a cache, or a data library. A promise created during render is recreated
  every render and never settles.
- **`ref` is a prop.** Function components accept `ref` directly. Do not write new
  `forwardRef` wrappers (Biome `suspicious/noReactForwardRef`).
- **`<Context value={...}>`** renders a provider. `<Context.Provider>` is legacy.
- **Document metadata.** `<title>`, `<meta>` and `<link>` rendered anywhere hoist to the
  head. In Next.js, use the Metadata API instead.

## Accessibility basics

- **Native elements first.** A `<button>` for actions, `<a href>` for navigation,
  `<input>` with a `<label>` for fields. A `div` with `onClick` is not keyboard or screen
  reader accessible (Biome `a11y/useSemanticElements`, `a11y/useKeyWithClickEvents`,
  `a11y/noStaticElementInteractions`).
- Every `<button>` has an explicit `type` (Biome `a11y/useButtonType`). Every image has
  meaningful `alt`, or `alt=""` when decorative (`a11y/useAltText`). Every field has a
  label (`a11y/noLabelWithoutControl`). Anchors have real `href`s (`a11y/useValidAnchor`).
- ARIA only when no native element fits, and then follow the APG pattern for that widget
  (`a11y/useAriaPropsForRole`, `a11y/noRedundantRoles`).
- Manage focus: move it into a dialog when it opens, return it when it closes, and keep
  a visible focus indicator. Never `tabIndex` above 0 (`a11y/noPositiveTabindex`).
- Announce async results (saved, failed, N results) with an `aria-live` region or a
  role such as `status` or `alert`.
- Do not rely on color alone. Meet WCAG 2.2 AA contrast.
- Test with Playwright role locators and an axe scan (`testing.md`).

## Performance, only where measured

- Measure first: the React DevTools Profiler, the React performance tracks in the browser
  profiler (React 19.2), Lighthouse and field Web Vitals. A change justified by speed
  cites the measurement before and after.
- With the React Compiler enabled, do not add `useMemo`, `useCallback` or `memo` by
  hand. Code that follows the Rules of React gets memoized automatically.
- Without the compiler, memoize when a profile shows a slow render, or when a stable
  identity is part of a contract (an effect dependency, a `memo` child).
- Bigger wins come first: render less on the client (Server Components), split large
  client-only widgets with lazy loading, virtualize long lists, avoid request waterfalls.
- Avoid barrel imports of large libraries in client code (`code.md`).
