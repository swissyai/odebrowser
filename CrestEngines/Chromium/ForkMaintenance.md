# Maintaining Ode's Chromium fork

The fork is the pinned recipe and patch set in this repository. `~/Dev/CrestChromium` is its
durable build workspace. A separate Git repository is unnecessary while the
Chromium host and Ode's C ABI evolve together. No product code belongs only in
the expanded Chromium tree: make changes in the overlay or patch set first.

## Build workspace

Install Python 3.11 or newer, Go, Xcode and its Metal toolchain. Retain the macOS
SDK named by `performanceInputs.macSDKVersion` in `source.lock.json`. Use one
tools environment and one source/output directory per pinned upstream recipe:

```sh
python3 -m venv ~/Dev/CrestChromium/tools
~/Dev/CrestChromium/tools/bin/python -m pip install ninja==1.13.0
export PATH="$HOME/Dev/CrestChromium/tools/bin:/opt/homebrew/bin:$PATH"
python Scripts/control-plane/chromium-fork.py status
python Scripts/control-plane/chromium-fork.py build \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
```

The command verifies upstream pins, prepares missing source, applies Ode's
host, configures the performance build, compiles, and checks JavaScript execution
in a headless browser with a temporary profile. It does not use installed Ode
or personal browser state. This smoke check covers engine startup and rendering;
native window, Space, input, extension, and persistence acceptance remains part
of approving the Chromium product for stable distribution.

The workspace contains `sources/<preparation-key>/src`, a `downloads` cache,
`profiles`, `tools`, and the Actions runner. A new preparation key gets its own
directory. Updates, preparation, builds and adoption never automatically prune
older workspaces or engines, even on failure or interruption. Adoption moves
the source you explicitly select. Changes that keep the same preparation key
can still rebuild the active output in place.

Plan disk space for every retained source tree and build, including incomplete
preparations such as `src.partial`. Fresh preparation requires 50 GiB free and
compilation reserves 15 GiB by default. These checks do not cap total usage.
Low space stops the operation. Cleanup is a separate maintenance decision.

To adopt an existing prepared source/build directory on the same volume:

```sh
python Scripts/control-plane/chromium-fork.py adopt --source /path/to/chromium/src
```

Supply a real, unmanaged directory on the destination volume, separate from
the checkout and workspace. Adoption verifies the source version, Ode's build
patches and the installed host. It moves the directory once, leaves a
compatibility link at the old path and writes `prepared.json` last. Keep using
the managed command for that build. Never pass the compatibility link or a
different preparation's source back to `adopt`.

### When ownership is uncertain

Before locking and again under the lock, the workspace command checks both
the selected tree and links back into it from sibling preparations. Reuse
requires the full preparation key in the marker, real source and output
directories, and regular `gn` and `args.gn` files. It rejects linked managed
files, including hard links at inspected file targets. SDK links beneath
`out/CrestBaseline/xcode_links/crest` remain supported. The directories
leading to those links must be real. A valid same-key rebuild can still change
files in place.

If a check fails, stop all writers and inspect the reported paths and full
keys together. Leave the trees, links, markers and receipts intact. A missing
marker, a partial source, a pending metadata write or an occupied adoption
destination needs separate recovery review. A broken sibling link can also
block a build. The command does not repair existing layouts. An interruption
after the move may leave the source at the destination without a marker.

The lock coordinates participating commands in one workspace. Stop older
checkouts, direct scripts and Ninja jobs first. Rechecking paths narrows races
but cannot prevent another writer replacing a path between check and use.
The reverse check covers known overlays, copied headers, patch inputs and
destinations recorded in sibling host metadata. Keep those records readable
and their paths relative. The scan is bounded. It cannot cover every external
link, mount, generated path or writer.

### Local build evidence

Use the workspace command for every managed mutation, including through an
adoption link. Direct preparation takes a fresh unmanaged source and a separate
cache. Direct host installation, configuration and compilation are for
unmanaged trees. The managed command passes a held workspace lock to its
writers. Verification alone does not start a generation. Preparation and
adoption require an empty reservation with no prior build evidence.

Before changing a prepared tree, the managed build installs a fresh
`build-generation.json` in that preparation. An earlier `build-receipt.json`
cannot authorize a different generation. Failure leaves the previous receipt
stale. After stopping all writers, a new build can start a fresh generation.
If a metadata or download partial remains, stop for inspection. The tools
do not promote, delete or repair interrupted evidence. A surviving compiler
can outlive its wrapper. File sync and atomic replacement do not establish
power-loss durability.

The completed receipt binds the generation, full preparation and engine keys,
source path, build commit, ARM64 recipe and GN arguments to a deterministic
digest of the entire application before and after the smoke check. The digest
includes paths, kinds, modes, regular-file lengths and bytes, empty directories
and literal internal links. It excludes timestamps, ownership and Darwin's
machine-assigned `com.apple.provenance`. Other extended attributes, resource
forks, ambiguous names, special files, hard-linked files, dangling links,
cycles and links leaving the bundle stop verification.

Keep older preparations and historical `last-build.json` intact. Neither
legacy evidence nor an application directory substitutes for a matching
generation and receipt. This evidence is local and unsigned.

Publication requires the canonical managed source and an existing workspace
lock. The publisher checks the exact generation, receipt, build inputs and
bundle. It extracts its new archive into a private temporary directory and
compares the whole bundle again. An upstream update also binds the build
base to the single child commit that records the update.

Discovery requires a published release with one archive, checksum and
provenance file. The release description binds a canonical digest of the
provenance, including the generation, preparation and engine keys, GN digest,
ARM64 bundle manifest and archive digest. The local source path stays private.
Provider asset IDs, sizes and digests must match. A historical release, a
conflicting draft or an interrupted upload requires inspection. Do not
resume, overwrite, or manufacture evidence for it.

Discovery checks metadata only. It cannot authenticate an unsigned producer
or establish the bytes of a local cache entry or packaged app. Keep
distribution disabled until those paths verify the same output and the real
provider, bundle and runtime have been independently tested.

## Source and toolchains

The engine is plain Chromium from Google's official source archive,
`chromium-<version>-lite.tar.xz`, whose SHA-256 the lock pins from the published
manifest. Preparation applies no third-party patch set, prunes nothing and
substitutes no domains.

The archive is exported on Linux and carries none of the Mac toolchains. Its own
`DEPS` pins each Google Storage object Chromium's build fetches, with a SHA-256,
so preparation evaluates `DEPS` for an Apple Silicon host and fetches only the
dependencies the lock lists: Chromium's clang and Rust toolchains, the Mac
libclang, and Node. Those are the compilers Chrome itself is built with. `DEPS`
names the build's Python, esbuild and the TypeScript compiler only by CIPD
version tag, so the lock pins each package's instance digest; an update resolves
new digests from the new archive's `DEPS`. Downloads are cached in `downloads`
by digest.

`odePatches` in the lock are build adjustments applied at preparation: DWARF
unwinding for the development preset's Apple-linked framework and V8 snapshot
generator. The performance preset links with LLD and does not use them.

## Upstream updates

```sh
python Scripts/control-plane/chromium-fork.py check-upstream
python Scripts/control-plane/chromium-fork.py update \
  --version 156.0.8078.80 \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
```

Use a real newer version reported by `check-upstream`; the version above
illustrates the syntax. Updates follow Chrome's own releases: `fork.json` names
the chromiumdash channel and platform, Extended Stable on Mac (8-week major
milestones with full upstream security updates). The source archive appears
a few hours after a release; until then an update reports that it isn't
published yet. Start updates from a clean Ode checkout. The updater pins the
archive checksum, resolves the CIPD tools and the PGO profile the new source
names and refreshes host hashes only after every Ode patch applies without fuzz.
On preparation failure it restores only metadata it replaced, while the
original workspace, lock, checkout and expected file contents still match.
Each replacement is atomic individually. An interrupted staging write, a
changed file or uncertain ownership can stop rollback between files. In that
case leave both JSON files and any temporary files in place for inspection.
Do not assume the checkout has returned to its original revision. Build
failures leave the candidate available for inspection. New milestones need
`--allow-major` here, and each needs the request review below. The schedule
builds a new milestone for review once the pinned one has no newer fix, but it
ships only when its PR is merged. `fork.json.automaticMajorUpdates` can also let
milestone updates release automatically.

## Ode's patches

`Patches/series` lists the patches applied over the overlay, in order. A file
may appear in more than one; each later patch applies to the earlier ones'
result, and `host-inputs.json` records each file's hash before the first and
after the last. Every patch states its reason in its header.

| Patch | What it does |
| --- | --- |
| `native-host.patch` | Ode's native window, pages, engine binding and the integrations the README describes. |
| `google-request-allowlist.patch` | Hooks the network service so the browser's own requests reach Google only for the services below. |
| `component-updater-services.patch` | Registers only the CRLSet, PKI metadata (Certificate Transparency logs, pins and Chrome Root Store) and file types for download warnings; Widevine is not registered. |
| `update-pings-off.patch` | Removes the active-day and roll-call counters from component and extension update checks, and the install and update event pings. |
| `autofill-crowdsourcing-off.patch` | Autofill sends no form signatures or field votes to content-autofill.googleapis.com. |
| `gaia-list-accounts-off.patch` | The browser never sends google.com cookies to `/ListAccounts` on a cookie change. |
| `network-time-off.patch` | No time queries to Google. |
| `intranet-redirect-detector-off.patch` | Never starts the intranet redirect detector, whose probes of random hostnames served only the omnibox. |
| `web-push-off.patch` | `PushManager.subscribe()` fails at once instead of registering with Google's GCM, which issues a persistent device identity. |
| `privacy-defaults.patch` | Starting values: Related Website Sets off, Safe Browsing off, `<a ping>` off, no network prediction, no alternate error pages or search suggestions, no Chromium password, address or card saving, no `canMakePayment`, and WebRTC limited to the default route's public address. Third-party cookies keep Chromium's default: allowed, and blocked in private windows. Chromium applies that block only to its primary incognito profile, and each Ode private window has its own off-the-record profile, so the patch treats every off-the-record profile as incognito for cookie controls. |
| `safe-browsing-reports-off.patch` | Whatever the Safe Browsing setting, no download pings, extended reporting, enhanced protection, client-side phishing reports or SCT auditing. |
| `certificate-transparency-enforced.patch` | Enforces Certificate Transparency, which Chromium does only in Google Chrome builds. |
| `manifest-v2-extensions.patch` | Keeps Manifest V2 extensions loading, without deprecation warnings. |
| `content-filter.patch` | Puts each Ode page's requests through the core's content filter, which blocks ads and trackers from the enabled filter lists, wires Chromium's `js_injection` renderer component in so each page runs the filter's scriptlets as its documents start, and gives Ode's content bridge user style sheets for its hiding rules, which the page can't read or override. |
| `navigation-keeps-last-frame.patch` | Retains the last composited frame across navigations in `BrowserCompositorMac` to avoid white flashes while the next page paints. |

`network-time-off`, `intranet-redirect-detector-off`, most of
`privacy-defaults`, `certificate-transparency-enforced` and
`manifest-v2-extensions` are adapted from ungoogled-chromium, whose BSD-3-Clause
license is retained in the repository's `ThirdParty/Chromium-LICENSE.txt`. The defaults keep the
values Ode's earlier ungoogled engine had, so a person's settings don't change.

Already off in a Chromium build, and checked again at each milestone: metrics
and crash upload (no consent, no UI), the variations seed (fetched only with
`--variations-server-url`), domain reliability (needs metrics consent), RLZ
(Chrome only), sign-in and sync (no OAuth client), the Optimization Guide and
on-device AI (no consent, no components), translation (Ode translates pages
itself), the Privacy Sandbox ad APIs, and the hangout services extension.

## Browser requests to Google

`Overlay/services/network/crest_request_policy.cc` decides each request in the
network service, redirects included. A request is allowed when its host isn't
Google's, when a renderer made it (a page, worker or extension), or when its
traffic annotation is one a page or the person directs: a navigation, a
download, a worker script, developer tools, and the network's own certificate,
DNS and proxy work. Otherwise a request to Google needs a service entry naming
its annotation and host, and fails with `ERR_BLOCKED_BY_CLIENT` without one.
The list fails closed: a request a later Chromium adds is blocked until it is
reviewed.

The services are the component updater (`update_client`) for
update.googleapis.com and its download hosts, extension update checks and
packages (`extension_manifest_fetcher`, `extension_crx_fetcher`,
`content_hash_verification_job`) for clients2.google.com and its download
hosts, and Ode's own Web Store download (`crest_web_store_download`).

Review the list at every milestone update:

1. Compare `tools/traffic_annotation/summary/annotations.xml` in the new source
   with the pinned one. List the IDs added and removed.
2. Read each added annotation's `semantics` in its source file: who sends it,
   when, what data, and its `destination`.
3. An annotation for a request a page or the person directs joins `kDirected`.
   One for a Google service Ode needs joins `kServices` with the hosts it
   uses, and its reason in the comment beside it. Leave every other one out,
   which blocks it.
4. Remove entries for annotations Chromium removed.
5. In the review build, capture a NetLog over startup, ten idle minutes, a
   Chrome Web Store install, an extension update check and a few page loads.
   Every host the browser contacted outside page loads must be on the list, and
   the log must show no other request to a Google host.

## Certificate trust

The component updater keeps the CRLSet, the Certificate Transparency log list
and the Chrome Root Store current. Until the first update arrives, the engine
uses the blocklist, root store and log list compiled into its source. Chromium
stops enforcing Certificate Transparency 70 days after the built-in log list's
date, which the component update replaces.

`native-host.patch` carries upstream distrust changes the pinned source does not
yet contain, copied hunk for hunk from Chromium:

| Files | Change | Upstream |
| --- | --- | --- |
| `net/data/ssl/chrome_root_store/root_store.textproto`, `root_store.certs` | Removes emSign ECC Root CA - G3 | Chrome Root Store version 43, Chromium `8793082f793c` |

The root store keeps its pinned version number. Once an upstream release
contains a change, its hunks no longer apply and the update stops there: remove
those sections from the host patch and refresh the host inputs.

## Safe Browsing

Safe Browsing is compiled in and off. Its list updates need a Google API key,
which Ode doesn't have, and the request list blocks every Safe Browsing host.
Download checks, extended reporting, enhanced protection's real-time lookups,
client-side phishing reports and SCT auditing send page, download or
certificate details to Google; `safe-browsing-reports-off.patch` turns them off
in code, whatever the setting, and the request list blocks them too. Turning
Safe Browsing on later takes a key and service entries for the list-update
annotations (`safe_browsing_v4_update` or `safe_browsing_v5_update`) only.

## Protected video

The engine is built without Widevine (`enable_widevine` is false in
`source.lock.json`) and the component updater does not install it, so Chromium
plays no Widevine-protected video. The core's `ProtectedMediaService` names
Netflix, Disney+, Max and Prime Video, and their sites open in WebKit, which
plays FairPlay, unless the person chose an engine for the site. A page that
asks for a key system Chromium lacks, such as Widevine or PlayReady, moves to
WebKit through `ProtectedMediaUnavailable`.

## GitHub Actions

This section and the two after it describe upstream Crest's engine and release
workflows. Ode does not run them; it packages the engine they publish with
`Scripts/release-ode.sh`, as [Distribution](../../Documentation/Distribution.md)
describes.

Install the repository-scoped runner on the build Mac:

```sh
python Scripts/control-plane/install-chromium-runner.py
```

This verifies GitHub's runner archive checksum and installs a user LaunchAgent
with the `crest-chromium` label. It starts at login; the Mac must remain awake and
online to accept builds. Use `~/Dev/CrestChromium/runner/svc.sh stop` and `start`
from that directory to control it. Signing keys stay in the existing release
environment. The maintenance workflow has no pull-request trigger; never run
untrusted pull-request code on this persistent personal Mac.

Configure these repository variables:

| Variable | Purpose |
| --- | --- |
| `CHROMIUM_WORKSPACE` | Absolute persistent workspace path on the Mac |
| `CHROMIUM_SDK` | Absolute path to the SDK pinned by the source lock |
| `CHROMIUM_BUILD_JOBS` | Compiler parallelism, default 4 |
| `CHROMIUM_CI_ENABLED` | `true` allows manual and scheduled engine builds |
| `CHROMIUM_UPSTREAM_ENABLED` | `true` builds new upstream releases every six hours and opens a PR for each |
| `CHROMIUM_AUTO_RELEASE` | `true` permits successful updates to merge and publish experimental |

The workflow must be present on the default branch for its schedule to run. Its
`fork.json` integration branch must also contain the maintenance scripts. Use the
Actions UI or `gh workflow run chromium.yml --ref <workflow-branch> -f operation=check`
to check upstream. `operation=build` builds and publishes the pinned engine;
`operation=update` builds a released update and opens a PR. `upstream_version` can
select a specific release, and `allow_major=true` allows manual milestone review.
The repository must allow Actions to create pull requests, and automatic merging
must be enabled before automatic experimental publication can merge update PRs.

An update PR contains the new pins, host hashes, a patch version increment, and
a release-note entry. Its engine is published before the branch is pushed.
App release jobs consume only the artifact whose engine key matches their own
source. No signing job reads a mutable local build directory.

## Publishing experimental builds

Enable `CHROMIUM_CI_ENABLED=true` after registering the Mac, then publish the
experimental branch with its own workflow definition:

```sh
gh workflow run experimental-release.yml --ref chromium-control-plane \
  -f source_ref=chromium-control-plane
```

The release resolves the branch to one commit. The reusable `Ensure Chromium
engine` workflow checks for its published engine, including the full input key,
archive, and checksum. If missing, it builds and publishes that engine on the
Mac. An existing artifact skips the Mac entirely. The signing job then downloads
that engine, verifies its checksum, builds the native core and UI from the
same commit, and signs and notarizes the installer. It publishes the
experimental feed and its `-webkit` twin, which offers the same installer.

## Enabling automatic upstream releases

Keep `CHROMIUM_UPSTREAM_ENABLED=false` and `CHROMIUM_AUTO_RELEASE=false` during
initial setup. Manual upstream updates can still build a candidate for review.
The six-hour schedule runs from `chromium.yml` on the default branch and updates
the integration branch named in `fork.json`. Every run reports the newest
upstream release and why it did or did not build it.

Set `CHROMIUM_UPSTREAM_ENABLED=true` to build new releases and open a PR for
each. A release gets one PR; later commits on the integration branch do not
rebuild it, and a closed PR stays closed. While an update PR is open, the
schedule waits for it instead of building the next release. Check out the PR branch and run
`Scripts/install-local-macos-release.sh` to try its published engine; merging
publishes Development. Set `CHROMIUM_AUTO_RELEASE=true` when those updates may
also merge and ship to Development on their own. Automation uses normal PR merge
rules. It checks the PR head has
not changed, then explicitly dispatches the experimental release at the merged
commit. Publication fails if the branch moves again before release preflight.
New milestones still wait for a merge unless `automaticMajorUpdates` is enabled.

Stable and development Chromium releases need a separate readiness decision and
implementation. Changing `automaticChannel` to either one fails the current gate.

Turn `CHROMIUM_AUTO_RELEASE=false` to stop future automatic publication, or
`CHROMIUM_CI_ENABLED=false` to stop new engine builds. Cancel a running workflow
separately if it must stop immediately. Failed or conflicting updates keep the
previous appcast in service. To roll back an engine, restore its reviewed pins
in a new patch-version commit and publish a newer app build; do not replace an
existing engine artifact or decrease the Sparkle build number. Toggle values
apply to newly started runs; cancel an in-progress run to stop it immediately.
