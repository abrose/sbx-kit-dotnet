#!/usr/bin/env bash
# The kit in a real sandbox. Usage: tests/check.sh [main | boot]
#   main  check-dotnet: .NET SDK 10.0 and ICU from the release metadata
# The single-quoted check commands expand in the sandbox's shell, in the workspace, not here.
# shellcheck disable=SC2016
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-main}
template=check-dotnet:tpl
kit_args=()
extra_files=()
case $mode in
  main)
    name=check-dotnet
    env_file=$repo/tests/sbxenv.yaml
    ;;
  *)
    echo "usage: tests/check.sh [main | boot]" >&2
    exit 2
    ;;
esac
log=$(mktemp)
fails=0

remove_sandbox() {
  sbx env rm --force --no-input --name "$name" "$env_file" ${extra_files[@]+"${extra_files[@]}"} >/dev/null 2>&1 || true
}

cleanup() {
  remove_sandbox
  sbx env rm --force --no-input --name check-dotnet-bad "$env_file" >/dev/null 2>&1 || true
  sbx template rm --force "$template" >/dev/null 2>&1 || true
  rm -f "$log"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }

fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# check <what> <command>: the command runs in the sandbox, in the workspace
check() {
  local what=$1
  shift
  if sbx exec "$name" sh -c "$*" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# mac <what> <command...>: the command runs on the Mac
mac() {
  local what=$1
  shift
  if "$@" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

create() {
  if ! sbx env create --force --no-input --name "$name" ${kit_args[@]+"${kit_args[@]}"} "$env_file" \
    ${extra_files[@]+"${extra_files[@]}"} >>"$log" 2>&1; then
    tail -20 "$log"
    echo "FAIL create $name"
    exit 1
  fi
}

# main: the SDK 10.0, ICU, the checked sha512, no invariant mode
main_checks() {
  check "dotnet runs a 10.0 SDK" 'dotnet --version | grep -q "^10\.0\."'
  check "DOTNET_ROOT is /opt/dotnet" '[ "$DOTNET_ROOT" = /opt/dotnet ]'
  check "ICU is installed and logged" \
    'grep -q "installed icu libicu" /var/log/sbx-dotnet.log && [ -n "$(find /usr/lib -name "libicuuc.so.*" -print -quit)" ]'
  check "the log has a checked sha512" 'grep -q "sha512 ok 10\.0\." /var/log/sbx-dotnet.log'
  check "dotnet runs without the invariant mode" \
    '[ -z "${DOTNET_SYSTEM_GLOBALIZATION_INVARIANT:-}" ] && dotnet --info >/dev/null'
}

mac "the kit is valid" sbx kit validate "$repo"
create
"${mode}_checks"

if [ "$fails" -ne 0 ]; then
  mkdir -p "$repo/scratchpad"
  cp "$log" "$repo/scratchpad/check.log"
fi

remove_sandbox
mac "no sandbox check-dotnet is left" sh -c '! sbx ls 2>/dev/null | grep -qw check-dotnet'

[ "$fails" -eq 0 ]
