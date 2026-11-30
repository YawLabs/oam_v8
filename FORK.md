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
   YawLabs/oam_v8 and `publish = false`. The V8 embedder string is `-oam`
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
