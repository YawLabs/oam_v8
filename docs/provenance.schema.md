# oam_v8 prebuilt provenance manifest (`oam-v8-provenance`, schema 1)

One JSON document per built triple, written by `build-v8.sh <triple>` to
`$OAM_V8_WORK/dist/<triple>/provenance_release_<triple>.json` and published as
a release asset next to the two assets it describes. It answers, for one
`rusty_v8_release_<triple>.lib.gz` / `librusty_v8_release_<triple>.a.gz` and
its `src_binding_release_<triple>.rs`:

* **what source** went in (the fork commit, every submodule commit and where
  the fork says to fetch it, every patch and what tree the patched submodule
  ended up as, and whether the patches, pins and build script were the ones
  committed in that source);
* **what toolchain** compiled it (each downloaded tool with the hash it was
  verified against, each host tool with the hash of the binary that ran);
* **how it was configured** (the GN args as GN wrote them, plus the values GN
  resolved for the ones that decide the output's shape);
* **where it ran** (host class: OS, CPU, memory, what ran under emulation);
* **what came out** (sha256 and size of the .gz, the decompressed lib and the
  binding), how long it took, and which post-build checks failed, if any.

It is a record, not an attestation: nothing in it is signed, and every value is
what the build host measured or read. Its use is (a) the comparison input for
`scripts/v8-asset-digests.sh` together with an independent rebuild's
provenance (release-v8.md 4d), (b) the diff target for a second build
(reproducibility.md), and (c) the answer to "what is this lib?" months later.

A rebuild's manifest has the same schema and is published as
`provenance_rebuild_<triple>.json`.

## Conventions

* All hashes are lowercase hex SHA-256 unless the field name says otherwise
  (git object ids are SHA-1; CIPD instance ids are CIPD's own encoding:
  base64url of the package's SHA-256 plus one algorithm byte, which
  build-v8.sh checks against the downloaded bytes).
* Host paths are redacted, in every string of the manifest (`gn.args` and
  `build.problems` included), by prefix, longest first, at path boundaries
  (case-insensitive on Windows). Each root is matched in every spelling: `/`,
  `\` and `\\` separators and, for a Windows drive root, the MSYS form
  (`/v/...` for `V:/...`, `/c/Users/<name>` for `C:/Users/<name>`). A root
  glued to a one-letter dash flag (`-I<root>`, `-L<root>`) is rewritten too,
  and so is an MSVC-style `/I<root>` when the root is a drive path:
  * under the work root (either spelling: the real path or the subst drive)
    -> `$WORK/...`. So `toolchain.libclang.path` and `env.LIBCLANG_PATH` of a
    triple whose libclang is Chromium's are the same in two work roots, and
    the reproducibility diff compares them like any other input;
  * under a per-user tool root -> `$RUSTUP_HOME/...` (when set),
    `$SCOOP/...` (`$SCOOP`, else `~/scoop` on Windows), `$SCOOP_GLOBAL/...`;
  * under the home directory (`$HOME`, and `%USERPROFILE%` on Windows) ->
    `$HOME/...`.

  Nothing else is touched: versions, hashes, and paths under system roots
  (Program Files, the Windows SDK, `/Applications/Xcode.app`, `/usr`) stay
  as they are, since they name no account. `paths.*` get only the host
  prefixes (they ARE the work root). The manifest is a public release asset;
  no account name belongs in it. The one path that becomes a key,
  `env.cargo_config_above.*`, is built from the home-relative spelling.
* Keys are sorted; the file is UTF-8 with LF line endings and a trailing
  newline, so two manifests diff cleanly.
* Types are fixed per key, never inferred from the value:
  * integers: every `*_bytes` and `*_seconds`, `host.cpus`,
    `host.windows.longest_source_path`, `schema_version`;
  * booleans: `build.incremental`, `build.cross`, `source.submodules[].patched`,
    `source.submodules[].origin_allowlisted`;
  * a list of strings: `build.problems`; lists of objects:
    `source.submodules`, `source.submodules[].patches`; a list of strings:
    `gn.args`;
  * everything else is a string, including GN's resolved values
    (`gn.effective.is_debug` is `"false"`, the text GN printed) and
    `toolchain.windows_sdk.debuggers_present`.
* A value that could not be determined is the string `unknown` (an integer
  key may then hold `"unknown"` too), never an empty string or an omitted
  key. An absent key means "this host class or this build has no such
  thing": `toolchain.sysroot` and `env.GN_ARGS` off Linux, `toolchain.msvc`,
  `env.vs_install_var` and `host.windows` off Windows, `host.note` when no
  note was given, `toolchain.libclang.resource_dir` and
  `env.BINDGEN_EXTRA_CLANG_ARGS` when the libclang has its own resource dir,
  `smoke.v8_version` when the smoke was skipped.

## Fields

| Key | Meaning | Source |
|---|---|---|
| `schema`, `schema_version` | `"oam-v8-provenance"`, `1` | constant |
| `target` | the Rust target triple; also the cargo HOST (native builds only) | argument, checked against `rustc -vV` |
| `profile`, `features` | `release`, `default` (the only combination oam consumes: no feature suffix in the asset name) | constant |
| `source.package` | the `[package] name` (`oam_v8`); the library crate is `v8` either way | checkout `Cargo.toml` |
| `source.version` | the crate version, = the `v<version>` path segment of every asset URL | checkout `Cargo.toml` |
| `source.embedder_string` | `v8_embedder_string` from `.gn` (`-oam`): the suffix of V8's version string, so of `process.versions.v8` | checkout `.gn` |
| `source.ref`, `source.ref_object` | the ref built (`OAM_V8_REF`, a commit or tag) and the object it names (an annotated tag's own id differs from the commit's) | `OAM_V8_REF`, `git rev-parse` |
| `source.commit` | the fork commit (HEAD, required to equal `ref^{commit}`) | `git rev-parse HEAD` |
| `source.origin` | the checkout's origin URL (what the cloner used) | `git remote get-url origin` |
| `source.submodules[]` | one entry per submodule, recursive: `path`, `commit` (the gitlink the fork pins, checked equal to the checked-out HEAD), `url` (the cloner's remote), `gitmodules_url` (what the fork's `.gitmodules` names; `unknown` for a nested submodule), `origin_allowlisted` (`gitmodules_url` starts with an `OAM_V8_ORIGIN_ALLOW` prefix), `patched` | `git submodule status --recursive`, `.gitmodules` |
| `source.submodules[].patches[]` | for a patched submodule: each patch's file (relative to the series dir) and sha256, in application order | `<series dir>/<path>/*.patch` |
| `source.submodules[].patch_series_sha256` | sha256 of the patch files concatenated in application order: one value that changes when any patch, or their order, changes | |
| `source.submodules[].base_tree`, `.patched_tree` | the git tree of the pinned commit, and of commit + series (computed in a temporary index; the worktree is checked to equal it, untracked non-ignored files included) | `git write-tree` |
| `toolchain.rust.*` | the cargo/rustc that built the build script, bindgen and the crate: `toolchain` (`X.Y.Z-<host triple>`; for the mac x86_64 cross build the arm64 toolchain, with the x86_64 target added), `rustc` (first line of `-vV`), `rustc_commit`, `rustc_llvm`, `cargo`, `rustc_sha256`, `cargo_sha256`, `rustup_home` | `rustup which`, `rustc -vV` |
| `toolchain.rustfmt.version`, `.sha256` | the rustfmt bindgen formatted `src_binding.rs` with (the toolchain's, passed as `RUSTFMT`; without one bindgen writes the binding unformatted) | `rustup which rustfmt` |
| `toolchain.chromium_rust.object`, `.tarball_sha256`, `.fetched_from` | Chromium's Rust toolchain (V8's own Rust parts, GN's Rust std build, and on Linux / Windows x64 the libclang bindgen loads), for the build HOST (Mac_arm64 for both mac triples), verified against `v8/DEPS` and the toolchain mirror's `SHA256SUMS`, fetched from the mirror URL in `fetched_from`, and unpacked afresh on every run | `v8/DEPS` `third_party/rust-toolchain` |
| `toolchain.clang.package_version` | Chromium clang package version (`CLANG_REVISION-CLANG_SUB_REVISION`) | `tools/clang/scripts/update.py` |
| `toolchain.clang.object`, `.tarball_sha256`, `.tarball_size_bytes`, `.fetched_from` | the package build.rs unpacked (for the build HOST: `Mac_arm64` for both mac triples), verified against `v8/DEPS` `third_party/llvm-build/Release+Asserts` and the mirror's `SHA256SUMS` before update.py saw it; `object` keeps the upstream `chromium-browser-clang/...` name, `fetched_from` the mirror URL | `v8/DEPS` |
| `toolchain.blobs.base`, `.sha256sums_sha256` | the toolchain mirror every download came from (default `https://github.com/YawLabs/oam-toolchain-blobs/releases/download`, `OAM_V8_TOOLCHAIN_BLOBS`) and the sha256 of the `manifest/SHA256SUMS` this run checked against | the mirror |
| `toolchain.clang.binary`, `.binary_sha256`, `.unpacked_from` | the compiler that ran (`clang-cl.exe` on Windows, `clang` elsewhere), and whether this run unpacked it | after the build |
| `toolchain.libclang.origin` | where bindgen's libclang came from: `chromium-rust-toolchain` (pinned by the tarball hash above), `xcode (<xcodebuild -version>)`, `host: LLVM <version> installer (pinned sha256, v150.89.0's)` (Windows arm64; any other file is refused), or `operator (OAM_V8_LIBCLANG_PATH)` | per triple |
| `toolchain.libclang.path`, `.sha256`, `.clang_version` | the libclang file bindgen loaded (redacted: `$WORK/src/third_party/rust-toolchain/...` for Chromium's), its hash, and the LLVM it is (the clang beside it, or the Chromium revision) | `LIBCLANG_PATH` |
| `toolchain.libclang.resource_dir` | when the libclang has no clang resource dir beside it (Chromium's): the verified clang package's `lib/clang/<major>` that bindgen got through `-resource-dir` | the clang tarball |
| `toolchain.gn.*`, `toolchain.ninja.*` | `cipd_package`, `cipd_version` (from `v8/DEPS` vars), `cipd_instance_id` (equal to the pin in `cipd-pins.tsv`, and to the downloaded package's hash), `package_sha256` (the zip, which the instance id encodes and the mirror's `SHA256SUMS` lists as `cipd/<tool>-<platform>-<sha256>.zip`), `binary_sha256`, `version` (`--version`) | `cipd-pins.tsv` + the mirror's `cipd` release (no CIPD API call) |
| `toolchain.sysroot.<key>.sha256`, `.fetched_from` | Linux only, one object per installed image (`bullseye_amd64`; plus `bullseye_arm64` for the aarch64 cross build): the Chromium Debian sysroot image as pinned in `build/linux/sysroot_scripts/sysroots.json`, fetched from the store's `sysroots` release and checked against its `SHA256SUMS`, or, for an image the store lacks (a store gap: today `bullseye_arm64`), from its `sysroots.json` URL and checked against the pin only; `fetched_from` says which. The dir is removed first, so install-sysroot.py always re-verifies the tarball from the local verified copy; `.stamp` is then set to the upstream URL + sha256, so build.rs's own install-sysroot.py runs find it | `sysroots.json` |
| `toolchain.msvc.*` | Windows only: VS `install` path, `version`, `env` (the `vs20xx_install` variable used), `vc_tools_version` (the MSVC toolset vcvarsall selects: `VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt`), `vc_tools_installed` (every toolset present) | `vswhere`, the VS install |
| `toolchain.windows_sdk.*` | Windows only: SDK `version` (`build/vs_toolchain.py SDK_VERSION`), `dir`, `debuggers_present` (`"true"`/`"false"`) | |
| `toolchain.xcode.*`, `toolchain.macos_sdk.*` | macOS only: `xcodebuild -version`, developer dir, SDK version / build / path | `xcodebuild`, `xcrun` |
| `toolchain.python.*` | `path`, `sha256` and `version` of the base interpreter, and `venv`: the build ran it through a fresh venv with no system site-packages, so no `.pth` hook of the host's install ran | |
| `toolchain.gzip.*`, `toolchain.git` | the gzip that compressed the asset (its implementation decides the .gz bytes), git | |
| `gn.args` | `gn_out/args.gn` as GN wrote it, comments and blank lines dropped, host paths redacted (work-root paths as `$WORK`) | `gn_out/args.gn` |
| `gn.args_gn_sha256` | sha256 of the raw `args.gn` (holds absolute paths: differs between work roots by design) | |
| `gn.args_normalized_sha256` | sha256 of `gn.args` joined with LF: comparable across work roots | |
| `gn.effective.*` | the values GN resolved for `host_cpu`, `target_cpu`, `is_debug`, `is_clang`, `use_sysroot`, `use_custom_libcxx`, `symbol_level` (args.gn lists only what was passed; `host_cpu` is never there). `gn args` runs in the build's environment; an empty answer is `unknown` and a build problem, and so is a `target_cpu` other than the triple's (`"x64"` / `"arm64"`) | `gn args --list=<a> --short` |
| `env.*` | the build-affecting environment the script set: `V8_FROM_SOURCE`, `GN_ARGS` (linux x86_64: `use_sysroot=true`; the x64 cross builds, mac and windows on arm64: `target_cpu="x64"`), `CARGO_BUILD_JOBS` (`OAM_V8_JOBS`), `LIBCLANG_PATH`, `BINDGEN_EXTRA_CLANG_ARGS` (`-resource-dir=...`, and `--sysroot=...` for aarch64 linux; paths as `$WORK/...`), `RUSTFMT`, `SOURCE_DATE_EPOCH`, `vs_install_var` and `DEPOT_TOOLS_WIN_TOOLCHAIN` (Windows), `cds_clang_override` (the verified local copy of the mirror, not the mirror URL), plus `cargo_config_above.*` (sha256 of any ancestor `.cargo/config` admitted with `OAM_V8_ALLOW_CARGO_CONFIG=1`). Everything else build.rs, bindgen, rustup, cargo and python read was unset | |
| `host.os`, `.os_version`, `.os_arch`, `.cpu`, `.cpus`, `.memory_bytes` | the host class | `ver`/`sw_vers`/`os-release`, `uname`, `sysctl`, `/proc/cpuinfo`, `/proc/meminfo`, CIM |
| `host.windows.longest_source_path` | Windows only: the length of the longest tracked source path under the short root (the MAX_PATH check) | `git ls-files` |
| `host.emulated` | what the script knows runs translated for this triple (static per triple) | constant per triple |
| `host.emulation` | what the host reported (mac x86_64, written after the smoke from its result: `none (cross build; the smoke binary ran under rosetta2)` when it passed, `none (cross build; smoke skipped, nothing ran under rosetta2)` with `OAM_V8_SKIP_SMOKE=1`, a `smoke failed` variant otherwise; `x86_64 userland on an arm64 kernel; binfmt rosetta`, `windows x64 emulation (...)`, `none`) | measured |
| `host.note` | free text from `OAM_V8_HOST_NOTE` (container image, VM type) | operator |
| `build.started_utc`, `.finished_utc`, `.cargo_wall_seconds`, `.total_wall_seconds` | wall times: the cargo build alone, and the whole script (downloads, smoke) | `date` |
| `build.host_triple`, `build.cross` | the Rust host toolchain's triple, and whether it differs from `target` (boolean; `true` for x86_64-apple-darwin and x86_64-pc-windows-msvc built from arm64 hosts, and aarch64-unknown-linux-gnu built from the x86_64 container). Also `build.mode` (`full`; `preflight` only in a preflight's `preflight-facts.tsv`, never in a release) and `build.jobs` | |
| `build.incremental` | `true` only when `OAM_V8_REUSE_TARGET=1` let a non-empty target dir be reused; a release asset should say `false` | |
| `build.problems` | the post-build checks that failed (toolchain substituted, rustfmt missing, gn args unreadable, smoke failed, ...). Empty for a usable build; the release gate refuses anything else | |
| `build.script_sha256`, `.script_origin` | the build-v8.sh that ran, and whether it is byte-equal to `scripts/build-v8.sh` in the checkout (`source`), absent from it (`external`), or different | |
| `build.patches_origin`, `.cipd_pins_origin`, `.cipd_pins_sha256` | whether the patch series and the CIPD pin file came from inside the checkout (`source`: fixed by `source.commit`) or from elsewhere (`external`) | |
| `outputs.gz`, `outputs.lib`, `outputs.binding` | `name` (the release asset name; `lib` is the decompressed name pinned in oam's manifest, not uploaded), `sha256`, `size_bytes` | measured after `gzip -9 -n` and a decompress round-trip |
| `smoke.result` | `ok` (a consumer linked from the assets through build.rs's prebuilt path, `RUSTY_V8_ARCHIVE` + `RUSTY_V8_SRC_BINDING_PATH`, ran and printed a version ending in `source.embedder_string`), `failed`, `skipped` (`OAM_V8_SKIP_SMOKE=1`), or `skipped (lib-only cross build: ...)` for aarch64-unknown-linux-gnu, whose host can neither link nor run it | smoke run |
| `smoke.v8_version` | what `v8::V8::get_version()` printed | smoke run |
| `paths.work`, `paths.work_as_built` | the work root, and the spelling the build saw (a subst drive on Windows), home-relative where they are under it | |

### What it deliberately does not hold

* The registry crates cargo compiled (bindgen, its deps): they are pinned by the
  checkout's `Cargo.lock` (`--locked`), which `source.commit` already fixes.
* The submodules' file contents: `commit` and `patched_tree` fix them; the line
  ending check (every LF-indexed file is LF on disk) and the ignored-content
  check are enforced, not recorded.
* Anything about signing or release keys.

## Example

Values from the oam_v8 tree where they were measured (fork commit
`70a2070`, submodule commits and URLs, patch and tree ids, DEPS pins, CIPD
instance ids and the package hashes they encode, clang package, rustc
1.91.0); the rest (binary hashes, outputs, times) are placeholders shaped like
the real thing and marked `EXAMPLE`, except the integers (sizes, times,
memory, cpus), which cannot carry the mark and are placeholders too.
Abbreviated: the real `source.submodules` has all 20 entries. The submodule
URLs are shown re-pointed at the public YawLabs mirrors (newer than
`70a2070`); the mirrors carry the same pinned commits (checked for
`YawLabs/FP16` and `YawLabs/chromium-buildtools` with `gh api`).

```json
{
  "build": {
    "cargo_wall_seconds": 5412,
    "cipd_pins_origin": "source",
    "cipd_pins_sha256": "EXAMPLEdddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
    "cross": false,
    "finished_utc": "2026-11-30T07:42:10Z",
    "host_triple": "aarch64-pc-windows-msvc",
    "incremental": false,
    "patches_origin": "source",
    "problems": [],
    "script_origin": "source",
    "script_sha256": "EXAMPLEeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
    "started_utc": "2026-11-30T06:11:58Z",
    "total_wall_seconds": 6033
  },
  "env": {
    "DEPOT_TOOLS_WIN_TOOLCHAIN": "0",
    "LIBCLANG_PATH": "$SCOOP/apps/llvm-arm64/current/bin",
    "RUSTFMT": "the toolchain's rustfmt (toolchain.rustfmt)",
    "SOURCE_DATE_EPOCH": "1796028575",
    "V8_FROM_SOURCE": "1",
    "cds_clang_override": "file mirror of the verified toolchain-blobs assets (toolchain.blobs)",
    "vs_install_var": "vs2026_install"
  },
  "features": "default",
  "gn": {
    "args": [
      "is_debug = false",
      "use_custom_libcxx = true",
      "v8_enable_sandbox = false",
      "v8_enable_pointer_compression = false",
      "v8_enable_v8_checks = false",
      "rusty_v8_enable_simdutf = false",
      "clang_base_path = \"$WORK/t/aarch64-pc-windows-msvc/aarch64-pc-windows-msvc\\\\release\\\\build\\\\clang\"",
      "target_cpu = \"arm64\""
    ],
    "args_gn_sha256": "EXAMPLE0000000000000000000000000000000000000000000000000000000000",
    "args_normalized_sha256": "EXAMPLEffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
    "effective": {
      "host_cpu": "\"x64\"",
      "is_clang": "true",
      "is_debug": "false",
      "symbol_level": "1",
      "target_cpu": "\"arm64\"",
      "use_custom_libcxx": "true",
      "use_sysroot": "false"
    }
  },
  "host": {
    "cpu": "ARMv8 (64-bit) Family 8 Model 1 Revision 201, Qualcomm Technologies Inc",
    "cpus": 12,
    "emulated": "gn (windows-amd64), Chromium clang-cl/lld-link (Win x64 package) and every GN host tool (host_cpu=x64) under Windows x64 emulation",
    "emulation": "windows x64 emulation (gn, clang-cl, GN host tools)",
    "memory_bytes": 34359738368,
    "os": "windows",
    "os_arch": "Arm64",
    "os_version": "Microsoft Windows [Version 10.0.26300.EXAMPLE]",
    "windows": {
      "longest_source_path": 201
    }
  },
  "outputs": {
    "binding": {
      "name": "src_binding_release_aarch64-pc-windows-msvc.rs",
      "sha256": "EXAMPLE1111111111111111111111111111111111111111111111111111111111",
      "size_bytes": 512345
    },
    "gz": {
      "name": "rusty_v8_release_aarch64-pc-windows-msvc.lib.gz",
      "sha256": "EXAMPLE2222222222222222222222222222222222222222222222222222222222",
      "size_bytes": 61234567
    },
    "lib": {
      "name": "rusty_v8_release_aarch64-pc-windows-msvc.lib",
      "sha256": "EXAMPLE3333333333333333333333333333333333333333333333333333333333",
      "size_bytes": 312345678
    }
  },
  "paths": {
    "work": "$HOME/oam-v8",
    "work_as_built": "V:/"
  },
  "profile": "release",
  "schema": "oam-v8-provenance",
  "schema_version": 1,
  "smoke": {
    "result": "ok",
    "v8_version": "14.EXAMPLE-oam"
  },
  "source": {
    "commit": "70a2070b21002a68f409729e513ce91bfa69e6fc",
    "embedder_string": "-oam",
    "origin": "https://github.com/YawLabs/oam_v8",
    "package": "oam_v8",
    "ref": "70a2070b21002a68f409729e513ce91bfa69e6fc",
    "ref_object": "70a2070b21002a68f409729e513ce91bfa69e6fc",
    "submodules": [
      {
        "base_tree": "1bf3b4f1de7e5e27e5934b71a0a4f0e819507b39",
        "commit": "b0b840cc6cf2648f15f8a6f7849f983811f843d4",
        "gitmodules_url": "https://github.com/YawLabs/chromium_build.git",
        "origin_allowlisted": true,
        "patch_series_sha256": "ac954f3240e861dd03446392d1cce83075ffcdbe02d773149f7713c184276bdb",
        "patched": true,
        "patched_tree": "3b17fbf8d14dfc4be22db999ff9070689d95dcf5",
        "patches": [
          {
            "file": "build/0001-vs_toolchain-debuggers-optional.patch",
            "sha256": "ac954f3240e861dd03446392d1cce83075ffcdbe02d773149f7713c184276bdb"
          }
        ],
        "path": "build",
        "url": "https://github.com/YawLabs/chromium_build.git"
      },
      {
        "commit": "17495e454aae81b581e8b3caccbb53054509b280",
        "gitmodules_url": "https://github.com/YawLabs/chromium-buildtools.git",
        "origin_allowlisted": true,
        "patched": false,
        "path": "buildtools",
        "url": "https://github.com/YawLabs/chromium-buildtools.git"
      },
      {
        "commit": "3d2de1816307bac63c16a297e8c4dc501b4076df",
        "gitmodules_url": "https://github.com/YawLabs/FP16.git",
        "origin_allowlisted": true,
        "patched": false,
        "path": "third_party/fp16/src",
        "url": "https://github.com/YawLabs/FP16.git"
      },
      {
        "commit": "fc58aa36fdde605f33fedd11ee0ef17eeab84861",
        "gitmodules_url": "https://github.com/YawLabs/v8.git",
        "origin_allowlisted": true,
        "patched": false,
        "path": "v8",
        "url": "https://github.com/YawLabs/v8.git"
      }
    ],
    "version": "150.0.0"
  },
  "target": "aarch64-pc-windows-msvc",
  "toolchain": {
    "blobs": {
      "base": "https://github.com/YawLabs/oam-toolchain-blobs/releases/download",
      "sha256sums_sha256": "EXAMPLE5555555555555555555555555555555555555555555555555555555555"
    },
    "chromium_rust": {
      "fetched_from": "https://github.com/YawLabs/oam-toolchain-blobs/releases/download/Win/rust-toolchain-4c4205163abcbd08948b3efab796c543ba1ea687-4-llvmorg-23-init-10931-g20b6ec66.tar.xz",
      "object": "chromium-browser-clang/Win/rust-toolchain-4c4205163abcbd08948b3efab796c543ba1ea687-4-llvmorg-23-init-10931-g20b6ec66.tar.xz",
      "tarball_sha256": "02d14cf9fe374123bdbf772a6f374bea19eacd0bb44592962588655f3e976c68"
    },
    "clang": {
      "binary": "clang-cl.exe",
      "binary_sha256": "EXAMPLE4444444444444444444444444444444444444444444444444444444444",
      "fetched_from": "https://github.com/YawLabs/oam-toolchain-blobs/releases/download/Win/clang-llvmorg-23-init-10931-g20b6ec66-11.tar.xz",
      "object": "chromium-browser-clang/Win/clang-llvmorg-23-init-10931-g20b6ec66-11.tar.xz",
      "package_version": "llvmorg-23-init-10931-g20b6ec66-11",
      "tarball_sha256": "855e4a23cfd89e0fa9a6899ccb343a7c28fd3d26f045a89cc40cc4c29cb6a85c",
      "tarball_size_bytes": 50194108,
      "unpacked_from": "local verified mirror"
    },
    "git": "git version 2.56.1.windows.1",
    "gn": {
      "binary_sha256": "EXAMPLE5555555555555555555555555555555555555555555555555555555555",
      "cipd_instance_id": "d-d-Lw176hmSdpNDxoq0MSuBUcWkM_MDAbNl3Y4PhocC",
      "cipd_package": "gn/gn/windows-amd64",
      "cipd_version": "git_revision:3357c4f51b1a9e676378c695dd9c7e9911c35ee6",
      "package_sha256": "77e77e2f0d7bea1992769343c68ab4312b8151c5a433f30301b365dd8e0f8687",
      "version": "EXAMPLE (3357c4f)"
    },
    "gzip": {
      "sha256": "EXAMPLE7777777777777777777777777777777777777777777777777777777777",
      "version": "gzip 1.14"
    },
    "libclang": {
      "clang_version": "clang version 22.1.7 (https://github.com/llvm/llvm-project a255c1ed36a1d06f79bd2633ba9f8d900153007c)",
      "origin": "host: LLVM 22.1.7 installer (pinned sha256, v150.89.0's)",
      "path": "C:/Program Files/LLVM/bin/libclang.dll",
      "sha256": "2a753fb820bdf6f59794bcf3c8f301073d33ae3efcfa8da23028aca01be32b74"
    },
    "msvc": {
      "env": "vs2026_install",
      "install": "C:\\Program Files (x86)\\Microsoft Visual Studio\\18\\BuildTools",
      "vc_tools_installed": "14.EXAMPLE",
      "vc_tools_version": "14.EXAMPLE",
      "version": "18.EXAMPLE"
    },
    "ninja": {
      "binary_sha256": "EXAMPLE9999999999999999999999999999999999999999999999999999999999",
      "cipd_instance_id": "noKfLTRLqYzcS8qENZ4tjycfB6_2sW8P3RPsY8Kte9IC",
      "cipd_package": "infra/3pp/tools/ninja/windows-arm64",
      "cipd_version": "version:3@1.12.1.chromium.4",
      "package_sha256": "9e829f2d344ba98cdc4bca84359e2d8f271f07aff6b16f0fdd13ec63c2ad7bd2",
      "version": "1.12.1"
    },
    "python": {
      "path": "$SCOOP/apps/python/current/python.exe",
      "sha256": "EXAMPLEbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "venv": "isolated venv, no system site-packages",
      "version": "3.EXAMPLE"
    },
    "rust": {
      "cargo": "cargo 1.91.0 (EXAMPLE)",
      "cargo_sha256": "EXAMPLEaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "rustc": "rustc 1.91.0 (f8297e351 2025-10-28)",
      "rustc_commit": "f8297e351a40c1439a467bbbb6879088047f50b3",
      "rustc_llvm": "EXAMPLE",
      "rustc_sha256": "EXAMPLEcccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
      "rustup_home": "$HOME/.rustup",
      "toolchain": "1.91.0-aarch64-pc-windows-msvc"
    },
    "rustfmt": {
      "sha256": "EXAMPLE1212121212121212121212121212121212121212121212121212121212",
      "version": "rustfmt 1.8.0-stable (EXAMPLE)"
    },
    "windows_sdk": {
      "debuggers_present": "false",
      "dir": "C:\\Program Files (x86)\\Windows Kits\\10",
      "version": "10.0.26100.0"
    }
  }
}
```

A Linux x64 manifest instead carries, among others,

```json
"toolchain": {
  "libclang": { "origin": "chromium-rust-toolchain",
                "path": "$WORK/src/third_party/rust-toolchain/lib/libclang.so.EXAMPLE",
                "resource_dir": "from Linux_x64/clang-llvmorg-23-init-10931-g20b6ec66-11.tar.xz (lib/clang/23)" },
  "sysroot": { "bullseye_amd64": {
                 "sha256": "52d61d4446ffebfaa3dda2cd02da4ab4876ff237853f46d273e7f9b666652e1d",
                 "fetched_from": "https://github.com/YawLabs/oam-toolchain-blobs/releases/download/sysroots/52d61d4446ffebfaa3dda2cd02da4ab4876ff237853f46d273e7f9b666652e1d" } } },
"env": { "GN_ARGS": "use_sysroot=true",
         "BINDGEN_EXTRA_CLANG_ARGS": "-resource-dir=$WORK/meta/x86_64-unknown-linux-gnu/clang-resource/lib/clang/23",
         "LIBCLANG_PATH": "$WORK/src/third_party/rust-toolchain/lib" },
"host": { "emulation": "x86_64 userland on an arm64 kernel; binfmt rosetta",
          "note": "debian:12 container, Lima vz VM, Rosetta" }
```

and a macOS one `toolchain.xcode`, `toolchain.macos_sdk`, a libclang
`origin` of `xcode (...)` in place of the MSVC / SDK blocks; for x64 also
`build.cross: true`, `build.host_triple: "aarch64-apple-darwin"`,
`env.GN_ARGS: "target_cpu=\"x64\""`, `gn.effective.host_cpu: "\"arm64\""`,
`gn.effective.target_cpu: "\"x64\""` and Mac_arm64 clang / Rust toolchain
objects.

## Versioning

`schema_version` bumps on any removal or change of meaning of a key; adding a
key does not bump it. (This revision changed meanings before any manifest
was published: typed-by-key booleans, `unknown` for empty values,
`smoke.result`, `build.problems`. It stays 1.) Consumers (release-v8.md's
gate and digest check) read `schema`, `schema_version`, `target`,
`source.version`, `source.commit`, `source.embedder_string`, `source.submodules`,
`build.*`, `smoke.*`, `gn.effective`, `paths`, `host` and `outputs.*`, and
refuse an unknown `schema` or a `schema_version` other than 1.
