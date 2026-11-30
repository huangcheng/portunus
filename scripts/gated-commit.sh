#!/usr/bin/env bash
# Gated commit: every commit runs `ocr review --audience agent`, and the commit is
# REFUSED unless the findings are read and resolved. "ocr review && git commit" chains
# commit on the command's exit code, not on the findings — the mistake this prevents.
#
#   scripts/gated-commit.sh -m "subject" [-m "body ..."]        # zero findings required
#   scripts/gated-commit.sh -m "subject" --allow "why finding N is a false positive"
#   scripts/gated-commit.sh -m "docs: ..." --allow "unsupported_ext: design docs"
#     (markdown-only staged set; ocr cannot review .md — reason must start with unsupported_ext)
#   scripts/gated-commit.sh -m "test: ..." --allow "tests_only: why these tests changed"
#     (test-only staged set; ocr does not select tests/ — reason must start with tests_only)
#
# --allow for findings binds to a review you have already read: a refused review is
# cached per (HEAD, staged tree), and --allow reuses that exact review instead of
# re-running ocr (whose findings differ run to run). No cached review → review and
# refuse, so new findings are always shown before anything can accept them.
# Skip-class reasons (unsupported_ext / tests_only) never reuse a cached review.
#
# Only -m/--allow are accepted here; staging flags (-a), --amend and friends are
# rejected on purpose: the gate must review exactly what is in the index.
set -euo pipefail
TOPLEVEL="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo "gated-commit: not inside a git repository" >&2; exit 2; }
cd "$TOPLEVEL"

ARGS=() ; ALLOW="" ; ALLOW_SET="" ; OCR_SKIP="" ; SKIP_KIND="" ; NON_SKIPPABLE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -m)
      [[ $# -ge 2 ]] || { echo "gated-commit: -m requires a value" >&2; exit 2; }
      ARGS+=("-m" "$2"); shift 2 ;;
    --allow)
      [[ $# -ge 2 ]] || { echo "gated-commit: --allow requires a value" >&2; exit 2; }
      [[ -z "${ALLOW_SET:-}" ]] || { echo "gated-commit: --allow given twice" >&2; exit 2; }
      [[ -n "$2" ]] || { echo "gated-commit: --allow requires a non-empty reason" >&2; exit 2; }
      ALLOW="$2"; ALLOW_SET=1; shift 2 ;;
    --)
      echo "gated-commit: rejecting '--' (only -m/--allow are accepted)" >&2; exit 2 ;;
    *)
      echo "gated-commit: rejecting option '$1' (stage with git add first; only -m/--allow are accepted)" >&2
      exit 2 ;;
  esac
done
[[ ${#ARGS[@]} -gt 0 ]] || { echo "usage: gated-commit.sh -m <subject> [-m <body>] [--allow <reason>]" >&2; exit 2; }
if git diff --cached --quiet; then
  echo "gated-commit: nothing staged" >&2; exit 2
fi

# Install the cleanup trap before any temp file exists, then freeze the index: the
# review must cover exactly what gets committed, with no window for a concurrent
# `git add` to slip unreviewed content into the commit.
OUT="$(mktemp "${TMPDIR:-/tmp}/ocr-gate.XXXXXX")"
IDX="$(mktemp "${TMPDIR:-/tmp}/ocr-gate-index.XXXXXX")"
trap 'rm -f "$OUT" "$IDX"' EXIT

IDX_ERR="$(mktemp "${TMPDIR:-/tmp}/ocr-gate-idxerr.XXXXXX")"
cp "$(git rev-parse --git-dir)/index" "$IDX"
export GIT_INDEX_FILE="$IDX"
if ! TREE_BEFORE="$(git write-tree 2>"$IDX_ERR")"; then
  echo "gated-commit: cannot read a committable index (unmerged entries? split index?)" >&2
  sed 's/^/  /' "$IDX_ERR" >&2 || true
  rm -f "$IDX_ERR"; exit 2
fi
rm -f "$IDX_ERR"
# ocr reads the working tree, not the frozen index: refuse when they diverge, or the
# review would cover content the commit does not contain (or miss content it does).
if ! git diff --quiet; then
  echo "gated-commit: REFUSING — the working tree has unstaged edits; ocr would review" >&2
  echo "content the commit does not contain. Stage or stash them first (git add / git stash)." >&2
  exit 1
fi
# ocr reviews the diff against HEAD, so a review is only reusable for the same
# base and the same staged tree.
CACHE_DIR="$(git rev-parse --git-dir)/ocr-gate"
BASE="$(git rev-parse -q --verify HEAD || echo no-head)"
CACHE="$CACHE_DIR/$BASE-$TREE_BEFORE.out"
find "$CACHE_DIR" -name '*.out' -mtime +7 -delete 2>/dev/null || true
SKIP_CLASSES='unsupported_ext|tests_only'
SKIP_CLASS_RE="^[[:space:]]*(${SKIP_CLASSES})([:[:space:]]|$)"
FROM_CACHE=0
# Skip-class reasons never replay a findings review: they must pass skip_allowed.
if [[ -n "${ALLOW_SET:-}" && -s "$CACHE" ]] && ! grep -qiE "$SKIP_CLASS_RE" <<<"$ALLOW"; then
  echo "== reusing the refused review of this exact staged tree ($TREE_BEFORE) =="
  cp "$CACHE" "$OUT"
  FROM_CACHE=1
elif ! ocr review --audience agent >"$OUT" 2>&1; then
  echo "gated-commit: ocr review itself failed — not committing. Output tail:" >&2
  tail -20 "$OUT" >&2
  exit 1
fi
# A *partial* review (files it could not read) is not a clean review: ocr exits 0 and
# reports 0 findings while having skipped content. Refuse on its error markers unless
# --allow explicitly records that the ocr malfunction itself is accepted (AGENTS.md:
# say so, never silently skip) — the marker lines are echoed into the commit body path.
OCR_ERRS="$(grep -E '^\[ocr\][[:space:]]+✘|^\[ocr\].*failed:' "$OUT" || true)"

# ocr declines whole classes of files (Markdown: unsupported_ext; tests/: not selected).
# A skip is accepted only when --allow names that class AND every text-changed path is
# in it — never a mixed set. Sets SKIP_KIND on success; --no-renames so a rename cannot
# hide a source file.
skip_allowed() {
  local raw text_paths others="" kind
  [[ -n "${ALLOW_SET:-}" ]] || return 1
  raw="$(git -c core.quotePath=false diff --cached --numstat --no-renames)" || {
    echo "gated-commit: REFUSING — cannot classify the staged diff (incomplete review)." >&2
    exit 1
  }
  text_paths="$(printf '%s\n' "$raw" \
    | awk -F'\t' 'NF >= 3 && $1 != "-" && $2 != "-" && ($1 + 0 > 0 || $2 + 0 > 0) { print $3 }')"
  [[ -n "$text_paths" ]] || return 1
  kind="$(tr '[:upper:]' '[:lower:]' <<<"$ALLOW" | sed -nE "s/${SKIP_CLASS_RE}.*/\\1/p" | head -1)"
  if [[ "$kind" == "unsupported_ext" ]]; then
    others="$(grep -viE '\.(md|markdown)$' <<<"$text_paths" || true)"
    [[ -z "$others" ]] && { SKIP_KIND="unsupported_ext"; return 0; }
  elif [[ "$kind" == "tests_only" ]]; then
    others="$(grep -vE '(^|/)(tests?|spec|__tests__)/|(^|/)(test_[^/]*|[^/]*_test|conftest)\.py$|_test\.go$|\.(test|spec)\.[cm]?[jt]sx?$|_spec\.rb$' <<<"$text_paths" || true)"
    [[ -z "$others" ]] && { SKIP_KIND="tests_only"; return 0; }
  fi
  NON_SKIPPABLE="${others:-$text_paths}"
  return 1
}
if [[ -n "$OCR_ERRS" ]]; then
  if [[ -z "${ALLOW_SET:-}" ]] || ! grep -qi "ocr internal error" <<<"$ALLOW"; then
    echo "gated-commit: REFUSING — ocr review reported internal errors (incomplete review):" >&2
    printf "%s\n" "$OCR_ERRS" >&2
    echo 'To record an accepted ocr malfunction (AGENTS.md: say so, never silently skip):' >&2
    echo '  --allow "ocr internal error: <the lines above>"' >&2
    exit 1
  fi
  echo "== ocr internal errors accepted (recorded below) =="
  printf "%s\n" "$OCR_ERRS"
fi

# ocr may print intermediate "Review (partially) complete" lines; the FINAL summary is last.
COUNT="$(sed -nE 's/.*Review complete: ([0-9]+) finding\(s\).*/\1/p' "$OUT" | tail -1 || true)"
if [[ -z "$COUNT" ]] && grep -q "Review skipped: no items were selected" "$OUT"; then
  # Legitimate skip (asset/binary-only diffs): no summary line exists. Trust it only
  # after independently proving the staged set is binary-only; a text diff that ocr
  # merely declined to select must still refuse, never pass as COUNT=0.
  # "Nothing reviewable" means every entry is binary (-/-) or content-empty (0/0:
  # mode-only or empty-file adds — no hunks for ocr either way). The classifier's
  # own status is checked: an awk failure fails closed, never open. Limitation,
  # documented rather than byte-probed: git marks a pair binary if EITHER side is,
  # so a binary->text replacement can slip through this narrow path; ocr skipping
  # selection remains the backstop.
  NUMSTAT="$(git diff --cached --numstat -M)" || {
    echo "gated-commit: REFUSING — cannot inspect the staged diff (incomplete review)." >&2
    exit 1
  }
  if ! TEXT_CHANGED="$(printf '%s\n' "$NUMSTAT" | awk -F'\t' 'NF >= 2 && $1 != "-" && $2 != "-" && ($1 + 0 > 0 || $2 + 0 > 0) {c++} END {print c + 0}')"; then
    echo "gated-commit: REFUSING — cannot classify the staged diff (incomplete review)." >&2
    exit 1
  fi
  [[ "$TEXT_CHANGED" =~ ^[0-9]+$ ]] || {
    echo "gated-commit: REFUSING — classifier returned an unparsable count (incomplete review)." >&2
    exit 1
  }
  if [[ "$TEXT_CHANGED" -gt 0 ]]; then
    NON_SKIPPABLE=""
    if skip_allowed; then
      if [[ -n "$OCR_ERRS" ]]; then
        echo "gated-commit: REFUSING — ocr also reported internal errors; fix those before a $SKIP_KIND skip allow." >&2
        printf "%s\n" "$OCR_ERRS" >&2
        exit 1
      fi
      echo "gated-commit: accepting ocr skip via --allow ($SKIP_KIND)." >&2
      COUNT=0
      OCR_SKIP=1
    else
      echo "gated-commit: REFUSING — ocr skipped the review but the staged changes are not binary-only (incomplete review)." >&2
      if [[ -n "$NON_SKIPPABLE" ]]; then
        echo "gated-commit: paths outside the allowed skip class:" >&2
        printf '%s\n' "$NON_SKIPPABLE" | sed 's/^/  /' >&2
      else
        echo 'Markdown-only: --allow "unsupported_ext: <why>"; tests-only: --allow "tests_only: <why>"' >&2
      fi
      exit 1
    fi
  else
    COUNT=0
  fi
fi
if [[ -z "$COUNT" ]]; then
  echo "gated-commit: could not parse a finding count (output format changed?) — not committing." >&2
  tail -20 "$OUT" >&2
  exit 1
fi
# A review that selected nothing while files are staged reviewed nothing.
SELECTED="$(sed -nE 's/.*Review (partially )?complete: [0-9]+ finding\(s\) across ([0-9]+) selected item\(s\).*/\2/p' "$OUT" | tail -1 || true)"
STAGED="$(git diff --cached --name-only | wc -l | tr -d ' ')"
if [[ "$SELECTED" == "0" && "$STAGED" != "0" && -z "${OCR_SKIP:-}" ]]; then
  NON_SKIPPABLE=""
  if [[ -z "$OCR_ERRS" && "$COUNT" == "0" ]] && skip_allowed; then
    echo "gated-commit: accepting ocr skip via --allow ($SKIP_KIND)." >&2
    COUNT=0
    OCR_SKIP=1
  else
    echo "gated-commit: REFUSING — ocr selected 0 items but $STAGED file(s) are staged (incomplete review)." >&2
    if [[ -n "$OCR_ERRS" ]]; then
      echo "gated-commit: ocr also reported internal errors; fix those before a skip allow." >&2
      printf "%s\n" "$OCR_ERRS" >&2
    elif [[ -n "$NON_SKIPPABLE" ]]; then
      echo "gated-commit: paths outside the allowed skip class:" >&2
      printf '%s\n' "$NON_SKIPPABLE" | sed 's/^/  /' >&2
    else
      echo 'Markdown-only: --allow "unsupported_ext: <why>"; tests-only: --allow "tests_only: <why>"' >&2
    fi
    exit 1
  fi
fi
echo "== ocr review: $COUNT finding(s) =="
# Print the report verbatim: filtered headers hide the detail lines the reader needs.
cat "$OUT"

# The live index must still equal the reviewed tree (the frozen copy cannot change,
# so compare against the real one), then commit normally so hooks and the real index
# behave exactly as in a plain `git commit`.
LIVE_TREE="$(GIT_INDEX_FILE="$(git rev-parse --git-dir)/index" git write-tree)"
if [[ "$LIVE_TREE" != "$TREE_BEFORE" ]]; then
  echo "gated-commit: REFUSING — the index changed during the review. Re-run." >&2
  exit 1
fi
unset GIT_INDEX_FILE

if [[ "$COUNT" != "0" ]]; then
  if [[ -z "$ALLOW" || "$FROM_CACHE" -ne 1 ]]; then
    { mkdir -p "$CACHE_DIR" && cp "$OUT" "$CACHE.tmp.$$" && mv -f "$CACHE.tmp.$$" "$CACHE"; } \
      2>/dev/null || {
      rm -f "$CACHE.tmp.$$"
      echo "gated-commit: REFUSING — $COUNT finding(s), and this review cannot be cached under" >&2
      echo "$CACHE_DIR, so --allow could never reuse it. Fix .git permissions/space, then re-run." >&2
      exit 1
    }
    echo
    echo "gated-commit: REFUSING — $COUNT unresolved finding(s)." >&2
    if [[ -n "$ALLOW" ]]; then
      echo "These findings come from a fresh review, so --allow was not applied to them." >&2
    fi
    echo "Resolve them, or re-run with --allow \"<judgment per finding>\": it will reuse exactly" >&2
    echo "this review (cached for staged tree $TREE_BEFORE) instead of running a new one." >&2
    exit 1
  fi
  echo
  echo "Committing with recorded override: $ALLOW"
  ACCEPTED="$(sed -nE 's/^─── (.*) ───$/  \1/p' "$OUT")"
  ACCEPTED_N="$(grep -c '[^[:space:]]' <<<"$ACCEPTED" || true)"
  if [[ "$ACCEPTED_N" -ne "$COUNT" ]]; then
    rm -f "$CACHE"
    echo "gated-commit: REFUSING — parsed $ACCEPTED_N finding location(s) but the review" >&2
    echo "reported $COUNT finding(s) (ocr output format changed?)." >&2
    exit 1
  fi
  DETAIL="Accepted findings (review of tree $TREE_BEFORE):
$ACCEPTED"
  if [[ -n "$OCR_ERRS" ]]; then
    DETAIL="$DETAIL

ocr internal error lines (accepted):
$OCR_ERRS"
  fi
  # The ocr-gate line goes last so git still parses it as a trailer.
  git commit "${ARGS[@]}" -m "$DETAIL" -m "ocr-gate: $COUNT finding(s) accepted — $ALLOW"
  rm -f "$CACHE"
else
  if [[ -n "${OCR_SKIP:-}" ]]; then
    git commit "${ARGS[@]}" \
      -m "ocr-gate: review skipped ($SKIP_KIND), accepted — $ALLOW"
  elif [[ -n "$OCR_ERRS" ]]; then
    git commit "${ARGS[@]}" \
      -m "ocr internal error lines (accepted):
$OCR_ERRS" \
      -m "ocr-gate: accepted ocr malfunction ($COUNT findings) — $ALLOW"
  else
    git commit "${ARGS[@]}"
  fi
fi
