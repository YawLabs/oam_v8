#!/usr/bin/env bash
# =============================================================================
# publish-release.sh -- assemble SHA256SUMS from the per-triple build outputs
# and publish them as a GitHub release of oam_v8, the way v150.89.0 shipped:
#
#   1. check every triple's dist dir: the .gz, the binding and the
#      SHA256SUMS.<triple> fragment exist, the fragment's lines hash right
#      (the .gz decompresses to the lib line's hash)
#   2. SHA256SUMS = per triple, in C-locale triple order, its fragment's
#      three lines (.gz, decompressed lib, binding) and then, when the dist
#      dir has one, the provenance_release_<triple>.json line. This script
#      is the ONLY writer of SHA256SUMS (docs/release-v8.md's gate checks
#      but writes nothing); v150.89.0 had no provenance files, so its
#      SHA256SUMS is the bare concatenation
#   3. the tag must already exist on the remote (gh release create
#      --verify-tag; without it gh silently creates one on the default branch)
#   4. create a DRAFT release, upload each triple's assets, then SHA256SUMS
#   5. read every asset's GitHub sha256 digest back and compare it with the
#      local bytes; SHA256SUMS' own digest separately
#   6. only then publish (draft=false). A mismatch stops before step 6.
#
#   scripts/publish-release.sh [--dry-run | --verify-only] <tag> <dist dir> [triple...]
#
#   <dist dir>    holds one directory per triple: build-v8.sh's
#                 $OAM_V8_WORK/dist/<triple>/ copied together
#   triple...     default: every subdirectory of <dist dir>
#   --dry-run     steps 1-2 only; prints SHA256SUMS and the upload list, no gh
#   --verify-only steps 1-2 and 5 against the EXISTING release (read only):
#                 checks a published release against the local outputs
#
# Needs bash 3.2+ (macOS /bin/bash is fine), gzip, sha256sum or shasum, and
# gh (authenticated) for everything but --dry-run.
#
# Env: OAM_V8_REPO (default YawLabs/oam_v8), OAM_V8_NOTES (release notes
# file; default a one-line note naming the tag's commit).
#
# Uploaded per triple: [lib]rusty_v8_release_<triple>.(lib|a).gz,
# src_binding_release_<triple>.rs, and provenance_release_<triple>.json or
# (v150.89.0's driver) build-info-<triple>.txt when present. The
# decompressed lib is listed in SHA256SUMS but not uploaded.
# =============================================================================
set -euo pipefail

PROG=publish-release
die()  { echo "$PROG: FAIL: $*" >&2; exit 1; }
note() { printf '   %s\n' "$*"; }

MODE=publish
case "${1:-}" in
  --dry-run)     MODE=dry; shift ;;
  --verify-only) MODE=verify; shift ;;
esac
[ "$#" -ge 2 ] || die "usage: publish-release.sh [--dry-run | --verify-only] <tag> <dist dir> [triple...]"
TAG="$1"; DIST="$2"; shift 2
REPO="${OAM_V8_REPO:-YawLabs/oam_v8}"
[ -d "$DIST" ] || die "$DIST is not a directory"
DIST="$(cd "$DIST" && pwd)"

sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{ print $1 }'; }
sha_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | awk '{ print $1 }'; }

if [ "$#" -gt 0 ]; then
  TRIPLES=("$@")
else
  TRIPLES=()
  while IFS= read -r t; do TRIPLES+=("$t"); done < <(cd "$DIST" && find . -mindepth 1 -maxdepth 1 -type d ! -name '.*' | sed 's|^\./||' | LC_ALL=C sort)
fi
[ "${#TRIPLES[@]}" -gt 0 ] || die "no triple directories in $DIST"
# C-locale order, as v150.89.0's SHA256SUMS lists them. (A read loop, not
# mapfile: this runs under bash 3.2 too, macOS /bin/bash.)
sorted=()
while IFS= read -r t; do sorted+=("$t"); done < <(printf '%s\n' "${TRIPLES[@]}" | LC_ALL=C sort -u)
TRIPLES=("${sorted[@]}")

# --- 1. per-triple checks -----------------------------------------------------
echo "== $PROG: checking ${#TRIPLES[@]} triple(s) in $DIST"
UPLOADS=()
SUMS_TMP="$(mktemp)"
trap 'rm -f "$SUMS_TMP"' EXIT
for t in "${TRIPLES[@]}"; do
  d="$DIST/$t"
  [ -d "$d" ] || die "no $d"
  case "$t" in *windows*) lib="rusty_v8_release_$t.lib" ;; *) lib="librusty_v8_release_$t.a" ;; esac
  gz="$lib.gz"; bind="src_binding_release_$t.rs"; frag="$d/SHA256SUMS.$t"
  for f in "$gz" "$bind"; do [ -f "$d/$f" ] || die "$t: no $f in $d"; done
  [ -f "$frag" ] || die "$t: no SHA256SUMS.$t in $d (build-v8.sh writes it)"
  # The fragment lists exactly the .gz, the lib and the binding.
  want_names="$(printf '%s\n' "$gz" "$lib" "$bind" | LC_ALL=C sort)"
  have_names="$(awk '{ print $2 }' "$frag" | LC_ALL=C sort)"
  [ "$want_names" = "$have_names" ] || die "$t: SHA256SUMS.$t lists [$(tr '\n' ' ' <<< "$have_names")], want [$(tr '\n' ' ' <<< "$want_names")]"
  gz_want="$(awk -v n="$gz" '$2 == n { print $1 }' "$frag")"
  lib_want="$(awk -v n="$lib" '$2 == n { print $1 }' "$frag")"
  bind_want="$(awk -v n="$bind" '$2 == n { print $1 }' "$frag")"
  [ "$(sha "$d/$gz")" = "$gz_want" ] || die "$t: $gz does not hash to its SHA256SUMS line"
  [ "$(sha "$d/$bind")" = "$bind_want" ] || die "$t: $bind does not hash to its SHA256SUMS line"
  [ "$(gzip -dc "$d/$gz" | sha_stdin)" = "$lib_want" ] || die "$t: $gz does not decompress to the lib line's hash"
  cat "$frag" >> "$SUMS_TMP"
  prov="provenance_release_$t.json"
  [ ! -f "$d/$prov" ] || printf '%s  %s\n' "$(sha "$d/$prov")" "$prov" >> "$SUMS_TMP"
  UPLOADS+=("$d/$gz" "$d/$bind")
  for extra in "provenance_release_$t.json" "build-info-$t.txt"; do
    [ ! -f "$d/$extra" ] || UPLOADS+=("$d/$extra")
  done
  note "$t: ok ($gz, $bind)"
done

# --- 2. SHA256SUMS -----------------------------------------------------------
SUMS="$DIST/SHA256SUMS"
if [ -f "$SUMS" ] && ! cmp -s "$SUMS" "$SUMS_TMP"; then
  die "$SUMS exists and differs from the one assembled from the fragments (+ provenance lines); only this script writes SHA256SUMS -- remove it if the dist dirs are the truth"
fi
cp "$SUMS_TMP" "$SUMS"
SUMS_SHA="$(sha "$SUMS")"
note "SHA256SUMS: $(wc -l < "$SUMS" | tr -d ' ') lines, sha256 $SUMS_SHA"

if [ "$MODE" = dry ]; then
  echo "== $PROG: dry run -- would upload to $REPO $TAG:"
  for f in "${UPLOADS[@]}" "$SUMS"; do note "${f#"$DIST"/}"; done
  exit 0
fi

command -v gh >/dev/null 2>&1 || die "gh is not on PATH"

# verify_digests: every asset of the release named $TAG (draft or not) has a
# GitHub sha256 digest equal to the local file's, and nothing unexpected is
# there. Drafts are not reachable by tag, so list all releases.
verify_digests() {
  local assets name dig f want count=0
  assets="$(gh api "repos/$REPO/releases" --paginate \
    --jq ".[] | select(.tag_name == \"$TAG\") | .assets[] | \"\(.digest // \"null\")\t\(.name)\"")"
  [ -n "$assets" ] || die "release $TAG on $REPO has no assets (or does not exist)"
  while IFS="$(printf '\t')" read -r dig name; do
    [ "$dig" != null ] || die "GitHub reports no digest for $name"
    f=""
    for u in "${UPLOADS[@]}" "$SUMS"; do [ "$(basename "$u")" != "$name" ] || f="$u"; done
    [ -n "$f" ] || die "$TAG has an asset this dist dir does not: $name"
    want="sha256:$(sha "$f")"
    [ "$dig" = "$want" ] || die "MISMATCH: $name: GitHub $dig, local $want"
    count=$((count + 1))
  done <<< "$assets"
  [ "$count" -eq $(( ${#UPLOADS[@]} + 1 )) ] || die "$TAG has $count assets; this dist dir has $(( ${#UPLOADS[@]} + 1 )) to upload"
  note "all $count GitHub digests equal the local bytes (SHA256SUMS $SUMS_SHA)"
}

if [ "$MODE" = verify ]; then
  echo "== $PROG: verifying $REPO $TAG against $DIST (read only)"
  verify_digests
  exit 0
fi

# --- 3. the tag --------------------------------------------------------------
echo "== $PROG: publishing $REPO $TAG"
gh api "repos/$REPO/git/ref/tags/$TAG" --jq .object.sha >/dev/null 2>&1 \
  || die "tag $TAG does not exist on $REPO: push it first (the release is created with --verify-tag)"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  die "a release $TAG already exists on $REPO; published assets are never replaced (oam pins their hashes)"
fi

# --- 4. draft + uploads ------------------------------------------------------
notes_args=()
if [ -n "${OAM_V8_NOTES:-}" ]; then
  [ -f "$OAM_V8_NOTES" ] || die "OAM_V8_NOTES=$OAM_V8_NOTES is not a file"
  notes_args=(--notes-file "$OAM_V8_NOTES")
else
  notes_args=(--notes "Prebuilt V8 (static lib + src_binding) for ${TRIPLES[*]}, built from source at $TAG. SHA256SUMS lists every asset and each decompressed library.")
fi
gh release create "$TAG" --repo "$REPO" --verify-tag --draft --title "$TAG" "${notes_args[@]}" >/dev/null
note "draft $TAG created"
for t in "${TRIPLES[@]}"; do
  files=()
  for u in "${UPLOADS[@]}"; do case "$u" in "$DIST/$t/"*) files+=("$u") ;; esac; done
  gh release upload "$TAG" --repo "$REPO" "${files[@]}"
  note "uploaded $t (${#files[@]} files)"
done
gh release upload "$TAG" --repo "$REPO" "$SUMS"
note "uploaded SHA256SUMS"

# --- 5. digests, 6. publish --------------------------------------------------
verify_digests
gh release edit "$TAG" --repo "$REPO" --draft=false >/dev/null
echo "== $PROG: published https://github.com/$REPO/releases/tag/$TAG"
