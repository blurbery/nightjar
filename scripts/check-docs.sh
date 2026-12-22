#!/bin/bash
# Fails if the app changes but its documentation doesn't. Usage: check-docs.sh BASE HEAD, with the pull request's
# description in PR_BODY. A line starting "Docs not needed:" and a reason is accepted instead.
set -euo pipefail
files=$(git diff --name-only "$1...$2")
failed=0

if grep -qE '^(OpalMail/|project\.yml$)' <<< "$files" && ! grep -qE '^(docs/|README\.md$)' <<< "$files"; then
  if ! grep -qiE '^docs not needed: *[^ ].{9,}' <<< "${PR_BODY:-}"; then
    echo "::error::The app changed but docs/ didn't. Update it, or add a line to the description: 'Docs not needed: <reason>'."
    failed=1
  fi
fi

while IFS= read -r file; do
  while IFS= read -r link; do
    [ -e "$(dirname "$file")/$link" ] || { echo "::error file=$file::This link goes nowhere: $link"; failed=1; }
  done < <(grep -oE '\]\([^)#]+' "$file" | cut -c3- | grep -vE '^[a-z]+:' || true)
done < <(git ls-files '*.md')

[ "$failed" = 0 ] && echo "Docs are up to date."
exit "$failed"
