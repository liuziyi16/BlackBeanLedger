# BlackBean Ledger — agent notes

HarmonyOS (ArkTS/ArkUI) accounting app. Read this before editing; several
rules below exist because violating them has already shipped compile errors
or stale-UI bugs that had to be fixed by hand afterwards.

## ArkTS pitfalls (do not reintroduce)

- `GradientDirection.RightBottom` exists; `GradientDirection.BottomRight`
  does not (API 20).
- No inline object-literal return types. Declare a named `interface` for
  every structured return value.
- Rethrow as `throw new Error(...)`, never `throw e`.
- `Scroll()` plus `.scrollable(ScrollDirection.Horizontal)`, never
  `Scroll({ direction: ... })`.
- `onAreaChange` geometry (`globalPosition.y` etc.) is `Length`-typed:
  convert explicitly to `number` before arithmetic or assignment to a
  `number` field.
- Before using an ArkUI API you are not sure exists in the target API
  level, check the SDK declarations in the project instead of guessing
  from web/TypeScript habits. ArkTS is not TypeScript.

## Reactivity is part of correctness

"Data correct, UI showing stale" is this app's recurring bug class. Every
change must explicitly consider:

- `LazyForEach` key reuse: keys must change when the rendered content
  changes, or rows will show old values.
- Refresh triggers after add/edit/delete/sync: every mounted surface
  showing the changed data must update in place, without a page reload.
- Embedded-tab lifecycle: tabs stay mounted; state and scroll position
  survive tab switches and expand/collapse. Expanding an item keeps the
  user's place (anchor the expanded item if an auto-collapse above would
  push it off-screen).
- Gesture gating: pull-to-refresh / pull-sync only arms at the top of the
  list; pushing back cancels.
- Theme colour and font size are app-wide systems: accents route through
  one token source, font sizes through one scaling helper. No hardcoded
  accent colours or bare `fontSize` outside those definitions. Semantic
  colours (income/expense, danger) stay fixed across themes. Fixed-height
  containers and line heights scale with the font tier; the largest tier
  must not truncate in lists, filters, calendar, or dialogs. Both choices
  persist and hydrate before first paint.

## Product rules

- Settings grows only when explicitly requested. Theme-colour and
  font-size settings belong there; do not add Budget or Export entries.
- Every operation that syncs with the remote (add/edit/delete record,
  category changes, manual sync, pull-sync) reports progress through the
  same top floating sync bar — no parallel toasts, no silent paths.
  Background polling stays silent.
- Floating overlays over content use a solid background, never
  transparency that blends with the data underneath.
- Dates shown to the user carry the weekday where space allows, via the
  single date-formatting source; do not format dates ad hoc per page.
- Same data, same value, every surface: derive from one source, and
  label stale data as stale instead of showing it as current.
- Preserve existing schema, sync, routing, filter, statistics, and
  add/edit/delete behaviour unless the task explicitly changes it.
- Light and dark mode both work for every change; check text contrast in
  both.

## Delivery

- A passing static check is not evidence the UI works. State plainly what
  was not verified on a real device, and give a short device-test
  checklist covering the touched surfaces, empty states, and dark mode.
- Mockups or previews made from parameters/sample data must be labelled
  as such, never presented as device screenshots.
- When one instance of a bug class is found, sweep every surface sharing
  that behaviour in the same round.
