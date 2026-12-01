#!/usr/bin/env bash
# =============================================================================
# build-v8.sh [--preflight] <triple> -- build ONE oam_v8 prebuilt (the static
# V8 library and its generated src_binding.rs) from source and write the
# release assets oam consumes, a SHA256SUMS fragment and a provenance manifest.
#
#   OAM_V8_WORK=<dir> OAM_V8_REF=<commit or tag> scripts/build-v8.sh aarch64-pc-windows-msvc
#   OAM_V8_WORK=<dir> OAM_V8_REF=<commit or tag> scripts/build-v8.sh --preflight aarch64-pc-windows-msvc
#
# --preflight runs everything up to and including `gn gen` (checkout, line
# endings, submodules, patches, every toolchain byte fetched from the
# toolchain store and hash-checked, the build environment, then cargo with
# v8's build.rs through clang/Rust-toolchain setup and gn gen) and stops
# before ninja: NINJA points at a path that does not exist, so build.rs
# panics at its first ninja call, after gn gen wrote args.gn and build.ninja.
# It then prints what it verified and copies args.gn to dist/<triple>/preflight.
#
# Home: oam_v8's scripts/ directory, next to scripts/patches/ and
# scripts/cipd-pins.tsv, so the script and its inputs are part of the source
# commit the provenance names (build.*_origin = "source").
#
# Each triple has ONE host recipe: the one that built v150.89.0 (the release
# driver's recipes, measured on each host; docs/release-v8.md section 1):
#
#   aarch64-pc-windows-msvc   the arm64 Windows box, native. gn is the
#                             windows-amd64 package under x64 emulation (CIPD
#                             has no windows-arm64 gn), ninja the native arm64
#                             one; vs2026_install names the Build Tools under
#                             Program Files (x86); patch build/0001 (dbghelp
#                             optional); a short path (subst drive: ninja hit
#                             MAX_PATH); LF checkout; bindgen loads the host's
#                             arm64 libclang (C:/Program Files/LLVM,
#                             pinned by sha256). SHIPPED v150.89.0.
#   x86_64-pc-windows-msvc    the SAME arm64 box, a CROSS build: the arm64
#                             Rust toolchain with the x86_64-pc-windows-msvc
#                             target, `--target x86_64-pc-windows-msvc`,
#                             GN_ARGS target_cpu="x64" (build.rs sets
#                             target_cpu only for arm targets), the same gn,
#                             ninja and arm64 libclang as the arm64 triple
#                             (the build script runs on the arm64 host). On
#                             an x64 Windows host it is a native build with
#                             the Chromium Rust toolchain's libclang.
#                             SHIPPED v150.89.0 (cross, from arm64).
#   aarch64-apple-darwin      the arm64 build Mac, native; needs FULL Xcode
#                             (refused without it). SHIPPED v150.89.0.
#   x86_64-apple-darwin       the SAME arm64 Mac, a CROSS build: the arm64
#                             Rust toolchain with the x86_64-apple-darwin
#                             target, `--target x86_64-apple-darwin`, and
#                             GN_ARGS target_cpu="x64". Every tool runs
#                             native arm64; only the smoke binary runs under
#                             Rosetta. (The all-Rosetta shape FAILED: lld
#                             cannot parse the macOS 27.2 SDK's libSystem.tbd,
#                             "unknown architecture arm64e.x1".) SHIPPED.
#   x86_64-unknown-linux-gnu  the linux leg's x86_64 container, native:
#                             Chromium's pinned Debian amd64 sysroot
#                             (GN_ARGS use_sysroot=true), libclang from
#                             Chromium's Rust toolchain with -resource-dir from
#                             the clang package. SHIPPED v150.89.0.
#   aarch64-unknown-linux-gnu the SAME x86_64 container, a CROSS, LIB-ONLY
#                             build (no aarch64 linker or runner there, so
#                             no smoke): `--target aarch64-unknown-linux-gnu`;
#                             build.rs itself sets target_cpu="arm64" and
#                             use_sysroot=true and runs install-sysroot.py
#                             for arm64 and amd64 -- this script installs
#                             both verified images first, so those runs find
#                             them; bindgen gets --sysroot=<arm64 sysroot>
#                             (the container's /usr/include has no aarch64
#                             bits/ headers). SHIPPED v150.89.0.
#
# (oam_engine's own build refuses cross-compilation because it generates the
# startup snapshot by running V8 on the build host; this script builds only
# the V8 library and its binding, which have no such constraint.)
#
# Source and toolchain origins (defaults):
#   source     YawLabs/oam_v8 (package oam_v8, [lib] name v8), every
#              submodule on a public YawLabs mirror (OAM_V8_ORIGIN_ALLOW)
#   toolchain  the public YawLabs/oam-toolchain-blobs releases (Linux_x64, Mac,
#              Mac_arm64, Win: Chromium clang + Rust toolchain; cipd: gn +
#              ninja; sysroots: the Debian sysroot; manifest: SHA256SUMS).
#              Every download is checked against BOTH the pin in the source
#              (v8/DEPS, sysroots.json, cipd-pins.tsv) and the manifest's
#              SHA256SUMS, and is refused when they disagree.
#              One store gap: the Debian bullseye ARM64 sysroot (only the
#              aarch64-linux cross build needs it) is not in the store yet;
#              it is fetched from its sysroots.json URL and checked against
#              sysroots.json's sha256 (toolchain.sysroot.*.fetched_from
#              records which), and taken from the store once it is listed.
#
# Layout (everything under OAM_V8_WORK; nothing is written elsewhere except
# the checkout's own gitignored download dirs and, on Windows, a subst drive):
#
#   $WORK/src                 the oam_v8 checkout WITH submodules, LF on disk
#                             (this script checks it, never clones it)
#   $WORK/dl                  verified toolchain downloads (the manifest's
#                             SHA256SUMS, a local clang mirror laid out like
#                             the blobs releases, the Chromium Rust toolchain
#                             tarball, the CIPD zips, the sysroot image)
#   $WORK/tools/<triple>      gn + ninja (CIPD packages, from the blobs)
#   $WORK/cargo-home          an isolated CARGO_HOME (no config.toml allowed)
#   $WORK/t/<triple>          an isolated CARGO_TARGET_DIR (must be fresh)
#   $WORK/pf/<triple>         --preflight's CARGO_TARGET_DIR (wiped each run)
#   $WORK/meta/<triple>       scratch for this script (python venv, ...)
#   $WORK/dist/<triple>       THE OUTPUTS: the .gz, the binding, provenance,
#                             SHA256SUMS.<triple> (the release's fragment),
#                             the oam pin fragment, args.gn, the build log;
#                             --preflight writes only dist/<triple>/preflight
#   $WORK/.build-v8.lock      held for the whole run: one build per work root
#                             at a time (see "One build per work root" below)
#
# Inputs (environment):
#   OAM_V8_WORK               required; see the layout above
#   OAM_V8_REF                required: the commit (or tag) the checkout must
#                             sit on; HEAD must equal <ref>^{commit}
#   OAM_V8_PATCHES            patch series dir (default: <support>/patches,
#                             where <support> is $SRC/scripts when the
#                             checkout carries this script, else this
#                             script's dir):
#                             <submodule path>/NNNN-*.patch, applied in
#                             C-locale order to that submodule on every triple
#   OAM_V8_CIPD_PINS          gn/ninja instance pins (default:
#                             <support>/cipd-pins.tsv)
#   OAM_V8_RUST_TOOLCHAIN     X.Y.Z (default 1.100.0: the toolchain that
#                             built v150.89.0, oam's pin. The checkout's
#                             rust-toolchain.toml says 1.91.0, upstream's
#                             development pin, and is not used)
#   OAM_V8_JOBS               parallel jobs for cargo and (through cargo's
#                             NUM_JOBS) ninja; default $CARGO_BUILD_JOBS when
#                             set (read before the scrub), else 4. A V8
#                             build at full width can exhaust a shared box's
#                             memory; v150.89.0 was built at 4 or less
#   OAM_V8_NICE=0             do not lower this run's priority (default: nice
#                             10 on macOS/Linux, BelowNormal on Windows,
#                             which every child process inherits)
#   OAM_V8_LIBCLANG_PATH      dir holding libclang for bindgen (default: per
#                             triple, see "libclang" below)
#   OAM_V8_ORIGIN_ALLOW       space-separated URL prefixes a submodule's
#                             .gitmodules URL may start with (default:
#                             https://github.com/YawLabs/ -- oam_v8's
#                             submodules point at the public YawLabs
#                             mirrors); others are recorded as not
#                             allowlisted, and warned about
#   OAM_V8_TOOLCHAIN_BLOBS    base URL of the toolchain mirror (default:
#                             https://github.com/YawLabs/oam-toolchain-blobs/releases/download);
#                             <base>/<release>/<asset>, with
#                             <base>/manifest/SHA256SUMS listing
#                             "<sha256>  <release>/<asset>" for every asset.
#                             The base is also the CDS_CLANG_BUCKET_OVERRIDE
#                             form (<base>/<host>/clang-<ver>.tar.xz); the
#                             build itself is pointed at a local verified
#                             copy of it, since update.py checks no hash
#   OAM_V8_SUBST_DRIVE        Windows: drive letter for the short path
#                             (default V; "none" builds in OAM_V8_WORK as
#                             it is, still under the MAX_PATH budget check)
#   OAM_V8_REUSE_TARGET=1     allow a non-empty target dir (provenance then
#                             says "incremental": true)
#   OAM_V8_ALLOW_CARGO_CONFIG=1  allow a .cargo/config(.toml) above the
#                             checkout (its sha256 is recorded)
#   OAM_V8_SKIP_SMOKE=1       skip the link-and-run check of the assets
#                             (always skipped for the lib-only aarch64-linux
#                             cross build)
#   OAM_V8_HOST_NOTE          free text recorded as host.note (e.g. "debian:12
#                             container, Lima vz VM, Rosetta")
#
# Needs: bash 3.2+ (macOS /bin/bash is fine), git, python3 (with the venv
# module), curl, gzip, sha256sum or shasum, rustup; Windows: Git Bash,
# cygpath, vswhere, VS Build Tools with the VC tools for the host and the
# target, the official arm64 LLVM 22.1.7 installer (C:/Program Files/LLVM:
# bindgen's pinned libclang) on an arm64 host; macOS:
# an arm64 Mac, full Xcode selected with xcode-select, and (x86_64 smoke)
# Rosetta 2; Linux: an x86_64 host for both triples.
#
# Failure model: a bad input or host stops the script before the build
# (die). After the build, a check that fails is a PROBLEM: the outputs and
# the provenance are still written (with build.problems listing it) so the
# hours of build are inspectable, and the script exits 1. release-v8.md's
# gate refuses any provenance whose build.problems is not empty. Exit 0
# means every output exists, was hashed, and (unless skipped) linked and ran.
# --preflight: exit 0 means every pre-ninja check passed and gn gen ran.
# =============================================================================
set -euo pipefail

PROG="build-v8"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
TAB=$'\t'
NL=$'\n'

die()  { echo "$PROG: FAIL: $*" >&2; exit 1; }
step() { printf '\n== %s: %s\n' "$PROG" "$*"; }
note() { printf '   %s\n' "$*"; }
warn() { echo "$PROG: WARNING: $*" >&2; }

PREFLIGHT=0
if [ "${1:-}" = --preflight ]; then PREFLIGHT=1; shift; fi
TRIPLE="${1:-}"
[ -n "$TRIPLE" ] || die "usage: build-v8.sh [--preflight] <triple>  (see the header for the supported triples)"
[ "$#" -eq 1 ] || die "usage: build-v8.sh [--preflight] <triple>: exactly one triple"

# Read before the scrub below unsets every CARGO_* variable: an operator (or
# Yaw's shell, which sets CARGO_BUILD_JOBS=2) that already caps cargo's width
# keeps that cap unless OAM_V8_JOBS says otherwise.
JOBS="${OAM_V8_JOBS:-${CARGO_BUILD_JOBS:-4}}"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || die "OAM_V8_JOBS / CARGO_BUILD_JOBS must be a positive integer, got '$JOBS'"

# --- the environment, scrubbed before anything runs --------------------------
# Everything v8's build.rs reads (its rerun-if-env-changed list), what bindgen,
# rustup and cargo read, and every PYTHON* knob, is unset here, before rustup,
# python or install-sysroot.py run. What the build needs is set again in step 6.
for v in RUSTY_V8_MIRROR RUSTY_V8_ARCHIVE RUSTY_V8_SRC_BINDING_PATH V8_FORCE_DEBUG \
         V8_FROM_SOURCE CLANG_BASE_PATH DISABLE_CLANG SCCACHE CCACHE EXTRA_GN_ARGS \
         GN_ARGS GN NINJA PYTHON CXXSTDLIB DENO_TRYBUILD OAM_V8_TRYBUILD DOCS_RS \
         PRINT_GN_ARGS RUSTFLAGS RUSTC RUSTDOC RUSTC_WRAPPER RUSTC_WORKSPACE_WRAPPER \
         RUSTFMT RUSTUP_TOOLCHAIN RUSTUP_DIST_SERVER RUSTUP_UPDATE_ROOT \
         LIBCLANG_PATH LIBCLANG_STATIC_PATH CLANG_PATH BINDGEN_EXTRA_CLANG_ARGS \
         CDS_CLANG_BUCKET_OVERRIDE NUM_JOBS DEPOT_TOOLS_WIN_TOOLCHAIN \
         vs2017_install vs2019_install vs2022_install vs2026_install \
         GYP_MSVS_OVERRIDE_PATH SOURCE_DATE_EPOCH; do
  unset "$v"
done
while IFS= read -r v; do unset "$v"; done \
  < <(compgen -e | grep -E '^(CARGO_|BINDGEN_EXTRA_CLANG_ARGS_|PYTHON)' || true)

# build.rs wraps every compile in sccache/ccache when `which` finds one; a
# cache is an unrecorded input. Refuse rather than edit PATH: dropping a whole
# PATH entry (Debian puts ccache in /usr/bin) would remove unrelated tools.
IFS=: read -r -a path_parts <<< "$PATH"
for p in "${path_parts[@]}"; do
  for c in sccache sccache.exe ccache ccache.exe; do
    [ ! -e "$p/$c" ] || die "$p/$c is on PATH; v8's build.rs would wrap every compile in it. Remove $p from PATH for this run (if it holds other tools, uninstall $c instead)"
  done
done

# --- the host ---------------------------------------------------------------
case "$(uname -s)" in
  MINGW* | MSYS*) HOST_OS=windows ;;
  Darwin)         HOST_OS=darwin ;;
  Linux)          HOST_OS=linux ;;
  *)              die "unsupported host OS: $(uname -s)" ;;
esac
# The NATIVE cpu. On an arm64 Windows box, Git Bash and Windows PowerShell
# 5.1 are x64 processes under emulation: uname -m, PROCESSOR_ARCHITECTURE
# and RuntimeInformation.OSArchitecture all say x64 there. The system
# environment in the registry names the machine's own architecture.
case "$HOST_OS" in
  windows)
    HOST_CPU="$(MSYS2_ARG_CONV_EXCL='*' reg query 'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' /v PROCESSOR_ARCHITECTURE 2>/dev/null \
      | tr -d '\r' | awk '$1 == "PROCESSOR_ARCHITECTURE" { print $3 }')"
    case "$HOST_CPU" in
      ARM64) HOST_CPU=arm64 ;;
      AMD64) HOST_CPU=x64 ;;
      *) die "cannot tell this Windows host's native cpu (registry PROCESSOR_ARCHITECTURE = '$HOST_CPU')" ;;
    esac ;;
  darwin)
    # Both mac triples are built on an arm64 Mac by native arm64 tools. Also
    # refuses a shell that itself runs under Rosetta (uname -m says x86_64
    # there): every child would inherit the translation.
    [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] \
      || die "$TRIPLE is built on an arm64 Mac (x86_64 as a cross build from it); this Mac is not arm64"
    [ "$(uname -m)" = arm64 ] \
      || die "this shell runs as $(uname -m) (under Rosetta?); run build-v8.sh from a native arm64 shell -- the x86_64 triple is a cross build, not a Rosetta build"
    HOST_CPU=arm64 ;;
  linux)
    case "$(uname -m)" in
      x86_64)  HOST_CPU=x64 ;;
      aarch64) HOST_CPU=arm64 ;;
      *) die "unsupported linux host cpu $(uname -m)" ;;
    esac ;;
esac

# --- per-triple facts --------------------------------------------------------
# OSK        os class
# LIBFILE    the static lib name in gn_out/obj
# ASSET_LIB  the release asset name of the decompressed lib
# CLANG_HOST the v8/DEPS / CDS host dir of Chromium's clang package (the
#            HOST's: clang runs on the build host)
# RT_OS/CPU  what tools/rust_toolchain.py evaluates DEPS conditions with
#            (the host's; on arm64 Windows DEPS maps it to the Win object)
# CIPD_*     the CIPD platforms for gn and ninja (gn is windows-amd64 on every
#            Windows host: CIPD has no windows-arm64 gn; ninja is native)
# VC_COMPONENTS the vswhere -requires list: the host's VC tools (cargo links
#            the build scripts for the host), the target's, and x86.x64 on
#            every Windows host (the GN host tools are x64: gn is x64)
# EMULATED   what runs translated on this host class (recorded, not inferred)
# HOST_TRIPLE the Rust host toolchain's triple; != TRIPLE for a cross build
# GN_TARGET_CPU what gn.effective.target_cpu must come out as
# GN_ARGS_ENV GN_ARGS for build.rs (use_sysroot for native linux x64;
#            target_cpu for the x64 cross builds, which build.rs does not set)
# SYSROOTS   Debian sysroots to install before the build ("<key>:<arch>")
# LIBONLY    1: the host can neither link nor run a target binary; no smoke
VC_COMPONENTS=""
GN_ARGS_ENV=""
HOST_TRIPLE="$TRIPLE"
SYSROOTS=""
LIBONLY=0
VC_ARM64=Microsoft.VisualStudio.Component.VC.Tools.ARM64
VC_X64=Microsoft.VisualStudio.Component.VC.Tools.x86.x64
case "$TRIPLE" in
  aarch64-pc-windows-msvc)
    [ "$HOST_OS:$HOST_CPU" = windows:arm64 ] || die "$TRIPLE is built natively on an arm64 Windows host (this is $HOST_OS/$HOST_CPU)"
    OSK=windows; LIBFILE=rusty_v8.lib; CLANG_HOST=Win; RT_OS=win; RT_CPU=arm64; GN_TARGET_CPU=arm64
    CIPD_GN=windows-amd64; CIPD_NINJA=windows-arm64
    VC_COMPONENTS="$VC_ARM64 $VC_X64"
    EMULATED="gn (windows-amd64), Chromium clang-cl/lld-link (Win x64 package) and every GN host tool (host_cpu=x64) under Windows x64 emulation" ;;
  x86_64-pc-windows-msvc)
    [ "$HOST_OS" = windows ] || die "$TRIPLE is built on a Windows host (this is $HOST_OS)"
    OSK=windows; LIBFILE=rusty_v8.lib; CLANG_HOST=Win; RT_OS=win; GN_TARGET_CPU=x64
    CIPD_GN=windows-amd64
    if [ "$HOST_CPU" = arm64 ]; then
      # v150.89.0's recipe: a cross build from the arm64 box.
      HOST_TRIPLE=aarch64-pc-windows-msvc; RT_CPU=arm64; CIPD_NINJA=windows-arm64
      GN_ARGS_ENV='target_cpu="x64"'
      VC_COMPONENTS="$VC_ARM64 $VC_X64"
      EMULATED="gn (windows-amd64), Chromium clang-cl/lld-link (Win x64 package) and every GN tool under Windows x64 emulation; cargo, rustc, the build scripts, ninja and bindgen run native arm64"
    else
      RT_CPU=x64; CIPD_NINJA=windows-amd64
      VC_COMPONENTS="$VC_X64"
      EMULATED="none"
    fi ;;
  aarch64-apple-darwin)
    [ "$HOST_OS" = darwin ] || die "$TRIPLE is built on an arm64 Mac (this is $HOST_OS)"
    OSK=darwin; LIBFILE=librusty_v8.a; CLANG_HOST=Mac_arm64; RT_OS=mac; RT_CPU=arm64; GN_TARGET_CPU=arm64
    CIPD_GN=mac-arm64; CIPD_NINJA=mac-arm64
    EMULATED="none" ;;
  x86_64-apple-darwin)
    # A cross build from the arm64 host: Chromium's Mac_arm64 clang, the
    # Mac_arm64 Rust toolchain, arm64 gn/ninja, the arm64 Rust toolchain.
    # build.rs pushes host_cpu="arm64" (its own cfg is the arm64 host) and
    # nothing for an x86_64 target, so target_cpu comes from GN_ARGS.
    [ "$HOST_OS" = darwin ] || die "$TRIPLE is built on an arm64 Mac, as a cross build (this is $HOST_OS)"
    OSK=darwin; LIBFILE=librusty_v8.a; CLANG_HOST=Mac_arm64; RT_OS=mac; RT_CPU=arm64; GN_TARGET_CPU=x64
    HOST_TRIPLE=aarch64-apple-darwin
    GN_ARGS_ENV='target_cpu="x64"'
    CIPD_GN=mac-arm64; CIPD_NINJA=mac-arm64
    EMULATED="none in the build (cross build from the arm64 host); the smoke binary, when the smoke runs, runs under Rosetta 2 (host.emulation records whether it did)" ;;
  x86_64-unknown-linux-gnu)
    [ "$HOST_OS:$HOST_CPU" = linux:x64 ] || die "$TRIPLE is built on an x86_64 Linux host (this is $HOST_OS/$HOST_CPU)"
    OSK=linux; LIBFILE=librusty_v8.a; CLANG_HOST=Linux_x64; RT_OS=linux; RT_CPU=x64; GN_TARGET_CPU=x64
    CIPD_GN=linux-amd64; CIPD_NINJA=linux-amd64
    # oam_v8's .gn sets use_sysroot=false and build.rs installs a sysroot
    # only for arm targets; the amd64 image is installed below.
    GN_ARGS_ENV="use_sysroot=true"
    SYSROOTS="bullseye_amd64:amd64"
    EMULATED="see host.emulation (an x86_64 container on an arm64 VM runs everything translated)" ;;
  aarch64-unknown-linux-gnu)
    # v150.89.0's recipe: the x86_64 container cross-builds the lib only.
    # v8/DEPS has no Linux_arm64 clang package, so there is no native arm64
    # Linux build of Chromium's toolchain to run on an arm64 host.
    [ "$HOST_OS:$HOST_CPU" = linux:x64 ] || die "$TRIPLE is a cross build from an x86_64 Linux host (this is $HOST_OS/$HOST_CPU; v8/DEPS has no Linux_arm64 clang)"
    OSK=linux; LIBFILE=librusty_v8.a; CLANG_HOST=Linux_x64; RT_OS=linux; RT_CPU=x64; GN_TARGET_CPU=arm64
    HOST_TRIPLE=x86_64-unknown-linux-gnu
    CIPD_GN=linux-amd64; CIPD_NINJA=linux-amd64
    # build.rs sets target_cpu="arm64" + use_sysroot=true and runs
    # install-sysroot.py for arm64 AND amd64 (host tools): both go first.
    SYSROOTS="bullseye_arm64:arm64 bullseye_amd64:amd64"
    LIBONLY=1
    EMULATED="see host.emulation (cross build; nothing aarch64 runs)" ;;
  *) die "unsupported triple '$TRIPLE'" ;;
esac
case "$LIBFILE" in
  *.lib) ASSET_LIB="rusty_v8_release_${TRIPLE}.lib" ;;
  *)     ASSET_LIB="librusty_v8_release_${TRIPLE}.a" ;;
esac
ASSET_GZ="${ASSET_LIB}.gz"
ASSET_BIND="src_binding_release_${TRIPLE}.rs"
ASSET_PROV="provenance_release_${TRIPLE}.json"
ASSET_SUMS="SHA256SUMS.${TRIPLE}"
CROSS=false; [ "$HOST_TRIPLE" = "$TRIPLE" ] || CROSS=true

# Path spellings: native tools on Windows want C:/... (mixed) or C:\...
mpath() { if [ "$HOST_OS" = windows ]; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
wpath() { if [ "$HOST_OS" = windows ]; then cygpath -w "$1"; else printf '%s\n' "$1"; fi; }
upath() { if [ "$HOST_OS" = windows ]; then cygpath -u "$1"; else printf '%s\n' "$1"; fi; }

sha256_of() {
  local out
  [ -f "$1" ] || { echo "sha256_of: no file $1" >&2; return 1; }
  if command -v sha256sum >/dev/null 2>&1; then out="$(sha256sum "$1")"
  else out="$(shasum -a 256 "$1")"; fi
  printf '%s\n' "${out%% *}"
}
sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | awk '{ print $1 }'
}

for tool in git python3 curl gzip rustup awk sed; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not on PATH"
done
command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 \
  || die "neither sha256sum nor shasum is on PATH"

T_START="$(date +%s)"

# A V8 build is hours of every core; it should not starve the box. On
# Windows the priority class is lowered on this shell's own process (Git
# Bash's winpid): BelowNormal is inherited by every process it starts.
RUN=()
if [ "${OAM_V8_NICE:-1}" != 0 ]; then
  if [ "$HOST_OS" = windows ]; then
    winpid="$(cat "/proc/$$/winpid" 2>/dev/null || true)"
    if [ -n "$winpid" ] && powershell -NoProfile -Command "(Get-Process -Id $winpid).PriorityClass = 'BelowNormal'" >/dev/null 2>&1; then
      note "priority: BelowNormal (inherited by the build)"
    else
      warn "could not lower this run's priority (OAM_V8_NICE=0 silences this)"
    fi
  else
    RUN=(nice -n 10)
  fi
fi

# --- work root (and the Windows short path) ----------------------------------
[ -n "${OAM_V8_WORK:-}" ] || die "OAM_V8_WORK is not set (the work root; the checkout must be at \$OAM_V8_WORK/src)"
[ -n "${OAM_V8_REF:-}" ] || die "OAM_V8_REF is not set: the oam_v8 commit (or tag) to build. oam_v8 has no default ref (a release is tagged AFTER its builds pass the gate, release-v8.md)"
WORK="$(cd "$OAM_V8_WORK" 2>/dev/null && pwd)" || die "OAM_V8_WORK=$OAM_V8_WORK is not a directory"
case "$WORK" in *[[:space:]]*) die "OAM_V8_WORK ($WORK) contains whitespace; bindgen's BINDGEN_EXTRA_CLANG_ARGS and several GN actions split on it" ;; esac
WORK_REAL="$WORK"      # the long spelling, recorded in provenance
SUBST_CREATED=""
LOCK=""

cleanup() {
  if [ -n "$SUBST_CREATED" ]; then
    MSYS2_ARG_CONV_EXCL='*' subst "${SUBST_CREATED}:" /D >/dev/null 2>&1 || true
  fi
  if [ -n "$LOCK" ]; then
    rm -f "$LOCK/owner" 2>/dev/null || true
    rmdir "$LOCK" 2>/dev/null || true
  fi
}
trap cleanup EXIT
# A signal ends the run through exit, so the EXIT trap above always runs.
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# One build per work root at a time. Builds sharing a root share its checkout,
# the unpacked Chromium Rust toolchain (deleted and re-unpacked by every run),
# the isolated CARGO_HOME and, on Windows, the subst drive (which the run that
# mapped it removes on exit, under any run still building through it). mkdir
# is atomic on every host this runs on and needs nothing bash 3.2 lacks. The
# lock is removed on exit, including on INT/TERM/HUP. A lock left by a run
# that could not clean up (SIGKILL, a power cut, a VM stopped mid-build) is
# STALE, and this script never removes a lock it did not take: the refusal
# says whether the recorded pid is still running on this host; check that no
# build-v8.sh is using the root, then delete the lock directory by hand.
LOCK_DIR="$WORK_REAL/.build-v8.lock"
THIS_HOST="$(uname -n 2>/dev/null || echo unknown)"
# The STALE hint compares the host name and asks kill -0: it cannot see
# across pid namespaces, so a live owner in a sibling container that shares
# the host name reads as stale. It is advice only; nothing is auto-deleted.
if lock_err="$(mkdir "$LOCK_DIR" 2>&1)"; then
  LOCK="$LOCK_DIR"
  printf 'pid %s\nhost %s\ntriple %s\nstarted %s\n' "$$" "$THIS_HOST" "$TRIPLE" "$(date -u +%FT%TZ)" > "$LOCK/owner"
elif [ ! -d "$LOCK_DIR" ]; then
  # Not held: mkdir failed for its own reason (read-only or full filesystem,
  # no permission on the work root). Say that, not "locked".
  die "cannot create the lock directory $LOCK_DIR: ${lock_err:-mkdir failed} (if another run released the lock at this moment, run again)"
else
  owner="$(tr '\n' ' ' < "$LOCK_DIR/owner" 2>/dev/null | sed 's/ *$//' || true)"
  o_pid="$(sed -n 's/^pid //p' "$LOCK_DIR/owner" 2>/dev/null || true)"
  o_host="$(sed -n 's/^host //p' "$LOCK_DIR/owner" 2>/dev/null || true)"
  state="held"
  if [ -n "$o_pid" ] && [ "$o_host" = "$THIS_HOST" ] && ! kill -0 "$o_pid" 2>/dev/null; then
    state="probably STALE: pid $o_pid is not running on this host (a run in another pid namespace, such as a container, would also look like this)"
  fi
  die "the work root $WORK_REAL is locked by another build-v8.sh run (${owner:-no owner file}), $state. Builds that share an OAM_V8_WORK must run one after the other. If no build is using it, delete $LOCK_DIR and run again"
fi

if [ "$HOST_OS" = windows ] && [ "${OAM_V8_SUBST_DRIVE:-V}" = none ]; then
  step "Windows short path"
  note "OAM_V8_SUBST_DRIVE=none: building in $(mpath "$WORK") as it is (the MAX_PATH budget is still checked)"
elif [ "$HOST_OS" = windows ]; then
  step "Windows short path"
  # ninja is not long-path aware: Phase 0 died opening a 268-character .ninja
  # path with LongPathsEnabled=1. Build through a subst drive mapped to WORK.
  drive="${OAM_V8_SUBST_DRIVE:-V}"
  case "$drive" in [A-Za-z]) ;; *) die "OAM_V8_SUBST_DRIVE must be one drive letter, got '$drive'" ;; esac
  drive="$(printf '%s' "$drive" | tr '[:lower:]' '[:upper:]')"
  want="$(cygpath -w "$WORK")"
  mapped="$(MSYS2_ARG_CONV_EXCL='*' subst | tr -d '\r' | sed -n "s/^${drive}:\\\\: => //p")"
  if [ -z "$mapped" ]; then
    [ ! -e "/$(printf '%s' "$drive" | tr '[:upper:]' '[:lower:]')/" ] \
      || die "drive ${drive}: exists and is not a subst mapping -- pick another OAM_V8_SUBST_DRIVE"
    MSYS2_ARG_CONV_EXCL='*' subst "${drive}:" "$want" || die "subst ${drive}: $want failed"
    SUBST_CREATED="$drive"
    note "mapped ${drive}: => $want (removed again on exit)"
  elif [ "${mapped%\\}" = "${want%\\}" ]; then
    note "reusing ${drive}: => $want"
  else
    die "drive ${drive}: is already mapped to $mapped, not $want"
  fi
  WORK="$(cygpath -u "${drive}:\\")"
  WORK="${WORK%/}"
fi

SRC="$WORK/src"
DL="$WORK/dl"
TOOLS="$WORK/tools/$TRIPLE"
CHOME="$WORK/cargo-home"
META="$WORK/meta/$TRIPLE"
if [ "$PREFLIGHT" = 1 ]; then
  # Its own target dir (wiped each run) and dist subdir: a preflight never
  # touches a real build's target dir or outputs.
  CT="$WORK/pf/$TRIPLE"
  DIST="$WORK/dist/$TRIPLE/preflight"
  rm -rf "$CT" "$DIST"
else
  CT="$WORK/t/$TRIPLE"
  DIST="$WORK/dist/$TRIPLE"
fi
LOG="$DIST/build.log"
[ -f "$SRC/Cargo.toml" ] || die "no checkout at $SRC. Make one with LF line endings and long paths (Windows' scoop git sets core.autocrlf=true system-wide, and core.eol defaults to native = CRLF for 'text=auto' files, as in dragonbox; the -c options before 'clone' override both and pass to the submodule clones; the ones after it persist in the new repo's config, for any later 'git submodule update' there):
  git -c core.autocrlf=false -c core.eol=lf -c core.longpaths=true \\
    clone -c core.autocrlf=false -c core.eol=lf -c core.longpaths=true --depth 1 --branch <tag> \\
      --recurse-submodules --shallow-submodules https://github.com/YawLabs/oam_v8 $WORK_REAL/src"
mkdir -p "$DL" "$TOOLS" "$CHOME" "$CT" "$META" "$DIST"
rm -f "$META"/*.tsv "$META/problems.txt"

# facts.tsv: "dotted.key<TAB>value" scalars the provenance writer nests. An
# empty value (a lookup that printed nothing, or a failed $(...) inside the
# argument, which set -e does not catch) is recorded as "unknown".
fact() {
  local v="$2"
  v="${v//$TAB/ }"
  [ -n "$v" ] || v=unknown
  printf '%s\t%s\n' "$1" "$v" >> "$META/facts.tsv"
}
# A post-build check that failed: recorded, outputs still written, exit 1.
problem() { printf '%s\n' "$*" >> "$META/problems.txt"; echo "$PROG: PROBLEM: $*" >&2; }

# --- macOS: full Xcode, before anything that assumes it ----------------------
if [ "$OSK" = darwin ]; then
  # Phase 0: with only the Command Line Tools the build dies in gn gen
  # (sdk_info.py / find_sdk.py need xcodebuild); with Xcode 27.2 installed
  # the arm64 build ran clean with no extra environment. No CLT fallback.
  case "$(xcode-select -p 2>/dev/null || true)" in
    "") die "full Xcode is required and xcode-select reports no developer dir. Install Xcode, then run: sudo xcode-select -s /Applications/Xcode.app" ;;
    */CommandLineTools*) die "full Xcode is required; xcode-select points at the Command Line Tools ($(xcode-select -p)), which Chromium's build/config/apple/sdk_info.py and build/mac/find_sdk.py cannot use. Install Xcode, then run: sudo xcode-select -s /Applications/Xcode.app" ;;
  esac
  xcodebuild -version >/dev/null 2>&1 || die "full Xcode is required (build/config/apple/sdk_info.py and build/mac/find_sdk.py run xcodebuild, and bindgen loads the Xcode toolchain's libclang); 'xcodebuild -version' fails here (license not accepted? run: sudo xcodebuild -license accept)"
fi
if [ "$TRIPLE" = x86_64-apple-darwin ] && [ "${OAM_V8_SKIP_SMOKE:-0}" != 1 ]; then
  # The build is native arm64; only the smoke binary (x86_64) needs Rosetta.
  /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null \
    || die "Rosetta 2 is not installed: the x86_64 smoke binary cannot run (softwareupdate --install-rosetta, or OAM_V8_SKIP_SMOKE=1)"
fi

# --- python: an isolated venv ------------------------------------------------
# build.rs runs $PYTHON (update.py, rust_toolchain.py, install-sysroot.py,
# get_bindgen_args.py) and GN runs it for every action script. A bare system
# interpreter executes its site-packages' .pth files on every start (measured
# on the arm64 Windows box: an unrelated editable install's .pth runs even
# under -I). A venv without system site-packages runs none of them, and still
# lets the scripts import their sibling modules (-I/-P would not).
PY_REAL="$(upath "$(python3 -S -c 'import sys; print(sys.executable)' | tr -d '\r')")"
[ -x "$PY_REAL" ] || die "python3's sys.executable ($PY_REAL) is not executable"
VENV="$META/venv"
rm -rf "$VENV"
"$PY_REAL" -S -m venv --without-pip "$(mpath "$VENV")" \
  || die "python3 -m venv failed (Debian: apt install python3-venv)"
if [ "$HOST_OS" = windows ]; then PY_VENV="$VENV/Scripts/python.exe"; else PY_VENV="$VENV/bin/python3"; fi
[ -x "$PY_VENV" ] || die "the venv has no interpreter at $PY_VENV"
PY="$PY_VENV"
"$PY" -c 'import sys; sys.exit(0 if sys.prefix != sys.base_prefix else 1)' \
  || die "$PY is not running inside the venv"

HELPER="$META/helper.py"
cat > "$HELPER" <<'PYEOF'
import base64, hashlib, io, json, os, re, sys, tarfile, zipfile

def load_deps(src):
    g = {'Str': str}
    def Var(name):
        if name == 'rbe_instance':
            return 'projects/rbe-chromium-untrusted/instances/default_instance'
        return g['vars'][name]
    g['Var'] = Var
    with open(os.path.join(src, 'v8', 'DEPS')) as f:
        exec(f.read(), g)
    return g

def gcs_object(src, name):
    for dep in load_deps(src)['deps'].values():
        if isinstance(dep, dict) and dep.get('dep_type') == 'gcs':
            for o in dep['objects']:
                if o['object_name'] == name:
                    return dep['bucket'], o
    sys.exit('no gcs object %s in v8/DEPS' % name)

def cmd_clang_version(src):
    s = open(os.path.join(src, 'tools', 'clang', 'scripts', 'update.py')).read()
    rev = re.search(r"^CLANG_REVISION = '([^']+)'", s, re.M).group(1)
    sub = re.search(r"^CLANG_SUB_REVISION = (\d+)", s, re.M).group(1)
    print('%s\t%s' % (rev, sub))

def cmd_gcs(src, name):
    bucket, o = gcs_object(src, name)
    print('%s\t%s\t%s' % (bucket, o['sha256sum'], o['size_bytes']))

def cmd_rust_toolchain(src, host_os, host_cpu):
    dep = load_deps(src)['deps']['third_party/rust-toolchain']
    env = {'host_os': host_os, 'host_cpu': host_cpu}
    hits = [o for o in dep['objects'] if eval(o['condition'], env)]
    if len(hits) != 1:
        sys.exit('rust-toolchain: %d DEPS objects match %s' % (len(hits), env))
    o = hits[0]
    print('%s\t%s\t%s' % (dep['bucket'], o['object_name'], o['sha256sum']))

def cmd_var(src, name):
    print(load_deps(src)['vars'][name])

def cmd_cargo_names(toml):
    # [package] name and [lib] name, without a TOML library (python 3.9+).
    sec, names = None, {}
    for line in open(toml, encoding='utf-8'):
        m = re.match(r'^\s*\[([^\]]+)\]\s*(#.*)?$', line)
        if m:
            sec = m.group(1).strip()
            continue
        m = re.match(r'^\s*name\s*=\s*"([^"]+)"', line)
        if m and sec in ('package', 'lib') and sec not in names:
            names[sec] = m.group(1)
    print('%s\t%s' % (names.get('package', ''), names.get('lib', '')))

def _iid_digest(iid):
    # CIPD instance ids: 40 hex chars = legacy SHA-1 of the package; otherwise
    # base64url(digest + one algorithm byte), 2 = SHA-256.
    if re.fullmatch(r'[0-9a-f]{40}', iid):
        return 'sha1', bytes.fromhex(iid)
    raw = base64.urlsafe_b64decode(iid + '=' * (-len(iid) % 4))
    algo = {1: 'sha1', 2: 'sha256'}.get(raw[-1])
    if algo is None:
        sys.exit('CIPD instance id %s: unknown hash algorithm byte %d' % (iid, raw[-1]))
    return algo, raw[:-1]

def _safe_extract_tar(t, outdir, members=None):
    if hasattr(tarfile, 'data_filter'):
        t.extractall(path=outdir, members=members, filter='data')
    else:
        t.extractall(path=outdir, members=members)

def cmd_cipd_pin(pins, package, version):
    # The pinned instance id for package @ version, and the package zip's
    # sha256 it encodes (the blobs name the zip by that sha256). Only
    # SHA-256 ids: the blobs manifest lists sha256 only.
    want = None
    with open(pins, encoding='utf-8') as f:
        for line in f:
            if line.startswith('#') or not line.strip():
                continue
            p, v, i = line.rstrip('\n').split('\t')
            if p == package and v == version:
                want = i
    if want is None:
        sys.exit('%s has no pin for %s @ %s: resolve it, check it, and add it' % (pins, package, version))
    algo, digest = _iid_digest(want)
    if algo != 'sha256':
        sys.exit('%s pins %s @ %s by a %s instance id; re-pin it by its SHA-256 id' % (pins, package, version, algo))
    print('%s\t%s' % (want, digest.hex()))

def cmd_unzip(zpath, outdir):
    with open(zpath, 'rb') as f:
        data = f.read()
    package = os.path.basename(zpath)
    os.makedirs(outdir, exist_ok=True)
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        for info in z.infolist():
            n = info.filename
            if n.startswith('/') or '..' in n.split('/') or ':' in n:
                sys.exit('CIPD %s: unsafe member %r' % (package, n))
        z.extractall(outdir)
        if os.name != 'nt':
            for info in z.infolist():
                hi = info.external_attr >> 16
                if hi and not info.is_dir():
                    p = os.path.join(outdir, info.filename)
                    os.chmod(p, os.stat(p).st_mode | hi)

def cmd_sysroot_json(src_json, key, url_prefix, out):
    # sysroots.json with only <key>, its URL re-pointed at url_prefix (a
    # file:// mirror of the verified image); install-sysroot.py still checks
    # the Sha256Sum against what it fetched.
    with open(src_json, encoding='utf-8') as f:
        d = json.load(f)
    if key not in d:
        sys.exit('%s has no %s' % (src_json, key))
    e = dict(d[key])
    upstream = e['URL']
    e['URL'] = url_prefix
    with open(out, 'w', encoding='utf-8', newline='\n') as f:
        json.dump({key: e}, f, indent=4, sort_keys=True)
        f.write('\n')
    # sha256, the upstream URL prefix (what build.rs's own install-sysroot.py
    # run compares .stamp with), the sysroot dir name
    print('%s\t%s\t%s' % (e['Sha256Sum'], upstream, e['SysrootDir']))

def cmd_file_url(path):
    # A file:// URL urllib.request opens on this OS (C:/x -> file:///C:/x).
    p = os.path.abspath(path).replace('\\', '/')
    print('file://' + ('' if p.startswith('/') else '/') + p)

def cmd_untar_xz(tarball, outdir):
    os.makedirs(outdir, exist_ok=True)
    with tarfile.open(tarball, mode='r:xz') as t:
        _safe_extract_tar(t, outdir)

def cmd_clang_resource(tarball, outdir):
    # Unpack only lib/clang/<major>/include from the (already verified) clang
    # package: the resource dir bindgen's libclang lacks. Prints the dir.
    os.makedirs(outdir, exist_ok=True)
    pat = re.compile(r'^(?:\./)?lib/clang/(\d+)/include(?:/|$)')
    with tarfile.open(tarball, mode='r:xz') as t:
        members = [m for m in t.getmembers() if pat.match(m.name)]
        majors = sorted({pat.match(m.name).group(1) for m in members})
        if len(majors) != 1:
            sys.exit('%s: expected one lib/clang/<major>/include, found %s' % (tarball, majors))
        _safe_extract_tar(t, outdir, members)
    print(os.path.join(outdir, 'lib', 'clang', majors[0]).replace('\\', '/'))

def _tsv(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding='utf-8') as f:
        return [l.rstrip('\n').split('\t') for l in f if l.strip()]

def _nest(d, key, value):
    parts = key.split('.')
    for p in parts[:-1]:
        d = d.setdefault(p, {})
    d[parts[-1]] = value

INT_KEYS = {'schema_version', 'host.cpus', 'host.windows.longest_source_path'}
BOOL_KEYS = {'build.incremental', 'build.cross'}

def _typed(key, value):
    # Typed by key, never by value: a string that reads "true" stays a string.
    if key in BOOL_KEYS:
        if value not in ('true', 'false'):
            sys.exit('provenance: %s must be true/false, got %r' % (key, value))
        return value == 'true'
    if key in INT_KEYS or key.endswith('_bytes') or key.endswith('_seconds'):
        if value == 'unknown':
            return value
        return int(value)
    return value

def _redactor(pairs):
    """pairs: 'TOKEN=root' strings. Returns redact(text, skip_tokens) that
    rewrites every spelling of each root (/, \\ and \\\\ separators, and for
    a drive root X:/... also the MSYS spelling /x/...) to its token, longest
    root first, only where the root starts and ends at a path boundary.
    Case-insensitive on Windows, where C:/Users/x and c:/users/x are one path."""
    rules = []
    for pair in pairs:
        tok, _, root = pair.partition('=')
        root = root.rstrip('/\\')
        if not tok or len(root) < 2:
            continue
        sps = {root, root.replace('/', '\\'), root.replace('/', '\\\\')}
        # The bash side runs under MSYS on Windows, so a path it interpolates
        # (a problem line) may read /v/... or /c/Users/... for V: or C:/Users.
        d = re.match(r'^([A-Za-z]):(?:/(.*))?$', root.replace('\\', '/'))
        if d:
            sps.add('/' + d.group(1).lower() + ('/' + d.group(2) if d.group(2) else ''))
        for sp in sps:
            rules.append((len(sp), tok, sp))
    rules.sort(key=lambda r: r[0], reverse=True)
    flags = re.IGNORECASE if os.name == 'nt' else 0
    # A boundary on both sides: V: must not match inside 'rev: ', nor
    # /home/al inside /home/alice. A root glued to a one-letter dash flag
    # (-I<root>, -L<root>) also counts as starting at a boundary when the dash
    # does. For a root that is not itself /-led, an MSVC-style /I<root> does
    # too; a /-led root (/home/x, /c/Users/x) never takes the /X form, or
    # /a/v/... would match the MSYS root /v.
    word = r'A-Za-z0-9_.+\-'
    def start(sp):
        alts = [r'(?<![%s])' % word,
                r'(?<=(?<![%s/])-[A-Za-z])' % word]
        if not sp.startswith(('/', '\\')):
            alts.append(r'(?<=(?<![%s/])/[A-Za-z])' % word)
        return '(?:' + '|'.join(alts) + ')'
    compiled = [(tok, re.compile(start(sp) + re.escape(sp) + r'(?![%s])' % word, flags))
                for _, tok, sp in rules]
    def redact(text, skip=()):
        for tok, rx in compiled:
            if tok not in skip:
                text = rx.sub(lambda m, t=tok: t, text)
        return text
    return redact

def _walk(node, fn, path=()):
    if isinstance(node, dict):
        return {k: _walk(v, fn, path + (k,)) for k, v in node.items()}
    if isinstance(node, list):
        return [_walk(v, fn, path) for v in node]
    if isinstance(node, str):
        return fn(node, path)
    return node

def cmd_provenance(meta, args_gn, out, *pairs):
    redact = _redactor(pairs)
    doc = {}
    for k, v in _tsv(os.path.join(meta, 'facts.tsv')):
        _nest(doc, k, _typed(k, v))
    patches = {}
    for sub, f, sha in _tsv(os.path.join(meta, 'patches.tsv')):
        patches.setdefault(sub, []).append({'file': f, 'sha256': sha})
    series = {r[0]: r[1:] for r in _tsv(os.path.join(meta, 'series.tsv'))}
    subs = []
    for path, commit, url, gm_url, allowed in _tsv(os.path.join(meta, 'submodules.tsv')):
        e = {'path': path, 'commit': commit, 'url': url, 'gitmodules_url': gm_url,
             'origin_allowlisted': allowed == 'true', 'patched': path in series}
        if path in series:
            s = series[path]
            e['patches'] = patches[path]
            e['patch_series_sha256'] = s[0]
            e['base_tree'] = s[1]
            e['patched_tree'] = s[2]
        subs.append(e)
    doc.setdefault('source', {})['submodules'] = subs
    probs = os.path.join(meta, 'problems.txt')
    doc.setdefault('build', {})['problems'] = (
        [l.rstrip('\n') for l in open(probs, encoding='utf-8') if l.strip()]
        if os.path.exists(probs) else [])
    gn = doc.setdefault('gn', {})
    if os.path.exists(args_gn):
        raw = open(args_gn, 'rb').read()
        text = redact(raw.decode('utf-8').replace('\r\n', '\n'))
        lines = [l for l in text.split('\n') if l.strip() and not l.lstrip().startswith('#')]
        gn['args_gn_sha256'] = hashlib.sha256(raw).hexdigest()
        gn['args'] = lines
        gn['args_normalized_sha256'] = hashlib.sha256('\n'.join(lines).encode()).hexdigest()
    # Every string in the manifest, problems included: host paths become
    # $WORK/... (so two work roots record the same value) or $HOME/... and
    # the other tokens (so no account name reaches a public asset). paths.*
    # names the work root itself, so only the host prefixes apply there.
    doc = _walk(doc, lambda v, path: redact(v, ('$WORK',) if path[:1] == ('paths',) else ()))
    with open(out, 'w', encoding='utf-8', newline='\n') as f:
        json.dump(doc, f, indent=2, sort_keys=True)
        f.write('\n')

cmds = {
    'clang-version': cmd_clang_version, 'gcs': cmd_gcs,
    'rust-toolchain': cmd_rust_toolchain, 'var': cmd_var, 'cipd-pin': cmd_cipd_pin,
    'unzip': cmd_unzip, 'sysroot-json': cmd_sysroot_json, 'file-url': cmd_file_url,
    'untar-xz': cmd_untar_xz, 'clang-resource': cmd_clang_resource,
    'cargo-names': cmd_cargo_names, 'provenance': cmd_provenance,
}
cmds[sys.argv[1]](*sys.argv[2:])
PYEOF
# -I: no PYTHON* env, no cwd on sys.path; the venv already keeps site-packages
# out. The checkout path is passed explicitly; nothing is imported from it.
helper() { "$PY" -I "$(mpath "$HELPER")" "$@"; }

fact schema "oam-v8-provenance"
fact schema_version 1
fact target "$TRIPLE"
fact profile release
fact features "default"
fact build.mode "$([ "$PREFLIGHT" = 1 ] && echo preflight || echo full)"
fact build.jobs "$JOBS"
[ -z "${OAM_V8_HOST_NOTE:-}" ] || fact host.note "$OAM_V8_HOST_NOTE"
fact host.emulated "$EMULATED"
fact paths.work "$(mpath "$WORK_REAL")"
fact paths.work_as_built "$(mpath "$WORK")"

# --- the support files: patches, CIPD pins, this script ----------------------
# They decide bytes, so they belong to the source commit: oam_v8's scripts/.
# A checkout older than this script (v150.89.0 itself) has none; the copies
# beside this script are used and recorded as "external".
if [ -f "$SRC/scripts/build-v8.sh" ]; then SUPPORT="$SRC/scripts"; else SUPPORT="$SCRIPT_DIR"; fi
PATCHES="${OAM_V8_PATCHES:-$SUPPORT/patches}"
[ ! -e "$PATCHES" ] || PATCHES="$(cd "$PATCHES" && pwd)"
PINS="${OAM_V8_CIPD_PINS:-$SUPPORT/cipd-pins.tsv}"
[ -f "$PINS" ] || die "no CIPD pin file at $PINS"
in_src() { case "$1" in "$SRC"/*) echo source ;; *) echo external ;; esac; }
# The home directory as HOME, for the one path that becomes a provenance KEY
# (env.cargo_config_above.*); the writer redacts every VALUE itself.
redact_home() {
  local p h; p="$(mpath "$1")"; h="$(mpath "${HOME:-/}")"; h="${h%/}"
  case "$p" in "$h"/*) [ -n "$h" ] && printf 'HOME%s\n' "${p#"$h"}" && return ;; esac
  printf '%s\n' "$p"
}
fact build.patches_origin "$(in_src "$PATCHES")"
fact build.cipd_pins_origin "$(in_src "$PINS")"
fact build.cipd_pins_sha256 "$(sha256_of "$PINS")"
fact build.script_sha256 "$(sha256_of "$SCRIPT_PATH")"
if [ -f "$SRC/scripts/build-v8.sh" ]; then
  if [ "$(sha256_of "$SRC/scripts/build-v8.sh")" = "$(sha256_of "$SCRIPT_PATH")" ]; then
    fact build.script_origin source
  else
    fact build.script_origin "differs from \$SRC/scripts/build-v8.sh"
  fi
else
  fact build.script_origin external
fi

# --- 1. the checkout ---------------------------------------------------------
step "checkout: commit, identity, submodules, line endings, cleanliness"
git_() { git -C "$1" -c core.autocrlf=false -c core.eol=lf -c core.longpaths=true -c core.quotepath=false "${@:2}"; }

VERSION="$(sed -n 's/^version = "\([0-9][0-9.]*\)"$/\1/p' "$SRC/Cargo.toml" | head -n1)"
[ -n "$VERSION" ] || die "cannot read the package version from $SRC/Cargo.toml"
names="$(helper cargo-names "$(mpath "$SRC/Cargo.toml")" | tr -d '\r')"
PKG_NAME="${names%%"$TAB"*}"; LIB_NAME="${names##*"$TAB"}"
[ -n "$PKG_NAME" ] || die "cannot read [package] name from $SRC/Cargo.toml"
# oam_v8 renames the package and keeps the library crate name; dependents
# (and the smoke consumer below) write `v8 = { package = "<pkg>", ... }`.
[ "${LIB_NAME:-$PKG_NAME}" = v8 ] || die "$SRC/Cargo.toml's library crate is '${LIB_NAME:-$PKG_NAME}', not v8 -- not the V8 bindings crate"
# The embedder string is appended to V8's version (V8::get_version, so
# process.versions.v8): the smoke check and the release gate compare to it.
EMBEDDER="$(sed -n 's/^[[:space:]]*v8_embedder_string[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$SRC/.gn" | tail -n1)"
[ -n "$EMBEDDER" ] || die "$SRC/.gn sets no v8_embedder_string; the smoke check cannot tell this build's V8 from another"
REF="$OAM_V8_REF"
HEAD_COMMIT="$(git_ "$SRC" rev-parse HEAD)"
REF_COMMIT="$(git_ "$SRC" rev-parse --verify --quiet "${REF}^{commit}")" \
  || die "ref $REF does not exist in $SRC (fetch it, or set OAM_V8_REF to the commit)"
[ "$HEAD_COMMIT" = "$REF_COMMIT" ] || die "$SRC is at $HEAD_COMMIT, not $REF ($REF_COMMIT)"
REF_OBJECT="$(git_ "$SRC" rev-parse "$REF")"
ORIGIN_URL="$(git_ "$SRC" remote get-url origin 2>/dev/null || true)"
fact source.package "$PKG_NAME"
fact source.version "$VERSION"
fact source.embedder_string "$EMBEDDER"
fact source.ref "$REF"
fact source.ref_object "$REF_OBJECT"
fact source.commit "$HEAD_COMMIT"
fact source.origin "$ORIGIN_URL"
case "$ORIGIN_URL" in
  https://github.com/YawLabs/oam_v8 | https://github.com/YawLabs/oam_v8.git \
  | git@github.com:YawLabs/oam_v8 | git@github.com:YawLabs/oam_v8.git) ;;
  *) warn "$SRC's origin is '${ORIGIN_URL:-none}', not https://github.com/YawLabs/oam_v8 (recorded as source.origin; source.commit must be fetchable from YawLabs/oam_v8 for anyone to rebuild)" ;;
esac
note "$PKG_NAME v$VERSION ($EMBEDDER) at $HEAD_COMMIT ($REF)"
# The clone recipe persists both in the checkout's config; a checkout made
# without them is fine as long as the line-ending check below passes, but a
# later 'git submodule update' there could write CRLF.
if [ "$(git -C "$SRC" config --get core.autocrlf 2>/dev/null || echo false)" != false ] \
   || { [ "$HOST_OS" = windows ] && [ "$(git -C "$SRC" config --get core.eol 2>/dev/null || echo native)" != lf ]; }; then
  warn "$SRC's git config lacks core.autocrlf=false / core.eol=lf; a later 'git submodule update' there could write CRLF (set: git -C $SRC config core.autocrlf false && git -C $SRC config core.eol lf)"
fi

[ -z "$(git_ "$SRC" status --porcelain --ignore-submodules=all --untracked-files=normal)" ] \
  || die "$SRC has uncommitted or untracked (non-ignored) changes: git -C $SRC status"

# update.py exec()s a .gclient it finds beside or above the checkout:
# unrecorded code, and it can add downloads.
for g in "$SRC/.gclient" "$(dirname "$SRC")/.gclient"; do
  [ ! -e "$g" ] || die "$g exists; tools/clang/scripts/update.py would execute it. Remove it"
done

# Submodules: initialised, at the commit the fork pins, nothing nested left out.
# The URL the fork's .gitmodules names is recorded next to the cloner's remote.
# oam_v8's submodules point at the public YawLabs mirrors, so the default
# allows only those; a submodule pinned elsewhere is warned about.
ALLOW="${OAM_V8_ORIGIN_ALLOW:-https://github.com/YawLabs/}"
git_ "$SRC" config -f .gitmodules --get-regexp '^submodule\..*\.path$' > "$META/gitmodules-paths.txt" || true
gitmodules_url() { # the top-level .gitmodules URL for a submodule path, or "unknown" (nested)
  local key
  key="$(awk -v p="$1" '$2 == p { print $1; exit }' "$META/gitmodules-paths.txt")"
  [ -n "$key" ] || { echo unknown; return 0; }
  git_ "$SRC" config -f .gitmodules --get "${key%.path}.url" || echo unknown
}
SUBS=()
while IFS= read -r line; do
  [ -n "$line" ] || continue
  flag="${line:0:1}"
  rest="${line:1}"
  sha="${rest%% *}"
  rest="${rest#* }"
  path="${rest%% (*}"
  case "$flag" in
    " ") ;;
    "-") die "submodule $path is not initialised (git -c core.autocrlf=false submodule update --init --recursive)" ;;
    "+") die "submodule $path is at $sha, not the commit $REF pins" ;;
    "U") die "submodule $path has merge conflicts" ;;
    *)   die "submodule status line not understood: $line" ;;
  esac
  SUBS+=("$path")
  url="$(git_ "$SRC/$path" remote get-url origin 2>/dev/null || true)"
  gm="$(gitmodules_url "$path")"
  allowed=false
  for a in $ALLOW; do case "$gm" in "$a"*) allowed=true ;; esac; done
  [ "$allowed" = true ] || warn "submodule $path comes from $gm, outside OAM_V8_ORIGIN_ALLOW (its pinned commit must stay fetchable there for anyone to rebuild)"
  printf '%s\t%s\t%s\t%s\t%s\n' "$path" "$sha" "${url:-unknown}" "$gm" "$allowed" >> "$META/submodules.tsv"
done < <(git_ "$SRC" submodule status --recursive)
[ "${#SUBS[@]}" -gt 0 ] || die "$SRC has no submodules -- the crates.io package is not a source-build input; clone with submodules"
note "${#SUBS[@]} submodules at their pinned commits"

# Line endings, ignored content and MAX_PATH, per repo. A CRLF checkout of an
# LF-indexed file is a different source tree (V8 embeds some sources), even
# when git status calls it clean: Phase 0's Windows box has core.autocrlf=true
# in the system gitconfig, and with core.autocrlf=false a 'text=auto' file
# still follows core.eol (native = CRLF on Windows): third_party/dragonbox's
# `* text=auto` gave 18 CRLF files (docs, CI, ryu test sources; no header V8
# compiles: dragonbox pins *.h/*.cc to eol=lf) in v150.89.0's Windows
# checkouts. Files whose attributes ask for eol=crlf are CRLF on every OS and
# are not a divergence.
LONGEST_REL=0
LONGEST_PATH=""
# Gitignored paths this script itself replaces before the build (it rm -rf's
# and re-creates both); anything else ignored is unrecorded input.
ignored_ok() { # ignored_ok <repo prefix> <path>
  case "$1$2" in
    third_party/rust-toolchain/*) return 0 ;;
    build/linux/debian_*-sysroot/*) return 0 ;;
  esac
  return 1
}
check_repo_files() { # check_repo_files <dir> <prefix>
  local d="$1" pre="$2" crlf ign bad="" e
  git_ "$d" ls-files --eol > "$META/eol.txt"
  # awk stops itself after 5 hits: `awk | head` under pipefail would kill
  # awk with SIGPIPE and the script with a silent 141 on a big CRLF tree.
  crlf="$(awk -F'\t' '$1 ~ /^i\/lf / && $1 ~ / w\/crlf / && $1 !~ /eol=crlf/ { print $2; if (++n == 5) exit }' "$META/eol.txt")"
  [ -z "$crlf" ] || die "$d has LF files checked out as CRLF (core.autocrlf), e.g.:
$crlf
re-make the checkout with -c core.autocrlf=false -c core.eol=lf (see the clone recipe: run this script with no checkout for it).
A CRLF checkout does build (Phase 0's Windows one did), but it is a different source tree from every other host's"
  ign="$(git_ "$d" status --porcelain --ignored --ignore-submodules=all --untracked-files=normal | sed -n 's/^!! //p')"
  if [ -n "$ign" ]; then
    while IFS= read -r e; do
      ignored_ok "$pre" "$e" || bad="${bad}${bad:+$NL}  $pre$e"
    done <<< "$ign"
  fi
  [ -z "$bad" ] || die "gitignored content in the checkout would be an unrecorded build input:
$bad
clean it: git -C $d clean -ffdX   (the script re-creates the Rust toolchain and the sysroot itself)"
  if [ "$HOST_OS" = windows ]; then
    local l p
    l="$(awk -F'\t' -v pre="$pre" '$2 !~ /^third_party\/libc\+\+\/src\/test\// && $2 !~ /^test\// {
           p = pre $2; if (length(p) > m) { m = length(p); mp = p } } END { print m "\t" mp }' "$META/eol.txt")"
    p="${l#*"$TAB"}"; l="${l%%"$TAB"*}"
    if [ "${l:-0}" -gt "$LONGEST_REL" ]; then LONGEST_REL="$l"; LONGEST_PATH="$p"; fi
  fi
}
check_repo_files "$SRC" ""
for s in "${SUBS[@]}"; do
  check_repo_files "$SRC/$s" "$s/"
  [ -z "$(git_ "$SRC/$s" status --porcelain --ignore-submodules=all --untracked-files=normal)" ] \
    || [ -d "$PATCHES/$s" ] \
    || die "submodule $s has local changes and no patch series accounts for them: git -C $SRC/$s status"
done
note "line endings: every LF-indexed file is LF on disk; no unexpected ignored content"

# --- 2. the patch series -----------------------------------------------------
step "patch series ($(in_src "$PATCHES"): $PATCHES)"
tree_of() { # tree_of <dir> <mode: head|work|series> [patch...]
  local d="$1" mode="$2" idx
  shift 2
  idx="$META/tmp.index"
  rm -f "$idx"
  GIT_INDEX_FILE="$(mpath "$idx")" git_ "$d" read-tree HEAD
  case "$mode" in
    head) ;;
    work) GIT_INDEX_FILE="$(mpath "$idx")" git_ "$d" add -A . ;;
    series)
      local p
      for p in "$@"; do
        GIT_INDEX_FILE="$(mpath "$idx")" git_ "$d" apply --cached "$(mpath "$p")" \
          || { rm -f "$idx"; echo "patch does not apply to $d HEAD: $p" >&2; return 1; }
      done ;;
  esac
  GIT_INDEX_FILE="$(mpath "$idx")" git_ "$d" write-tree
  rm -f "$idx"
}
PATCHED_SUBS=()
if [ -d "$PATCHES" ]; then
  while IFS= read -r dir; do
    sub="${dir#"$PATCHES"/}"
    known=false
    for k in "${SUBS[@]}"; do [ "$k" != "$sub" ] || known=true; done
    [ "$known" = true ] || die "patch dir $dir names no submodule of $SRC ($sub)"
    series=()
    while IFS= read -r p; do series+=("$p"); done \
      < <(LC_ALL=C find "$dir" -maxdepth 1 -name '*.patch' -type f | LC_ALL=C sort)
    [ "${#series[@]}" -gt 0 ] || continue
    d="$SRC/$sub"
    base="$(tree_of "$d" head)"
    want="$(tree_of "$d" series "${series[@]}")" || die "the $sub series does not apply to its pinned commit"
    have="$(tree_of "$d" work)"
    if [ "$have" = "$base" ]; then
      for p in "${series[@]}"; do
        git_ "$d" apply --whitespace=nowarn "$(mpath "$p")" || die "applying $p to $sub failed"
      done
      have="$(tree_of "$d" work)"
      [ "$have" = "$want" ] || die "$sub after applying its series is tree $have, expected $want"
      note "$sub: applied ${#series[@]} patch(es)"
    elif [ "$have" = "$want" ]; then
      note "$sub: series already applied (worktree is exactly HEAD + series)"
    else
      die "$sub's worktree ($have) is neither its pinned commit ($base) nor commit + patch series ($want) -- reset it: git -C $d checkout -- . && git -C $d clean -fd"
    fi
    for p in "${series[@]}"; do
      printf '%s\t%s\t%s\n' "$sub" "${p#"$PATCHES"/}" "$(sha256_of "$p")" >> "$META/patches.tsv"
    done
    printf '%s\t%s\t%s\t%s\n' "$sub" "$(cat "${series[@]}" | sha256_stdin)" "$base" "$want" >> "$META/series.tsv"
    PATCHED_SUBS+=("$sub")
  done < <(find "$PATCHES" -type f -name '*.patch' -exec dirname {} \; | LC_ALL=C sort -u)
fi
[ "${#PATCHED_SUBS[@]}" -gt 0 ] || note "no patches (none under $PATCHES)"

# --- 3. host toolchain checks ------------------------------------------------
step "host toolchain"
# v150.89.0 was built with 1.100.0 on every host (oam's pin). The checkout's
# rust-toolchain.toml channel is upstream's development pin (1.91.0 at
# v150.89.0) and is deliberately not read: RUSTUP_TOOLCHAIN overrides it.
RUST_VER="${OAM_V8_RUST_TOOLCHAIN:-1.100.0}"
[[ "$RUST_VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Rust toolchain must be an exact X.Y.Z (got '$RUST_VER')"
RUST_TC="${RUST_VER}-${HOST_TRIPLE}"
# rustfmt is a byte input: bindgen formats src_binding.rs with it, and when it
# is missing writes the binding UNFORMATTED with only a stderr note.
if ! rustup run "$RUST_TC" rustc -V >/dev/null 2>&1; then
  note "installing $RUST_TC"
  rustup toolchain install "$RUST_TC" --profile minimal --component rustfmt --force-non-host >/dev/null \
    || die "rustup toolchain install $RUST_TC failed"
fi
if [ "$HOST_TRIPLE" != "$TRIPLE" ]; then
  # The cross build's target std (x86_64 mac/windows from the arm64
  # toolchain, aarch64 linux from the x86_64 one).
  rustup target add --toolchain "$RUST_TC" "$TRIPLE" >/dev/null \
    || die "rustup target add --toolchain $RUST_TC $TRIPLE failed"
fi
if ! rustup which --toolchain "$RUST_TC" rustfmt >/dev/null 2>&1; then
  note "adding rustfmt to $RUST_TC"
  rustup component add rustfmt --toolchain "$RUST_TC" >/dev/null || die "rustup component add rustfmt --toolchain $RUST_TC failed"
fi
CARGO_BIN="$(upath "$(rustup which --toolchain "$RUST_TC" cargo | tr -d '\r')")" || die "rustup which cargo ($RUST_TC)"
RUSTC_BIN="$(upath "$(rustup which --toolchain "$RUST_TC" rustc | tr -d '\r')")" || die "rustup which rustc ($RUST_TC)"
RUSTFMT_BIN="$(upath "$(rustup which --toolchain "$RUST_TC" rustfmt | tr -d '\r')")" || die "rustup which rustfmt ($RUST_TC)"
rustfmt_v="$("$RUSTFMT_BIN" --version 2>/dev/null | tr -d '\r')" || die "$RUSTFMT_BIN does not run"
RUSTC_VV="$("$RUSTC_BIN" -vV | tr -d '\r')"
RUSTC_HOST="$(printf '%s\n' "$RUSTC_VV" | sed -n 's/^host: //p')"
[ "$RUSTC_HOST" = "$HOST_TRIPLE" ] || die "rustc $RUST_TC reports host $RUSTC_HOST, not $HOST_TRIPLE (the host toolchain this triple's recipe uses)"
fact toolchain.rust.toolchain "$RUST_TC"
fact build.host_triple "$HOST_TRIPLE"
fact build.cross "$([ "$HOST_TRIPLE" = "$TRIPLE" ] && echo false || echo true)"
fact toolchain.rust.rustup_home "$(mpath "${RUSTUP_HOME:-$HOME/.rustup}")"
fact toolchain.rust.rustc "$(printf '%s\n' "$RUSTC_VV" | head -n1)"
fact toolchain.rust.rustc_commit "$(printf '%s\n' "$RUSTC_VV" | sed -n 's/^commit-hash: //p')"
fact toolchain.rust.rustc_llvm "$(printf '%s\n' "$RUSTC_VV" | sed -n 's/^LLVM version: //p')"
fact toolchain.rust.cargo "$("$CARGO_BIN" -V | tr -d '\r')"
fact toolchain.rust.rustc_sha256 "$(sha256_of "$RUSTC_BIN")"
fact toolchain.rust.cargo_sha256 "$(sha256_of "$CARGO_BIN")"
fact toolchain.rustfmt.version "$rustfmt_v"
fact toolchain.rustfmt.sha256 "$(sha256_of "$RUSTFMT_BIN")"
fact toolchain.python.version "$("$PY" -c 'import sys; print(sys.version.split()[0])' | tr -d '\r')"
fact toolchain.python.path "$(mpath "$PY_REAL")"
fact toolchain.python.sha256 "$(sha256_of "$PY_REAL")"
fact toolchain.python.venv "isolated venv, no system site-packages"
fact toolchain.gzip.version "$(gzip --version 2>&1 | head -n1 | tr -d '\r')"
fact toolchain.gzip.sha256 "$(sha256_of "$(command -v gzip)" 2>/dev/null || true)"
fact toolchain.git "$(git --version | tr -d '\r')"
note "rust $RUST_TC ($RUSTC_HOST), $rustfmt_v, python $("$PY" -c 'import sys; print(sys.version.split()[0])' | tr -d '\r') (venv)"

# Cargo config files cargo would read: the isolated CARGO_HOME's own (it
# persists across runs, so a dropped-in config.toml would apply unseen), and
# every ancestor's above the checkout. The checkout's own .cargo is source.
for f in "$CHOME/config" "$CHOME/config.toml" "$CHOME"/credentials*; do
  [ ! -e "$f" ] || die "$f exists in the isolated CARGO_HOME; it would configure this build unrecorded -- delete it"
done
d="$(dirname "$SRC")"
while :; do
  for f in "$d/.cargo/config.toml" "$d/.cargo/config"; do
    if [ -f "$f" ]; then
      [ "${OAM_V8_ALLOW_CARGO_CONFIG:-0}" = 1 ] \
        || die "$f would apply to this build (cargo reads every ancestor's .cargo/config) -- move OAM_V8_WORK, or set OAM_V8_ALLOW_CARGO_CONFIG=1 to record it"
      fact "env.cargo_config_above.$(printf '%s' "$(redact_home "$f")" | tr -c 'A-Za-z0-9' '_')" "$(sha256_of "$f")"
    fi
  done
  [ "$d" != / ] && [ "$d" != "$(dirname "$d")" ] || break
  d="$(dirname "$d")"
done

# --- 4. per-OS host requirements --------------------------------------------
step "host requirements ($OSK)"
VS_ENV_NAME=""; VS_PATH=""
case "$OSK" in
  windows)
    pf86="$(printenv 'ProgramFiles(x86)' 2>/dev/null || echo 'C:\Program Files (x86)')"
    vswhere="$(cygpath -u "$pf86")/Microsoft Visual Studio/Installer/vswhere.exe"
    [ -x "$vswhere" ] || die "vswhere.exe not found at $vswhere"
    # shellcheck disable=SC2086  # VC_COMPONENTS is a word list on purpose
    VS_PATH="$(MSYS2_ARG_CONV_EXCL='*' "$vswhere" -products '*' -latest -requires $VC_COMPONENTS -property installationPath | tr -d '\r')"
    # shellcheck disable=SC2086
    VS_VER="$(MSYS2_ARG_CONV_EXCL='*' "$vswhere" -products '*' -latest -requires $VC_COMPONENTS -property installationVersion | tr -d '\r')"
    [ -n "$VS_PATH" ] || die "no Visual Studio / Build Tools install has all of: $VC_COMPONENTS"
    # build/vs_toolchain.py looks for 2022/2026 under %ProgramFiles% only;
    # Build Tools live under Program Files (x86). Name the install explicitly.
    case "${VS_VER%%.*}" in
      18) VS_ENV_NAME=vs2026_install ;;
      17) VS_ENV_NAME=vs2022_install ;;
      *)  die "Visual Studio $VS_VER is not one build/vs_toolchain.py supports (17.x or 18.x)" ;;
    esac
    # The MSVC toolset (headers, libs) is what vcvarsall.bat selects by
    # default, which is not the VS installationVersion.
    vs_u="$(cygpath -u "$VS_PATH")"
    vc_default="$(tr -d '\r\n ' < "$vs_u/VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt" 2>/dev/null || true)"
    [ -n "$vc_default" ] && [ -d "$vs_u/VC/Tools/MSVC/$vc_default" ] \
      || die "cannot tell which MSVC toolset $VS_PATH selects (VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt)"
    vc_all=""
    for t in "$vs_u/VC/Tools/MSVC"/*/; do t="${t%/}"; vc_all="${vc_all:+$vc_all }${t##*/}"; done
    SDK_VER="$(sed -n "s/^SDK_VERSION = '\([^']*\)'.*/\1/p" "$SRC/build/vs_toolchain.py")"
    sdk_dir="${WINDOWSSDKDIR:-$pf86\\Windows Kits\\10}"
    [ -d "$(cygpath -u "$sdk_dir")/Include/$SDK_VER" ] || die "Windows SDK $SDK_VER (build/vs_toolchain.py SDK_VERSION) is not installed under $sdk_dir"
    fact toolchain.msvc.install "$VS_PATH"
    fact toolchain.msvc.version "$VS_VER"
    fact toolchain.msvc.env "$VS_ENV_NAME"
    fact toolchain.msvc.vc_tools_version "$vc_default"
    fact toolchain.msvc.vc_tools_installed "$vc_all"
    fact toolchain.windows_sdk.version "$SDK_VER"
    fact toolchain.windows_sdk.dir "$sdk_dir"
    fact toolchain.windows_sdk.debuggers_present "$([ -f "$(cygpath -u "$sdk_dir")/Debuggers/x64/dbghelp.dll" ] && echo true || echo false)"
    note "$VS_ENV_NAME=$VS_PATH ($VS_VER, MSVC $vc_default), SDK $SDK_VER"
    # MAX_PATH: the gn_out dir plus the longest output path ninja opens under
    # it (Phase 0: 118 chars, win_clang_x64_for_rust_host_build_tools/obj/
    # build/rust/std/rules/compiler_builtins_..._build_script.ninja), and the
    # source root plus the longest tracked path. Budgets, not proofs.
    out_budget="${OAM_V8_WIN_OUT_BUDGET:-150}"
    for g in "$CT/$TRIPLE/release/gn_out" "$CT/$TRIPLE/release/build/gn_out"; do
      len=$(( ${#g} + 1 + out_budget ))
      [ "$len" -le 259 ] || die "gn_out $(mpath "$g") + a $out_budget-char output budget = $len > 259 (MAX_PATH) -- use a shorter OAM_V8_SUBST_DRIVE root"
    done
    src_len=$(( ${#SRC} + 1 + LONGEST_REL ))
    [ "$src_len" -le 259 ] || die "$(mpath "$SRC")/$LONGEST_PATH is $src_len chars > 259 (MAX_PATH)"
    fact host.windows.longest_source_path "$src_len"
    ;;
  darwin)
    fact toolchain.xcode.version "$(xcodebuild -version | tr '\n' ' ' | sed 's/ *$//')"
    fact toolchain.xcode.developer_dir "$(xcode-select -p)"
    fact toolchain.macos_sdk.version "$(xcrun --sdk macosx --show-sdk-version)"
    fact toolchain.macos_sdk.build "$(xcrun --sdk macosx --show-sdk-build-version 2>/dev/null || true)"
    fact toolchain.macos_sdk.path "$(xcrun --sdk macosx --show-sdk-path)"
    ;;
  linux)
    ;;
esac

# --- 5. toolchain downloads, each verified before use ------------------------
# Every toolchain byte comes from the YawLabs/oam-toolchain-blobs mirror (byte-
# identical copies of Chromium's chromium-browser-clang, chrome-linux-sysroot
# and CIPD packages). Each asset must hash to the pin in the SOURCE (v8/DEPS,
# sysroots.json, cipd-pins.tsv) AND be listed with that hash in the mirror's
# manifest/SHA256SUMS; a disagreement is a refusal, not a choice. Downloads
# land in $DL/blobs/<release>/<asset>, which is laid out like the mirror, so
# that directory is itself a CDS_CLANG_BUCKET_OVERRIDE for update.py.
step "toolchain mirror manifest"
BLOBS="${OAM_V8_TOOLCHAIN_BLOBS:-https://github.com/YawLabs/oam-toolchain-blobs/releases/download}"
BLOBS="${BLOBS%/}"
case "$BLOBS" in https://*) ;; *) die "OAM_V8_TOOLCHAIN_BLOBS must be an https:// URL, got '$BLOBS'" ;; esac
BL="$DL/blobs"
SUMS="$DL/blobs-SHA256SUMS"
mkdir -p "$BL"
rm -f "$SUMS" "$SUMS.partial"
# Fetched afresh every run: it is small, and a cached copy would hide a
# re-published mirror.
curl -fsSL --retry 2 -o "$SUMS.partial" "$BLOBS/manifest/SHA256SUMS" || die "download failed: $BLOBS/manifest/SHA256SUMS"
tr -d '\r' < "$SUMS.partial" > "$SUMS"
rm -f "$SUMS.partial"
[ -s "$SUMS" ] || die "$BLOBS/manifest/SHA256SUMS is empty"
fact toolchain.blobs.base "$BLOBS"
fact toolchain.blobs.sha256sums_sha256 "$(sha256_of "$SUMS")"
note "$BLOBS (SHA256SUMS sha256 $(sha256_of "$SUMS"))"
# blob_fetch <release>/<asset> <sha256 pinned in source>: the verified local
# copy's path on stdout. The manifest must list exactly that hash for that
# path; the bytes must hash to it.
blob_fetch() {
  local rel="$1" want="$2" listed dest got
  listed="$(awk -v p="$rel" '$2 == p || $2 == "*" p { print $1 }' "$SUMS")"
  [ -n "$listed" ] || { echo "$PROG: FAIL: $rel is not in $BLOBS/manifest/SHA256SUMS" >&2; return 1; }
  [ "$listed" = "$want" ] || { echo "$PROG: FAIL: $rel: the mirror's SHA256SUMS lists $listed, the source pins $want -- the mirror and this checkout disagree; refusing both" >&2; return 1; }
  dest="$BL/$rel"
  mkdir -p "$(dirname "$dest")"
  if [ ! -f "$dest" ] || [ "$(sha256_of "$dest")" != "$want" ]; then
    rm -f "$dest" "$dest.partial"
    curl -fsSL --retry 2 -o "$dest.partial" "$BLOBS/$rel" || { echo "$PROG: FAIL: download failed: $BLOBS/$rel" >&2; return 1; }
    got="$(sha256_of "$dest.partial")"
    [ "$got" = "$want" ] || { rm -f "$dest.partial"; echo "$PROG: FAIL: $BLOBS/$rel hashes to $got, pinned $want" >&2; return 1; }
    mv -f "$dest.partial" "$dest"
  fi
  printf '%s\n' "$dest"
}
# upstream_fetch <release>/<asset> <upstream url> <sha256 pinned in source>:
# for an asset the store does not carry yet (a STORE GAP, warned about by
# the caller). Same local layout as blob_fetch; only the source pin checks it.
upstream_fetch() {
  local rel="$1" url="$2" want="$3" dest got
  dest="$BL/$rel"
  mkdir -p "$(dirname "$dest")"
  if [ ! -f "$dest" ] || [ "$(sha256_of "$dest")" != "$want" ]; then
    rm -f "$dest" "$dest.partial"
    curl -fsSL --retry 2 -o "$dest.partial" "$url" || { echo "$PROG: FAIL: download failed: $url" >&2; return 1; }
    got="$(sha256_of "$dest.partial")"
    [ "$got" = "$want" ] || { rm -f "$dest.partial"; echo "$PROG: FAIL: $url hashes to $got, pinned $want" >&2; return 1; }
    mv -f "$dest.partial" "$dest"
  fi
}

step "gn + ninja (CIPD packages from the mirror, pinned by instance id = package sha256)"
GN_VERSION="$(helper var "$(mpath "$SRC")" gn_version | tr -d '\r')"
NINJA_VERSION="$(helper var "$(mpath "$SRC")" ninja_version | tr -d '\r')"
rm -rf "$TOOLS/gn" "$TOOLS/ninja"
# cipd_tool <tool> <cipd package> <cipd version> <outdir>: "<iid><TAB><sha256>".
# The mirror names each zip <tool>-<cipd platform>-<sha256>.zip.
cipd_tool() {
  local tool="$1" pkg="$2" ver="$3" out="$4" pin iid sha zip
  pin="$(helper cipd-pin "$(mpath "$PINS")" "$pkg" "$ver" | tr -d '\r')" || return 1
  iid="${pin%%"$TAB"*}"; sha="${pin##*"$TAB"}"
  zip="$(blob_fetch "cipd/$tool-${pkg##*/}-$sha.zip" "$sha")" || return 1
  helper unzip "$(mpath "$zip")" "$(mpath "$out")" || return 1
  printf '%s\t%s\n' "$iid" "$sha"
}
gn_res="$(cipd_tool gn "gn/gn/$CIPD_GN" "$GN_VERSION" "$TOOLS/gn")" \
  || die "gn/gn/$CIPD_GN $GN_VERSION (above)"
ninja_res="$(cipd_tool ninja "infra/3pp/tools/ninja/$CIPD_NINJA" "$NINJA_VERSION" "$TOOLS/ninja")" \
  || die "ninja $CIPD_NINJA $NINJA_VERSION (above)"
exe=""; [ "$OSK" = windows ] && exe=.exe
GN_BIN="$TOOLS/gn/gn$exe"; NINJA_BIN="$TOOLS/ninja/ninja$exe"
[ -x "$GN_BIN" ] && [ -x "$NINJA_BIN" ] || die "CIPD packages did not contain gn$exe / ninja$exe"
gn_v="$("$GN_BIN" --version | tr -d '\r')"; ninja_v="$("$NINJA_BIN" --version | tr -d '\r')"
fact toolchain.gn.cipd_package "gn/gn/$CIPD_GN"
fact toolchain.gn.cipd_version "$GN_VERSION"
fact toolchain.gn.cipd_instance_id "${gn_res%%"$TAB"*}"
fact toolchain.gn.package_sha256 "${gn_res##*"$TAB"}"
fact toolchain.gn.binary_sha256 "$(sha256_of "$GN_BIN")"
fact toolchain.gn.version "$gn_v"
fact toolchain.ninja.cipd_package "infra/3pp/tools/ninja/$CIPD_NINJA"
fact toolchain.ninja.cipd_version "$NINJA_VERSION"
fact toolchain.ninja.cipd_instance_id "${ninja_res%%"$TAB"*}"
fact toolchain.ninja.package_sha256 "${ninja_res##*"$TAB"}"
fact toolchain.ninja.binary_sha256 "$(sha256_of "$NINJA_BIN")"
fact toolchain.ninja.version "$ninja_v"
note "gn $gn_v ($CIPD_GN), ninja $ninja_v ($CIPD_NINJA)"

step "Chromium clang (pinned by v8/DEPS sha256)"
IFS="$TAB" read -r CLANG_REV CLANG_SUB < <(helper clang-version "$(mpath "$SRC")" | tr -d '\r') \
  || die "cannot read CLANG_REVISION from tools/clang/scripts/update.py"
CLANG_PKG="$CLANG_REV-$CLANG_SUB"
CLANG_OBJ="$CLANG_HOST/clang-$CLANG_PKG.tar.xz"
IFS="$TAB" read -r clang_bucket clang_want clang_size < <(helper gcs "$(mpath "$SRC")" "$CLANG_OBJ" | tr -d '\r') \
  || die "v8/DEPS pins no $CLANG_OBJ"
[ "$clang_bucket" = chromium-browser-clang ] || die "v8/DEPS takes $CLANG_OBJ from bucket $clang_bucket; the mirror carries chromium-browser-clang only"
clang_tar="$(blob_fetch "$CLANG_OBJ" "$clang_want")" || die "Chromium clang $CLANG_OBJ (above)"
# update.py fetches CDS_URL/<host>/clang-<ver>.tar.xz and checks no hash.
# Point it at the verified local copy of the mirror ($BL has the mirror's
# <release>/<asset> layout), so the bytes it unpacks are the bytes hashed
# above. (CDS_CLANG_BUCKET_OVERRIDE=$BLOBS is the same layout, unverified.)
CDS_URL_LOCAL="$(helper file-url "$(mpath "$BL")" | tr -d '\r')"
fact toolchain.clang.package_version "$CLANG_PKG"
fact toolchain.clang.object "$clang_bucket/$CLANG_OBJ"
fact toolchain.clang.fetched_from "$BLOBS/$CLANG_OBJ"
fact toolchain.clang.tarball_sha256 "$clang_want"
fact toolchain.clang.tarball_size_bytes "$clang_size"
note "$CLANG_OBJ sha256 $clang_want"

step "Chromium Rust toolchain (pinned by v8/DEPS sha256)"
IFS="$TAB" read -r rt_bucket rt_obj rt_want < <(helper rust-toolchain "$(mpath "$SRC")" "$RT_OS" "$RT_CPU" | tr -d '\r') \
  || die "v8/DEPS has no rust-toolchain object for $RT_OS/$RT_CPU"
[ "$rt_bucket" = chromium-browser-clang ] || die "v8/DEPS takes $rt_obj from bucket $rt_bucket; the mirror carries chromium-browser-clang only"
# The URL tools/rust_toolchain.py computes (and compares its sentinel to).
rt_url="https://storage.googleapis.com/$rt_bucket/$rt_obj"
rt_dir="$SRC/third_party/rust-toolchain"
rt_sentinel="$rt_dir/.rusty_v8_version"
rt_tar="$(blob_fetch "$rt_obj" "$rt_want")" || die "Chromium Rust toolchain $rt_obj (above)"
# Always unpacked afresh: the dir is gitignored, and tools/rust_toolchain.py
# (which an earlier plain build may have run) downloads with no hash check
# and writes the same sentinel, so an existing tree proves nothing.
rm -rf "$rt_dir"
helper untar-xz "$(mpath "$rt_tar")" "$(mpath "$rt_dir")" || die "unpacking $rt_tar failed"
# Exactly what tools/rust_toolchain.py writes, so build.rs's run of it finds
# the sentinel and does not download again (checked after the build).
printf '%s' "$rt_url" > "$rt_sentinel"
fact toolchain.chromium_rust.object "$rt_bucket/$rt_obj"
fact toolchain.chromium_rust.fetched_from "$BLOBS/$rt_obj"
fact toolchain.chromium_rust.tarball_sha256 "$rt_want"
note "$rt_obj sha256 $rt_want (unpacked afresh)"

# --- libclang for bindgen ----------------------------------------------------
# src_binding.rs is bindgen's output and is pinned by hash, so the libclang
# that produced it is a byte input. Defaults, per HOST (bindgen runs in the
# build script, on the build host, so the host decides what can be loaded):
#   linux (both triples)    Chromium's Rust toolchain's libclang (pinned by
#                           the v8/DEPS sha256 above). Chromium's 'libclang'
#                           clang package holds only python bindings. This
#                           libclang has no clang resource dir beside it, so
#                           bindgen gets -resource-dir=<the verified clang
#                           package's lib/clang/<major>>; the aarch64 cross
#                           build also gets --sysroot=<the arm64 sysroot>
#                           (the x86_64 container's /usr/include lacks the
#                           aarch64 bits/ headers: 'bits/wordsize.h' not
#                           found). Both are v150.89.0's recipe.
#   windows, arm64 host     the official arm64 LLVM installer's libclang,
#   (both triples)          C:/Program Files/LLVM/bin/libclang.dll: the one
#                           v150.89.0's builds loaded (its driver unset
#                           LIBCLANG_PATH, and clang-sys 1.9.1 searches
#                           C:/Program Files*/LLVM/lib + the sibling bin,
#                           never PATH; scoop's llvm-arm64 is not on its
#                           list). Chromium's Win toolchain is x64 only, and
#                           the arm64 build script cannot load an x64 DLL.
#                           Pinned by sha256 (WIN_ARM64_LIBCLANG_SHA256,
#                           LLVM 22.1.7); any other file is refused unless
#                           the operator names it (OAM_V8_LIBCLANG_PATH),
#                           which is then a different binding input.
#   windows, x64 host       Chromium's Rust toolchain's libclang.dll with
#                           the resource dir, as on linux (not measured).
#   macOS (both triples)    the Xcode toolchain's (upstream's choice); the
#                           x86_64 cross build's bindgen runs on the arm64
#                           host, so the arm64 slice is the one loaded.
# The Windows arm64 default: the libclang v150.89.0's two Windows builds
# loaded (measured 2026-12-01 on the build box: PE32+ ARM64, beside clang
# 22.1.7 a255c1ed36a1, installed 2026-06-02 before the ship).
WIN_ARM64_LIBCLANG_SHA256=2a753fb820bdf6f59794bcf3c8f301073d33ae3efcfa8da23028aca01be32b74
WIN_ARM64_LIBCLANG_LLVM=22.1.7
step "libclang for bindgen"
BINDGEN_ARGS=""
LIBCLANG_ORIGIN=""
if [ -n "${OAM_V8_LIBCLANG_PATH:-}" ]; then
  LIBCLANG_DIR="$(upath "$OAM_V8_LIBCLANG_PATH")"; LIBCLANG_ORIGIN="operator (OAM_V8_LIBCLANG_PATH)"
else
  case "$HOST_OS:$HOST_CPU" in
    linux:*)     LIBCLANG_DIR="$rt_dir/lib"; LIBCLANG_ORIGIN="chromium-rust-toolchain" ;;
    windows:x64) LIBCLANG_DIR="$rt_dir/bin"; LIBCLANG_ORIGIN="chromium-rust-toolchain" ;;
    windows:arm64)
      LIBCLANG_DIR="$(upath 'C:/Program Files/LLVM/bin')"; LIBCLANG_ORIGIN="host-pinned"
      [ -f "$LIBCLANG_DIR/libclang.dll" ] || die "no $LIBCLANG_DIR/libclang.dll: install the official arm64 LLVM $WIN_ARM64_LIBCLANG_LLVM (the libclang v150.89.0 loaded; Chromium's Win toolchain is x64 only), or set OAM_V8_LIBCLANG_PATH to choose another (a different binding input)" ;;
    darwin:*)
      LIBCLANG_DIR="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/lib"; LIBCLANG_ORIGIN="xcode" ;;
  esac
fi
[ -d "$LIBCLANG_DIR" ] || die "libclang dir $LIBCLANG_DIR does not exist"
case "$HOST_OS" in
  windows) LIBCLANG_FILE="$LIBCLANG_DIR/libclang.dll" ;;
  darwin)  LIBCLANG_FILE="$LIBCLANG_DIR/libclang.dylib" ;;
  linux)   LIBCLANG_FILE="$(find "$LIBCLANG_DIR" -maxdepth 1 -name 'libclang.so*' | sort -V | tail -n1)" ;;
esac
[ -n "$LIBCLANG_FILE" ] && [ -f "$LIBCLANG_FILE" ] || die "no libclang library in $LIBCLANG_DIR"
if [ "$LIBCLANG_ORIGIN" = chromium-rust-toolchain ]; then
  # The resource dir must come from the same LLVM the toolchain was built with.
  case "$rt_obj" in
    *"$CLANG_REV"*) ;;
    *) die "the Chromium Rust toolchain ($rt_obj) is not built from the clang package's LLVM ($CLANG_REV); its libclang would get a foreign resource dir" ;;
  esac
  rm -rf "$META/clang-resource"
  RESOURCE_DIR="$(helper clang-resource "$(mpath "$clang_tar")" "$(mpath "$META/clang-resource")" | tr -d '\r')" \
    || die "cannot unpack the clang resource dir from $clang_tar"
  BINDGEN_ARGS="-resource-dir=$RESOURCE_DIR"
  fact toolchain.libclang.resource_dir "from $CLANG_OBJ (lib/clang/${RESOURCE_DIR##*/})"
  libclang_ver="$CLANG_REV (Chromium Rust toolchain $(cat "$rt_dir/VERSION" 2>/dev/null | head -n1 | tr -d '\r'))"
else
  libclang_ver=""
  for c in "$LIBCLANG_DIR/clang" "$LIBCLANG_DIR/clang.exe" "$LIBCLANG_DIR/../bin/clang"; do
    if [ -x "$c" ]; then libclang_ver="$("$c" --version | head -n1 | tr -d '\r')"; break; fi
  done
  [ -n "$libclang_ver" ] || [ "$HOST_OS" != darwin ] || libclang_ver="$(xcrun clang --version | head -n1)"
  case "$LIBCLANG_ORIGIN" in
    xcode) LIBCLANG_ORIGIN="xcode ($(xcodebuild -version | tr '\n' ' ' | sed 's/ *$//'))" ;;
    host-pinned)
      got="$(sha256_of "$LIBCLANG_FILE")"
      [ "$got" = "$WIN_ARM64_LIBCLANG_SHA256" ] \
        || die "$LIBCLANG_FILE is sha256 $got ($libclang_ver), not the LLVM $WIN_ARM64_LIBCLANG_LLVM libclang v150.89.0 loaded ($WIN_ARM64_LIBCLANG_SHA256); restore that install, or set OAM_V8_LIBCLANG_PATH to choose this one deliberately (a different binding input)"
      LIBCLANG_ORIGIN="host: LLVM $WIN_ARM64_LIBCLANG_LLVM installer (pinned sha256, v150.89.0's)" ;;
  esac
fi
fact toolchain.libclang.origin "$LIBCLANG_ORIGIN"
fact toolchain.libclang.path "$(mpath "$LIBCLANG_FILE")"
fact toolchain.libclang.sha256 "$(sha256_of "$LIBCLANG_FILE")"
fact toolchain.libclang.clang_version "$libclang_ver"
note "libclang: $LIBCLANG_FILE ($LIBCLANG_ORIGIN)${BINDGEN_ARGS:+, $BINDGEN_ARGS}"

# --- Debian sysroots (linux) -------------------------------------------------
# x86_64: oam_v8's .gn sets use_sysroot=false and build.rs installs a sysroot
# only for arm targets, so a native x64 build would compile against the
# HOST's glib headers (Phase 0: the release container has no glib-2.0.pc);
# GN_ARGS use_sysroot=true plus the amd64 image installed here. aarch64
# (cross): build.rs itself runs install-sysroot.py --arch=arm64 and amd64
# (it tests for a debian_sid_* dir that never exists, so it always runs the
# script), which would fetch from Google storage unless each image's .stamp
# already names the URL it computes.
#
# Each image comes from the toolchain store's sysroots release (named by
# sha256, as in chrome-linux-sysroot) and must hash to sysroots.json's pin.
# install-sysroot.py runs on a one-entry copy of sysroots.json whose URL is
# the verified local copy, so it re-checks the Sha256Sum on the bytes it
# unpacks; the dir is removed first, so that check always runs. Then .stamp
# is set to the upstream URL + sha256 (the same image, by its pin), so
# build.rs's own runs return without a download -- checked after the build.
#
# STORE GAP: the bullseye arm64 image is not in the store yet. When the
# manifest does not list sysroots/<sha256>, the image is fetched from its
# sysroots.json URL and accepted only if it hashes to the sysroots.json pin
# (toolchain.sysroot.<key>.fetched_from records the upstream URL).
SYSROOT_ARM64_DIR=""
if [ -n "$SYSROOTS" ]; then
  step "Chromium Debian sysroots (pinned by sysroots.json sha256)"
  sr_prefix="$(helper file-url "$(mpath "$BL/sysroots")" | tr -d '\r')"
  for sr in $SYSROOTS; do
    sr_key="${sr%%:*}"; sr_arch="${sr##*:}"
    sr_json="$META/sysroots-$sr_key.json"
    IFS="$TAB" read -r sr_sha sr_upstream sr_dirname < <(helper sysroot-json "$(mpath "$SRC/build/linux/sysroot_scripts/sysroots.json")" "$sr_key" "$sr_prefix" "$(mpath "$sr_json")" | tr -d '\r') \
      || die "cannot read $sr_key from build/linux/sysroot_scripts/sysroots.json"
    [ -n "$sr_sha" ] && [ -n "$sr_dirname" ] || die "sysroots.json $sr_key: no Sha256Sum / SysrootDir"
    sr_dir="$SRC/build/linux/$sr_dirname"
    if awk -v p="sysroots/$sr_sha" '$2 == p || $2 == "*" p { f = 1 } END { exit !f }' "$SUMS"; then
      blob_fetch "sysroots/$sr_sha" "$sr_sha" >/dev/null || die "sysroot image $sr_key $sr_sha (above)"
      sr_from="$BLOBS/sysroots/$sr_sha"
    else
      upstream_fetch "sysroots/$sr_sha" "$sr_upstream/$sr_sha" "$sr_sha" || die "sysroot image $sr_key $sr_sha (above)"
      sr_from="$sr_upstream/$sr_sha"
      warn "STORE GAP: $sr_key ($sr_sha) is not in $BLOBS/manifest/SHA256SUMS; fetched from $sr_upstream and checked against sysroots.json's sha256. Add it to the toolchain store."
    fi
    rm -rf "$sr_dir"
    ( cd "$SRC" && "$PY" build/linux/sysroot_scripts/install-sysroot.py --arch="$sr_arch" --sysroots-json-path="$(mpath "$sr_json")" ) \
      || die "install-sysroot.py --arch=$sr_arch failed"
    [ "$(cat "$sr_dir/.stamp" 2>/dev/null || true)" = "$sr_prefix/$sr_sha" ] \
      || die "$sr_dir/.stamp does not name the verified sysroots.json image $sr_sha"
    printf '%s' "$sr_upstream/$sr_sha" > "$sr_dir/.stamp"
    fact "toolchain.sysroot.$sr_key.sha256" "$sr_sha"
    fact "toolchain.sysroot.$sr_key.fetched_from" "$sr_from"
    [ "$sr_arch" != arm64 ] || SYSROOT_ARM64_DIR="$sr_dir"
    note "$sr_key sha256 $sr_sha (installed afresh from $sr_from)"
  done
fi
if [ "$TRIPLE" = aarch64-unknown-linux-gnu ]; then
  [ -n "$SYSROOT_ARM64_DIR" ] || die "no arm64 sysroot installed"
  BINDGEN_ARGS="${BINDGEN_ARGS:+$BINDGEN_ARGS }--sysroot=$(mpath "$SYSROOT_ARM64_DIR")"
  note "bindgen: --sysroot=$(mpath "$SYSROOT_ARM64_DIR")"
fi

# --- 6. the build environment ------------------------------------------------
step "build environment"
export CARGO_HOME; CARGO_HOME="$(mpath "$CHOME")"
export CARGO_TARGET_DIR; CARGO_TARGET_DIR="$(mpath "$CT")"
export RUSTC; RUSTC="$(mpath "$RUSTC_BIN")"
export RUSTUP_TOOLCHAIN="$RUST_TC"
export RUSTFMT; RUSTFMT="$(wpath "$RUSTFMT_BIN")"
export V8_FROM_SOURCE=1
export GN; GN="$(wpath "$GN_BIN")"
export NINJA; NINJA="$(wpath "$NINJA_BIN")"
if [ "$PREFLIGHT" = 1 ]; then
  # Stop before ninja: build.rs runs gn gen, asserts args.gn exists, then
  # spawns $NINJA (first `ninja -t graph`). A path that does not exist makes
  # that spawn fail ("ninja -t graph failed"), so nothing is compiled by
  # ninja. The real ninja was verified and ran (--version) above.
  NINJA="$(wpath "$META/preflight-stops-here/ninja$exe")"
  rm -rf "$META/preflight-stops-here"
fi
# cargo's -j; cargo hands it to build.rs as NUM_JOBS, which build.rs passes
# to ninja as -j. One knob for both.
export CARGO_BUILD_JOBS="$JOBS"
export PYTHON; PYTHON="$(wpath "$PY")"
export PYTHONDONTWRITEBYTECODE=1
export CDS_CLANG_BUCKET_OVERRIDE="$CDS_URL_LOCAL"
export LIBCLANG_PATH; LIBCLANG_PATH="$(wpath "$LIBCLANG_DIR")"
[ -z "$BINDGEN_ARGS" ] || export BINDGEN_EXTRA_CLANG_ARGS="$BINDGEN_ARGS"
[ -z "$GN_ARGS_ENV" ] || export GN_ARGS="$GN_ARGS_ENV"
if [ -n "$VS_ENV_NAME" ]; then
  export "$VS_ENV_NAME=$VS_PATH"
  # build.rs sets this only inside its own process; set it for everything
  # (the post-build `gn args` re-evaluates BUILDCONFIG -> vs_toolchain.py).
  export DEPOT_TOOLS_WIN_TOOLCHAIN=0
fi
export SOURCE_DATE_EPOCH; SOURCE_DATE_EPOCH="$(git_ "$SRC" log -1 --format=%ct HEAD)"
# No Rosetta, no tool wrappers: the mac x86_64 triple is a cross build by
# native arm64 tools (see the header for why the Rosetta shape was dropped).
fact env.V8_FROM_SOURCE 1
fact env.CARGO_BUILD_JOBS "$JOBS"
[ -z "$GN_ARGS_ENV" ] || fact env.GN_ARGS "$GN_ARGS_ENV"
fact env.SOURCE_DATE_EPOCH "$SOURCE_DATE_EPOCH"
[ -z "$VS_ENV_NAME" ] || { fact env.vs_install_var "$VS_ENV_NAME"; fact env.DEPOT_TOOLS_WIN_TOOLCHAIN 0; }
fact env.LIBCLANG_PATH "$(mpath "$LIBCLANG_DIR")"
[ -z "$BINDGEN_ARGS" ] || fact env.BINDGEN_EXTRA_CLANG_ARGS "$BINDGEN_ARGS"
fact env.RUSTFMT "the toolchain's rustfmt (toolchain.rustfmt)"
fact env.cds_clang_override "file mirror of the verified toolchain-blobs assets (toolchain.blobs)"

incremental=false
if [ -n "$(ls -A "$CT" 2>/dev/null)" ]; then
  [ "${OAM_V8_REUSE_TARGET:-0}" = 1 ] || die "$CT is not empty -- a release build starts from an empty target dir (rm -rf it, or set OAM_V8_REUSE_TARGET=1 for an incremental, recorded as such)"
  incremental=true
fi
fact build.incremental "$incremental"

# --- 7. build ----------------------------------------------------------------
if [ "$PREFLIGHT" = 1 ]; then
  step "cargo build (V8_FROM_SOURCE=1) up to gn gen, -j $JOBS -- log: $(mpath "$LOG")"
else
  step "cargo build (V8_FROM_SOURCE=1), -j $JOBS -- log: $(mpath "$LOG")"
fi
: > "$LOG"
T_BUILD="$(date +%s)"
fact build.started_utc "$(date -u +%FT%TZ)"
set +e
# --locked: the checkout's Cargo.lock decides bindgen and its dependencies
# (a byte input of the binding). v150.89.0 resolved them unlocked, through a
# probe crate; the lock was bumped to that resolution (bindgen 0.72.1,
# clang-sys 1.9.1, ...): docs/reproducibility.md section 5a.
( cd "$SRC" && ${RUN[@]+"${RUN[@]}"} "$CARGO_BIN" build --locked --release --lib --target "$TRIPLE" -j "$JOBS" -vv ) >> "$LOG" 2>&1
rc=$?
set -e
T_BUILT="$(date +%s)"
fact build.finished_utc "$(date -u +%FT%TZ)"
fact build.cargo_wall_seconds "$(( T_BUILT - T_BUILD ))"
if [ "$PREFLIGHT" = 1 ]; then
  # Expected: build.rs got through gn gen and died spawning the absent ninja.
  # Anything else (rc 0, or a failure before that point) is a real failure.
  if [ "$rc" -eq 0 ] || ! grep -q 'ninja -t graph failed' "$LOG"; then
    tail -n 40 "$LOG" >&2
    die "preflight: cargo exited $rc without reaching build.rs's first ninja call (full log: $(mpath "$LOG"))"
  fi
  note "stopped at build.rs's first ninja call, as intended ($(( T_BUILT - T_BUILD ))s)"
elif [ "$rc" -ne 0 ]; then
  tail -n 40 "$LOG" >&2
  die "cargo build exited $rc after $(( T_BUILT - T_BUILD ))s (full log: $(mpath "$LOG"))"
else
  note "built in $(( T_BUILT - T_BUILD ))s"
fi

# --- 8. locate what the build produced, and check how ------------------------
# The build script's own stdout, from the -vv log (cargo prefixes each line
# with "[<package> <version>] "); the same text cargo keeps as its output
# file, but present even when the script stopped (the preflight).
# grep FILES, never `printf | grep -q`: under pipefail, grep -q exiting on
# the first match can SIGPIPE the writer and turn a match into a failure.
bs_txt="$META/bs_out.txt"
tr -d '\r' < "$LOG" | awk -v p="[$PKG_NAME $VERSION] " 'index($0, p) == 1 { print substr($0, length(p) + 1) }' > "$bs_txt"
[ -s "$bs_txt" ] || die "no '[$PKG_NAME $VERSION]' build-script lines in $(mpath "$LOG")"
if [ "$PREFLIGHT" = 1 ]; then
  step "gn gen output"
  # build.rs prints "gn gen --root=<src> <gn_out>" just before running it.
  GN_OUT="$(sed -n 's/^gn gen --root=[^ ]* //p' "$bs_txt" | tail -n1)"
  [ -n "$GN_OUT" ] || die "the build script printed no 'gn gen' line"
  GN_OUT="$(upath "$GN_OUT")"
  [ -f "$GN_OUT/args.gn" ] && [ -f "$GN_OUT/build.ninja" ] || die "gn gen left no args.gn + build.ninja in $(mpath "$GN_OUT")"
  ! grep -q '^cargo:rustc-env=GN_OUT_DIR=' "$bs_txt" || die "the build script got past its ninja call (it printed GN_OUT_DIR)"
else
  step "outputs"
  outs=()
  for f in "$CT/$TRIPLE/release/build"/v8-*/output "$CT/$TRIPLE/release/build"/v8/*/run/stdout \
           "$CT/$TRIPLE/release/build"/oam_v8-*/output "$CT/$TRIPLE/release/build"/oam_v8/*/run/stdout; do
    if [ -f "$f" ] && grep -q '^cargo:rustc-env=GN_OUT_DIR=' "$f"; then outs+=("$f"); fi
  done
  [ "${#outs[@]}" -eq 1 ] || die "expected exactly one v8 build-script output naming GN_OUT_DIR under $CT/$TRIPLE/release/build, found ${#outs[@]}"
  bs_out="${outs[0]}"
  GN_OUT="$(upath "$(tr -d '\r' < "$bs_out" | sed -n 's/^cargo:rustc-env=GN_OUT_DIR=//p' | tail -n1)")"
  BIND="$(upath "$(tr -d '\r' < "$bs_out" | sed -n 's/^cargo:rustc-env=RUSTY_V8_SRC_BINDING_PATH=//p' | tail -n1)")"
  LIB="$GN_OUT/obj/$LIBFILE"
  [ -f "$GN_OUT/args.gn" ] || die "no args.gn in $GN_OUT"
  [ -f "$LIB" ] || die "no $LIBFILE in $GN_OUT/obj"
  [ -f "$BIND" ] || die "the binding the build named ($BIND) does not exist"
  [ "$BIND" = "$GN_OUT/src_binding.rs" ] || problem "the build compiled $(mpath "$BIND"), not gn_out/src_binding.rs -- a binding from outside the source build"
fi
# The toolchains build.rs used are the ones verified above.
[ "$(cat "$rt_sentinel" 2>/dev/null || true)" = "$rt_url" ] || problem "tools/rust_toolchain.py replaced the verified Rust toolchain ($(mpath "$rt_sentinel") no longer names $rt_url)"
grep -q '^third_party/rust-toolchain: already downloaded' "$bs_txt" \
  || problem "the build log lacks rust_toolchain.py's 'already downloaded' line -- it may have fetched its own (unverified) toolchain"
clang_dir="$(dirname "$GN_OUT")/clang"
stamp="$(cut -d, -f1 < "$clang_dir/cr_build_revision" 2>/dev/null || true)"
[ "$stamp" = "$CLANG_PKG" ] || problem "the clang build.rs used ($(mpath "$clang_dir"), stamp '$stamp') is not the verified $CLANG_PKG"
if grep -qF "Downloading $CDS_URL_LOCAL/" "$bs_txt"; then
  fact toolchain.clang.unpacked_from "local verified mirror"
elif grep -q '^Downloading ' "$bs_txt"; then
  problem "update.py downloaded something other than the verified local clang mirror: $(grep -m1 '^Downloading ' "$bs_txt")"
else
  fact toolchain.clang.unpacked_from "earlier run (stamp matched; incremental)"
fi
# build.rs's own install-sysroot.py runs (aarch64 linux) must have found the
# verified images: "Installing Debian ..." means it replaced one.
! grep -q '^Installing Debian ' "$bs_txt" \
  || problem "install-sysroot.py (run by build.rs) re-installed a sysroot: $(grep -m1 '^Installing Debian ' "$bs_txt")"
# Nothing in the build may have been fetched from Google's hosts: every
# toolchain byte came from the store (or a recorded store gap) before cargo.
if grep -Eq '(Downloading|Fetching|curl|urlopen)[^ ]* .*https?://[^ ]*(googleapis|googlesource|appspot)\.com' "$bs_txt"; then
  problem "the build fetched from a Google host: $(grep -Em1 '(Downloading|Fetching|curl|urlopen)[^ ]* .*https?://[^ ]*(googleapis|googlesource|appspot)\.com' "$bs_txt")"
fi
for c in "$clang_dir/bin/clang-cl.exe" "$clang_dir/bin/clang"; do
  if [ -f "$c" ]; then fact toolchain.clang.binary_sha256 "$(sha256_of "$c")"; fact toolchain.clang.binary "$(basename "$c")"; break; fi
done
grep -q '^cargo:warning=Not using sccache or ccache' "$bs_txt" \
  || problem "the build log does not show 'Not using sccache or ccache' -- a compiler cache was in the build"
# bindgen falls back to writing the binding unformatted, with only this note.
if grep -q 'Failed to run rustfmt' "$LOG"; then
  problem "bindgen could not run rustfmt ($(grep -m1 'Failed to run rustfmt' "$LOG" | tr -d '\r')): the binding is unformatted"
fi
# What GN actually resolved (args.gn lists only what was passed). Same env as
# the build (DEPOT_TOOLS_WIN_TOOLCHAIN=0, vs20xx_install); stderr kept.
: > "$DIST/gn-args.err"
for a in host_cpu target_cpu is_debug is_clang use_sysroot use_custom_libcxx symbol_level; do
  val="$( (cd "$SRC" && "$GN_BIN" --script-executable="$PYTHON" args "$(mpath "$GN_OUT")" --list="$a" --short) 2>>"$DIST/gn-args.err" | tr -d '\r' | sed -n "s/^$a = //p" || true)"
  [ -n "$val" ] || problem "gn args --list=$a printed no value (stderr: $(mpath "$DIST/gn-args.err"))"
  fact "gn.effective.$a" "$val"
  # The one value a recipe can silently get wrong: build.rs sets target_cpu
  # only for arm targets, so a cross build without GN_ARGS target_cpu would
  # build the HOST's arch under the target's asset name.
  if [ "$a" = target_cpu ] && [ -n "$val" ] && [ "$val" != "\"$GN_TARGET_CPU\"" ]; then
    problem "GN resolved target_cpu = $val; $TRIPLE needs \"$GN_TARGET_CPU\""
  fi
done
[ -s "$DIST/gn-args.err" ] || rm -f "$DIST/gn-args.err"

if [ "$PREFLIGHT" = 1 ]; then
  cp "$GN_OUT/args.gn" "$DIST/args.gn"
  cp "$META/facts.tsv" "$DIST/preflight-facts.tsv"
  fact_of() { awk -F'\t' -v k="$1" '$1 == k { v = $2 } END { print v }' "$META/facts.tsv"; }
  step "preflight summary: $TRIPLE v$VERSION (host $HOST_TRIPLE, cross $CROSS)"
  note "source     $PKG_NAME $VERSION at $HEAD_COMMIT ($REF); ${#SUBS[@]} submodules at their pins; LF on disk; clean"
  note "patches    ${PATCHED_SUBS[*]:-none} (series applied, trees checked)"
  note "store      $BLOBS (manifest SHA256SUMS sha256 $(fact_of toolchain.blobs.sha256sums_sha256))"
  note "gn         $(fact_of toolchain.gn.cipd_package) $(fact_of toolchain.gn.version), zip sha256 $(fact_of toolchain.gn.package_sha256)"
  note "ninja      $(fact_of toolchain.ninja.cipd_package) $(fact_of toolchain.ninja.version), zip sha256 $(fact_of toolchain.ninja.package_sha256) (verified, not run for the build)"
  note "clang      $(fact_of toolchain.clang.object), sha256 $(fact_of toolchain.clang.tarball_sha256), unpacked by update.py from the verified local copy"
  note "rust tc    $(fact_of toolchain.chromium_rust.object), sha256 $(fact_of toolchain.chromium_rust.tarball_sha256)"
  for sr in $SYSROOTS; do
    note "sysroot    ${sr%%:*} $(fact_of "toolchain.sysroot.${sr%%:*}.sha256") from $(fact_of "toolchain.sysroot.${sr%%:*}.fetched_from")"
  done
  note "rustc      $(fact_of toolchain.rust.rustc) ($RUST_TC), rustfmt $(fact_of toolchain.rustfmt.version)"
  note "libclang   $(fact_of toolchain.libclang.path) ($(fact_of toolchain.libclang.origin))"
  note "gn args    target_cpu=$(fact_of gn.effective.target_cpu) host_cpu=$(fact_of gn.effective.host_cpu) is_debug=$(fact_of gn.effective.is_debug) use_custom_libcxx=$(fact_of gn.effective.use_custom_libcxx) use_sysroot=$(fact_of gn.effective.use_sysroot)"
  note "args.gn    $(mpath "$DIST/args.gn")"
  note "log        $(mpath "$LOG")"
  if [ -s "$META/problems.txt" ]; then
    echo "$PROG: FAIL: preflight $TRIPLE: these checks failed:" >&2
    sed 's/^/  /' "$META/problems.txt" >&2
    exit 1
  fi
  step "preflight OK: $TRIPLE -- everything up to and including gn gen verified; ninja not run"
  exit 0
fi

# --- 9. assets ---------------------------------------------------------------
gz="$DIST/$ASSET_GZ"
rm -f "$gz" "$gz.partial" "$DIST/$ASSET_BIND"
# -n: no name, no mtime in the gzip header (upstream's `gzip -9c` stores both).
gzip -9 -n -c "$LIB" > "$gz.partial" || die "gzip failed"
gzip -t "$gz.partial" || die "gzip -t rejects $gz.partial"
mv -f "$gz.partial" "$gz"
cp "$BIND" "$DIST/$ASSET_BIND"
raw_sha="$(sha256_of "$LIB")"
gz_sha="$(sha256_of "$gz")"
bind_sha="$(sha256_of "$DIST/$ASSET_BIND")"
round="$(gzip -dc "$gz" | sha256_stdin)"
[ "$round" = "$raw_sha" ] || die "$ASSET_GZ decompresses to $round, not the built lib $raw_sha"
fact outputs.gz.name "$ASSET_GZ"
fact outputs.gz.sha256 "$gz_sha"
fact outputs.gz.size_bytes "$(wc -c < "$gz" | tr -d ' ')"
fact outputs.lib.name "$ASSET_LIB"
fact outputs.lib.sha256 "$raw_sha"
fact outputs.lib.size_bytes "$(wc -c < "$LIB" | tr -d ' ')"
fact outputs.binding.name "$ASSET_BIND"
fact outputs.binding.sha256 "$bind_sha"
fact outputs.binding.size_bytes "$(wc -c < "$DIST/$ASSET_BIND" | tr -d ' ')"
# The three lines oam's .cargo/rusty_v8-assets.sha256 pins for this triple.
printf '%s  v%s/%s\n' "$gz_sha" "$VERSION" "$ASSET_GZ" "$raw_sha" "$VERSION" "$ASSET_LIB" \
  "$bind_sha" "$VERSION" "$ASSET_BIND" > "$DIST/rusty_v8-assets.sha256.fragment"
# The release's SHA256SUMS fragment, in the form v150.89.0 shipped: the .gz,
# the decompressed lib (not uploaded; what oam hashes after decompressing),
# the binding. scripts/publish-release.sh concatenates the fragments.
printf '%s  %s\n' "$gz_sha" "$ASSET_GZ" "$raw_sha" "$ASSET_LIB" "$bind_sha" "$ASSET_BIND" > "$DIST/$ASSET_SUMS"

# --- 10. host class ----------------------------------------------------------
fact host.os "$OSK"
case "$OSK" in
  windows)
    fact host.os_version "$(cmd //c ver 2>/dev/null | tr -d '\r' | sed '/^$/d' || true)"
    fact host.os_arch "$HOST_CPU"
    fact host.cpu "${PROCESSOR_IDENTIFIER:-}"
    fact host.cpus "${NUMBER_OF_PROCESSORS:-}"
    fact host.memory_bytes "$(powershell -NoProfile -Command '(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory' 2>/dev/null | tr -d '\r' || true)"
    case "$HOST_CPU" in
      arm64) fact host.emulation "windows x64 emulation (gn, clang-cl, GN host tools); cargo, rustc, build scripts and ninja native arm64" ;;
      x64)   fact host.emulation "none" ;;
    esac ;;
  darwin)
    fact host.os_version "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
    fact host.os_arch "$(/usr/bin/arch -arm64 /usr/bin/uname -m 2>/dev/null || uname -m)"
    fact host.cpu "$(sysctl -n machdep.cpu.brand_string)"
    fact host.cpus "$(sysctl -n hw.ncpu)"
    fact host.memory_bytes "$(sysctl -n hw.memsize)"
    # x86_64-apple-darwin: written after the smoke step (section 11), whose
    # result decides whether anything actually ran under Rosetta.
    [ "$TRIPLE" = x86_64-apple-darwin ] || fact host.emulation none ;;
  linux)
    fact host.os_version "$(sed -n 's/^PRETTY_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' /etc/os-release), kernel $(uname -r)"
    fact host.os_arch "$(uname -m)"
    fact host.cpu "$(sed -n 's/^model name[[:space:]]*: //p' /proc/cpuinfo | head -n1)"
    fact host.cpus "$(getconf _NPROCESSORS_ONLN)"
    fact host.memory_bytes "$(awk '/^MemTotal:/ { printf "%.0f\n", $2 * 1024 }' /proc/meminfo)"
    emu=none
    if grep -q '^CPU implementer' /proc/cpuinfo 2>/dev/null && [ "$(uname -m)" = x86_64 ]; then emu="x86_64 userland on an arm64 kernel"; fi
    for f in /proc/sys/fs/binfmt_misc/rosetta /proc/sys/fs/binfmt_misc/qemu-x86_64; do
      [ -e "$f" ] && emu="$emu; binfmt $(basename "$f")"
    done
    fact host.emulation "$emu" ;;
esac

# --- 11. smoke: link the ASSETS (not gn_out) and run them --------------------
smoke_result=skipped
if [ "$LIBONLY" = 1 ]; then
  smoke_result="skipped (lib-only cross build: no $TRIPLE linker or runner on $HOST_TRIPLE)"
  note "smoke: $smoke_result"
elif [ "${OAM_V8_SKIP_SMOKE:-0}" != 1 ]; then
  step "smoke: a consumer built from the assets through build.rs's prebuilt path"
  sm="$WORK/smoke/$TRIPLE"
  rm -rf "$sm" "$WORK/smoke-t/$TRIPLE"
  mkdir -p "$sm/src"
  # The dependency key is v8 (the [lib] name); the package is oam_v8's.
  printf '[package]\nname = "v8-smoke"\nversion = "0.0.0"\nedition = "2021"\npublish = false\n\n[dependencies]\nv8 = { package = "%s", path = "%s" }\n\n[workspace]\n' \
    "$PKG_NAME" "$(mpath "$SRC")" > "$sm/Cargo.toml"
  # Start from the checkout's lock so the crate's dependencies resolve to the
  # versions the assets were built with (cargo only adds the smoke package).
  cp "$SRC/Cargo.lock" "$sm/Cargo.lock"
  printf 'fn main() { println!("{}", v8::V8::get_version()); }\n' > "$sm/src/main.rs"
  # --target: the smoke links for the asset's triple, so the mac cross build's
  # x86_64 smoke binary is built by the arm64 cargo and run (by cargo run)
  # under Rosetta, checked present at the start.
  smoke_rustflags=()
  if [ "$OSK" = windows ]; then
    # oam links the static CRT, like the lib itself (.cargo/config.toml).
    tvar="CARGO_TARGET_$(printf '%s' "$TRIPLE" | tr 'a-z-' 'A-Z_')_RUSTFLAGS"
    smoke_rustflags=("$tvar=-C target-feature=+crt-static -C link-arg=libcmt.lib")
  fi
  set +e
  smoke_out="$(cd "$sm" && env -u V8_FROM_SOURCE -u GN_ARGS -u BINDGEN_EXTRA_CLANG_ARGS \
      RUSTY_V8_ARCHIVE="$(mpath "$gz")" RUSTY_V8_SRC_BINDING_PATH="$(mpath "$DIST/$ASSET_BIND")" \
      CARGO_TARGET_DIR="$(mpath "$WORK/smoke-t/$TRIPLE")" ${smoke_rustflags[@]+"${smoke_rustflags[@]}"} \
      ${RUN[@]+"${RUN[@]}"} "$CARGO_BIN" run --release -q --target "$TRIPLE" 2>"$META/smoke.err")"
  smoke_rc=$?
  set -e
  smoke_out="$(printf '%s' "$smoke_out" | tr -d '\r')"
  fact smoke.v8_version "$smoke_out"
  if [ "$smoke_rc" -ne 0 ]; then
    cp "$META/smoke.err" "$DIST/smoke.err"
    tail -n 30 "$META/smoke.err" >&2
    smoke_result=failed
    problem "smoke consumer failed (exit $smoke_rc; $(mpath "$DIST/smoke.err"))"
  else
    case "$smoke_out" in
      *"$EMBEDDER") smoke_result=ok; note "V8 $smoke_out" ;;
      *) smoke_result=failed; problem "smoke consumer printed '$smoke_out', not a V8 version ending in this checkout's embedder string '$EMBEDDER'" ;;
    esac
  fi
fi
fact smoke.result "$smoke_result"
# The mac cross build's emulation fact, from what the smoke step did: the
# build itself is all native arm64; only a smoke binary that ran (cargo run
# exits non-zero both when the link fails and when the binary fails) used
# Rosetta, and none ran when the smoke was skipped.
if [ "$OSK" = darwin ] && [ "$TRIPLE" = x86_64-apple-darwin ]; then
  case "$smoke_result" in
    ok)     fact host.emulation "none (cross build; the smoke binary ran under rosetta2)" ;;
    failed) fact host.emulation "none (cross build; the smoke failed, so whether its binary ran under rosetta2 is in smoke.err)" ;;
    *)      fact host.emulation "none (cross build; smoke skipped, nothing ran under rosetta2)" ;;
  esac
fi

# --- 12. provenance ----------------------------------------------------------
fact build.total_wall_seconds "$(( $(date +%s) - T_START ))"
# Host path prefixes the manifest must not carry (provenance.schema.md,
# "Conventions"): the work root (both spellings), then the per-user tool roots
# and the home directory. Roots that are not per-user (Program Files, the
# Windows SDK, /Applications/Xcode.app, /usr) stay as they are.
REDACT=("\$WORK=$(mpath "$WORK")" "\$WORK=$(mpath "$WORK_REAL")")
[ -z "${RUSTUP_HOME:-}" ] || REDACT+=("\$RUSTUP_HOME=$(mpath "$RUSTUP_HOME")")
# scoop's root is $SCOOP when the operator moved it, else ~/scoop.
if [ -n "${SCOOP:-}" ]; then REDACT+=("\$SCOOP=$(mpath "$SCOOP")")
elif [ "$HOST_OS" = windows ] && [ -d "${HOME:-/nonexistent}/scoop/apps" ]; then REDACT+=("\$SCOOP=$(mpath "$HOME/scoop")"); fi
[ -z "${SCOOP_GLOBAL:-}" ] || REDACT+=("\$SCOOP_GLOBAL=$(mpath "$SCOOP_GLOBAL")")
[ -z "${HOME:-}" ] || [ "$HOME" = / ] || REDACT+=("\$HOME=$(mpath "$HOME")")
if [ "$HOST_OS" = windows ] && [ -n "${USERPROFILE:-}" ]; then REDACT+=("\$HOME=$(mpath "$USERPROFILE")"); fi
helper provenance "$(mpath "$META")" "$(mpath "$GN_OUT/args.gn")" "$(mpath "$DIST/$ASSET_PROV")" \
  "${REDACT[@]}" || die "writing provenance failed"
cp "$GN_OUT/args.gn" "$DIST/args.gn"

note "outputs in $(mpath "$DIST"):"
note "  $ASSET_GZ          sha256 $gz_sha"
note "  ($ASSET_LIB        sha256 $raw_sha, not uploaded)"
note "  $ASSET_BIND        sha256 $bind_sha"
note "  $ASSET_PROV"
note "  $ASSET_SUMS (for publish-release.sh), rusty_v8-assets.sha256.fragment, args.gn, build.log"
if [ -s "$META/problems.txt" ]; then
  echo "$PROG: FAIL: $TRIPLE v$VERSION built, but these checks failed (also in $ASSET_PROV build.problems; the release gate refuses it):" >&2
  sed 's/^/  /' "$META/problems.txt" >&2
  exit 1
fi
step "done: $TRIPLE v$VERSION"
