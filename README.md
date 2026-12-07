# sbx-kit-dotnet

A schema 3 mixin layer of sbx-stack. It installs one or more .NET SDKs in a sandbox on the base image
`sbx-stack-base`, at create time, and makes `dotnet`, NuGet and `dotnet ef` work through the sbx proxy. The project
file picks the SDKs through a kit arg.

## What it does

- **ICU (root):** the base image has no ICU, and `dotnet` aborts without it. The hook installs the newest `libicu<N>`
  from the apt sources of the base image (`libicu76` on Debian trixie). It checks first, so a sandbox from a template
  needs no apt host. Cultures work as in the `mcr.microsoft.com/dotnet` images, and the invariant mode stays off.
- **Install (root):** for each entry of `sdkVersions`, the hook reads the release metadata on
  `builds.dotnet.microsoft.com`, downloads the `linux-arm64` SDK tarball, checks its sha512 and installs it in
  `/opt/dotnet`. An SDK that is already there is kept. No sha512, a mismatch or a file on another host: no install, the
  create fails with the reason in the log.
- **Smoke test:** after each install `dotnet --info` runs on the new SDK. A failure fails the create.
- **One `DOTNET_ROOT`:** all SDKs share `/opt/dotnet`. The newest SDK of the list is the default. The muxer
  (`dotnet`) and its license files come from the newest SDK the hook has installed, as Microsoft's installers do; a
  shorter list keeps it. A `global.json` of a repo picks another SDK of the list. The kit writes no `global.json`.
- **Prune:** an SDK that is not in the list is removed with the runtimes, packs and workload manifests that no
  remaining SDK brings. A sandbox from a template with a changed list ends with exactly that list.
- **Tools on `PATH`:** `~/.dotnet/tools` goes on `PATH` for zsh (a line with a kit marker in `/etc/zsh/zshenv`, once)
  and for bash login shells (`/etc/profile.d/sbx-dotnet.sh`). A global tool such as `dotnet-ef` runs there. A plain
  `sh -c` reads neither file: use the full path `~/.dotnet/tools/<tool>`.
- **`dnx`:** the `dnx` script of the newest SDK comes with the muxer to `/opt/dotnet/dnx`, linked as
  `/usr/local/bin/dnx` for every shell. `dnx <package>` runs a tool from nuget.org without an install. The script
  always takes the newest SDK and ignores a `global.json`. A newest SDK older than 10.0 gets no `dnx`. A sandbox from
  a template of kit 0.1.0 keeps its newest SDK without the script: `dnx` comes when an SDK newer than that one
  installs (a new patch of its channel), or with a template made with kit 0.2.0. Until then, `dotnet dnx` does the same.
- **Environment:** `DOTNET_ROOT`, `DOTNET_CLI_TELEMETRY_OPTOUT=1`, `NUGET_CERT_REVOCATION_MODE=offline` and
  `DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK=1`, through fixed args. Telemetry and the online revocation lookup would be
  blocked requests at the proxy. The first `dotnet` run of each user checks the workloads of the SDK root; the agent
  cannot write to the root-owned `/opt/dotnet`, so the check fails and prints a warning. The kit installs no
  workloads, so it skips the check.
- **Agent context:** the agent learns the installed SDKs, the `global.json` rule, the feed, the tool paths and what a
  403 of the proxy means.
- **Log:** `/var/log/sbx-dotnet.log`: the ICU package, each resolved SDK and runtime, the sha512 result, the SDK of the
  muxer, the `dnx` link or why there is none, kept and pruned SDKs, a warning for an EOL channel.

A channel (`10.0`) takes the newest SDK of it at each create. An exact SDK version (`10.0.404`) keeps one SDK: it is the
pin for a project that needs one. An EOL channel installs with a warning line in the log. Entries older than 8.0, an
unknown channel, an unknown version or a channel whose newest SDK is a preview fail the create before any SDK
download.

## Use it

```yaml
# sbxenv.yaml of a project
kits:
  - docker.io/docker/sbx-kit-claude:latest
  - source: git+https://github.com/OWNER/sbx-kit-dotnet.git   # newest commit of main; add #ref=<40-hex sha> to keep one
    args:
      sdkVersions: "10.0,8.0"    # the newest is the default
  - git+https://github.com/OWNER/sbx-kit-docker.git          # for Testcontainers
sandboxOptions:
  template: sbx-stack-base:0
  pullPolicy: never
  skills: "off"
```

A git source needs the sbx user setting `kit.allowedSources` to allow it. The kit line without `#ref` follows the
newest commit of `main`.

## Args

| Arg | Default | What |
|---|---|---|
| `sdkVersions` | `"10.0"` | Comma list of channels (`10.0`) or exact SDK versions (`10.0.404`, a three-digit patch). Channels from 8.0 up. The newest SDK is the default |
| `dotnetRoot` | `/opt/dotnet` | Sets `DOTNET_ROOT`. Not meant to change: schema 3 sets an env variable only through an arg |
| `telemetryOptOut` | `"1"` | Sets `DOTNET_CLI_TELEMETRY_OPTOUT`. Not meant to change |
| `revocationMode` | `offline` | Sets `NUGET_CERT_REVOCATION_MODE`. The NuGet signature check stays on, only the online revocation lookup is skipped. Not meant to change |
| `skipWorkloadCheck` | `"1"` | Sets `DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK`. Without it, the agent's first `dotnet` command warns about workloads. Not meant to change |

`--kit-arg sdkVersions=10.0,8.0` passes the comma list whole (sbx v0.55.0).

## Network rules

| Phase | Host | Methods | For |
|---|---|---|---|
| install | `builds.dotnet.microsoft.com` | `GET`, `HEAD` | the release metadata and the SDK tarballs |
| install | `deb.debian.org`, `dhi.io` | `GET`, `HEAD` | ICU from the apt sources of the base image |
| runtime | `api.nuget.org` | `GET`, `HEAD` | every restore and `dotnet tool install`; a push gets 403 |

The install hosts are closed while the agent works: nothing downloads an SDK then.

## .NET and the sbx proxy

Every connection of a sandbox goes through the sbx proxy, which signs HTTPS with its own authority.

- With ICU, .NET needs no trust and no proxy hook. `HttpClient` and NuGet read the proxy env, and the system bundle
  holds the proxy authority.
- The default revocation mode and the telemetry cause blocked requests. The two fixed args stop them. The kit opens no
  certificate authority host.
- A global tool needs `~/.dotnet/tools` on `PATH`. The agent's shell is zsh, and every zsh reads `/etc/zsh/zshenv`.
- No runtime of 8.0, 9.0 or 10.0.13-10.0.15 crashes in the VM, so the kit has no version floor for it.

Notes from the build:

- `dotnet --info` shows under "Host" the newest `host/fxr` version of `DOTNET_ROOT`, not the version of the muxer file.
  The hook logs `muxer from sdk <version>` to tell which SDK the muxer came from.
- The base image has no `/etc/ld.so.cache`, and an apt library does not create one, so `ldconfig -p` fails. The hook
  looks for the library with `find /usr/lib -name 'libicuuc.so.*'`.
- `dotnet tool restore` restores the tools only. A project needs `dotnet restore` before `dotnet ef`, or the command
  fails with `NETSDK1004`.
- SDK tarballs of one channel bring the same workload manifest band, each with the manifest versions of its own
  release: 10.0.401 and 10.0.404 both bring `sdk-manifests/10.0.100` (`10.0.112` and `10.0.115`), 8.0.100 and
  8.0.428 both bring `sdk-manifests/8.0.100`. The hook merges and prunes
  them per version folder, `sdk-manifests/<band>/<id>/<version>`, so an SDK update on a template create gets its own
  manifests.
- A failed install logs its reason; a failure the hook does not expect logs `error: line <n>: <command> failed`.
- `dnx dotnet-ef --version` prints the help of `dnx`: an option that `dnx` knows, right after the package id, goes to
  `dnx` itself.

## Limits

- **Runtime-only entries:** each SDK brings its own runtime. No entry for a runtime alone.
- **GA only:** no previews and no release candidates.
- **Channels from 8.0:** an older entry fails the create.
- **Workloads:** Aspire, MAUI and the WebAssembly tools are not tested. A separate request when a project needs one.
- **Feeds:** nuget.org only, without login. Another feed gets a 403 from the proxy. Such a host needs a kit with a
  rule, never a rule added on the spot. A `dotnet nuget push` fails on purpose.
- **No change while the agent works:** an SDK that is not in the list needs a change of the project file and a new
  sandbox. No `dotnet-install.sh`.
- **Feature bands:** no `10.0.4xx` entries.
- **`dnx`:** only when the newest SDK of the list is 10.0 or newer.
- **aarch64 only:** the sandboxes run on arm64 Macs.

## Check

```bash
sbx kit validate .
bash tests/check.sh
bash tests/check.sh boot
```

| Mode | Sandbox | What it proves | Time (2026-12-07) |
|---|---|---|---|
| `main` | `check-dotnet` | SDKs 10.0 and 8.0, ICU, a checked sha512, no invariant mode, no workload warning on the first run, a test solution and a web app with packages from nuget.org, `global.json`, the muxer, the EOL warning, a local and a global tool in zsh and bash, `dnx` in sh, zsh and a pinned folder, the policy log, a 403 for a push, stop and start, a template run that downloads nothing, prunes 8.0 and still builds with 10.0, a template run with a list down to 8.0 (no `dnx`, the kept 10.0 muxer), failing creates, the agent context | ~130 s |
| `boot` | `check-dotnet-boot` | an EF Core migration and a Testcontainers test on PostgreSQL, with the local `../../sbx-kit-docker` beside this kit | ~40 s |

- Each mode creates its sandbox from a file in `tests/` on the base image `sbx-stack-base`, asserts with `sbx exec`,
  and removes it. Run `build.sh` in `sbx-stack-base` first.
- `main` also saves and removes the template `check-dotnet:tpl`.

## License

MIT, see `LICENSE`.
