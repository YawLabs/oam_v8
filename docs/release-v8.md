# Publishing a self-built V8 release on YawLabs/oam_v8, and consuming it in oam

The pipeline is `scripts/build-v8.sh` (one triple per run, on that triple's
build host) and `scripts/publish-release.sh` (assemble `SHA256SUMS`, draft,
upload, verify every GitHub digest, publish). Their per-host recipes are the
ones that built and shipped `v150.89.0`; `build-v8.sh --preflight` proves a
host and checkout ready in minutes, without the hours of ninja.

```bash
VER=150.89.0                     # = source.version in every provenance file
TAG=v$VER
COMMIT=<the oam_v8 commit to build, full sha>
REPO=YawLabs/oam_v8
DIST=~/oam-v8-release/$TAG       # where the per-triple dist dirs are gathered
OAM_V8_CHECKOUT=<path to your oam_v8 checkout>
DEPLOY_KEY=<path to your SSH key with push access to $REPO>
TRIPLES="aarch64-apple-darwin aarch64-pc-windows-msvc aarch64-unknown-linux-gnu x86_64-apple-darwin x86_64-pc-windows-msvc x86_64-unknown-linux-gnu"
```

## 0. The checkout, on every host

build-v8.sh checks a checkout; it never makes one. It needs `OAM_V8_REF`,
and it refuses a checkout where any LF-indexed file is CRLF on disk.

**Windows: `core.autocrlf=false` AND `core.eol=lf`.** scoop's git sets
`core.autocrlf=true` in the system gitconfig, and with `autocrlf=false` a file
under a `text=auto` attribute still follows `core.eol`, which defaults to
native (CRLF on Windows): `third_party/dragonbox` has `* text=auto`, and a
clone with only `-c core.autocrlf=false` (v150.89.0's Windows checkouts)
writes 18 of its files CRLF (docs, CI files, ryu test sources; dragonbox pins
`*.h`/`*.cc` to `eol=lf`, so no file V8 compiles was affected). Passed with
`-c` before `clone`, both options reach the submodule clones; passed again
after `clone`, they persist in the new repo's config (top-level `-c` does
not), so a later `git submodule update` there stays LF and build-v8.sh does
not warn:

```bash
W=<work root>                    # = OAM_V8_WORK; on Windows keep it short
git -c core.autocrlf=false -c core.eol=lf -c core.longpaths=true \
  clone -c core.autocrlf=false -c core.eol=lf -c core.longpaths=true \
  --depth 1 --branch "$TAG" --recurse-submodules --shallow-submodules \
  https://github.com/YawLabs/oam_v8 "$W/src"
```

(For a commit that is not tagged yet: `git init`, `git config core.autocrlf
false`, `git config core.eol lf`, `git config core.longpaths true`, `git
remote add origin https://github.com/YawLabs/oam_v8`, `git fetch --depth 1 origin
$COMMIT`, `git checkout --detach FETCH_HEAD`, then `git -c core.autocrlf=false
-c core.eol=lf -c core.longpaths=true submodule update --init --recursive
--depth 1`.) The same recipe works on the Mac and in the Linux container (the
options are no-ops there; keep them).

## 1. Build every triple

On each host, from the same oam_v8 commit, with the same patch series. First
`--preflight` (everything up to and including `gn gen`: checkout, line
endings, submodules, patches, every toolchain byte from the toolchain store
with its hash checked, the build environment, cargo through build.rs's clang
and Rust-toolchain setup and `gn gen`; it stops at build.rs's first ninja
call and prints what it verified), then the full build:

```bash
OAM_V8_WORK=$W OAM_V8_REF=$TAG scripts/build-v8.sh --preflight <triple>
OAM_V8_WORK=$W OAM_V8_REF=$TAG scripts/build-v8.sh <triple>
```

| triple | host and recipe | v150.89.0 |
|---|---|---|
| aarch64-pc-windows-msvc | arm64 Windows box (Git Bash), native: amd64 gn under emulation, arm64 ninja, `vs2026_install`, patch build/0001, subst drive, host arm64 libclang | shipped (36 min warm, 9h17m cold in Phase 0) |
| x86_64-pc-windows-msvc | the same arm64 box, **cross**: arm64 Rust toolchain + `--target x86_64-pc-windows-msvc`, `GN_ARGS='target_cpu="x64"'`, the same gn/ninja/libclang | shipped (72 min) |
| aarch64-apple-darwin | arm64 build Mac, native, **full Xcode** | shipped (22 min) |
| x86_64-apple-darwin | the same arm64 Mac, **cross**: arm64 Rust toolchain + `--target x86_64-apple-darwin`, `GN_ARGS='target_cpu="x64"'` | shipped (35 min); smoke ran under Rosetta |
| x86_64-unknown-linux-gnu | the linux leg's x86_64 container, native: amd64 sysroot + `GN_ARGS=use_sysroot=true`, Chromium Rust toolchain libclang + `-resource-dir` | shipped (77 min) |
| aarch64-unknown-linux-gnu | the same x86_64 container, **cross, lib only** (no aarch64 linker/runner, no smoke): build.rs sets `target_cpu="arm64"` + `use_sysroot=true`; arm64 + amd64 sysroots installed first; bindgen `--sysroot=<arm64 sysroot>` | shipped |

Knobs that matter on a shared box: `OAM_V8_JOBS` (default
`$CARGO_BUILD_JOBS` when set, else 4; one value for cargo's `-j` and, through
`NUM_JOBS`, ninja's) and `OAM_V8_NICE` (default on: nice 10, or BelowNormal on
Windows, inherited by every child). A V8 build at full width can exhaust the
memory of a box running other work; v150.89.0 was built at 4 or less.

**Why the x64 triples on arm64 hosts are cross builds.** On the Mac, the
all-Rosetta shape died at ninja step 74/2377 (Chromium's `ld64.lld` could not
parse the macOS 27.2 SDK's `libSystem.tbd`, "unknown architecture
arm64e.x1"); the cross build keeps every tool native. On Windows, the cross
build keeps cargo, rustc and the build scripts native arm64, so bindgen loads
the host's arm64 libclang (Chromium's Win toolchain is x64 only): the
LLVM 22.1.7 installer's `C:/Program Files/LLVM/bin/libclang.dll`, which is
what clang-sys found for v150.89.0 (its driver unset `LIBCLANG_PATH`, and
clang-sys searches `C:/Program Files*/LLVM`, not PATH). v8's
build.rs sets `target_cpu` only for arm targets, so both pass
`GN_ARGS='target_cpu="x64"'`, and build-v8.sh records a problem if GN
resolves any other `target_cpu`.

**Toolchain source.** Every toolchain download comes from the public
[YawLabs/oam-toolchain-blobs](https://github.com/YawLabs/oam-toolchain-blobs)
releases (override: `OAM_V8_TOOLCHAIN_BLOBS`):

| release | contents |
|---|---|
| `Linux_x64`, `Mac`, `Mac_arm64`, `Win` | Chromium clang and Rust toolchain packages, byte-identical to `chromium-browser-clang/<host>/` |
| `cipd` | gn and ninja CIPD packages, `<tool>-<cipd platform>-<sha256>.zip` (no gn windows-arm64 exists upstream; Windows arm64 uses gn windows-amd64) |
| `sysroots` | the Debian bullseye amd64 sysroot, named by its sha256 as in `chrome-linux-sysroot` |
| `manifest` | `SHA256SUMS` (`<sha256>  <release>/<asset>`) and `provenance.tsv` |

build-v8.sh fetches `manifest/SHA256SUMS` afresh every run and accepts an
asset only when its hash equals BOTH the pin in the checkout (v8/DEPS for
clang and the Rust toolchain, `sysroots.json` for the sysroots,
`scripts/cipd-pins.tsv` for gn/ninja) and the manifest's line for that path.
`update.py` is pointed (`CDS_CLANG_BUCKET_OVERRIDE`) at the verified local
copy (`$OAM_V8_WORK/dl/blobs`, the store's layout), because it checks no hash.
Each sysroot goes through `install-sysroot.py --sysroots-json-path` with a
one-entry copy whose URL is that local copy (the script re-checks the
sha256); its `.stamp` is then set to the upstream URL + sha256, so the
`install-sysroot.py` runs build.rs makes for an aarch64 linux target find it
and download nothing. After the build (and the preflight), the log must show
no download from a Google host.

**Store gap: the Debian bullseye arm64 sysroot**
(`c7176a4c7aacbf46bda58a029f39f79a68008d3dee6518f154dcf5161a5486d8`, only
the aarch64-linux cross build needs it) is not in the store yet. Until the
manifest lists `sysroots/<sha256>`, build-v8.sh fetches it from its
`sysroots.json` URL (`commondatastorage.googleapis.com/chrome-linux-sysroot`),
accepts it only if it hashes to the `sysroots.json` pin, warns `STORE GAP`,
and records the URL in `toolchain.sysroot.bullseye_arm64.fetched_from`. It
switches to the store by itself once the asset is listed.

**One build per work root at a time.** Builds sharing an `OAM_V8_WORK` share
its checkout, the unpacked Chromium Rust toolchain (re-unpacked every run),
the isolated `CARGO_HOME` and, on Windows, the subst drive. build-v8.sh takes
`$OAM_V8_WORK/.build-v8.lock` (a directory created atomically, holding the
owner's pid, host, triple and start time) and refuses to start while it
exists; it is removed on exit, including Ctrl-C, TERM and HUP. A lock left by
a run killed outright is stale; build-v8.sh never removes a lock it did not
take. Its refusal says whether the recorded pid is still running; once no
run uses the root, delete the directory by hand. Each full build needs an
empty `$OAM_V8_WORK/t/<triple>`; `--preflight` uses `$OAM_V8_WORK/pf/<triple>`
and `dist/<triple>/preflight/`, and never touches a real build's.

What each host needs beyond the checkout:

* **Linux container (x86_64, both linux triples):** python3 with the venv
  module (Debian: `python3-venv`). No LLVM package and no host glib headers.
* **Windows:** VS Build Tools with the ARM64 and x86.x64 VC tools on an arm64
  host (cargo links the build scripts for arm64; the GN host tools are x64),
  SDK 10.0.26100, the official arm64 LLVM 22.1.7 installer in
  `C:/Program Files/LLVM` (bindgen's libclang: the one v150.89.0 loaded,
  pinned by sha256 `2a753fb8...`; any other is refused unless named with
  `OAM_V8_LIBCLANG_PATH`, which makes it a different binding input), and a
  short path: the subst
  drive (`OAM_V8_SUBST_DRIVE`, default `V`; `none` when `OAM_V8_WORK` is
  already short) because ninja is not long-path aware.
* **Mac:** an arm64 Mac for both triples, run from a native (not Rosetta)
  shell, **full Xcode** selected with `xcode-select` (the Command Line Tools
  are refused), and Rosetta 2 for the x86_64 smoke binary.

Copy each `$OAM_V8_WORK/dist/<triple>/` to `$DIST/<triple>/` on the release
box. A build whose post-build checks failed still writes its dist dir, with
`build.problems` listing what failed, and exits 1; the gate refuses it.

## 2. Check the set before anything is uploaded

All six must describe the same source, be complete, have built from the
support files committed in that source, and agree with the bytes on disk.
This is the gate; nothing is tagged until it prints `ok`. It writes
nothing: `SHA256SUMS` has one definition and one writer,
`scripts/publish-release.sh` (section 3, step 2), and the gate checks that
each `SHA256SUMS.<triple>` fragment it is assembled from agrees with that
triple's provenance.

```bash
python3 -I - "$DIST" "$VER" $TRIPLES <<'PY'
import hashlib, json, os, sys
dist, ver, triples = sys.argv[1], sys.argv[2], sys.argv[3:]
def sha(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
    return h.hexdigest()
same = {'commit': set(), 'embedder': set(), 'series': set()}
for t in triples:
    d = os.path.join(dist, t)
    p = json.load(open(os.path.join(d, 'provenance_release_%s.json' % t)))
    assert p['schema'] == 'oam-v8-provenance' and p['schema_version'] == 1, t
    assert p['target'] == t and p['source']['version'] == ver, t
    assert p['build']['problems'] == [], '%s: %s' % (t, p['build']['problems'])
    assert p['build']['incremental'] is False, '%s: incremental build' % t
    # the patches, CIPD pins and script are the ones in source.commit
    for k in ('patches_origin', 'cipd_pins_origin', 'script_origin'):
        assert p['build'][k] == 'source', '%s: build.%s = %r' % (t, k, p['build'][k])
    emb = p['source']['embedder_string']
    assert p['build']['mode'] == 'full', '%s: build.mode %s' % (t, p['build']['mode'])
    if t == 'aarch64-unknown-linux-gnu':
        # the lib-only cross build: no aarch64 linker or runner on its host
        assert p['smoke']['result'].startswith('skipped (lib-only'), '%s: smoke %s' % (t, p['smoke']['result'])
    else:
        assert p['smoke']['result'] == 'ok', '%s: smoke %s' % (t, p['smoke']['result'])
        assert p['smoke']['v8_version'].endswith(emb), '%s: smoke %r does not end in %r' % (t, p['smoke']['v8_version'], emb)
    eff = p['gn']['effective']
    assert 'unknown' not in eff.values(), '%s: gn.effective %s' % (t, eff)
    # the x64 cross builds get target_cpu only from GN_ARGS
    cpu = '"x64"' if t.startswith('x86_64-') else '"arm64"'
    assert eff['target_cpu'] == cpu, '%s: gn target_cpu %s, want %s' % (t, eff['target_cpu'], cpu)
    same['commit'].add(p['source']['commit'])
    same['embedder'].add(emb)
    same['series'].add(json.dumps(sorted((s['path'], s.get('patch_series_sha256'), s.get('patched_tree'))
                                         for s in p['source']['submodules'])))
    for k in ('gz', 'binding'):
        o = p['outputs'][k]
        got = sha(os.path.join(d, o['name']))
        assert got == o['sha256'], '%s: %s is %s, provenance says %s' % (t, o['name'], got, o['sha256'])
    # the fragment publish-release.sh assembles SHA256SUMS from says the same
    frag = open(os.path.join(d, 'SHA256SUMS.%s' % t), newline='').read()
    want = ''.join('%s  %s\n' % (p['outputs'][k]['sha256'], p['outputs'][k]['name']) for k in ('gz', 'lib', 'binding'))
    assert frag == want, '%s: SHA256SUMS.%s disagrees with the provenance outputs' % (t, t)
for k, v in same.items():
    assert len(v) == 1, 'triples disagree on %s: %s' % (k, v)
print('ok', same['commit'].pop())
PY
```

The printed commit must be `$COMMIT`.

## 3. Tag oam_v8 and publish the release

The tag goes first, on the commit the provenance names. Before the first
tag, protect `v*` tags in oam_v8's repository rules, so the commit a consumer
compares the provenance against cannot be moved later.

```bash
git -C "$OAM_V8_CHECKOUT" cat-file -e "$COMMIT^{commit}"
git -C "$OAM_V8_CHECKOUT" tag -a "$TAG" "$COMMIT" -m "oam_v8 $TAG prebuilts"
GIT_SSH_COMMAND="ssh -i $DEPLOY_KEY -o IdentitiesOnly=yes -o BatchMode=yes" \
  git -C "$OAM_V8_CHECKOUT" push origin "refs/tags/$TAG"
```

Then `scripts/publish-release.sh`, the steps that shipped v150.89.0 as one
script that stops before publishing on any mismatch:

```bash
scripts/publish-release.sh --dry-run "$TAG" "$DIST"     # checks + SHA256SUMS, no gh
OAM_V8_NOTES=notes.md scripts/publish-release.sh "$TAG" "$DIST"
```

1. Each triple's dist dir must hold the `.gz`, the binding and
   `SHA256SUMS.<triple>`; every fragment line must hash right, and the `.gz`
   must decompress to the lib line's hash.
2. `SHA256SUMS`, its one definition: per triple, in C-locale triple order,
   the fragment's three lines (the .gz, the decompressed lib, the binding),
   then the `provenance_release_<triple>.json` line when the dist dir has
   one. The decompressed lib is listed but not uploaded. v150.89.0 had no
   provenance files, so its `SHA256SUMS` is the bare concatenation. An
   existing `$DIST/SHA256SUMS` that differs is refused.
3. The tag must exist on `$REPO` (the release is created with
   `--verify-tag`: without an existing tag `gh release create` silently
   creates one on the default branch), and no release `$TAG` may exist.
4. A **draft** release; each triple's `.gz`, binding and provenance (or
   v150.89.0's `build-info-<triple>.txt`) uploaded, then `SHA256SUMS`.
5. Every asset's GitHub `sha256:` digest read back (drafts are not reachable
   by tag, so the release list is searched) and compared with the local
   bytes; a missing digest, an extra asset or any mismatch exits 1.
6. Only then `gh release edit --draft=false`.

`--verify-only "$TAG" "$DIST"` runs steps 1, 2 and 5 against an existing
release, read only. Run against v150.89.0's outputs it reproduces the
published `SHA256SUMS` byte for byte (sha256 `523c73cc...`) and matches all
19 GitHub digests. The whole sequence (section 2's gate as written here,
then `--dry-run`, then both again) was run on 2026-12-01 against a copy of
those outputs reshaped as build-v8.sh dist dirs (fixture provenance files
carrying v150.89.0's real hashes): the gate printed `ok`, the dry run
assembled a 24-line `SHA256SUMS` (four lines per triple) and listed 19
uploads, and the second runs agreed with the first.

After publishing: a release is immutable by convention. Assets are never
replaced in place (oam pins their hashes; publish-release.sh refuses an
existing release). A rebuild that changes any byte is a new version.

## 4. How oam consumes it

### 4a. The mirror base, and which Rust code the assets go with

`.cargo/config.toml`:

```toml
RUSTY_V8_MIRROR = "https://github.com/YawLabs/oam_v8/releases/download"
```

v8's build.rs keeps fetching `{base}/v{CARGO_PKG_VERSION}/{asset}`, so the
asset names above are unchanged and `lib/v8-mirror.sh` needs no change to its
name or URL logic.

What the assets must match: the Rust side oam compiles. There are two ways to
get it, and only the second ties the Rust side to the provenance:

1. **Keep crates.io `v8 = "150"` and only point the mirror here.** The lib
   and binding come from oam_v8, the Rust wrapper from the crates.io package
   (`.cargo_vcs_info.json`: upstream `7e2d4a2e`, marked `"dirty": true` by
   cargo publish). As of oam_v8 `70a2070` (checked 2026-11-30 with
   `git diff f888158 70a2070 -- src .gn Cargo.toml`), the fork differs from
   that import in `.gn` (`v8_embedder_string` `-rusty` -> `-oam`),
   `Cargo.toml` (package renamed `oam_v8`, `[lib] name = "v8"` kept), the
   submodule URLs (tree-identical pins), and `build.rs`. `src/` is identical,
   `src/binding.cc` and `src/binding.hpp` included, so the C++/Rust ABI the
   wrapper assumes is unchanged today. **The version string is not:** the
   embedder string is compiled into the lib, so oam would report
   `process.versions.v8` ending `-oam`, not `-rusty`. Nothing enforces that
   `src/` stays identical (see 4d for the check this option would need), and
   oam_v8 is still moving (it had four commits at the start of this draft and
   nine at the end of it).
2. **Depend on oam_v8 at `source.commit`** (a git dependency,
   `v8 = { package = "oam_v8", git = "https://github.com/YawLabs/oam_v8", rev = "<commit>" }`,
   or a registry publish). The consumer's Rust is then the commit the
   provenance names, and the preflight in 4c compares Cargo.lock's
   `source = "git+...#<commit>"` with the release's `source.commit`.
   Recommended. While oam_v8 is private, cargo needs git credentials for the
   fetch on every host (`net.git-fetch-with-cli`), which is 4b's problem
   again.

### 4b. Private repo: what breaks, and the stopgap

Asset URLs of a private repo do not answer anonymous requests, so while
`YawLabs/oam_v8` is private:

* v8's build.rs downloader, `v8_seed_verified`'s `curl`, and release-local.sh's
  `curl -sIL` URL probe all get 404 for every asset (they fail closed);
* the remote legs (Mac, Lima container) have no GitHub credentials of their
  own to fall back on.

Stopgap until the repo is public: fetch through `gh`, which is
authenticated on the release box. A sketch for `lib/v8-mirror.sh`. It
returns a status like the rest of the lib, and `v8_seed_verified` would call
it in place of its `curl` line:

```bash
# v8_mirror_fetch <url> <out> -- download one mirror asset. Anonymous curl for
# a public mirror; for a github.com/<owner>/<repo>/releases/download base with
# OAM_V8_MIRROR_AUTH=gh, `gh release download` (private repos).
v8_mirror_fetch() {
  local url="$1" out="$2" repo tag name rest
  if [ "${OAM_V8_MIRROR_AUTH:-}" = gh ]; then
    rest="${url#https://github.com/}"
    repo="${rest%%/releases/download/*}"
    rest="${rest#*/releases/download/}"
    tag="${rest%%/*}"; name="${rest#*/}"
    gh release download "$tag" --repo "$repo" --pattern "$name" --output "$out" --clobber
  else
    curl -fsSL --retry 2 -o "$out" "$url"
  fi
}
```

The seeds land in `$CARGO_HOME/.rusty_v8/<escaped URL>`, where build.rs looks
before it downloads (keyed on the URL, not on how it was fetched), and the
pinned digest is checked exactly as today. The remote legs would get their
seeds copied from the release box. They must not get a token. That copy is
new plumbing in `build-remote.sh`, so the recommendation is to make the
asset repo public before oam's first release uses it and treat this as the
interim path only. The assets are V8 builds plus generated Rust source;
nothing in them is confidential.

A gap that exists today and that this switch does not change: a plain
developer `cargo build` on a fresh CARGO_HOME lets v8's build.rs download from
`RUSTY_V8_MIRROR` with no hash check until `assert_v8_linked_digests` runs.
The release paths (ci-local.sh, release-local.sh, build-remote.sh) are gated
by `v8_seed_verified` first.

### 4c. The release-local.sh preflight addition

The existing cheap-half block probes that each URL answers 200
(`v8_mirror_asset_urls` + `curl -sIL`), then that the manifest covers every
asset (`v8_digests_cover`). Add a third check: the assets for the locked tag
exist, GitHub's digest of each one equals the pinned line, and each was
uploaded by an allowlisted account. That costs one API call and no downloads,
and it also works on a private repo (gh is authenticated), so in the private
phase it stands in for the `curl` probe.

New function for `lib/v8-mirror.sh` (it returns a status and never exits, like
the rest of the lib):

```bash
# v8_release_assets_match <version> <target>... -- 0 when the COMMITTED
# mirror base names a GitHub release whose published v<version> assets
# include every .gz and src_binding the triples fetch, each with a GitHub
# sha256 digest equal to its pinned line in .cargo/rusty_v8-assets.sha256
# and an uploader in V8_MIRROR_UPLOADERS. 1 with every mismatch on stderr.
V8_MIRROR_UPLOADERS="${V8_MIRROR_UPLOADERS:-<the release account login(s)>}"
v8_release_assets_match() {
  local version="${1:-}" base repo api names name want got who rc=0
  [ -n "$version" ] || { echo "v8_release_assets_match: version required" >&2; return 1; }
  shift
  base="$(v8_mirror_config_base)" || { echo "v8_release_assets_match: no RUSTY_V8_MIRROR in .cargo/config.toml" >&2; return 1; }
  repo="$(printf '%s\n' "$base" | sed -n 's#^https://github.com/\([^/]*/[^/]*\)/releases/download$#\1#p')"
  [ -n "$repo" ] || { echo "v8_release_assets_match: $base is not a GitHub releases/download base" >&2; return 1; }
  api="$(gh api "repos/$repo/releases/tags/v${version}" \
           --jq '.assets[] | "\(.digest // "null") \(.name) \(.uploader.login)"' 2>&1)" \
    || { echo "v8_release_assets_match: $repo has no published release v${version} ($api)" >&2; return 1; }
  names="$(v8_mirror_asset_names "$version" "$@")" || return 1
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    want="$(v8_expected_digest "$version" "$name")" || { rc=1; continue; }
    got="$(printf '%s\n' "$api" | awk -v n="$name" '$2 == n { sub(/^sha256:/, "", $1); print $1; exit }')"
    who="$(printf '%s\n' "$api" | awk -v n="$name" '$2 == n { print $3; exit }')"
    if [ -z "$got" ]; then
      echo "v8_release_assets_match: $repo v${version} has no asset $name" >&2; rc=1
    elif [ "$got" != "$want" ]; then
      echo "v8_release_assets_match: $repo v${version}/$name: GitHub digest $got, pinned $want" >&2; rc=1
    fi
    case " $V8_MIRROR_UPLOADERS " in
      *" $who "*) ;;
      *) echo "v8_release_assets_match: $repo v${version}/$name was uploaded by '$who', not one of: $V8_MIRROR_UPLOADERS" >&2; rc=1 ;;
    esac
  done <<<"$names"
  return "$rc"
}
```

(A null digest prints as `null`, which never equals a pinned line: it fails
closed.) Call site in `release-local.sh`, in the existing `{ ... }` block
right after the `v8_digests_cover` check:

```bash
  v8_release_assets_match "$v8_mirror_ver" "${v8_mirror_triples[@]}" \
    || fail "the v$v8_mirror_ver release on the v8 mirror does not carry the pinned bytes for every leg's triple, or they were uploaded by an unexpected account (mismatches above) -- a leg would refuse the asset at its seed. Regenerate .cargo/rusty_v8-assets.sha256 with scripts/v8-asset-digests.sh $v8_mirror_ver from the release, or restore the release"
  ok "every v$v8_mirror_ver asset on the mirror matches its pinned SHA-256 (GitHub digests)"
```

When oam depends on oam_v8 at a commit (4a option 2), the same block also
compares Cargo.lock's v8 `source = "git+...#<commit>"` with the release's
provenance `source.commit` (one small asset download per triple through
`gh release download --pattern provenance_release_<t>.json`).

### 4d. Regenerating `.cargo/rusty_v8-assets.sha256`

`scripts/v8-asset-digests.sh` today refuses to write unless the measured
digests match two statements: GitHub's digest on the YawLabs mirror release,
and GitHub's digest on **denoland's** release (`SOURCE_REPO=denoland/rusty_v8`),
because the mirror was a byte copy of denoland's release. A self-built
release is not a copy. Its `.gz` has a different gzip header (`-n`), its lib
is a different build, and its binding comes from a different libclang. So the
denoland check fails on every asset, correctly.

What replaces it has to be a statement from a second, independent party, not
just a second file. The provenance JSON, GitHub's digest and the bytes the
regenerating box downloads are three views of what one uploader put there:
they prove the assets arrived intact, not that they are genuine. Someone
holding a leaked token (or a mistaken rebuild with a different patch set)
can upload a modified lib with a matching provenance and SHA256SUMS. So the
replacement needs all of:

1. **An independent rebuild per triple.** A second build of the same
   `source.commit` on a separate work root (better: a separate host of the
   same class, run by a separate account), whose provenance is uploaded as
   `provenance_rebuild_<triple>.json` and whose `outputs.{gz,lib,binding}`
   digests are byte-equal to the release build's. reproducibility.md is the
   procedure; until it has been run once per host class, regeneration
   against oam_v8 must not happen.
2. **The uploader allowlist** of 4c, applied to every asset including both
   provenance files.
3. **The tag** the provenance's `source.commit` is compared against, under
   tag protection (section 3).

```bash
# replaces: SOURCE_REPO="denoland/rusty_v8", the source.api fetch, and
# check_both's second comparison.
prov_check() { # prov_check <triple> <measured-gz> <measured-raw> <measured-rs>
  local t="$1" kind p
  for kind in release rebuild; do
    p="$TMP/prov-$kind-$1.json"
    curl -fsSL --retry 2 -o "$p" "$BASE/v${VERSION}/provenance_${kind}_${t}.json" \
      || die "the mirror's v$VERSION has no provenance_${kind}_${t}.json -- not a self-built release this script can vouch for"
    check_mirror "provenance_${kind}_${t}.json" "$(hash_stdin < "$p")"
  done
  python3 -I - "$TMP/prov-release-$t.json" "$TMP/prov-rebuild-$t.json" "$t" "$VERSION" "$2" "$3" "$4" <<'PY' \
    || die "the provenance for $t disagrees with itself or the measured bytes (above)"
import json, sys
pa, pb, t, ver, gz, raw, rs = sys.argv[1:]
bad = []
docs = [json.load(open(pa)), json.load(open(pb))]
for name, d in zip(('release', 'rebuild'), docs):
    o = d['outputs']
    bad += ['%s: %s' % (name, m) for m in (
        d.get('schema') != 'oam-v8-provenance' and 'schema %r' % d.get('schema'),
        d.get('schema_version') != 1 and 'schema_version %r' % d.get('schema_version'),
        d['target'] != t and 'target %s' % d['target'],
        d['source']['version'] != ver and 'version %s' % d['source']['version'],
        d['build']['incremental'] is not False and 'incremental build',
        d['build'].get('problems') != [] and 'problems %s' % d['build'].get('problems'),
        o['gz']['sha256'] != gz and 'gz %s != measured %s' % (o['gz']['sha256'], gz),
        o['lib']['sha256'] != raw and 'lib %s != measured %s' % (o['lib']['sha256'], raw),
        o['binding']['sha256'] != rs and 'binding %s != measured %s' % (o['binding']['sha256'], rs),
    ) if m]
a, b = docs
if a['source']['commit'] != b['source']['commit']:
    bad.append('release and rebuild name different commits')
if a['paths'] == b['paths'] and a.get('host') == b.get('host'):
    bad.append('the rebuild ran in the same work root on the same host: not independent')
for m in bad: print('  ' + m, file=sys.stderr)
print(a['source']['commit'])
sys.exit(1 if bad else 0)
PY
}
```

with, in the per-triple loop, `check_mirror` (the old `check_both` minus
the denoland comparison) for the `.gz` and the binding, then
`commit="$(prov_check "$t" "$gz" "$raw" "$rs")"`. After the loop, every triple's
commit must be the same one, and it must equal what the mirror's tag points
at: `gh api "repos/$MIRROR_REPO/commits/v$VERSION" --jq .sha`. The decompressed
lib's digest becomes a cross-checked value. Today it is only measured, because
denoland's release states no digest for it.

If oam keeps the crates.io wrapper (4a option 1), the same script must also
check that the wrapper still matches: read `.cargo_vcs_info.json` from the
locked `v8` crate in the cargo registry (its `git.sha1` is upstream's commit)
and require, in an oam_v8 clone, that `git diff --quiet <that sha1's import
commit> <source.commit> -- src/` holds. A later oam_v8 commit that touches
`src/binding.hpp` would otherwise be pinned without a word and break the ABI
in oam. Option 2 makes this check unnecessary.

Other edits that go with it:

* `TRIPLES` lists `aarch64-unknown-linux-gnu` (WSL's linux conformance
  step). build-v8.sh refuses that triple (v8/DEPS has no arm64 Linux clang).
  Until that is decided (below), the script must either drop it or keep
  pinning it from a different release. One manifest pinning two origins is
  something `v8_seed_verified` cannot express, because it reads one base.
* The manifest's comment header and the `.cargo/config.toml` hedge comment
  describe a denoland byte-mirror; both are rewritten to describe a self-built
  release with provenance.
* Like the rest of `v8-mirror.sh` in the private phase, the downloads go
  through `v8_mirror_fetch` (4b).

## Open decisions

1. **aarch64-unknown-linux-gnu.** Decided by v150.89.0: a cargo cross build
   of the lib only on the x86_64 linux leg (`--target
   aarch64-unknown-linux-gnu`, upstream's approach; no smoke). Open: the
   arm64 sysroot store gap (section 1).
2. **Republishing a version.** The asset path is `v{CARGO_PKG_VERSION}`, so a
   rebuild with different bytes (new patch, new toolchain) cannot reuse a
   published version without breaking every pinned manifest: bump oam_v8's
   crate version, or never republish.
3. **Rust toolchain for the build.** Decided: build-v8.sh defaults to 1.100.0
   (what built v150.89.0, oam's pin), not the checkout's
   `rust-toolchain.toml` (1.91.0, upstream's). Bump it with oam's pin; the
   cargo layout (`gn_out` under `build/` since 1.100) makes it a byte input
   (reproducibility.md).
4. **Going public.** oam_v8 is public; section 4b's stopgap is historical.
5. **Support files in oam_v8.** Done from the first tag after v150.89.0:
   `scripts/build-v8.sh`, `scripts/patches/` and `scripts/cipd-pins.tsv`
   are in the source, and the gate in section 2 refuses a build that took any
   of them from outside the checkout. (v150.89.0 itself predates them; a
   rebuild of it records them as `external`.)
6. **Submodule origins.** oam_v8's submodules point at the public YawLabs
   mirrors, so the default `OAM_V8_ORIGIN_ALLOW` is
   `https://github.com/YawLabs/` alone and any other `.gitmodules` URL is
   warned about and recorded as `origin_allowlisted: false`. Still open:
   whether that warning should be a refusal for a release build.
