#!/bin/bash
# Fails if a pull request would publish something this project keeps private. Usage: check-privacy.sh BASE HEAD
# It looks at every commit, because anything in the history stays readable even if a later commit removes it.
# A pull request can change this script, so read any change to it with care.
set -euo pipefail
base=$1 head=$2 failed=0
fail() { echo "::error::$1"; failed=1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# Merges are compared with their first parent, so what is changed while merging is seen too.
git log -p --no-color --no-ext-diff --diff-merges=first-parent --format= "$base..$head" > "$work/patch"
git log --diff-merges=first-parent --diff-filter=d --name-only --format= "$base..$head" > "$work/names"
git log --format='%ae%n%ce' "$base..$head" > "$work/people"
git log --format='%B' "$base..$head" > "$work/messages"
awk '/^\+/ && !/^\+\+\+ /' "$work/patch" > "$work/added"
cat "$work/added" "$work/messages" "$work/names" > "$work/text"

ai='claude|anthropic|codex|openai|chatgpt|gemini|antigravity|copilot|cursor'
# Made-up addresses for samples and tests, and addresses that belong to services.
sample='@([a-z0-9-]+\.)*example\.(com|org|net)$|@([a-z0-9-]+\.)+(example|test|invalid)$|@users\.noreply\.github\.com$|^noreply@github\.com$'

if grep -qE '^private/|^Config/Local\.xcconfig$|\.(p8|p12|mobileprovision|pem)$' "$work/names"; then
  fail "A private or signing file is in one of the commits."
fi
# The text found isn't printed, because this log can be read by others.
if grep -qE '[0-9]{8,}-[a-z0-9]{20,}\.apps\.googleusercontent\.com|com\.googleusercontent\.apps\.[0-9]{8,}-' "$work/text"; then
  fail "A Google client ID was added. It belongs in Config/Local.xcconfig."
fi
if grep -qE '/Users/[A-Za-z]' "$work/text"; then fail "A path from someone's own computer was added."; fi
if grep -qiE "^co-authored-by:.*($ai)|generated (with|by) .*($ai)" "$work/messages"; then
  fail "A commit credits an AI as its author. Say which tools were used in the pull request instead."
fi
if grep -vE '@users\.noreply\.github\.com$|^noreply@github\.com$' "$work/people" | grep -q .; then
  fail "A commit uses a personal email address. Use your GitHub noreply address."
fi
if { grep -oiE '[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}' "$work/text" || [ $? = 1 ]; } | tr '[:upper:]' '[:lower:]' | grep -vE "$sample" | grep -q .; then
  fail "An email address was added. Use one ending in example.com for samples."
fi
mkdir "$work/tree" && git archive "$head" | tar x -C "$work/tree"
if find "$work/tree" \( -name '*.plist' -o -name project.yml \) -exec perl -0ne 'exit 0 if /NSAllowsArbitraryLoads\w*(<\/key>\s*<true|["\x27]?\s*:\s*(true|yes))/i; exit 1' {} \; -print | grep -q .; then
  fail "Unencrypted connections were allowed."
fi

[ "$failed" = 0 ] && echo "Nothing private found."
exit "$failed"
