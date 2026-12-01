# Reproducing an oam_v8 prebuilt

DRAFT (Phase 3). Not yet run: no two builds of one host class exist yet.

This is not optional ceremony. release-v8.md 4d makes an independent rebuild
(`provenance_rebuild_<triple>.json`, byte-equal outputs) a precondition of
pinning oam_v8 assets in oam: the provenance, GitHub's digest and the
downloaded bytes all come from one uploader, so only a second build is a
second party.

The claim to test is narrow. Two builds of the same triple, from the same
source, with the toolchain identities in the provenance equal, on the same
host class, produce byte-identical `.gz`, lib and binding. Being equal to
denoland's assets is **not** expected (see the end).

## 1. Two builds on one host class

Use two work roots that differ in every way the build should not care about:
the absolute path, the time and, on Windows, the subst drive. Same machine is
fine. A second machine of the same class is better: it also exercises the
hardware and the OS install.

```bash
T=x86_64-unknown-linux-gnu          # any triple
REF=<oam_v8 tag>                    # clone --branch takes a tag, not a sha; for an
                                    # untagged commit use release-v8.md section 0's init + fetch recipe
URL=https://github.com/YawLabs/oam_v8

for w in /work/repro-a /work/longer-path/repro-b; do
  # LF on disk on every OS: autocrlf off, and eol=lf for text=auto files
  # (-c before clone: the submodule clones; after it: the new repo's config)
  git -c core.autocrlf=false -c core.eol=lf -c core.longpaths=true \
    clone -c core.autocrlf=false -c core.eol=lf -c core.longpaths=true \
    --depth 1 --branch "$REF" --recurse-submodules --shallow-submodules \
    "$URL" "$w/src"
done

OAM_V8_WORK=/work/repro-a             OAM_V8_REF=$REF scripts/build-v8.sh "$T"
# later -- a different hour, ideally a reboot in between
OAM_V8_WORK=/work/longer-path/repro-b OAM_V8_REF=$REF scripts/build-v8.sh "$T"
```

`core.autocrlf=false` and `core.eol=lf` matter on Windows: scoop's git turns
autocrlf on system-wide, and `text=auto` files (third_party/dragonbox) follow
`core.eol`, native CRLF, even with autocrlf off. build-v8.sh refuses the CRLF
checkout that results.

On Windows, give the second run a different drive as well:
`OAM_V8_SUBST_DRIVE=U`. Each run needs an empty `t/<triple>` (the default);
never compare an `OAM_V8_REUSE_TARGET=1` build. The two work roots are
separate, so the two runs may overlap in time; two runs on ONE work root may
not (build-v8.sh refuses the second while `$OAM_V8_WORK/.build-v8.lock` is
held).

## 2. Compare

First the provenance minus the keys that are supposed to differ:

```bash
A=/work/repro-a/dist/$T/provenance_release_$T.json
B=/work/longer-path/repro-b/dist/$T/provenance_release_$T.json
# .gn.args_gn_sha256 hashes the RAW args.gn, which holds the absolute
# clang_base_path, so it differs between two work roots by design; the
# normalised list (.gn.args) and its hash (.gn.args_normalized_sha256) do not.
# Every other path is recorded with the work root as $WORK (and the home dir
# as $HOME, ...: provenance.schema.md "Conventions"), so libclang.path and
# env.LIBCLANG_PATH compare equal between /work/repro-a and V:, and are
# deliberately NOT stripped: a different libclang must show up as an input.
strip='del(.build, .paths, .host.note, .gn.args_gn_sha256)'
diff <(jq -S "$strip" "$A") <(jq -S "$strip" "$B") && echo "same inputs, same outputs"
# .build is dropped for the times; compare what in it must still agree:
for f in "$A" "$B"; do jq -c '.build | {problems, incremental, script_sha256, cipd_pins_sha256}' "$f"; done
```

* **Only `outputs` differ.** That is a reproducibility defect; go to section 3.
* **Something in `toolchain`, `source` or `gn` differs.** The inputs were not
  the same. Fix that first and do not interpret the output diff. A changed CIPD
  instance id cannot happen silently any more (build-v8.sh refuses an id
  other than the pinned one). A different `libclang.sha256` or
  `rustfmt.sha256` changes the binding, and only the binding.
* **Only `host` differs** (another machine of the class). That is expected and
  says nothing by itself.

## 3. Find the differing bytes

Work from the outside in and stop at the first layer that differs.

1. **The binding** (`src_binding_release_<t>.rs`): `diff -u`. It is text. A
   difference means bindgen, libclang, its resource dir or rustfmt differed
   (provenance should already say so), or the headers it parsed did: the SDK
   on mac/Windows, the sysroot on Linux. A binding that is one huge line was
   not formatted at all (build-v8.sh flags that as a problem).
2. **The `.gz` with an identical lib.** The difference is gzip itself: the
   `gzip.version` / `gzip.sha256`, or a header field. Compare
   `cmp <(head -c 10 a.gz) <(head -c 10 b.gz)` (bytes 4-7 are the mtime, 9 the
   OS). build-v8.sh's `-n` zeroes the mtime and drops the name.
3. **The lib.** Unpack both archives and compare member by member:

   ```bash
   # Chromium's llvm-ar handles both the .a and the COFF .lib
   AR=$WORK/t/$T/$T/release/build/clang/bin/llvm-ar   # or .../gn_out/../clang
   mkdir a b
   (cd a && "$AR" x ../librusty_v8_a.a) && (cd b && "$AR" x ../librusty_v8_b.a)
   "$AR" tv librusty_v8_a.a | head            # member dates/uid/gid/mode
   diff <(cd a && find . -type f -exec sha256sum {} + | sort -k2) \
        <(cd b && find . -type f -exec sha256sum {} + | sort -k2)
   ```

   A member list in a different order points at archive creation (GN's
   `complete_static_lib` flattening), not at compilation. For a differing
   object, use `llvm-objdump -h` / `llvm-readobj --file-headers --sections`
   (`--coff-debug-directory` on Windows) to find which section differs.
   `diffoscope` in the Linux container does all of this in one command, if
   it can be installed there.

## 4. Expected differences, and the knob for each

| Source of difference | Where it shows | Knob (status) |
|---|---|---|
| gzip header mtime and file name | `.gz` only | `gzip -9 -n` (in build-v8.sh) |
| gzip implementation (GNU on Linux and Git Bash, Apple's on macOS) | `.gz` only; the lib is identical | same host class means the same binary; recorded as `toolchain.gzip.*`. A cross-host-class check compares the lib, not the `.gz` |
| Archive member timestamps, uid/gid, mode | lib (archive headers) | Chromium's toolchain writes deterministic archives (llvm-ar `D` mode). Check with `ar tv`: all dates should be the epoch. If a mac build uses Apple's `libtool`, `ZERO_AR_DATE=1` is Apple's knob. Not yet verified for this build |
| COFF object/lib timestamps | Windows lib | Chromium passes `/Brepro` (deterministic) to clang-cl and lld-link. Not yet verified for v150's build/ |
| Absolute paths in debug info (DW_AT_comp_dir, CodeView) | objects (`.debug_*`, `.debug$S`) | Chromium compiles from `gn_out` with relative paths and `-fdebug-compilation-dir=.`. `symbol_level=1` plus `line_tables_only` keeps the remainder small. Two different `OAM_V8_WORK` roots are exactly the test of this. If paths leak: `EXTRA_GN_ARGS='extra_cflags=["-ffile-prefix-map=<root>=."]'` (recorded in `env`) |
| `__FILE__` strings (V8 `CHECK`/`DCHECK` messages, source positions) | `.rodata` | They are relative to `gn_out` (`../../../../src/v8/...`), so they depend on the **layout depth**, not the absolute root. build-v8.sh fixes the layout (`$WORK/src`, `$WORK/t/<triple>`). cargo's own layout is the other factor: 1.91 puts `gn_out` at `<target>/<triple>/release/gn_out`, 1.100 at `.../release/build/gn_out`. So **the Rust toolchain version is a byte input** even though rustc compiles none of V8. Pin it (`toolchain.rust.toolchain`) |
| `clang_base_path` (absolute, in args.gn) | include paths of the clang resource dir in debug info | recorded as `$WORK/...`. Same knob as the absolute paths above |
| Rust code inside V8 (built by GN with Chromium's rustc) | objects from `third_party/rust` crates | Chromium remaps the source root for rustc. Same two-root test. Knob: `--remap-path-prefix` through GN's `rustflags` if it leaks (not yet verified) |
| The embedded builtins blob / snapshot (`mksnapshot`, run on the GN host, under emulation on the arm64 Windows box) | `embedded.S` objects | V8 treats mksnapshot determinism as a requirement; its build has a deterministic-mksnapshot verification target. Emulation should not change the output of a deterministic program. A difference here is a real bug to report, not a knob. Compare `gn_out/gen/embedded.S` between the two runs before the archive |
| Line endings of the checkout | anything embedded from source | refused by build-v8.sh (LF-indexed file checked out CRLF, unless its attributes ask for eol=crlf); make Windows checkouts with core.autocrlf=false |
| A compiler cache (sccache/ccache) | anything | build-v8.sh refuses to run with one on PATH and checks build.rs logged "Not using sccache or ccache" |
| Parallelism (`-j`, core count), wall time, hostname, user | nothing expected | none needed. A difference that tracks `host.cpus` would be a defect |
| `SOURCE_DATE_EPOCH` | nothing expected | set to the commit time anyway, so any tool that honours it agrees between runs |
| rustfmt (bindgen formats the binding with it; without it the binding is written unformatted) | binding | the build toolchain's rustfmt, installed with it and passed as `RUSTFMT`; recorded as `toolchain.rustfmt.*`; a "Failed to run rustfmt" in the log is a build problem |
| libclang and its resource dir | binding | per triple: Chromium's Rust toolchain libclang plus the verified clang package's `lib/clang/<major>` (Linux, Windows x64), Xcode's (macOS), the official LLVM 22.1.7 installer's in `C:/Program Files/LLVM` (Windows arm64; the host's, but pinned by sha256 `2a753fb820bd...` to the one v150.89.0 loaded, unless `OAM_V8_LIBCLANG_PATH` names another). `toolchain.libclang.*` |
| The python that runs build.rs's and GN's scripts | anything those scripts generate | a fresh venv without system site-packages, so no `.pth` hook of the host's python runs; the base interpreter is hashed (`toolchain.python.*`) |
| The toolchain mirror | nothing expected | every download is from YawLabs/oam-toolchain-blobs, accepted only when its hash equals both the source pin (v8/DEPS, sysroots.json, cipd-pins.tsv) and the mirror's `SHA256SUMS`, so a different mirror base (`OAM_V8_TOOLCHAIN_BLOBS`) cannot change bytes. `toolchain.blobs.*` records the base and the manifest's hash; a different `sha256sums_sha256` between two runs means the mirror was re-published, not that inputs differ |
| Native vs cross (mac x86_64) | lib, binding | mac x86_64 is a cross build from the arm64 Mac (arm64 toolchain, Mac_arm64 clang, `GN_ARGS='target_cpu="x64"'`). Two mac x86_64 runs are comparable only with each other; an x86_64 lib built natively (or under Rosetta, which failed in Phase 0) is a different build. `build.cross` / `build.host_triple` say which |
| Toolchain identity changes (Xcode/SDK, MSVC toolset/SDK, sysroot, libclang) | lib, binding | not a reproducibility failure: those are different inputs. Provenance records each one (`toolchain.msvc.vc_tools_version` is the toolset vcvarsall selects) so the diff in section 2 names it |

## 5. Versus Phase 0's builds

Phase 0's builds are not a baseline for build-v8.sh's output, and a
difference between them means nothing by itself. Differences, any one of
which changes bytes or paths:

* the source: Phase 0 built YawLabs/rusty_v8 `v150.0.0` (embedder string
  `-rusty`, package `v8`); build-v8.sh builds YawLabs/oam_v8 (`-oam`,
  package `oam_v8`, `[lib] name = "v8"`, submodules on the public YawLabs
  mirrors, tree-identical);
* the Rust toolchain: none now -- both Phase 0 and build-v8.sh (default)
  use 1.100.0 (the checkout's rust-toolchain.toml says 1.91.0, which would
  put `gn_out` at a different depth);
* the cargo invocation: Phase 0 built a probe consumer without `--target`;
  build-v8.sh builds the crate itself with `--lib --target <triple>`, another
  layout (`<target>/<triple>/release/...`);
* the inputs build-v8.sh pins and Phase 0 did not: every toolchain byte
  from YawLabs/oam-toolchain-blobs checked against the source pins and the
  mirror's `SHA256SUMS` (Phase 0 downloaded from Google storage and CIPD
  directly), clang through a local verified copy of that mirror
  (`CDS_CLANG_BUCKET_OVERRIDE`), the Chromium Rust toolchain unpacked ahead
  from its verified tarball, CIPD gn/ninja by instance id, a
  venv python, the toolchain's rustfmt, and on Linux the libclang resource
  dir from the verified clang package (Phase 0 found it from a re-run's
  downloaded clang);
* the checkout: Phase 0's Windows `W:/src` is CRLF on disk (core.autocrlf),
  which build-v8.sh refuses; the Mac's CLT-only patch-02 is not used (full
  Xcode is required instead; Phase 0's arm64 Mac build that passed had
  Xcode 27.2 and no patch);
* mac x86_64: Phase 0's Rosetta attempt failed (ld64.lld vs the SDK 27.2
  `libSystem.tbd`); its cross build from the arm64 Air passed (rc 0,
  42 min, Mach-O x86_64 objects), so the mac x86_64 lib is a cross-built
  one, not a Rosetta-built one.

Phase 0's finished builds (linux x86_64, windows aarch64, mac aarch64, mac
x86_64 cross) each
produced a `src_binding.rs` byte-identical to Deno's prebuilt binding apart
from the bindgen version comment (0.72.0 vs 0.72.1): the binding, at least,
is reproducible across hosts and against upstream.

To compare against Phase 0 anyway, build with `OAM_V8_RUST_TOOLCHAIN=1.100.0`
from an LF checkout of the same commit Phase 0 built, and accept that
`--target` still changes the layout.

## 5a. Versus v150.89.0, the shipped release

v150.89.0 was built by a driver (`run-ship.sh`) through a probe crate
(`[dependencies] v8 = { package = "oam_v8", path = "../src" }`) with no
lock of its own, so cargo resolved every dependency fresh on the day.
build-v8.sh builds the crate itself with `cargo build --locked`, so oam_v8's
`Cargo.lock` decides instead. The published bindings' first line is
`/* automatically generated by rust-bindgen 0.72.1 */`; at v150.89.0 the
lock pinned bindgen 0.72.0 and clang-sys 1.8.1, so a locked rebuild of that
commit cannot reproduce the published binding, at least on that line.

Fixed for the next tag: `Cargo.lock` now pins bindgen's whole dependency
closure to the probe's resolution (`W:/ship/probe/Cargo.lock`, checked with
`cargo tree --locked -e normal,build`):

| crate | v150.89.0's lock | the probe (shipped) = the lock now |
|---|---|---|
| bindgen | 0.72.0 | 0.72.1 |
| clang-sys | 1.8.1 | 1.9.1 |
| proc-macro2 / quote / syn 2 | 1.0.101 / 1.0.45 / 2.0.106 | 1.0.107 / 1.0.47 / 2.0.119 |
| regex / regex-automata / regex-syntax | 1.11.2 / 0.4.10 / 0.8.6 | 1.13.2 / 0.4.19 / 0.8.12 |
| aho-corasick, memchr | 1.1.3, 2.7.5 | 1.1.5, 2.8.3 |
| rustc-hash, log, unicode-ident | 2.1.1, 0.4.27, 1.0.18 | 2.1.3, 0.4.35, 1.0.27 |
| either, glob, libloading, libc | 1.15.0, 0.3.3, 0.8.8, 0.2.175 | 1.19.0, 0.3.4, 0.8.9, 0.2.191 |
| bitflags 2, cfg-if 1 | 2.9.3, 1.0.3 | 2.13.2, 1.0.5 |

cexpr 0.6.0, itertools 0.13.0, nom 7.1.3, prettyplease 0.2.37 and shlex
1.3.0 already agreed.

Known differences that remain, none of them in the uploaded bytes:

* **The rest of the lock.** The probe also resolved oam_v8's normal
  dependencies newer: `temporal_capi` / `temporal_rs` /
  `timezone_provider` 0.2.3 -> 0.2.6, the icu4x crates 2.2 -> 2.4,
  `diplomat*` 0.15 -> 0.16, and their small helpers (zerovec, yoke,
  tinystr, ...). cargo compiles those as rlibs for the consumer's link; the
  release's static lib is GN's output and the binding is bindgen's, so
  neither contains them. Left at the lock's versions on purpose: a consumer
  resolves them in its own lock anyway.
* **dev-dependencies** (trybuild, the wgpu/winit example stack) exist only
  in oam_v8's lock; the probe never saw them, and `--lib` never builds them.
* **The layout** (section 5: the probe without `--target` vs the crate with
  `--lib --target <triple>`), which moves `gn_out` and so paths, not the
  binding.
* **Windows arm64 libclang:** now the same file v150.89.0 loaded (LLVM
  22.1.7, sha256 `2a753fb820bd...`, pinned by build-v8.sh); an earlier
  draft of the pipeline took scoop's llvm-arm64 22.1.8 from PATH.

So a build-v8.sh rebuild of a commit carrying this lock should reproduce
the shipped Windows bindings byte for byte; that has not been run yet (it
needs a full build, not a preflight).

## 6. Versus denoland's release

Not expected to match, for known reasons, any one of which is enough:

* upstream's `gzip -9c` stores the file name and mtime in every `.gz`;
* upstream builds `aarch64-pc-windows-msvc` as a cargo cross build on an x64
  runner. This box builds natively with GN host tools emulated: the same
  GN host_cpu=x64, but a different cargo layout and different paths;
* the binding comes from a different libclang (upstream: LLVM 19 on Linux,
  Xcode's on macOS, the runner's LLVM on Windows);
* different MSVC / Windows SDK / Xcode builds.

The comparison that does carry meaning is the decompressed lib of a triple
whose toolchain identities can be matched to upstream's (Linux x64 with the
same sysroot, clang package and libclang 19). Treat any match as a bonus. It
is not a gate.
