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

# policy_check <host:port>: the policy log of this run allowed the host, and blocked nothing beyond the known
# harmless ones. The Claude kit's apt refresh is blocked in every sandbox (plain HTTP, and with sbx v0.55.0 its SRV
# lookup of the proxy); every other blocked host is a finding.
policy_check() {
  local policy blocked
  policy=$(sbx policy log "$name" --json --limit 0 2>>"$log" || true)
  if jq -e --arg since "$since" --arg host "$1" \
    '[.allowed[]? | select(.last_seen[0:19] >= $since) | .host] | index($host) != null' <<<"$policy" >/dev/null 2>&1; then
    pass "the policy log of this run allowed $1"
  else
    fail "the policy log of this run allowed $1"
  fi
  blocked=$(jq -r --arg since "$since" '[.blocked[]? | select(.last_seen[0:19] >= $since) | .host
    | select(. != "deb.debian.org:80" and . != "dhi.io:80" and . != "_http._tcp.gateway.docker.internal")] | unique
    | join(" ")' <<<"$policy" 2>>"$log" || true)
  if [ -z "$blocked" ]; then
    pass "the network policy blocks nothing the kit needs"
  else
    fail "the network policy blocks: $blocked"
  fi
}

# main: the SDKs 10.0 and 8.0.428, ICU, the checked sha512, no invariant mode, a test solution and a web app from nuget.org, a local and a global tool, the PATH line
main_checks() {
  check "dotnet runs a 10.0 SDK" 'dotnet --version | grep -q "^10\.0\."'
  check "DOTNET_ROOT is /opt/dotnet" '[ "$DOTNET_ROOT" = /opt/dotnet ]'
  check "ICU is installed and logged" \
    'grep -q "installed icu libicu" /var/log/sbx-dotnet.log && [ -n "$(find /usr/lib -name "libicuuc.so.*" -print -quit)" ]'
  check "the log has a checked sha512" 'grep -q "sha512 ok 10\.0\." /var/log/sbx-dotnet.log'
  check "dotnet runs without the invariant mode" \
    '[ -z "${DOTNET_SYSTEM_GLOBALIZATION_INVARIANT:-}" ] && dotnet --info >/dev/null'
  check "dotnet test passes (restore from nuget.org, de-DE through ICU)" 'dotnet test Probe.slnx'
  check "the web app answers on a port" \
    'dotnet build -o /tmp/web Probe.Web >/dev/null && (ASPNETCORE_URLS=http://127.0.0.1:18080 dotnet /tmp/web/Probe.Web.dll & p=$!;
     for i in $(seq 1 40); do curl -s --noproxy "*" http://127.0.0.1:18080/ | grep -q probe && kill $p && exit 0; sleep 0.5; done; kill $p; exit 1)'
  check "the telemetry opt-out and the revocation mode are set" \
    '[ "$DOTNET_CLI_TELEMETRY_OPTOUT" = 1 ] && [ "$NUGET_CERT_REVOCATION_MODE" = offline ]'
  check "exactly one 10.0 and one 8.0 SDK" \
    '[ "$(dotnet --list-sdks | grep -c "^10\.0\.")" -eq 1 ] && dotnet --list-sdks | grep -q "^8\.0\.428 "'
  check "the newest SDK is the default" 'cd / && dotnet --version | grep -q "^10\.0\."'
  check "global.json picks 8.0.428" 'cd legacy && [ "$(dotnet --version)" = 8.0.428 ]'
  check "the muxer is the 10.0 host" 'dotnet --info | grep -A1 "^Host:" | grep -q "Version: *10\.0\."'
  check "the muxer file is the 10.0 one" 'grep -q "muxer from sdk 10\.0\." /var/log/sbx-dotnet.log'
  check "the EOL channel is logged" 'grep -q "warning: 8.0 is eol" /var/log/sbx-dotnet.log'
  check "a local tool runs" 'dotnet tool restore && dotnet ef --version | grep -q "^10\.0\."'
  check "the PATH line is in zshenv once and in profile.d" \
    '[ "$(grep -c "sbx-kit-dotnet: managed" /etc/zsh/zshenv)" -eq 1 ] && grep -q "sbx-kit-dotnet: managed" /etc/profile.d/sbx-dotnet.sh'
  check "a global tool installs" 'dotnet tool update -g dotnet-ef --version "10.*"'
  # the exec PATH has no .dotnet/tools; the clean PATH keeps even a leaked entry out, so only zshenv can supply it
  check "a global tool runs from zsh (clean PATH, zshenv only)" \
    'env PATH=/usr/local/bin:/usr/bin:/bin zsh -c "cd / && dotnet ef --version"'
  check "a global tool runs from a bash login shell (profile.d)" 'bash -lc "cd / && dotnet ef --version"'
  # before the push, which must be blocked
  policy_check api.nuget.org:443
  check "a push to nuget.org fails at the proxy" \
    '[ "$(curl -s -o /dev/null -w "%{http_code}" -X PUT https://api.nuget.org/v3/index.json)" = 403 ]'
}

mac "the kit is valid" sbx kit validate "$repo"
# sbx keeps the policy log of a removed sandbox under its name: only entries after this create count.
since=$(date +%Y-%m-%dT%H:%M:%S)
create
"${mode}_checks"

if [ "$fails" -ne 0 ]; then
  mkdir -p "$repo/scratchpad"
  cp "$log" "$repo/scratchpad/check.log"
fi

remove_sandbox
mac "no sandbox check-dotnet is left" sh -c '! sbx ls 2>/dev/null | grep -qw check-dotnet'

[ "$fails" -eq 0 ]
