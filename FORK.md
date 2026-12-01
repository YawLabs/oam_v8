# oam_v8

oam_v8 is oam's hard fork of [rusty_v8](https://github.com/denoland/rusty_v8),
the Rust bindings to V8 written by the Deno authors. It is a plain repository
(not a GitHub fork object) and does not track upstream automatically.

## Origin

* Upstream: https://github.com/denoland/rusty_v8 (also mirrored as
  YawLabs/rusty_v8, whose releases oam's prebuilt mirror serves).
* Version: tag `v150.0.0`, commit `7e2d4a2ed643a67e5b49d48e56aea66341e9dd15`.
* The import commit's tree is identical to that commit's tree
  (`6f0ea45dd9fa08cd23fbf21e2e0b45e27c30b842`). Submodules are recorded as
  gitlinks at the pinned commits; no submodule contents are vendored. (The
  `v8` and `build` gitlinks were moved afterwards to tree-identical YawLabs
  commits; see "Submodules" below.)
* License: MIT, Copyright the Deno authors. `LICENSE` is kept as-is, and so
  are the per-file copyright headers and the package `authors`. Changes made
  here are released under the same license.

## What changed from upstream

1. `build.rs`: the `deno eval --allow-net --allow-write` downloader is gone.
   Upstream ran it first whenever a `deno` binary was on PATH; downloads now
   go through `tools/download_file.py` (python), then `curl`.
2. `build.rs`: no default prebuilt origin. Upstream fell back to
   `https://github.com/denoland/rusty_v8/releases/download`. A prebuilt build
   (no `V8_FROM_SOURCE`) must now name its origin:
   * the static library: `RUSTY_V8_ARCHIVE` (a path or URL of the archive
     itself) or `RUSTY_V8_MIRROR` (a base URL laid out like a rusty_v8
     release, `{base}/v{version}/{lib}.gz`);
   * the generated binding (`src_binding_*.rs`): `RUSTY_V8_MIRROR`, or
     `RUSTY_V8_SRC_BINDING_PATH` for a local copy. `RUSTY_V8_ARCHIVE` never
     covers the binding, and a file in the crate's `gen/` directory (where
     upstream's crates.io package shipped those files; empty here) is never
     used, so a stale leftover cannot stand in for the binding. The binding
     is written under the build script's `OUT_DIR`, never into the source
     tree, so a build never dirties the checkout and target dirs never share
     the file.
   With neither, the build script panics naming the variables. The
   `RUSTY_V8_*` names are kept because oam's build and release scripts set
   them.
3. Identity: the package is `oam_v8`, its library target is still `v8` (so
   dependents keep writing `use v8::...` and depend on it as
   `v8 = { package = "oam_v8", ... }`), `repository` points at
   YawLabs/oam_v8, and the version is `150.<V8 patch>.0` (`150` = the
   rusty_v8 base, the middle number = the V8 patch level, e.g. `150.89.0`
   for V8 15.0.245.89). There is no `publish = false`: oam's cargo-about
   configuration ignores unpublishable crates, which would drop oam_v8's MIT
   notice from oam's attribution. Cargo keys profile overrides and
   `cargo clean -p` / `cargo update -p` on the package name, so dependents
   write `[profile.dev.package.oam_v8]` (the build script's ASAN abort hint
   says so) and `-p oam_v8`, not `v8`. The V8 embedder string is `-oam`
   instead of `-rusty`; it only reaches libraries built from source here --
   the v150.0.0 prebuilts on the YawLabs/rusty_v8 mirror are upstream's and
   still report `-rusty`.
4. Build-script metadata: `links = "oam_v8"`, and the build script emits
   `cargo:icu_version` / `cargo:unicode_version` on every build path, read
   from `U_ICU_VERSION` (third_party/icu/source/common/unicode/uvernum.h) and
   `U_UNICODE_VERSION` (.../unicode/uchar.h). A direct dependent's build
   script reads them as `DEP_OAM_V8_ICU_VERSION` / `DEP_OAM_V8_UNICODE_VERSION`
   (oam's `process.versions.icu` / `unicode`). The `third_party/icu`
   submodule must therefore be checked out even for a prebuilt build; without
   it the build script panics instead of guessing. The values describe the
   pinned ICU submodule, which the published prebuilt is built from; the
   build script also checks that the `U_ICU_VERSION` major matches the ICU
   symbol suffix the crate links (`udata_setCommonData_<major>` in
   `src/icu.rs`, `U_ICU_VERSION_SUFFIX` in uvernum.h) and panics on a
   mismatch.

## Submodules: v8 and build come from YawLabs

Upstream v150.0.0 pins Deno's forks for two submodules. Here they point at
YawLabs repositories:

| path    | repository (branch)                                       | commit       | tree         | based on |
|---------|-----------------------------------------------------------|--------------|--------------|----------|
| `v8`    | https://github.com/YawLabs/v8.git (`oam/15.0.245.89`)     | `67b351d4834a5d0826801c6f906a49676c9e8493` | `46a857abaa75ce72c1e348c19f8ad146d739712d` | V8 15.0.245.89 + Deno's four patches |
| `build` | https://github.com/YawLabs/chromium_build.git (`oam/v150.0.0`) | `b0b840cc6cf2648f15f8a6f7849f983811f843d4` | `1bf3b4f1de7e5e27e5934b71a0a4f0e819507b39` | tree-identical to denoland/chromium_build `2aeedfc1aae7eca3852cfe921657bc62330baaf9` |

**V8 15.0.245.89.** Upstream v150.0.0 pins V8 15.0.245.2 (denoland/v8
`ac1e23989121713ca642f6650b34deff7b686896`). The first YawLabs/v8 import,
branch `oam/15.0.245.2` (`fc58aa36fdde605f33fedd11ee0ef17eeab84861`, tree
`ff06e1a909291763a6f8526b44079551f037246a`), was tree-identical to that pin:
upstream V8 15.0.245.2 plus Deno's four patches as plain commits. The pin is
now `oam/15.0.245.89`: upstream V8 15.0.245.89, i.e. 15.0.245.2 plus 180
upstream backports (mostly security fixes), with the same four Deno patches
on top, unchanged (identical patch-id
`2ae1a635209dcbe4088ed1f0341b5473ca148808`). V8 15.0.245.89's DEPS moves
nothing the other submodules here provide, so they stay at upstream
v150.0.0's pins. YawLabs/chromium_build is a plain copy; its tree equality
was checked by fetching both commits (depth 1) into a scratch repository and
comparing `git rev-parse <sha>^{tree}`.

The other 18 submodules are YawLabs mirrors of the Chromium / LLVM /
third-party upstreams rusty_v8 v150.0.0 pins, at the same commits.

All 20 submodule repositories, and this one, are public: a recursive clone
(or a cargo git dependency on this crate) needs no GitHub credentials.

Prebuilt static libraries and generated bindings are published as releases
of this repository (YawLabs/oam_v8), tagged `v<package version>`. They are
built by `scripts/build-v8.sh` (one triple per host; `--preflight` checks a
host and checkout through `gn gen`) from toolchains in the public
YawLabs/oam-toolchain-blobs store, and published by
`scripts/publish-release.sh`; docs/release-v8.md is the procedure,
docs/provenance.schema.md and docs/reproducibility.md its references.

## Plan

* Phase 1 (done): YawLabs/v8 and YawLabs/chromium_build, tree-identical to
  the commits upstream pinned.
* Phase 2 (this repository): the import plus the changes above, with the
  `v8` and `build` submodules re-pointed at the Phase 1 repositories. No part
  of the build graph fetches from Deno-operated infrastructure any more.
* Later: build and publish oam_v8's own prebuilts (static library plus
  generated bindings) so a from-source build and the prebuilt agree, then
  move oam from `v8 = "150"` to this crate.

## Renamed for the build graph

* `DENO_TRYBUILD` -> `OAM_V8_TRYBUILD` (`build.rs`, `tests/test_ui.rs`): the
  variable `tests/test_ui.rs` sets so the nested trybuild compiles link
  instead of rebuilding V8.

## Remaining

Deno references left after the import, as of this commit. "Build graph" means
a consumer's or a from-source build reaches it.

Build graph: no Deno-operated URL is left. (`.gitmodules` `v8` and `build`
now point at YawLabs; see "Submodules" above. Those repositories are
public.)

Build graph, deferred (names only, no Deno dependency):

* `BUILD.gn:20`, `BUILD.gn:54`, `src/deno_inspector/` (directory,
  `BUILD.gn:85` target `deno_inspector_protocol`,
  `inspector_protocol_config.json:3,5,19`, the `deno_inspector` C++
  namespace and include guards in `string_util.{h,cc}`). Renaming changes
  what a from-source build compiles, which cannot be verified without
  building V8; do it together with the first from-source oam_v8 build.

Maintainer tooling, not in the build graph (oam runs no GitHub Actions):

* `.github/workflows/ci.yml:78-177,325,421,498,523,600,617,647,648` --
  runner selection and release steps gated on
  `github.repository == 'denoland/rusty_v8'` (inert here, but they are also
  the record of how upstream builds and uploads the prebuilts).
* `.github/workflows/release.yml:25,27,32,35,36,37` -- `DENOBOT_PAT`,
  `denoland/setup-deno`, `denobot` identity, and
  `deno run -A https://raw.githubusercontent.com/denoland/automation/...`.
* `.github/workflows/update-v8.yml:5,13,19,21,24-29,31` -- daily V8 autoroll
  against denoland/rusty_v8 with `denoland/setup-deno` and `DENOBOT_PAT`.
* `tools/auto_update_v8.ts:1,10,36,40,52,66,71,79,85,113` -- the autoroll
  script itself: a Deno program tracking `15.0-lkgr-denoland` and opening PRs
  on `denoland:autoroll`.

Docs, to rewrite for oam_v8:

* `README.md:5,49,63,69,82,92,202,204,205,218,231,232,238,239,247` -- CI
  badge, prebuilt download instructions and cache-file examples naming
  denoland/rusty_v8 releases (now wrong: there is no default origin), and the
  project-history section about Deno.

Attribution, kept as-is:

* `LICENSE:3`, `Cargo.toml:6` and `examples/android/Cargo.toml:5` (authors),
  and the `Copyright ... the Deno authors` headers in `.rustfmt.toml`,
  `BUILD.gn`, `build.rs`, `src/`, `examples/`, `tests/`,
  `src/deno_inspector/BUILD.gn`.

Runtime-visible strings, kept as upstream wrote them (faithful import):

* `src/value_serializer.rs:293,307,329` and
  `src/value_deserializer.rs:195,209,224` -- the default
  `ValueSerializerImpl` / `ValueDeserializerImpl` methods throw errors into
  JS whose messages start `Deno serializer:` / `Deno deserializer:`. They are
  not a dependency on Deno, oam does not match on them, and changing them is
  a JS-observable behaviour change, so they stay until there is a reason.

Comments only (history and upstream issue links):

* `src/V8.rs:120,135`, `src/binding.cc:3226`, `src/inspector.rs:14`,
  `src/isolate.rs:1926`, `tests/slots.rs:1,173`,
  `tests/test_api.rs:1132,4536,7251,10510,12360,12406,12465,12715`,
  `tests/compile_fail/build_fast_local_overloads.rs:3`,
  `src/deno_inspector/string_util.cc:1`. (`src/object.rs:877` is the word
  "denote".)

Other notes:

* `build.rs` `download_file` compares the cached `.sum` against
  `static_lib_url()` even when it is downloading the generated binding, so
  the binding is re-fetched on every fresh build-script run instead of being
  reused. Upstream behaviour, left unchanged here.
* `Dockerfile` downloads sccache from `github.com/mozilla/sccache` and
  `Cross.toml` names a `cross-rusty_v8` image: not Deno's, but both are
  outside oam's build and still carry upstream's naming.

## oam-side changes for the switch (not done; oam work for later)

Findings from the Phase 2 review that live in oam, not here. Each must land
in oam before (or with) `v8 = { package = "oam_v8", ... }`. Line numbers are
oam's at the time of the review.

* `crates/oam_engine/build.rs:85-106,193-208` (high) -- the ICU/Unicode
  probe looks up `name = "v8"` in Cargo.lock and the crate under
  `$CARGO_HOME/registry/src/*`; a git `oam_v8` is neither, so every
  oam_engine build panics. Fix: give oam_v8 `links = "oam_v8"` and have its
  build.rs print `cargo:root=` (or the ICU/Unicode versions); read
  `DEP_OAM_V8_*` in oam_engine and keep the "do not hardcode" panic.
* `scripts/lib/v8-mirror.sh:74,339,358,402` and `release-local.sh:1438,1472`
  (high) -- `v8_locked_version` matches only `name = "v8"`;
  `v8_build_outputs` globs `build/v8/*` / `build/v8-*`; `cargo clean -p v8`
  stops matching. Accept `oam_v8` (refuse a lock that has both), glob
  `build/oam_v8*`, `cargo clean -p oam_v8`; repoint comment line refs
  (:87,:129,:138, `.cargo/config.toml:102`). Callers: ci-local.sh:508,
  build-remote.sh:132,142, release-local.sh:942,1433,
  v8-asset-digests.sh:39.
* `about.toml:39` (high) -- `private = { ignore = true }` drops crates with
  `publish = false`, so cargo-about would drop oam_v8 and its MIT notice
  from THIRD_PARTY_LICENSES.md. Fixed here: `publish = false` is gone. In
  oam, regenerate and confirm an `oam_v8 150.89.0` entry with the
  Deno-authors MIT text; add a ci-local.sh assertion that the binding crate
  is listed; reword NOTICE:15,219,288 ("the `v8` crate").
* oam `Cargo.toml:37` (high) -- a git dependency makes cargo clone all 20
  submodules recursively (multi-GB, googlesource-dependent) on every fresh
  CARGO_HOME, though a prebuilt build needs none of them. Depend on a
  "packaged" tag whose tree is the `cargo package` output (no gitlinks, the
  needed `third_party/icu` headers in-tree), or on a private registry.
* `.cargo/config.toml:136` (high) -- resolved by making oam_v8, its
  submodule repositories and its release assets public: build.rs's
  downloader and `v8_seed_verified`'s unauthenticated curl
  (v8-mirror.sh:279) need no credentials. Repoint `RUSTY_V8_MIRROR` at this
  repository's releases once the assets are up.
* `scripts/test-scripts.sh:1750,1886-1887,1924-1925,8197,8200` (medium) --
  fixtures hardcode `name = "v8"`, `registry/src/.../v8-$VER/gen`,
  `build/v8/<hash>/run` and "cargo clean -p v8"; update with the
  v8-mirror.sh change (binding under `git/checkouts/oam_v8-<hash>/<rev>/gen`).
* `crates/oam_engine/src/node_ops.rs:96` (low) -- `process.versions.v8`
  stays `15.0.245.2-rusty` until oam links a fork-built prebuilt; then it
  becomes `-oam` and `v8.cachedDataVersionTag()` changes once. Then: update
  docs/node-divergences.md:177, add a CHANGELOG note, repoint
  `RUSTY_V8_MIRROR`, regenerate `.cargo/rusty_v8-assets.sha256`, and
  redesign v8-asset-digests.sh's denoland/rusty_v8 cross-check (:17-18,:62).
  The package version (150.89.0, no `+oam`) is in every mirror URL
  (`{base}/v{version}/...`), so the mirror's release tag must match it.
* Docs/messages (low) -- oam `Cargo.toml:31-36`, `.cargo/config.toml:100-130`,
  `ci-local.sh:680`, `release-local.sh:938`,
  `docs/design/app-startup-snapshot.md:21` describe crates.io rusty_v8, the
  registry layout and `cargo update -p v8`; rewrite for oam_v8
  (`cargo update -p oam_v8`).
