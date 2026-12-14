# Patch inventory

Hunk-by-hunk inventory of `patches/` (ADR 0001: a patch needs "not
shippable without it"; every patch is re-validated on every Bump).

**Current count: 3.**

## 0001-preset-server-flow-and-brand-colors.patch

Raul rejected the first installable build on three product grounds
(2026-09-02): the wizard still shows a server page instead of going
straight to the login, signing in downloads everything, and the app
outside the wizard keeps ownCloud's blues. None of the four hunks is
expressible through the OEM theme - the upstream theme has no hook for
any of them - so a build without this patch is not shippable as Aity
Drive. Candidates for upstreaming as proper `Theme` hooks; drop any hunk
a Bump makes redundant.

- **`src/gui/newaccountwizard/newaccountwizardcontroller.cpp`** - when the
  theme presets the server URL and forbids changing it (our
  `overrideServerUrl()`), the URL page has nothing to ask; queue one
  `QWizard::next()` so the wizard opens on the sign-in step and the
  browser launches immediately. The page's own validation still runs (it
  performs the server checks), and a failed check leaves the URL page
  visible with its error, so nothing is lost on a broken network.
- **`src/gui/newaccountwizard/advancedsettingspagecontroller.cpp`** - when
  no virtual-files plugin exists (this Pin ships VFS for Windows only),
  the default sync type becomes SELECTIVE_SYNC instead of SYNC_ALL: the
  folder picker opens after sign-in and nothing downloads until chosen.
  Windows keeps upstream's USE_VFS default, which is what the spec's
  "virtual files where they exist" asks for.
- **`src/gui/main.cpp`** - apply the theme's wizard colors to
  `QPalette::Highlight`/`HighlightedText` app-wide (guarded on the theme
  providing a color, so vanilla builds are untouched). This is what turns
  the selected-account tab and list selections brand red instead of the
  platform style's blue.
- **`src/resources/resources.cpp`** - the core-icon tint is a hardcoded
  pair of literals (`#435671`/`#ADACAB`) used by every in-app icon
  (toolbar, connection state, folder status, default space image);
  replaced with the aity-ds neutrals slate-600 `#4b5160` / slate-400
  `#99a0af`.

## 0002-launcher-entry-uses-the-product-name.patch

Reported from a real install (2026-09-14): on Linux the app is called
"Aity Drive desktop" everywhere. Upstream's `owncloud.desktop.in` names the
launcher entry `@APPLICATION_NAME@ desktop sync client`, so the brand name
only ever appears with a suffix glued to it, and the theme has no hook for
the template.

- **`owncloud.desktop.in`** - `Name` is exactly `@APPLICATION_NAME@` and
  `Comment` is `@APPLICATION_NAME@ sync client`. The ~50 localized `Name[xx]`
  and `Comment[xx]` lines are deleted: a brand name is not translated, and
  every one of them re-embedded the same "desktop sync client" phrasing in
  its own language, so leaving them would have kept the old name for every
  non-English desktop. `GenericName` (Folder Sync) and its translations stay
  - that is a category, not a name. The two `[Desktop Action]` entries keep
  their own labels ("Show ... settings", "Quit ..."), which read correctly
  with the bare name substituted.

Drop this the moment upstream parameterises the entry itself.

## 0003-restore-macos-folder-selection-indicators.patch

On macOS 27, the shipped Qt 6.8.3 native style leaves checked, unchecked
and partially checked indicators blank. Users cannot see which folders
are included or where to click in the selective sync tree. Branding has
no widget-style hook, so this is not shippable without the patch.

- **`src/gui/selectivesyncwidget.cpp`** - use Qt's Fusion style on the
  folder tree only on macOS 27 and newer when the current style is
  `macos`. Give the unchecked box a palette-text outline: on the
  shipped Qt, the default Fusion outline is not legible against either
  light or dark backgrounds. Both the existing-folder dialog and the
  folder wizard share this tree. The check-state model, saved exclusions
  and sync behavior are unchanged. Remove the patch once the pinned
  native style draws all three states on macOS 27 without it.

