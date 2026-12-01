# Publishing a self-built V8 release on YawLabs/oam_v8, and consuming it in oam

DRAFT (Phase 3). Nothing here has been run. Every `gh` / `git push` command is
written out for a human to run; parameters are shell variables set once at the
top of each section.

```bash
VER=150.0.0                      # = source.version in every provenance file
COMMIT=<the oam_v8 commit to build, full sha>   # oam_v8 has no tags yet
REPO=YawLabs/oam_v8
DIST=~/oam-v8-release/v$VER      # where the per-triple dist dirs are gathered
OAM_V8_CHECKOUT=<path to your oam_v8 checkout>
DEPLOY_KEY=<path to your SSH key with push access to $REPO>
TRIPLES="x86_64-pc-windows-msvc aarch64-pc-windows-msvc aarch64-apple-darwin x86_64-apple-darwin x86_64-unknown-linux-gnu"
```

## 0. The checkout, on every host

build-v8.sh checks a checkout; it never makes one. It needs `OAM_V8_REF` (no
default: oam_v8 is tagged only after its builds pass the gate in section 2),
and it refuses a checkout where any LF-indexed file is CRLF on disk.

**Windows: `core.autocrlf` must be false.** scoop's git sets
`core.autocrlf=true` in the system gitconfig, and a checkout made under it is
a different source tree from the Mac's and Linux's, though `git status`
calls it clean. (Phase 0's `W:/src` is such a checkout: 152 CRLF files in the
root repo, 1430 in `build`, 1009 in `tools/clang`. It cannot be reused.) The
recipe below sets the option in the repo's own config, and passes it with
`-c` to the submodule clones, which do not read the parent's config:

```bash
W=<work root>                    # = OAM_V8_WORK
git init "$W/src" && cd "$W/src"
git config core.autocrlf false
git config core.longpaths true
git remote add origin https://github.com/YawLabs/oam_v8
git fetch --depth 1 origin "$COMMIT"
git checkout --detach FETCH_HEAD
git -c core.autocrlf=false -c core.longpaths=true submodule update --init --recursive --depth 1
```

The same recipe works on the Mac and in the Linux container (the options are
no-ops there, but keep them: a copied checkout should not change meaning).
Until oam_v8 is public, the fetch needs credentials on each host (see 4b).

## 1. Build every triple

On each host, from the same oam_v8 commit, with the same patch series:

| triple | host | command | Phase 0 (rusty_v8 v150.0.0, Rust 1.100.0) |
|---|---|---|---|
| aarch64-pc-windows-msvc | arm64 Windows box (Git Bash) | `OAM_V8_WORK=C:/oam-v8 OAM_V8_REF=$COMMIT build-v8.sh aarch64-pc-windows-msvc` | **passed**: rc 0, 9h17m (x64 Chromium clang under emulation); oam linked the lib and ran (smoke, Intl, URLPattern) |
| x86_64-pc-windows-msvc | same box, x64 Rust toolchain under emulation | `OAM_V8_WORK=C:/oam-v8 OAM_V8_REF=$COMMIT build-v8.sh x86_64-pc-windows-msvc` | not measured |
| aarch64-apple-darwin | arm64 build Mac, native, **full Xcode** | `OAM_V8_WORK=~/oam-v8 OAM_V8_REF=$COMMIT build-v8.sh aarch64-apple-darwin` | **passed** with Xcode 27.2: rc 0, 24 min, 8 cpus, no extra env |
| x86_64-apple-darwin | the same arm64 Mac, **cross build** (arm64 toolchain, `--target x86_64-apple-darwin`, `GN_ARGS='target_cpu="x64"'`) | `OAM_V8_WORK=~/oam-v8 OAM_V8_REF=$COMMIT build-v8.sh x86_64-apple-darwin` | **passed** (cross build) on the arm64 Air: rc 0, 42 min; the objects are Mach-O x86_64; `src_binding.rs` identical to Deno's apart from the bindgen version comment. The Rosetta shape **failed** (below) |
| x86_64-unknown-linux-gnu | the linux leg's debian:12 container (Lima, Rosetta) | `OAM_V8_WORK=/work/oam-v8 OAM_V8_REF=$COMMIT OAM_V8_HOST_NOTE="debian:12 container, Lima vz, Rosetta" build-v8.sh x86_64-unknown-linux-gnu` | **passed**: rc 0, 73 min ninja, 4 cpus |

Every finished Phase 0 build's `src_binding.rs` (all four measured triples,
the mac x86_64 cross build included) is byte-identical to Deno's prebuilt
binding apart from the bindgen version comment (0.72.0 vs 0.72.1).

**Why mac x86_64 is a cross build, not Rosetta.** Building everything
x86_64 under Rosetta 2 (oam's own `build_mac_x64` shape: the x86_64 Rust
toolchain, x86_64 python/gn/ninja, the Mac x64 Chromium clang, arm64 Apple
tools through wrappers) died at ninja step 74/2377: Chromium's `ld64.lld`
could not parse the macOS 27.2 SDK's `libSystem.tbd` ("unknown architecture
arm64e.x1") while linking an x64 host build tool. The arm64 build links its
host tools with the same lld (68 links, no error), so build-v8.sh keeps the
host arm64 and moves only the target: the arm64 Rust toolchain plus
`rustup target add x86_64-apple-darwin`, `cargo build --target
x86_64-apple-darwin`, the Mac_arm64 clang and Rust toolchain packages, arm64
gn/ninja. v8's build.rs sets `target_cpu` only for arm targets, so
build-v8.sh passes `GN_ARGS='target_cpu="x64"'`, and records a build
problem if GN resolves any other `target_cpu`. Only the smoke binary runs
under Rosetta. (oam_engine's own snapshot-on-host rule does not apply here:
this builds only the V8 library and its binding.) The cross build is
proven: rc 0 in 42 min on the arm64 Air (GN `target_cpu="x64"`, `--target
x86_64-apple-darwin`), every object in the lib is Mach-O x86_64, and its
`src_binding.rs` matches Deno's apart from the bindgen version comment.

**Toolchain source.** Every toolchain download comes from the public
[YawLabs/oam-toolchain-blobs](https://github.com/YawLabs/oam-toolchain-blobs)
releases (override: `OAM_V8_TOOLCHAIN_BLOBS`):

| release | contents |
|---|---|
| `Linux_x64`, `Mac`, `Mac_arm64`, `Win` | Chromium clang and Rust toolchain packages, byte-identical to `chromium-browser-clang/<host>/` |
| `cipd` | gn and ninja CIPD packages, `<tool>-<cipd platform>-<sha256>.zip` (no gn windows-arm64 exists upstream; Windows arm64 uses gn windows-amd64) |
| `sysroots` | the Debian bullseye amd64 sysroot, named by its sha256 as in `chrome-linux-sysroot` |
| `manifest` | `SHA256SUMS` (`<sha256>  <release>/<asset>`) and `provenance.tsv` (each asset's upstream URL and the upstream-published hash it was checked against) |

build-v8.sh fetches `manifest/SHA256SUMS` afresh every run and accepts an
asset only when its hash equals BOTH the pin in the checkout (v8/DEPS for
clang and the Rust toolchain, `sysroots.json` for the sysroot,
`cipd-pins.tsv` for gn/ninja) and the manifest's line for that path; it
refuses the build when they disagree. The release layout is also the
`CDS_CLANG_BUCKET_OVERRIDE` layout (`<base>/<host>/clang-<ver>.tar.xz`), so
by hand `CDS_CLANG_BUCKET_OVERRIDE=https://github.com/YawLabs/oam-toolchain-blobs/releases/download`
works; build-v8.sh instead points the override at its verified local copy
(`$OAM_V8_WORK/dl/blobs`, same layout), because `update.py` checks no hash.
The sysroot goes through `install-sysroot.py --sysroots-json-path` with a
one-entry copy whose URL is that local copy (the script re-checks the
sha256). Nothing is fetched from Google storage or CIPD during a build-v8.sh
run.

The two Windows triples can share one `OAM_V8_WORK` (and so one checkout): the
target dirs, tools and dist dirs are per triple. The two mac triples likewise.
**Builds that share a work root run one after the other, never at the same
time**: they also share the checkout, the unpacked Chromium Rust toolchain
(every run deletes and re-unpacks it; both mac triples now use the
Mac_arm64 one), the isolated `CARGO_HOME` and, on Windows, the subst drive
(the run that mapped it removes it on exit, under any run still using it).
build-v8.sh enforces this: it takes `$OAM_V8_WORK/.build-v8.lock` (a
directory, created atomically with `mkdir`, holding the owner's pid, host,
triple and start time) and refuses to start while it exists. The lock is
removed when the run exits, including on Ctrl-C, TERM and HUP. A run killed
outright (SIGKILL, a power cut, the VM stopped) leaves it behind: that lock
is stale, and build-v8.sh never removes a lock it did not take. Its refusal
says whether the recorded pid is still running on this host; once no
build-v8.sh is using the root, delete the directory by hand and run again.
To build two triples at once, give each its own `OAM_V8_WORK` (and checkout)
and, on Windows, its own `OAM_V8_SUBST_DRIVE`.
Each build needs an empty `$OAM_V8_WORK/t/<triple>`.

What each host needs beyond the checkout:

* **Linux container:** python3 with the venv module (Debian:
  `python3-venv` if `python3 -m venv` fails). No LLVM package and no host
  glib headers. What Phase 0 needed, and build-v8.sh now sets itself:
  Chromium's amd64 sysroot (`install-sysroot.py --arch=amd64`, then
  `GN_ARGS=use_sysroot=true`: oam_v8's `.gn` has `use_sysroot=false` and
  build.rs installs a sysroot only for arm targets);
  `LIBCLANG_PATH=<src>/third_party/rust-toolchain/lib` (Chromium's Rust
  toolchain ships `libclang.so`; the clang package's `libclang` is python
  bindings only); `BINDGEN_EXTRA_CLANG_ARGS=-resource-dir=<clang>/lib/clang/<major>`
  (that libclang has no resource dir beside it). Phase 0 found the resource
  dir in `target/release/build/clang` and so needed a re-run; build-v8.sh
  unpacks `lib/clang/<major>/include` from the verified clang tarball before
  the build, so a cold run works.
* **Windows:** VS Build Tools with the VC tools for the target (arm64 needs
  both the ARM64 and the x86.x64 component: its GN host tools are x64), SDK
  10.0.26100. What Phase 0 needed, and build-v8.sh now does itself:
  `GN` = the windows-amd64 gn (CIPD has no windows-arm64 gn; it runs under
  emulation) and `NINJA` = the native windows-arm64 ninja; `vs2026_install`
  (or `vs2022_install`) naming the Build Tools found by vswhere under
  Program Files (x86), where `build/vs_toolchain.py` does not look; patch
  0001 (`build/vs_toolchain.py`: `dbghelp.dll` optional, since an SDK
  without "Debugging Tools for Windows" leaves `Debuggers/` empty); a subst
  drive (`OAM_V8_SUBST_DRIVE`, default `V`; ninja is not long-path aware and
  hit MAX_PATH at 268 characters); an LF checkout (Phase 0's checkout was
  CRLF from scoop git's `core.autocrlf=true` and still built, but it is a
  different source tree: clone with `core.autocrlf=false`, section 0). The
  arm64 triple's bindgen needs an arm64 libclang (`clang` on PATH, recorded
  with its scoop version; Chromium's Win Rust toolchain is x64 only). The
  x64 triple uses the Chromium toolchain's x64 `libclang.dll` (not yet
  measured).
* **Mac:** an arm64 Mac for both triples, run from a native (not Rosetta)
  shell. **Full Xcode**, selected with `xcode-select`: build-v8.sh refuses
  the Command Line Tools (Chromium's `sdk_info.py` / `find_sdk.py` need
  `xcodebuild`; Phase 0's CLT-only attempt needed a patch to get past gn,
  and with Xcode 27.2 installed the build needed nothing). For the x86_64
  triple, Rosetta 2 (only to run the smoke binary).

Copy each `$OAM_V8_WORK/dist/<triple>/` to `$DIST/<triple>/` on the release
box (the Mac and the Lima container already have scp/rsync paths through
`build-platforms-*.sh`; this step reuses them, it adds no new channel).

A build whose post-build checks failed still writes its dist dir, with
`build.problems` listing what failed, and exits 1. Its outputs are for
diagnosis only; the gate below refuses them.

## 2. Check the set before anything is uploaded

All five must describe the same source, be complete, have built from the
support files committed in that source, and agree with the bytes on disk.
This is the gate; nothing is tagged until it prints `ok`.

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
lines = []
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
    assert p['smoke']['result'] == 'ok', '%s: smoke %s' % (t, p['smoke']['result'])
    assert p['smoke']['v8_version'].endswith(emb), '%s: smoke %r does not end in %r' % (t, p['smoke']['v8_version'], emb)
    eff = p['gn']['effective']
    assert 'unknown' not in eff.values(), '%s: gn.effective %s' % (t, eff)
    # the mac x86_64 cross build gets target_cpu only from GN_ARGS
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
        lines.append('%s  %s' % (got, o['name']))
    lines.append('%s  %s' % (sha(os.path.join(d, 'provenance_release_%s.json' % t)), 'provenance_release_%s.json' % t))
for k, v in same.items():
    assert len(v) == 1, 'triples disagree on %s: %s' % (k, v)
open(os.path.join(dist, 'SHA256SUMS'), 'w', newline='\n').write('\n'.join(sorted(lines, key=lambda l: l[66:])) + '\n')
print('ok', same['commit'].pop())
PY
```

The printed commit must be `$COMMIT`.

## 3. Tag oam_v8 and publish the release

The tag goes first, on the commit the provenance names, and the release is
created with `--verify-tag` (same reason as the rusty_v8 mirror recipe in
oam's `.cargo/config.toml`: without an existing tag, `gh release create`
silently creates one on the default branch). Before the first tag, protect
`v*` tags in oam_v8's repository rules, so the commit a consumer compares the
provenance against cannot be moved later.

```bash
# in the oam_v8 checkout
git -C "$OAM_V8_CHECKOUT" cat-file -e "$COMMIT^{commit}"
git -C "$OAM_V8_CHECKOUT" tag -a "v$VER" "$COMMIT" -m "oam_v8 v$VER prebuilts"
GIT_SSH_COMMAND="ssh -i $DEPLOY_KEY -o IdentitiesOnly=yes -o BatchMode=yes" \
  git -C "$OAM_V8_CHECKOUT" push origin "refs/tags/v$VER"

# the repo is private for now; check that before publishing anything
gh repo view "$REPO" --json visibility --jq .visibility      # expect PRIVATE

# draft first: assets are uploaded and checked before the release is visible
gh release create "v$VER" --repo "$REPO" --verify-tag --draft \
  --title "v$VER prebuilts" \
  --notes "Static V8 + src_binding for $TRIPLES, built from $COMMIT. Per-triple provenance_release_<triple>.json describes each build; SHA256SUMS lists every asset."

gh release upload "v$VER" --repo "$REPO" \
  "$DIST"/*/rusty_v8_release_*.lib.gz \
  "$DIST"/*/librusty_v8_release_*.a.gz \
  "$DIST"/*/src_binding_release_*.rs \
  "$DIST"/*/provenance_release_*.json \
  "$DIST/SHA256SUMS"
```

Then the digest check and the publish, as ONE script, so a mismatch stops the
publish instead of scrolling past it:

```bash
bash -euo pipefail -s "$REPO" "$VER" "$DIST" <<'SH'
REPO="$1" VER="$2" DIST="$3"
# A draft is not reachable by tag (releases/tags/<tag> 404s for drafts).
assets="$(gh api "repos/$REPO/releases" --paginate \
  --jq ".[] | select(.tag_name == \"v$VER\") | .assets[] | \"\(.digest // \"null\")  \(.name)\"")"
[ -n "$assets" ] || { echo "no draft v$VER on $REPO" >&2; exit 1; }
if printf '%s\n' "$assets" | grep -q '^null '; then
  echo "GitHub reports no digest for:" >&2; printf '%s\n' "$assets" | grep '^null ' >&2; exit 1
fi
# SHA256SUMS lists every asset but itself; compare it separately.
listed="$(printf '%s\n' "$assets" | grep -v '  SHA256SUMS$' | sed 's/^sha256://' | sort -k2)"
diff <(printf '%s\n' "$listed") <(sort -k2 "$DIST/SHA256SUMS") \
  || { echo "MISMATCH: GitHub's digests differ from SHA256SUMS (above)" >&2; exit 1; }
sums_gh="$(printf '%s\n' "$assets" | sed -n 's/^sha256:\([0-9a-f]*\)  SHA256SUMS$/\1/p')"
sums_local="$(sha256sum "$DIST/SHA256SUMS" | cut -d' ' -f1)"
[ "$sums_gh" = "$sums_local" ] || { echo "MISMATCH: SHA256SUMS on GitHub $sums_gh, local $sums_local" >&2; exit 1; }
echo "digests match"
gh release edit "v$VER" --repo "$REPO" --draft=false
SH
```

After publishing: a `v<VER>` release is immutable by convention. Assets are
never replaced in place (oam pins their hashes; a replaced asset is exactly
the swap `v8_seed_verified` exists to refuse). If the repo's settings offer
GitHub's immutable-releases option, turn it on. A rebuild that changes any
byte is a new version, which is an open decision (below), because the version
is also the asset URL path that v8's build.rs derives.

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

1. **aarch64-unknown-linux-gnu.** No native Chromium clang exists for arm64
   Linux hosts. The options are a cargo cross build on the x64 linux leg
   (`--target aarch64-unknown-linux-gnu`, which is what upstream does; the V8
   lib has no snapshot-on-host constraint of its own, only oam_engine does),
   or dropping the triple from the pinned set and the WSL conformance step's
   prebuilt use.
2. **Republishing a version.** The asset path is `v{CARGO_PKG_VERSION}`, so a
   rebuild with different bytes (new patch, new toolchain) cannot reuse
   `v150.0.0` without breaking every pinned manifest. The candidates are
   bumping oam_v8's crate version, or never republishing and carrying fixes
   to the next upstream version.
3. **Rust toolchain for the build.** build-v8.sh defaults to the checkout's
   `rust-toolchain.toml` (1.91.0, upstream's). oam gates on 1.100.0. Only
   bindgen and the build script are compiled by it, but cargo's build-dir
   layout differs between them (`gn_out` moved under `build/` in 1.100), which
   changes relative paths, and so possibly bytes (reproducibility.md).
4. **Going public.** It ends 4b's stopgap and the credential question in 4a
   option 2.
5. **Committing the support files into oam_v8.** build-v8.sh,
   `patches/` and `cipd-pins.tsv` belong in oam_v8's `oam/` directory, so
   that `source.commit` alone re-derives a build. The gate in section 2
   refuses a build that took any of them from outside the checkout.
6. **Submodule origins.** oam_v8's submodules now point at the public
   YawLabs mirrors (`YawLabs/v8`, `YawLabs/chromium_build`,
   `YawLabs/chromium-*`, `YawLabs/FP16`, ...), so build-v8.sh's default
   `OAM_V8_ORIGIN_ALLOW` is `https://github.com/YawLabs/` alone and any
   other `.gitmodules` URL is warned about and recorded as
   `origin_allowlisted: false`. Still open: whether that warning should be a
   refusal for a release build. (The local oam_v8 checkout this draft was
   checked against, `70a2070`, still had the googlesource and
   `Maratyszcza/FP16` URLs; the re-point is newer than it.)
