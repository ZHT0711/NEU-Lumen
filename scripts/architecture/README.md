# Architecture check

Run from the repository root. Python 3.9+ standard library only:

    python3 -m unittest discover -s scripts/architecture -p 'test_*.py' -v
    python3 scripts/architecture/check.py

This checks **both shipping Swift source trees**, regardless of which paths a PR changed. The separate pull-request workflow is read-only, checks that Swift exists, and runs the native routing and widget settings boundary tests. It neither publishes nor changes the existing app or release build.

## Rules and review

- Every app source belongs to App (shell), App/Composition, App/Routing, Components, a named Features directory, or an explicit Core layer. The widget has a separate source root.
- Routing, Models and Support import Foundation only and may use other pure types. New app-owned presentation types cannot flow into Core, and infrastructure adapters cannot depend on services. Reusable components may not reach into features.
- A feature cannot name a sibling feature's types directly. Stitch screens together in app composition/routing; share contracts, not sibling UI. New UI cannot instantiate account/repository owners or concrete infrastructure clients/stores, import sibling feature modules, acquire known shared service/adapter singletons or use the tracked system I/O APIs directly. Existing AppEnvironment **injection** is compatible during migration; new code should take only the capability it needs.
- Widget and explicitly shared sources may reference widget-local declarations or one of the exact app-side shared source files in the policy. App sources do not import widget-only types. Relative app Swift file references in the widget Xcode group must match the checked-in shared contracts.
- The ledger keys are exact source path, rule and symbol; the number is actual occurrences, not a score or a per-directory allowance. Moving an offending dependency to a different file is a new violation. Remove/reduce the matching entry in the same change that fixes debt. Do not refresh the ledger from the current tree. Once a base ledger exists the PR checks it too, refusing new exceptions even if a change edits the local ledger.
- This is a lightweight **lexical guard**, not Swift type checking. It indexes visible top-level nominal types and aliases throughout the app and widget, ignores comments and literal text (including embedded JS), and retains interpolated Swift code. It does not resolve inference, overloads, dynamic dispatch, private/nested types, conditional build contexts, arbitrary side effects or every way to access a system API. Ambiguous multi-layer symbols are not guessed. Target membership, behavior, thread safety, UI and actual storage/wire compatibility still need code review, native builds and regression tests.

The exact legacy dependencies are in [legacy-edges.json](legacy-edges.json). The app architecture and the production vertical example are documented in the repository's architecture guide.
