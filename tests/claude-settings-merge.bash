#!/usr/bin/env bash
# Tests for the three-way merge that writes ~/.claude/settings.json
# (claude-settings-three-way in bin/bootstrap.d/70-claude.bash).
# Run: bash tests/claude-settings-merge.bash
# shellcheck disable=SC2034,SC2088  # globals the sourced module reads; literal ~ test data
set -u
cd "$(dirname "$0")/.." || exit 1
category() { :; }
# shellcheck source=/dev/null
source bin/bootstrap.d/70-claude.bash

fails=0
# check <name> <base|-> <theirs> <mine|-> <expected>   ("-" = no such file)
check() {
  local name=$1 dir got want
  dir=$(mktemp -d)
  [[ $2 != - ]] && printf '%s' "$2" > "$dir/base"
  printf '%s' "$3" > "$dir/theirs"
  [[ $4 != - ]] && printf '%s' "$4" > "$dir/mine"
  got=$(claude-settings-three-way "$dir/base" "$dir/theirs" "$dir/mine" | jq -cS .)
  want=$(jq -cS . <<< "$5")
  if [[ "$got" == "$want" ]]; then
    printf 'ok   %s\n' "$name"
  else
    printf 'FAIL %s\n  want %s\n  got  %s\n' "$name" "$want" "$got"
    fails=$((fails + 1))
  fi
  rm -rf "$dir"
}

check "no current file: layers as they are" \
  - '{"a":1}' - '{"a":1}'
check "a value no layer sets is kept" \
  '{"a":1}' '{"a":1}' '{"a":1,"model":"fable","voice":{"enabled":true}}' \
  '{"a":1,"model":"fable","voice":{"enabled":true}}'
check "a value a layer sets wins over a hand edit" \
  '{"model":"opus"}' '{"model":"opus"}' '{"model":"fable"}' '{"model":"opus"}'
check "a new layer value is added" \
  '{"a":1}' '{"a":1,"b":2}' '{"a":1,"x":9}' '{"a":1,"b":2,"x":9}'
check "a value a layer drops is removed" \
  '{"p":{"x":true,"y":true}}' '{"p":{"x":true}}' '{"p":{"x":true,"y":true,"mine":true}}' \
  '{"p":{"x":true,"mine":true}}'
check "a dropped value that was hand-changed since is kept" \
  '{"a":1}' '{}' '{"a":2}' '{"a":2}'
check "a dropped object goes when nothing of the user's is in it" \
  '{"p":{"x":true},"k":1}' '{"k":1}' '{"p":{"x":true},"k":1}' '{"k":1}'
check "arrays: user items kept, layer items added, dropped ones removed" \
  '{"l":["a","b"]}' '{"l":["a","c"]}' '{"l":["a","b","mine"]}' '{"l":["a","mine","c"]}'
check "arrays of objects compare whole items" \
  '{"h":[{"c":"old"}]}' '{"h":[{"c":"new"}]}' '{"h":[{"c":"old"},{"c":"rex"}]}' \
  '{"h":[{"c":"rex"},{"c":"new"}]}'
check "a plugin another tool installed stays enabled" \
  '{"enabledPlugins":{"a@m":true}}' '{"enabledPlugins":{"a@m":true}}' \
  '{"enabledPlugins":{"a@m":true,"dev@j2":true}}' '{"enabledPlugins":{"a@m":true,"dev@j2":true}}'
check "no record of the last write: nothing of the user's is removed" \
  - '{"a":1}' '{"a":0,"model":"fable"}' '{"a":1,"model":"fable"}'
check "a type change follows the layer" \
  '{"s":"x"}' '{"s":{"k":1}}' '{"s":"x"}' '{"s":{"k":1}}'

# claude-settings-layers: order, and outside files an extension names.
layers_home=$(mktemp -d)
(
  HOME=$layers_home
  JULIET_DIR=$HOME/juliet
  EXTENSION_DIRS=("$HOME/work" "$HOME/me")
  mkdir -p "$JULIET_DIR/etc/claude" "$HOME/work/claude" "$HOME/me/claude" "$HOME/team" "$HOME/.config/local/claude"
  touch "$JULIET_DIR/etc/claude/settings.json" "$HOME/work/claude/settings.json" "$HOME/me/claude/settings.json" \
    "$HOME/team/baseline.json" "$HOME/.config/local/claude/settings.json"
  printf '%s\n' '# the team baseline' '' '  ~/team/baseline.json  # trailing note' '~/team/not-there.json' \
    > "$HOME/work/claude/settings-sources"
  got=$(claude-settings-layers | sed "s|^$HOME/||" | tr '\n' ' ')
  want='team/baseline.json juliet/etc/claude/settings.json work/claude/settings.json me/claude/settings.json .config/local/claude/settings.json '
  [[ "$got" == "$want" ]] || { printf 'FAIL layers: outside baseline first, missing one skipped\n  want %s\n  got  %s\n' "$want" "$got"; exit 1; }
  printf 'ok   layers: outside baseline first, missing one skipped\n'
) || fails=$((fails + 1))
rm -rf "$layers_home"

exit $((fails > 0))
