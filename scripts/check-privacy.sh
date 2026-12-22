#!/bin/bash
# Fails if a pull request would publish something this project keeps private. Usage: check-privacy.sh BASE HEAD
set -euo pipefail
base=$1 head=$2 failed=0
fail() { echo "::error::$1"; failed=1; }

files=$(git ls-tree -r --name-only "$head")
added=$(git log -p --no-color --format= "$base..$head" | grep '^+' | grep -v '^+++' || true)
messages=$(git log --format='%an <%ae>%n%cn <%ce>%n%B' "$base..$head")

if grep -qE '^private/|^Config/Local\.xcconfig$|\.(p8|p12|mobileprovision|pem)$' <<< "$files"; then
  fail "A private or signing file is in the repository."
fi
# The line itself isn't printed, because this log can be read by others.
if grep -qE '[0-9]{8,}-[a-z0-9]{20,}\.apps\.googleusercontent\.com|com\.googleusercontent\.apps\.[0-9]{8,}-' <<< "$added"; then
  fail "A Google client ID was added. It belongs in Config/Local.xcconfig."
fi
if grep -qE '/Users/[A-Za-z]' <<< "$added"; then fail "A path from someone's own computer was added."; fi
if grep -qiE '^(co-authored-by:.*(claude|anthropic|codex|openai|gemini|copilot)|.*generated with .*claude)' <<< "$messages"; then
  fail "A commit credits an AI as its author. Say which tools were used in the pull request instead."
fi
if grep -qE '<[^>]+@[^>]+>' <<< "$(grep -E '^[^<]+ <[^>]+@[^>]+>$' <<< "$messages" | grep -vE '@users\.noreply\.github\.com>$|<noreply@github\.com>$' || true)"; then
  fail "A commit uses a personal email address. Use your GitHub noreply address."
fi
if git grep -q 'NSAllowsArbitraryLoads' "$head" -- '*.plist' '*.yml' ':!.github'; then fail "Unencrypted connections were allowed."; fi

[ "$failed" = 0 ] && echo "Nothing private found."
exit "$failed"
