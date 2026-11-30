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
  gitlinks at the pinned commits; no submodule contents are vendored.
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
     `RUSTY_V8_SRC_BINDING_PATH` for a local copy. `gen/` is empty in this
     repository (upstream's crates.io package shipped those files), and
     `RUSTY_V8_ARCHIVE` never covers the binding.
   With neither, the build script panics naming the variables. The
   `RUSTY_V8_*` names are kept because oam's build and release scripts set
   them.
3. Identity: the package is `oam_v8`, its library target is still `v8` (so
   dependents keep writing `use v8::...` and depend on it as
   `v8 = { package = "oam_v8", ... }`), `repository` points at
   YawLabs/oam_v8 and `publish = false`. Cargo keys profile overrides and
   `cargo clean -p` / `cargo update -p` on the package name, so dependents
   write `[profile.dev.package.oam_v8]` (the build script's ASAN abort hint
   says so) and `-p oam_v8`, not `v8`. The V8 embedder string is `-oam`
   instead of `-rusty`; it only reaches libraries built from source here --
   the v150.0.0 prebuilts on the YawLabs/rusty_v8 mirror are upstream's and
   still report `-rusty`.

## Submodules still point at Deno's forks

`.gitmodules` still names `https://github.com/denoland/v8.git` (`v8`) and
`https://github.com/denoland/chromium_build.git` (`build`), pinned at the same
commits upstream v150.0.0 pins. They are not re-pointed yet because their
replacements, YawLabs/v8 and YawLabs/chromium_build (Phase 1), do not exist.
The other submodules are Chromium / LLVM / third-party upstreams and are not
Deno's.

## Plan

* Phase 1: create YawLabs/v8 and YawLabs/chromium_build from the commits
  pinned here, then re-point the `v8` and `build` submodules at them.
* Phase 2 (this repository): the import plus the changes above; remove what
  is left of the build graph's dependence on Deno-operated infrastructure.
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

Build graph, waiting on Phase 1:

* `.gitmodules:3` -- `v8` -> `https://github.com/denoland/v8.git`.
* `.gitmodules:6` -- `build` -> `https://github.com/denoland/chromium_build.git`.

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
