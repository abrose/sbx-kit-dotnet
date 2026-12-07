#!/usr/bin/env bash
# The kit in a real sandbox. Usage: tests/check.sh [main | boot]
#   main  check-dotnet: .NET SDKs and ICU from the release metadata, repeat runs, a template, failing creates
#   boot  check-dotnet-boot: a Testcontainers PostgreSQL test with an EF Core migration, with ../../sbx-kit-docker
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
  boot)
    name=check-dotnet-boot
    env_file=$repo/tests/sbxenv-boot.yaml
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
  check "the log names each resolved SDK and its runtime" \
    'grep -q "resolved 10\.0: sdk 10\.0\.[0-9]*, runtime 10\.0\.[0-9]*$" /var/log/sbx-dotnet.log &&
     grep -q "resolved 8\.0\.428: sdk 8\.0\.428, runtime 8\.0\.[0-9]*$" /var/log/sbx-dotnet.log'
  check "dotnet runs without the invariant mode" \
    '[ -z "${DOTNET_SYSTEM_GLOBALIZATION_INVARIANT:-}" ] && dotnet --info >/dev/null'
  check "dotnet test passes (restore from nuget.org, de-DE through ICU)" 'dotnet test Probe.slnx'
  # F53: the first run of a root-owned SDK root checks workloads and warns; the marker goes, so this is a first run
  check "the first dotnet new prints no workload warning" \
    'rm -f ~/.dotnet/*.dotnetFirstUseSentinel && out=$(dotnet new console -o /tmp/first-run 2>&1) &&
     ! printf "%s\n" "$out" | grep -q "verifying workloads"'
  check "the web app answers on a port" \
    'dotnet build -o /tmp/web Probe.Web >/dev/null && (ASPNETCORE_URLS=http://127.0.0.1:18080 dotnet /tmp/web/Probe.Web.dll & p=$!;
     for i in $(seq 1 40); do curl -s --noproxy "*" http://127.0.0.1:18080/ | grep -q probe && kill $p && exit 0; sleep 0.5; done; kill $p; exit 1)'
  check "the telemetry opt-out, the revocation mode and the workload check skip are set" \
    '[ "$DOTNET_CLI_TELEMETRY_OPTOUT" = 1 ] && [ "$NUGET_CERT_REVOCATION_MODE" = offline ] &&
     [ "$DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK" = 1 ]'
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
  check "dnx is linked from the newest SDK" \
    '[ "$(readlink /usr/local/bin/dnx)" = /opt/dotnet/dnx ] && [ "$(stat -c %u:%a /opt/dotnet/dnx)" = 0:755 ] &&
     grep -q "dnx -> /opt/dotnet/dnx" /var/log/sbx-dotnet.log'
  # No TTY, no --yes (F52). With stdin redirected, dotnetsay prints its stdin in the bubble and ignores its arguments.
  check "dnx runs a tool from nuget.org in sh" 'cd / && echo sbx-sh | dnx dotnetsay | grep -q sbx-sh'
  check "dnx runs from zsh (clean PATH)" \
    'env PATH=/usr/local/bin:/usr/bin:/bin zsh -c "cd / && echo sbx-zsh | dnx dotnetsay" | grep -q sbx-zsh'
  check "dnx takes the newest SDK in a folder pinned to 8.0.428" 'cd legacy && echo sbx-legacy | dnx dotnetsay | grep -q sbx-legacy'
  check "the agent context names the SDK list, the feed and the dnx fallback, CLAUDE.md names the kit" \
    'grep -q "dotnet --list-sdks" ~/.claude/kits-agent-context/sbx-kit-dotnet.md &&
     grep -q api.nuget.org ~/.claude/kits-agent-context/sbx-kit-dotnet.md && grep -q "sbx-kit-dotnet" ~/.claude/CLAUDE.md &&
     grep -q "dotnet dnx" ~/.claude/kits-agent-context/sbx-kit-dotnet.md'
  # before the push, which must be blocked
  policy_check api.nuget.org:443
  check "a push to nuget.org fails at the proxy" \
    '[ "$(curl -s -o /dev/null -w "%{http_code}" -X PUT https://api.nuget.org/v3/index.json)" = 403 ]'

  # a start runs no install hook (only a create and a create from a template do): what the create installed stays
  for round in 1 2; do
    sbx stop "$name" >>"$log" 2>&1
    check "stop and start $round: dotnet, DOTNET_ROOT and the zshenv line intact" \
      'dotnet --version | grep -q "^10\.0\." && [ "$DOTNET_ROOT" = /opt/dotnet ] &&
       [ "$(grep -c "sbx-kit-dotnet: managed" /etc/zsh/zshenv)" -eq 1 ]'
  done

  # A sandbox from a template keeps the VM disk and runs the install hook again, with the install rules open: it
  # must find its SDKs and ICU, download nothing, prune what the shorter list leaves out, and clear a killed run's
  # temp dir. The list has a duplicate entry: one SDK is left.
  check "a killed run's temp dir is there" 'sudo mkdir /opt/.sbx-dotnet.stale'
  n=$(count "sha512 ok")
  sbx stop "$name" >>"$log" 2>&1
  mac "the sandbox is saved as a template" sbx template save "$name" "$template"
  remove_sandbox
  kit_args=(--kit-arg "sdkVersions=10.0,10.0")
  extra_files=("$repo/tests/from-template.yaml")
  create
  check "the template run downloads nothing and keeps ICU and 10.0" \
    "[ \"\$(grep -c 'sha512 ok' /var/log/sbx-dotnet.log)\" -eq $n ] && grep -q 'kept icu libicu' /var/log/sbx-dotnet.log && grep -q 'kept sdk 10\.0\.' /var/log/sbx-dotnet.log"
  check "8.0.428 is pruned and one SDK is left" \
    'grep -q "pruned sdk 8.0.428" /var/log/sbx-dotnet.log && [ "$(dotnet --list-sdks | wc -l)" -eq 1 ] && ! dotnet --list-runtimes | grep -q " 8\.0\."'
  check "the workload manifests of 8.0 are pruned with their band folder" '[ ! -e /opt/dotnet/sdk-manifests/8.0.100 ]'
  # --list-sdks runs without any runtime: only a run of the SDK proves the prune left its runtime and packs
  check "the remaining default is the 10.0 SDK" 'cd / && dotnet --version | grep -q "^10\.0\."'
  check "the remaining SDK builds the solution" 'dotnet build Probe.slnx'
  check "the stale temp dir is gone" '! ls -d /opt/.sbx-dotnet.* 2>/dev/null'
  check "the zshenv line is still there once" '[ "$(grep -c "sbx-kit-dotnet: managed" /etc/zsh/zshenv)" -eq 1 ]'
  check "dnx is still linked after the template run" '[ "$(readlink /usr/local/bin/dnx)" = /opt/dotnet/dnx ] && [ -x /opt/dotnet/dnx ]'
  remove_sandbox

  # A list shortened to 8.0: the 10.0 muxer stays (R14), its dnx must go, and the muxer runs the 8.0 SDK alone.
  kit_args=(--kit-arg "sdkVersions=8.0.428")
  create
  check "a list down to 8.0.428 leaves no dnx and logs why" \
    '! command -v dnx && [ ! -e /opt/dotnet/dnx ] && grep -q "no dnx: the newest sdk 8\.0\.428 is older than 10\.0" /var/log/sbx-dotnet.log'
  check "the kept 10.0 muxer runs 8.0.428 as the default" 'cd / && [ "$(dotnet --version)" = 8.0.428 ]'
  remove_sandbox
  kit_args=()
  extra_files=()
  mac "the template is removed" sbx template rm --force "$template"

  # a version older than the kit supports, and one the release metadata does not have
  bad_create sdkVersions=7.0 "7.0 is older than 8.0"
  bad_create sdkVersions=10.0.999 "no SDK for 10.0.999"
}

# count <text>: how often the install log of the sandbox holds the text
count() { sbx exec "$name" sh -c "grep -c '$1' /var/log/sbx-dotnet.log || true" 2>>"$log" | tr -d '[:space:]'; }

# bad_create <kit arg> <text>: a create of check-dotnet-bad with the arg must fail, and its output must hold the text
bad_create() {
  local bad
  if bad=$(sbx env create --force --no-input --name check-dotnet-bad --kit-arg "$1" "$env_file" 2>&1); then
    fail "a create with $1 fails"
  else
    pass "a create with $1 fails"
  fi
  printf '%s\n' "$bad" >>"$log"
  mac "its output says: $2" grep -qF "$2" <<<"$bad"
  sbx env rm --force --no-input --name check-dotnet-bad "$env_file" >>"$log" 2>&1 || true
}

# boot: an EF Core migration and a Testcontainers PostgreSQL test, with sbx-kit-docker beside this kit. The workspace
# is the Mac folder: the build and the generated migration go to a copy.
boot_checks() {
  check "a migration is made and the Testcontainers test applies it" \
    'rm -rf /tmp/boot && cp -R . /tmp/boot && cd /tmp/boot && dotnet tool restore &&
     dotnet restore && dotnet ef migrations add Init && dotnet test'
  policy_check api.nuget.org:443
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
mac "no sandbox $name is left" sh -c '! sbx ls 2>/dev/null | grep -qw "$1"' _ "$name"

[ "$fails" -eq 0 ]
