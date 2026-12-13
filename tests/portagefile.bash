#!/usr/bin/env bash
# Tests for the Gentoo Portagefile plumbing: merging an extension's Portagefile
# and `exclude` (build-package-file in 90-extension.bash) and generating
# package.accept_keywords (portage-keywords-file in 10-packages.bash).
# Run: bash tests/portagefile.bash
# shellcheck disable=SC2034  # globals the sourced modules read
set -u
cd "$(dirname "$0")/.." || exit 1
category() { :; }
# shellcheck source=/dev/null
source bin/bootstrap.d/10-packages.bash
# shellcheck source=/dev/null
source bin/bootstrap.d/90-extension.bash

fails=0
check() {
  if [[ "$2" == "$3" ]]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n  want %s\n  got  %s\n' "$1" "$(printf '%q' "$2")" "$(printf '%q' "$3")"
    fails=$((fails + 1))
  fi
}

tmp=$(mktemp -d)
cat > "$tmp/Portagefile" << 'PF'
# comment
repo guru
keywords */*::guru ~amd64
app-shells/fish
app-shells/zoxide ~amd64  # trailing comment
gui-wm/niri
PF
mkdir -p "$tmp/ext"
printf 'repo steam-overlay\nwww-client/zen-bin ~amd64\n' > "$tmp/ext/Portagefile"
# Excludes by bare name and by category/name; neither may touch repo/keywords.
printf 'fish\ngui-wm/niri\nguru\n' > "$tmp/ext/exclude"
EXTENSION_DIRS=("$tmp/ext")

merged=$(build-package-file "$tmp/Portagefile" Portagefile)
got=$(grep -vE '^[[:space:]]*(#|$)' "$merged")
want=$(printf '%s\n' 'repo guru' 'keywords */*::guru ~amd64' \
  'app-shells/zoxide ~amd64  # trailing comment' 'repo steam-overlay' 'www-client/zen-bin ~amd64')
check "merge drops excluded atoms, keeps repo/keywords, appends extension" "$want" "$got"

got=$(portage-keywords-file "$merged")
want=$(printf '%s\n' '*/*::guru ~amd64' 'app-shells/zoxide ~amd64' 'www-client/zen-bin ~amd64')
check "keywords come from atom tokens and keywords lines only" "$want" "$got"

got=$(sed -nE 's/^repo[[:space:]]+([^[:space:]]+).*/\1/p' "$merged" | paste -sd ' ' -)
check "repo lines from Juliet and the extension" "guru steam-overlay" "$got"

rm -rf "$tmp" "$merged"
(( fails == 0 )) && echo "all passed"
exit $(( fails > 0 ))
