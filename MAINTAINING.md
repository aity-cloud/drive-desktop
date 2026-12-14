# Maintaining the desktop Factory

Traps this Factory has actually hit, and the standing gaps. The generic
loop (watch, response targets, per-Bump checklist) is
`../meta/docs/maintenance.md`; the Pin mechanics are `UPSTREAM.md`.

## Sync smoke: CLOSED 2026-09-02 - a real round-trip runs in CI

`smoke:sync` round-trips a real file both ways through the SHIPPED staging
AppImage against `https://drive.aity.works`, headless, on every pipeline.
`smoke:sync:production` is its manual twin against production (it signs in
as a real user and writes files there, so a human decides - and it stays
invisible until `AITY_CONTRACT_USER_PROD` / `AITY_CONTRACT_PASSWORD_PROD`
exist; no production contract user has been created yet). Once the realm
requires a second factor both also need the account's base32 Authenticator
App seed, `AITY_CONTRACT_TOTP_SECRET` (`_PROD` for production): the seed
phase answers the one-time code page and verify's password grant sends
`totp`, each with a fresh 30 s code.

How: `scripts/smoke-sync.sh` extracts the AppImage (no FUSE in CI), starts a
private dbus session with gnome-keyring as the Secret Service, and
`scripts/smoke-sync.py seed` signs in as `drive-desktop` (authorization code
+ PKCE, the realm's identity-first pages - the flow meta's
`drive_client_auth.py` proves) and plants a ready-to-sync account. The
client runs under `QT_QPA_PLATFORM=offscreen` and does everything a user's
client does: reads the keychain, refreshes the token, connects, syncs. The
`verify` phase then proves a file goes local -> server and server -> local,
sweeps `smoke-sync-*` litter from earlier failed runs, and deletes what it
created (staging hygiene rule).

The two claims of the 2026-08-27 investigation still hold: there is no
headless entry point in the AppImage (one binary, no sync/account CLI
options, `owncloudcmd` is gone at this Pin) and upstream's own GUI harness
is Squish (commercial) plus Playwright for the OIDC page. What changed is
the third route: seeding the config stopped being guesswork once each piece
was pinned to the code, and the WAF fix (below) made the login provable
first. Every trap found on the way, so a Bump knows what to re-verify
(all paths `src/` of the materialised tree):

- **A seeded account whose `capabilities` value is missing, unparseable or
  not spaces-enabled is DELETED at load**, credentials included
  (`AccountManager::loadAccountHelper`: `settings.remove("")`). The seeder
  fetches the LIVE `/ocs/v2.php/cloud/capabilities` map and lets Qt itself
  serialise it - python3-pyqt6's QSettings writes the `@Variant` QVariantMap
  encoding the client reads. Never hand-roll that encoding.
- **The client only asks the keychain for keys book-kept in the cfg**:
  `CredentialManager::get` checks `[Credentials/<scope>]` first and logs
  `We don't know "http/oauthtoken" skipping retrieval from keychain` if the
  entry is absent. The scope is `<appName>_credentials:<host>:<uuid>`
  (`credentialKeyC()` - the prefix is the BRANDED app name, not a literal).
- **The keychain entry** (qtkeychain 0.15, libsecret backend): service =
  `Theme::appName()` (`aitydrive-staging` / `aitydrive`), key =
  `<scope>:http/oauthtoken`, item attributes `user`/`server`/`type=base64`,
  secret = base64 of a CBOR text string (`CredentialJob` parses CBOR).
  python3-secretstorage creates a matching item; gnome-keyring must be
  unlocked on the session bus first.
- **An account alone syncs nothing.** The default theme has
  `syncNewlyDiscoveredSpaces() == false`, and the wizard-only
  `setUpInitialSyncFolders` path never runs for config-loaded accounts, so
  the seeder writes one Folder definition for the personal space too. Keys
  per `FolderDefinition::save` - the display name key is `displayString`,
  the journal is `.sync_journal.db` (`SyncJournalDb::makeDbName`), and the
  journal file itself need not exist.
- **A file written into the folder in the same second the client discovers
  it is not uploaded.** The propagator defers it ("Local file changed
  during sync. It will be resumed.") and the resume never re-examined it
  (observed against 7.1.0.20). The verify phase writes the file OUTSIDE the
  folder, backdates its mtime 30s, and renames it in atomically.
- **The probe must not share the client's tokens.** Keycloak rotates
  refresh tokens: after the client's first refresh the seeder's copy is
  dead. `verify` holds its own password-grant token on the `drive` client
  (the one client the realm allows the grant on, same as
  `drive_contract.py`), re-granted on 401 so long polls survive expiry.

What is still true and worth keeping in mind: the branding facts stay in
`smoke:appimage` (no server needed there), and the sync smoke's seeding
touches private on-disk formats, so a Pin bump re-runs this job as its
proof - if upstream reshapes the cfg or the credential scope, the smoke
fails loudly and this section plus `scripts/smoke-sync.py` are what to
update.

### The staging WAF used to 403 the desktop's loopback redirect (FIXED 2026-08-27)

The staging gateway had no loopback exception at all (prod's rule 10023
listed only ownCloud's stock client ids and the staging twin was missing
entirely), so every authorization request with a loopback `redirect_uri`
got a bare 403 from istio-envoy - the desktop client, whose redirects are
all loopback, could not sign in at all, and neither could a human testing
it. Both gateways now list the drive ids and staging has the 10023/10024
twin (infra/harvester-cluster `platform/istio/values.yaml`). Verified end
to end: `drive-desktop` completes authorization, token exchange, a rotated
refresh, and oCIS accepts the token; removed from `KNOWN_BLOCKED` in meta's
`contract/drive_client_auth.py`. Diagnostic worth keeping: a 403 with an
empty body and `Server: istio-envoy` on the auth endpoint is the WAF, while
Keycloak answers a 400 to a bad-but-reachable redirect.

## The upstream theme brands the login screen and nothing else (2026-09-02)

Raul's first installable build was branded ONLY on the wizard/login screen;
the rest of the app kept ownCloud's blue, the wizard opened on a server-URL
page despite the URL being preset, and signing in downloaded every space.
The `Theme` subclass has no hook for any of these - they are the first
patch (`patches/0001-*`, PATCHES.md). Facts that cost time to find, kept
here so a Bump can re-verify fast:

- **All in-app icons are tinted by ONE hardcoded literal pair** in
  `Resources::getCoreIcon` (`#435671` light / `#ADACAB` dark), used by the
  toolbar, connection-state dots, folder-status icons and the default space
  image. It is not a `Theme` value. The patch swaps it for the aity-ds
  neutrals; if a Bump makes it themable, drop that hunk.
- **The selection/highlight color comes from the platform style, not the
  theme.** The blue selected-account tab and list selections are
  `QPalette::Highlight`. The patch sets it app-wide in `main.cpp` from
  `wizardHeaderBackgroundColor()`. `avatarColor()`/`avatarColorChecked()`
  ARE real `Theme` hooks (overlay, no patch) - the checked avatar sits on
  the new red highlight, so it is white.
- **`SYNC_ALL` is upstream's default whenever no VFS plugin exists**, and
  this Pin ships a VFS plugin for Windows ONLY (`src/plugins/vfs/{win,off}`,
  no linux/mac). So on Linux/macOS "sign in" meant "download everything".
  The patch makes the no-VFS default `SELECTIVE_SYNC` (picker opens, nothing
  downloads until chosen); Windows keeps `USE_VFS`. There is no Linux/mac
  virtual-files option to select at this Pin - that is upstream, not the
  overlay.
- **A preset+locked server URL still shows the URL page.** The patch queues
  one `QWizard::next()` in the controller ctor when
  `AppConfig::serverUrl()` is set and `allowServerUrlChange()` is false, so
  the wizard opens on the sign-in step and the browser launches at once. The
  URL page's own validation is what runs, so a network failure still shows
  it with the error.

Verifying the GUI headlessly: run the AppImage under `xvfb-run -s "-screen 0
1280x900x24"` and `xwd -root -out x.xwd` (Chromium device emulation cannot
show any of this, and WebKit will not launch here). For the logged-in
window, seed an account with `scripts/smoke-sync.py seed` first and pass
`--show`. There is no `xdotool` on the dev box, so the Advanced page's
default radio cannot be clicked to for a screenshot - read the built default
in `build/materialized/<env>/src/gui/newaccountwizard/advancedsettingspagecontroller.cpp`
instead.

## macOS selective-sync checkbox regression

On macOS 27 in an active desktop session, use the Qt SDK headers matching
`QtVersion` in the Pin's `.craft.ini` and a read-only mount of the affected
staging DMG. The test links the shipped frameworks without launching or
modifying Drive. Use a matching Xcode compiler and SDK; set `DEVELOPER_DIR`
if the default would mix an older compiler with newer Command Line Tools.

```bash
scripts/materialize.sh staging
scripts/smoke-selective-sync-macos.sh \
  "$MOUNT/Aity Drive Staging.app" "$QT_SDK/lib" "$NEW_EVIDENCE_DIR"
```

The check compiles the patched constructor block without duplicating its
style logic. It checks all three states for contrast in app-local light
and dark mode, checks a mouse deselection, and exercises the older OS guard
on a simulated macOS 26 version and the custom-style guard on the device.
The log and four PNGs stay in the evidence directory. No Screen Capture
grant, login or sync profile is needed. If a Qt Bump starts drawing all
three native states, review removing the workaround rather than updating
the test to expect blank indicators. The component check does not replace
verification of Apply, reopen and staging sync on the candidate DMG.

## Linux .deb/.rpm (added 2026-09-02)

`package:linux` turns each built AppImage into a `.deb` and a `.rpm`
(`scripts/package-linux.sh`, fpm in an ubuntu image). The package is the
AppImage's own relocatable tree dropped under `/opt/<shortname>` plus the
desktop-menu integration the bare AppImage lacks: a launcher on `PATH`, the
`.desktop`, and the hicolor icons. Both Environment builds coexist
(`aitydrive` vs `aitydrive-staging`: distinct package name, `/opt` dir,
launcher and `.desktop`). No distro dependencies are declared - the bundle
carries Qt and a desktop already has the GL/xcb/fontconfig runtime it
dlopens, the same assumption the AppImage makes. The packages land in
`dist/<env>` next to the AppImage, so `publish:staging-prerelease` and
`promote` upload them with everything else (both jobs now `need`
`package:linux`).

Two traps, both proven by installing the built `.deb` in a container:

- **`/usr/bin/<exe>` must be a launcher SCRIPT, not a symlink to AppRun.**
  AppRun resolves its own directory with `this_dir="$(readlink -f "$(dirname
  "$0")")"` - it does NOT `readlink` `$0` itself first. Invoked through a
  symlink at `/usr/bin/<exe>`, `$0` is the symlink, `dirname` gives
  `/usr/bin`, and AppRun then sources `/usr/bin/apprun-hooks/*.sh` which do
  not exist and dies. A `#!/bin/sh` launcher that `exec`s the absolute
  `/opt/<shortname>/AppRun` gives it the right `$0`.
- **fpm needs `rpmbuild` for the rpm and `dpkg`/`dpkg-deb` for the deb**, plus
  `ruby`/`ruby-dev`/`build-essential` to install the fpm gem. The job's apt
  line carries `ruby ruby-dev build-essential rpm libarchive-tools`; drop any
  and one of the two formats fails at the fpm call, not at install.

## Traps

- **`registry.aity.tech/catalog` is a curated mirror, not a Docker Hub
  proxy.** `catalog/library/alpine` exists; `catalog/library/ubuntu` and
  `catalog/owncloudci/*` return "not found" (pipelines #2788232840 and
  #2788463409). Images outside the curated set are pulled from Docker Hub
  directly and inherit that path's flakiness - hence the retry blocks.
- **Craft silently no-ops a second build of an installed package.** After
  the staging build, `craft owncloud/owncloud-client` for production does
  nothing (already merged) and `--package` archives STAGING files - the
  production leg must pass `-i` (ignore installed) plus the build-dir
  wipe. Failed exactly this way in pipeline #2788240525.
- **Craft's CMake cache leaks branding across Environment builds.** The
  blueprint reuses one build dir; `OEM_THEME_DIR` and other
  `CACHE STRING`s stick. `build:appimage` wipes the blueprint build dir
  (`craft -q --get buildDir owncloud-client`) before each Environment's
  build - keep that when touching the job.
- **The blueprint hardcodes the NSIS icon path to
  `src/gui/owncloud.ico`** (`createPackage` in
  `craft-blueprints-owncloud/owncloud/owncloud-client.py`), but
  `ecm_add_app_icon(... OUTFILE_BASENAME ${APPLICATION_ICON_NAME})`
  writes `aitydrive.ico` for a branded build. Affects the Windows
  installer's own icon only (the app's icon is correct). Check what the
  first Windows build produces; the fix, if needed, is an upstream
  blueprint PR (env-var lookup like appname), not a patch here.
- **Blueprints float on `master` at the Pin.** `.craft.shelf` records its
  blueprint repositories at `|master|`, and `--unshelve` parses that tree
  before it reaches the `revision` of `craft/craft-blueprints-kde` and
  `-owncloud` further down the same file. KDE's `dev-utils/info.ini`
  (`platforms = Native`, ef845127) then killed every rebuild of v7.1.1 with
  `KeyError: 'native'`, because ownCloud's Craft fork has no such platform
  (pipeline #3012776228). `scripts/pin-craft-blueprints.py` rewrites both to
  the shelf's revisions in the materialised tree, and it stops loudly if a
  Bump changes the shape. If a previously-green pipeline breaks without a
  repo change, diff the CraftMaster, ownCloud Craft fork and build image
  next: those three still float.
- **`APPLICATION_EXECUTABLE`/`APPLICATION_SHORTNAME` env vars at package
  time.** The blueprint filters executables by them; forgetting the
  staging values ships an AppImage without the binary. The CI exports
  them per Environment - keep build and package in the same exported
  scope.
- **Brand master is low-res.** `../meta/brand/logo.svg` embeds 188px
  raster layers, so the 512/1024 icon renders are upscales and slightly
  soft, and at 16px the wordmark is a faint line (mitigated with alpha
  gain in `scripts/gen-icons.py`). The real fix is a vector master in
  meta/brand; regenerate with `scripts/gen-icons.sh` when one lands.
- **Do not assert the stock OAuth client id is gone.** The default
  `Theme::oauthClientId()` body (upstream's `xdXOt13...` literal) stays
  compiled into libowncloudsync even though the subclass overrides it;
  the smoke asserts the presence of `drive-desktop` instead.
- **Static Pages cannot dispatch the updater by query string.** The
  client appends `platform=`/`oem=`/... to `APPLICATION_UPDATE_URL`, but
  the three platforms need three response formats. Hence the per-OS
  `APPLICATION_UPDATE_URL` branch in `overlay/production/OEM.cmake` and
  the per-OS files from `scripts/gen-update-feeds.sh`. If a Bump changes
  the updater protocol (`src/gui/updater/`), re-derive both.

## Unverified scaffolds (state as of 2026-08-25)

- `build:windows`: GREEN since 2026-09-02 (below). Wall-clock on the
  hosted runner: 61 minutes for one Environment build (production leg,
  job 16253630690), so both Environments cost about two hours of purchased
  minutes per release. The Harvester Windows VM fallback stays unneeded.
- `build:macos`: cannot run until the `macos` runner exists (M0).
- `sign:windows`: no-op until `AZURE_*` variables exist (runbook
  `../meta/docs/runbooks/publisher-accounts.md` section 4); the Jsign
  invocation is sketched in the job.
- `publish:staging-prerelease` / `promote`: implemented end to end
  (2026-09-02) but UNVERIFIED - no tag has run them, and both stay
  invisible until the `GITHUB_RELEASES_TOKEN` variable exists (the mirror
  deploy key cannot create releases). One release per tag: the staging
  pre-release is created first and promote flips the SAME release to a
  full Release, adds the production assets, the AppImage's .zsync and the
  materialised source tarball (ADR 0004), and pushes the update feeds to
  the mirror's gh-pages branch with `GITHUB_MIRROR_KEY`. What Raul must
  create, once: a GitHub FINE-GRAINED token scoped to the single repo
  `aity-cloud/drive-desktop` with the "Contents" repository permission set
  to read-write (releases ride the contents permission; no narrower one
  exists), stored as a protected+masked CI variable
  `GITHUB_RELEASES_TOKEN` on `aity-cloud/drive` (group level, so the other
  desktop-adjacent factories can reuse the pattern) - plus enabling Pages
  on the mirror (source: gh-pages branch, root) in the repo settings.

## Smoke image: libOpenGL.so.0 (hit 2026-08-25)

`AppRun --version` on a bare `ubuntu:24.04` died with `error while loading
shared libraries: libOpenGL.so.0` even under `QT_QPA_PLATFORM=offscreen`:
the AppImage bundles Qt but not the GL vendor-neutral dispatch library or
the X/xcb runtime the platform plugins dlopen. The smoke job installs
`libopengl0 libglx0` plus the xcb set; if a Bump adds a new Qt platform
dependency, this apt line is where it shows up first.

## macOS identity and signing (2026-08-27)

The macOS bundle id is `tech.aity.drive.desktop` (staging:
`.desktop.staging`), NOT the iOS app's `tech.aity.drive`. They are
different binaries from different codebases and both can sit on one Apple
Silicon Mac (the iOS app runs there too), so one shared identifier is a
LaunchServices collision. Changed before anything shipped.

Signing is Developer ID, never App Store: the sandbox forbids this
client's Finder integration and arbitrary-filesystem sync, and GPLv2 has
no App Store exception. `scripts/sign-macos.sh` pulls the Developer ID
certificate from the shared match store (that is the only reason this
Factory has a Gemfile and a two-file fastlane setup), codesigns with
`--options runtime` (the notary service refuses anything else), then
notarises with `notarytool` and staples. Missing credentials skip the
whole step loudly rather than producing a quietly unsigned artifact.

Developer ID is gated by ROLE (Account Holder), not by membership type -
an individual Apple account signs and notarises fine.

## macOS: `ld: framework 'AGL' not found` (first build:macos run, 2026-08-30)

The first ever `build:macos` configured cleanly, compiled 69 of 425 objects
and died on the first link:

    ld: framework 'AGL' not found

AGL is Apple's legacy OpenGL wrapper, deprecated since 10.11 and gone from
the modern SDK. Nothing in this client calls it. It arrives through Qt:
Qt ships its own `FindWrapOpenGL.cmake`, that module looks AGL up and feeds
the result into `WrapOpenGL::WrapOpenGL`, which `Qt6::Gui` links - so every
target linking Qt6::Gui gets `-framework AGL`, and the first to link dies.
The link line names it in Qt's own order, `QtGui -framework AGL -framework
AppKit -framework OpenGL`, which is what identifies the source.

**The find SUCCEEDS and the link FAILS**, measured on the runner:

    absent : <Xcode>/…/MacOSX.sdk/System/Library/Frameworks/AGL.framework
    present: /System/Library/Frameworks/AGL.framework

CMake's lookup also searches the RUNNING SYSTEM; `ld` is pinned to the SDK
by `-isysroot`. Never read "configure found it" as "it is there".

`scripts/mac-sdk-quirks.sh` (run by the job after `--install-deps`) empties
the lookup inside the Craft prefix, which is disposable and rebuilt from
cache - no source patch, no blueprint fork. It asks the LINKER whether AGL
works rather than hardcoding an SDK version, so it becomes a no-op by itself
when a Qt bump or an SDK fixes this, and it is idempotent.

**Two mistakes in the first version of that script, both worth not
repeating:**

- It matched `find_library(... AGL)` only. Qt does not use `find_library`
  here - it uses its own Apple-framework wrapper - so the script patched
  NOTHING while printing output that read like success (`patched 0
  find_library(AGL) call(s)`). It now matches any lookup of the shape
  `<something-find-something>(<VAR> AGL)`, it PRINTS every AGL-referencing
  line it finds before touching anything, and it additionally appends a
  scrub of `WrapOpenGL::WrapOpenGL`'s link interface, which does not care
  how AGL got in there.
- Its per-file exit status leaked through `set -e` and killed the job with
  a bare `exit status 3`. The patching is now one python pass that returns
  only 0 or 1.

The lesson under both: a CI-only script still has to be exercised before it
is shipped. The fixture in this repo's history is two synthetic `.cmake`
files under a fake prefix; running the patcher over them takes seconds on
Linux and would have caught both.

### Two icon messages in the same log that are NOT defects

Checked, because they read like branding leaks and are not:

    -- Icon not found: .../theme/colored/aitydrive-icon.png
    -- Icon not found: .../theme/colored/wizard_logo.png

`generate_theme` probes the legacy "ownbrander" layout (`theme/colored/`)
first and the full-theme layout (`theme/universal/`) second. We ship the
full theme, so the first probe misses and the second resolves - all four of
`aitydrive-icon.svg`, `wizard_logo.svg`, `wizard_logo_dark.svg` and
`wizard_footer_logo.svg` are in `overlay/common/theme/universal/` and none
of them printed a miss. There is no fallback to ownCloud artwork here.

    -- not found sidebar_icons_at_1024px .../1024-aitydrive-sidebar.png
    -- not found sidebar_icons_at_512px  .../512-aitydrive-sidebar.png

Both files exist and are genuinely 1024x1024 and 512x512 (checked). The
message is not in this tree at all - it comes from outside the materialised
source, so it is the Craft blueprint or ECM doing the `.icns` assembly.
UNVERIFIED and macOS-only: confirm the sidebar icon on the built `.app`
once the link succeeds, rather than theorising about it now.

## macOS shipped a DMG labelled 7.1.1 that contained 7.1.0 code (2026-09-04)

The first `build:macos` at the new Pin "built" the client in 20 seconds and
produced `aity-drive-7.1.1.37-macos-arm64.dmg`. It was 7.1.0 inside. The
only honest line in the log is easy to read past:

    *** owncloud/owncloud-client is up to date, nothing to do ***

This is the SAME trap the AppImage job already documents between its two
Environment legs, arriving by a different door: Craft's install DB lives in
`$HOME`, which SURVIVES between jobs on this shell runner, so a client
merged by an EARLIER JOB counts as installed no matter what the Pin, the
srcDir or the Environment now say. `--package` then archives whatever is
installed. Nothing warns, and every downstream name comes from the
materialised tree's `VERSION.cmake`, so the artifact, its checksum and the
version in its filename are all confidently wrong TOGETHER.

Fixed with the two resets build:appimage already uses: wipe the blueprint
build dir (`craft --get buildDir`) and pass `-i` (`--ignore-installed`) to
the build. Both are load-bearing - `-i` alone leaves a CMake cache pinning
`OEM_THEME_DIR` and the old source dir.

**Read a suspiciously fast macOS build as a bug, not as luck.** A real one
compiles 425 objects and takes minutes; anything near instant means Craft
skipped the work and the DMG is a lie. The same reasoning applies to any
future platform whose runner keeps `$HOME` between jobs; the SaaS Windows
VMs and the AppImage container are fresh each run and cannot hit it.

## The installer wore ownCloud's name, and OEM.cmake could not reach it (2026-09-14)

Raul installed the first Windows build and found ownCloud branding through
the whole installer. It is not a leak from our overlay - Craft never asks
CMake about any of this:

- craft-core's `PackagerBase.setDefaults` derives `productname` and
  `description` from `subinfo.displayName` / `subinfo.description`, which
  the ownCloud blueprint sets to "ownCloud" and "ownCloud Desktop Client".
- `createPackage` in that blueprint sets `company` to "ownCloud GmbH", and
  `setTargets` points `webpage` at github.com/owncloud/client.
- The NSIS template spends them where a user cannot miss them:
  `Name` (installer window), `Caption`, the Add/Remove Programs
  `DisplayName`, `Publisher`, `URLInfoAbout`, and the Start Menu shortcut.

`APPLICATION_NAME` and friends in OEM.cmake reach the BINARY and nothing
else. Only `appname` reads the environment (that is the blueprint's
`_get_env_vars`), and none of these are registered Craft options, so there
is no supported override to configure. `scripts/craft-blueprint-branding.sh`
rewrites the four literals into environment lookups inside the Craft prefix
- disposable, rebuilt from cache, and the same shape an upstream blueprint
PR would take - then reads `overlay/<env>/OEM.cmake` and writes the values
to `build/craft-branding.env` for the job to export.

Env lookups rather than baked-in literals ON PURPOSE: one patched prefix has
to serve both Environment builds, and on the Mac the prefix persists between
jobs. Baking staging's name in would have shipped it in the production
installer the same way the stale-install trap above ships old binaries.

The script refuses to be a silent no-op - if the blueprint stops matching it
exits non-zero rather than letting an ownCloud-branded installer through,
which is the `mac-sdk-quirks.sh` lesson applied ahead of time. Exercised
against the real blueprint (fresh, already-applied, drifted, missing root)
before it ever ran in CI.

**The installer also SHIPS a file named after the icon define.** NSIS writes
`@{iconname}` into the install directory and points the uninstall entry's
`DisplayIcon` at it, and the blueprint hardcodes
`buildDir/src/gui/owncloud.ico` - so `owncloud.ico` landed in Program Files
on every install. Found by extracting a built installer with `7z x`
(p7zip reads NSIS), which is the only way to see inside one: the whole NSIS
header is solid-LZMA, so `strings` finds NOTHING in any encoding, and a
grep for "owncloud" returning 0 proves only that the file is compressed.
The icon define now takes `APPLICATION_ICON_NAME` from the environment, and
the CI step that used to copy our .ico onto upstream's name is gone with it.

**The Windows runner has `python` but no `python3`, and every repo script
is written for Unix.** The PowerShell `python --version` in the preflight
proves nothing about this: the two have different PATH views, and the gap
only shows up inside a repo script. It bit twice in one afternoon, hours
apart - `craft-blueprint-branding.sh` 26 minutes into a job, then
`materialize.sh` at 8 minutes, the second time because a commit added a
`python3` call to a script that had always worked on Windows.

Defending inside each script does not scale: the next script someone writes
will assume `python3` like every other Unix script in the repo, and nobody
will think about Windows. So the preflight now COPIES `python.exe` to
`python3.exe` and asserts git-bash can resolve it, in the first seconds.
The runner environment is the anomaly; normalise it once.

Worth checking on a Bump: `subinfo.displayName`, `subinfo.description`,
`subinfo.webpage` and `defines["company"]` are the four literals. An upstream
PR making them env-driven (like `appname`) retires this script.

## The macos runner is a SHELL executor: nothing may assume a clean machine

GitLab wipes the PROJECT directory between jobs and nothing else. `$HOME` on
Raul's laptop persists, so every step that writes outside `$CI_PROJECT_DIR`
has to be written twice-runnable. The second `build:macos` run died on the
second line for exactly this reason:

    fatal: destination path '/Users/raul/craft/CraftMaster/CraftMaster'
    already exists and is not an empty directory

Two places are now hardened, and they fail in opposite ways:

- **The CraftMaster checkout** fails LOUDLY on the second run. Fixed by
  updating an existing checkout in place and only cloning when there is no
  usable git dir there.
- **`$HOME/craft/binaries`**, Craft's package destination, fails SILENTLY:
  the job used to `mv "$HOME"/craft/binaries/*` into `dist/`, so a previous
  run's `.dmg` would be collected, artifacted and eventually signed and
  notarised as if this pipeline had produced it. The directory is now emptied
  before packaging, and the collection step fails if `--package` produced
  nothing instead of silently shipping whatever was lying around. This one
  had never fired yet - it was waiting for the first run that got far enough
  to package twice.

The rest of the job is deliberately left alone: `materialize.sh` writes only
under the project dir, and Craft's own `--setup` / `--unshelve` / `--set` are
built for persistent CI workspaces. `scripts/mac-sdk-quirks.sh` is idempotent
by construction (it re-checks the linker and skips files it has already
marked).

When adding a step to `build:macos`, ask what it leaves behind in `$HOME` and
what happens when it finds that thing already there.

## macOS: `Finder got an error: AppleEvent timed out. (-1712)` (2026-08-30)

The run after the AGL fix compiled and linked all 425 objects and then died
in packaging. ownCloud's craft-core fork packages with `create-dmg`, which
drives FINDER over AppleScript to position the icons and set the window
background. That needs a logged-in Aqua session AND macOS Automation (TCC)
permission for the calling process; a GitLab LaunchAgent has neither
reliably - the TCC prompt has nobody to answer it, so the Apple event just
times out after the expensive part of the job is already done.

`scripts/mac-dmg-headless.sh` adds create-dmg's own `--skip-jenkins`, which
upstream documents as "skip Finder-prettifying AppleScript, useful in Sandbox
and non-GUI environments". The DMG still carries the app and the
`/Applications` drop link; what is lost is icon positioning and the
background image.

**Deliberately NOT fixed by granting Automation permission.** That would make
the build work only while somebody is logged in with Finder responsive, and
hang for five minutes when they are not. A release build must not depend on a
desktop session, and the cosmetics are worth strictly less than that.

**The better fix, when the window layout starts to matter:** KDE's craft-core
uses `dmgbuild` instead - pure Python, no Finder at all, and it keeps the
background and icon positions. Switching means replacing that packager's
`createPackage` wholesale, which is more than a quirk workaround deserves
today. The script already recognises the dmgbuild variant and no-ops on it,
so a craft-core bump that adopts it needs no further action here.

## The DMG shipped upstream's trademark in its FILENAME (2026-08-30)

The first successful macOS package produced:

    dist/macos-production/owncloud-client-HEAD-14-macos-clang-arm64.dmg

The `.app` inside was branded correctly all along - Craft names the PACKAGE
after the blueprint, and the macOS job moved it into `dist/` untouched while
the AppImage job had been renaming its output via `scripts/collect-binaries.sh`
since day one. meta/AGENTS.md allows no "owncloud" in anything we hand out,
and a filename is the first thing a customer sees.

`collect-binaries.sh` now handles both platforms and the macOS job uses it:

    aity-drive-7.1.0.<build>-macos-arm64.dmg (+ .sha256)

Two macOS specifics in there: the destination is overridable with
`COLLECT_DEST` because the macOS job writes to `dist/macos-<env>` rather than
`dist/<env>`, and checksums fall back to `shasum -a 256` because macOS has no
`sha256sum`. Both paths are exercised in the repo's history against a fake
Darwin PATH with no `sha256sum` present.

## Signing preflight, and why bundler could not find fastlane (2026-08-30)

`bundle install --quiet && bundle exec fastlane` failed with:

    bundler: command not found: fastlane
    Install missing gem executables with `bundle install`

after the client had built and the DMG had been packaged - i.e. at the most
expensive possible moment. The runner carries Homebrew ruby 4.0.6 alongside
user gems in `~/.gem/ruby/4.0.0`, and every invocation logs two rdoc versions
initialising over each other, so that environment is inconsistent before we
ask it for anything.

Two changes, and the second matters more than the first:

- `--quiet` is gone, because it hid what bundler actually did. If bundler
  cannot produce a runnable fastlane the script now PRINTS the ground truth
  (`bundle list`, `bundle config`, `gem env`, every `fastlane` on PATH) and
  then self-heals: fastlane on PATH if there is one, otherwise a
  `--user-install`. It only gives up after that, and says so.
- **`scripts/sign-macos.sh --preflight` runs FIRST in the job**, before
  `materialize.sh`. It checks the credential variables and resolves fastlane,
  then stops - none of which needs build output. A missing variable or broken
  gem now fails in seconds instead of after the build.

The general rule the third macOS iteration in a row taught: when a step near
the END of a long job depends only on things known at the START, check it at
the start. The desktop factory's build is ~6 minutes; the iOS one is far
worse.

## Signing: the keychain first, match only as a fallback (2026-08-30)

The run that got through build, DMG and match's git store ended with Apple
refusing:

    This request is forbidden for security reasons -
    This operation can only be performed by the Account Holder.

**An App Store Connect API key is not the Account Holder**, whatever role it
carries, and creating a Developer ID certificate is Account-Holder-only. No
retry helps and no keychain prompt is involved: that is an HTTP response from
Apple's portal. fastlane reaches the same conclusion by itself and prints
"Enabling match readonly mode" in every CI run.

The note in this file and in the checkpoint said "Developer ID is gated by
ROLE (Account Holder), not membership type - the individual Apple account can
do it today". True, and never the problem; what it omitted is that the
account holder has to be the one ASKING, which means Apple ID login with 2FA
from a Mac, not an API key from a runner.

So `sign-macos.sh` now looks in the KEYCHAIN first. Raul's Mac already holds
a `Developer ID Application: Raul Bag` certificate, and when an identity is
present the script needs no match store, no fastlane and no gems at all - it
just signs. `MACOS_SIGN_IDENTITY` overrides the search when several
identities exist. match remains as the fallback for a machine that holds no
certificate, and its lane is `readonly: true` permanently.

Consequences worth knowing:

- The credential requirements now split. Notarisation always needs
  `ASC_KEY_ID` / `ASC_ISSUER_ID` / `ASC_KEY_P8`; the match variables are
  required ONLY when a certificate has to be fetched. A machine with the
  certificate and the API key can sign and notarise with nothing else.
- **codesign needs the private KEY**, so macOS asks permission the first time
  a process that is not Xcode uses it. A LaunchAgent runner cannot answer
  that prompt unattended, and a Deny fails the job at signing. Allow it once
  for that keychain and it stops asking.
- `developer_id_certificate_bootstrap` exists for the day a second machine
  needs the certificate in the store. Certificates cap at 5 per account and
  revoking one invalidates everything already signed with it, so it is a
  once-ever command, not a refresh.

### While here: the runner's gem env is split

    USER INSTALLATION DIRECTORY: /Users/raul/.gem/ruby/4.0.0
    EXECUTABLE DIRECTORY:        /opt/homebrew/lib/ruby/gems/4.0.0/bin

which is why `bundle install` reports success and `bundle exec fastlane` then
cannot find the binary. The script puts the user gem bin dir on PATH before
trying anything, so the fallback installs fastlane at most once per machine
rather than once per invocation. On the keychain path it never runs at all.

### An Apple Distribution certificate is NOT a substitute (measured 2026-08-30)

The runner reported:

    identities this process can see:
      1) 5CEA2980... "Apple Distribution: Raul Bag (Z3C9R3AHZ8)"
         1 valid identities found
    keychains in its search list:
      "/Users/raul/Library/Keychains/login.keychain-db"
      "/Users/raul/Library/Keychains/fastlane_tmp_keychain-db"

So the runner's keychain visibility was never the problem - the login
keychain is in its search list and it can read it. The machine simply holds
the wrong TYPE of certificate:

- **Apple Development** signs builds for your own devices.
- **Apple Distribution** signs for the App Store. This is what the iOS
  Factory uses, and it is the one that was there.
- **Developer ID Application** is the only one that can be NOTARISED and the
  only one Gatekeeper accepts for a download outside the App Store.

Signing the DMG with the Distribution certificate would be worse than
shipping it unsigned: it would look signed and fail to open on every Mac but
this one. The script deliberately refuses and says why, rather than picking
whatever identity it finds.

Creating the right one is Account-Holder-only, so it is a human step either
way. Xcode (Settings > Accounts > Manage Certificates > + > Developer ID
Application) puts it in the login keychain, where the runner will find it
immediately. `developer_id_certificate_bootstrap` does the same AND pushes it
to the match store, which is what a second machine or a different runner
would need later.

### An empty match store must not fail the build (2026-09-04)

With no certificate in the keychain the script fell through to match, match
is `readonly: true` permanently and the store is empty, so fastlane crashed
the job:

    [!] No code signing identity found and cannot create a new one
        because you enabled `readonly`

There is no retry out of that: only the Account Holder can create the
certificate, and not from a runner. So this is now the same outcome as
absent credentials - say LOUDLY that the artifact is unsigned and
unnotarised, and exit 0. The build itself was fine; failing the job only
hid a usable DMG behind a red pipeline. The rule the script still keeps is
"never a QUIETLY unsigned artifact", not "never an unsigned artifact".

Unlike Windows signing (deferred on cost, see the Windows section), macOS
signing costs nothing extra - the Apple account is already paid for. It is
blocked purely on a two-minute human step at the Mac, and it matters more
than on Windows: Gatekeeper REFUSES an unsigned, unnotarised download on
another Mac, where SmartScreen only warns.

## Windows: the first green run (2026-09-02, job 16253630690)

Seven plays got there, each failure one layer deeper - the expected pattern
for a first Craft run on a new platform. What the SaaS runner
(`saas-windows-medium-amd64`) actually is, measured not assumed:

- VS 2022 Build Tools 17.14 (VC x64 present - the vswhere preflight passes),
  Python 3.13 on PATH, chocolatey present.
- **Its git is MinGit at `C:\Git`** (cmd/etc/mingw64/usr, no bash.exe
  anywhere) and there is NO Git for Windows under `Program Files`. The
  preflight resolves bash by deriving the install root from `git
  --exec-path`, probing known spots, and `choco install -y git` only when
  every probe misses (about a minute). Never `Get-Command bash`: that can
  find WSL's `System32\bash.exe`, which has no distro on a CI image.
- **Jobs run under Windows PowerShell 5.1, not PowerShell Core.**
  `$IsWindows` is NULL there. craft.ps1 used it and took the unix branch;
  worse, the failure was non-terminating, `$LASTEXITCODE` stayed stale at 0,
  and craft.ps1 exited 0 having done NOTHING - every craft step no-opped and
  the job only died at collection, which is the most expensive way to learn
  it. Branch on `$env:OS -eq 'Windows_NT'` and exit explicitly.
- **Craft derives patch.exe/sed.exe from the first git on PATH.**
  `dev-utils/git` goes virtual for any system git >= 2.27 and `locateGit()`
  is `findApplication("git")`; the patch/sed blueprints then take
  `<gitdir>\..\usr\bin\*.exe` (verified in craft-core
  `blueprints/dev-utils/_windows/{git,patch}`). MinGit qualifies on version
  and lacks both tools, so kshimgen failed the bootstrap at
  `dev-utils/patch`. The preflight puts full Git for Windows' `cmd` dir
  first on PATH and asserts both tools exist BEFORE anything is built.
- **The blueprint's NSIS icon hardcode is FATAL on Windows, not cosmetic.**
  `createPackage` pins `<buildDir>/src/gui/owncloud.ico`; a branded build
  writes `$APPLICATION_ICON_NAME.ico`, and makensis ABORTS on the missing
  file - after the whole client has compiled. The job copies the branded
  .ico to the hardcoded name between build and `--package` (the name never
  leaves the build dir; the installer carries the branded artwork). The
  real fix stays an upstream blueprint PR (env-var lookup like appname).
- **`interruptible: true` + purchased minutes is money on fire.** A
  docs-sized push to main auto-canceled the first real run 10 minutes in.
  `build:windows` is now `interruptible: false`, same reasoning as macOS.
- **Craft's package step drops its binary-cache machinery beside the
  installer**: `owncloud-client-HEAD-<n>-*.7z` (the raw image archive) plus
  `manifest.json`. The collector now swaps the `owncloud-client` prefix for
  the branded executable name on every ride-along, on all platforms - the
  first green run shipped that .7z into dist/ under the trademark name.
- Timing of the green run: ~9 min to the client build's first compile
  (bootstrap + Qt from binary cache), 476 objects in ~35 min, package +
  NSIS ~3 min, 61 min total. The 2 vCPU runner is slow but nowhere near
  the 3h timeout.
- The wget Craft bootstraps with cannot verify files.kde.org's Sectigo
  chain and fails; Craft falls back to System32 curl.exe and continues.
  Noise, not a defect - do not chase it in a failed log.

Still open after the green run:

- **Signing: DEFERRED on purpose (decision 2026-09-04), not pending.** No
  Azure Artifact Signing subscription is being bought yet; revisit at
  roughly 5-10k users. `sign:windows` stays the loud no-op and the
  Jsign-on-Linux shape is unchanged, so arming it later is only the
  `AZURE_*` variables plus the implementation (runbook
  `../meta/docs/runbooks/publisher-accounts.md` section 4).

  What we accept until then, so nobody re-argues it: an unsigned installer
  shows the SmartScreen "Windows protected your PC" wall (More info ->
  Run anyway) and Edge flags the download, and enterprise AppLocker/WDAC
  policies that block unsigned executables will refuse it outright with no
  click-through. Fine for staff and pilot testing, NOT fine for a public
  promote - the first customer-facing Windows release is the real gate.

  Why the price is what it is: since the 2023 CA/Browser rules an OV
  certificate needs its key on an HSM or hardware token (300-500 USD/year
  plus a token that does not fit CI), so Azure Trusted Signing at ~10
  USD/month is the cheapest way to sign as Aity. SignPath Foundation is
  free but signs OSS as "SignPath Foundation", which is the wrong
  publisher on our own product.
- **Real-hardware testing**: the .exe installer has never been executed on
  a real Windows machine - install, login against staging, sync, uninstall
  are all unproven. Needs a human with a Windows box (or the Harvester
  Windows VM) once a staging-Environment installer exists.
- ~~The staging Environment leg~~ GREEN the same day (job 16255259217,
  60 min): `dist/windows-staging/aity-drive-staging-7.1.0.33-windows-x86_64.exe`
  (+ .sha256), branded icon and renamed ride-alongs confirmed in CI.
- **`glab api ... /play --field 'job_variables_attributes[][key]=...'` does
  NOT send the variable.** The job runs with the yml default and nothing
  warns - that is how one staging request built production a second time.
  `build:windows` no longer depends on this (2026-09-14: it is a
  `parallel: matrix` over `WIN_ENV`, like `build:macos`, so each Environment
  is its own manual job), but the API behaviour is unchanged for anything
  else. To pass a variable at all, put it on the PIPELINE
  (`POST /projects/:id/pipeline` with
  `{"ref":"main","variables":[{"key":"...","value":"..."}]}`) - pipeline
  variables outrank yml job variables - and confirm it took from the trace
  within the first minutes, never from the play response.

## macOS signing and notarisation, the working shape (2026-09-11)

First notarised build: `aity-drive-7.1.1.43-macos-arm64.dmg`, job
16443227040, Apple verdict Accepted, stapled, opened on Raul's Mac with no
Gatekeeper dialog. What it took, in the order the failures appeared:

1. **Only the Account Holder can create a Developer ID certificate**, and an
   App Store Connect API key is never the Account Holder. CI cannot mint it;
   `match` is readonly for good. Raul created it in Xcode after the account
   became an organisation, and `sign-macos.sh` finds it in the login
   keychain. An `Apple Distribution` certificate (the iOS one) is NOT a
   substitute - the notary service rejects it.
2. **Signing the DMG alone is worthless.** The notary service checks every
   Mach-O inside. Craft's `CodeSigning/Enabled` does the bundle signing
   properly, so it is on for the macOS target in `ci/craft-override.ini`.
3. **`MacCustomSignCommand` is called for BOTH the `.app` and the `.dmg`**,
   and it has to be a custom command: Craft's own package signer ends with
   `spctl -a -t open`, which rejects any Developer ID DMG that is not
   notarised yet, and its notarisation wants Apple ID + app-specific password
   rather than our API key. So `sign-macos.sh --sign <path>` dispatches on
   the extension.
4. **`codesign --deep` never descends into `Contents/Resources`**, and Qt
   keeps its QML plugins there. Apple named three of them. Every loose Mach-O
   is signed individually first, then `--deep` for the nested bundles.
5. **`notarytool submit --wait` exits 0 whatever the verdict.** The script
   greps `status: Accepted` and on anything else prints `notarytool log`,
   which names each offending file - that log is how item 4 was found. Craft
   also swallows the custom command's output, so the script traces itself to
   `sign-macos.log`, printed by the job when `--package` fails.
6. **The bundle is named after `APPLICATION_EXECUTABLE`**, so the first build
   landed as `aity-drive.app` (upstream ships `owncloud.app`). On APPLE the
   OEM.cmake now sets the executable to the display name, and the macOS job
   derives `APPLICATION_EXECUTABLE`/`SHORTNAME` from the same OEM.cmake.

Still open on this path: the Developer ID certificate exists only in that
one login keychain (exported to Raul's password manager; not yet in the
match store), Sparkle update-feed keys, and adding the macOS DMG to the
GitHub release jobs - `publish:staging-prerelease` only knows the Linux
artifacts today.
