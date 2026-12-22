#!/bin/bash
# Fails if the app changes but its documentation doesn't. Usage: check-docs.sh BASE HEAD, with the pull request's
# description in PR_BODY. A line starting "Docs not needed:" and a reason is accepted instead.
# It also checks links written as [words](file#heading) between the project's own files.
set -euo pipefail
failed=0 app=0 docs=0
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

git diff --name-only -z "$1...$2" > "$work/changed"
while IFS= read -r -d '' file; do
  case "$file" in
    docs/*) docs=1 ;;
    OpalMail/*|Config/*|project.yml) app=1 ;;
  esac
done < "$work/changed"

if [ "$app" = 1 ] && [ "$docs" = 0 ] && ! grep -qiE '^docs not needed:.*[[:alnum:]]' <<< "${PR_BODY:-}"; then
  echo "::error::The app changed but docs/ didn't. Update it, or add a line to the description: 'Docs not needed: <reason>'."
  failed=1
fi

# A page's headings, written the way GitHub does in links.
headings() {
  sed -nE 's/^#{1,6} +(.*[^ ]) *$/\1/p' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^[:alnum:] _-]//g; s/ /-/g'
}

git ls-files -z '*.md' > "$work/pages"
while IFS= read -r -d '' file; do
  [ -r "$file" ] || { echo "::error file=$file::This page can't be read."; failed=1; continue; }
  sed -nE '/\]\(/p' "$file" > "$work/lines"
  { grep -oE '\]\([^) ]+' "$work/lines" || [ $? = 1 ]; } | cut -c3- > "$work/links"
  while IFS= read -r link; do
    [[ "$link" =~ ^[a-z]+: ]] && continue
    path=${link%%#*} heading=""
    [[ "$link" == *"#"* ]] && heading=${link#*#}
    target=$file
    [ -n "$path" ] && target=$(dirname "$file")/$path
    if [ ! -e "$target" ]; then
      echo "::error file=$file::This link goes nowhere: $link"; failed=1
    elif [ -n "$heading" ] && [[ "$target" == *.md ]]; then
      headings "$target" > "$work/headings"
      grep -qxF -- "$heading" "$work/headings" || { echo "::error file=$file::There is no such heading: $link"; failed=1; }
    fi
  done < "$work/links"
done < "$work/pages"

[ "$failed" = 0 ] && echo "Docs are up to date."
exit "$failed"
