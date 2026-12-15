# OpenButler

![OpenButler](assets/openbutler-banner.png)

![Stars](https://img.shields.io/github/stars/m4rs1l/openbutler?style=flat) ![Language](https://img.shields.io/github/languages/top/m4rs1l/openbutler?style=flat) ![License](https://img.shields.io/github/license/m4rs1l/openbutler?style=flat)

> [!WARNING]
> **Pre-release: not ready for use.** The OpenButler ecosystem is not
> ready yet. The product is not usable in its current state, and no
> feature is guaranteed to work. Work on a stable release is in
> progress, and it will be published soon.

**A butler for everyone.** It runs your tasks
and automations on your own machines, inside boundaries you control,
reachable from any device you're on.

OpenButler is one daemon plus the clients around it: a terminal CLI today,
browser and phone clients next, all attached to the same running session
and the same memory.

## Install

One command installs the daemon, the CLI and the executor (Linux):

```sh
curl -fsSL https://raw.githubusercontent.com/m4rs1l/openbutler/main/install.sh | sh
```

Windows (PowerShell):

```powershell
irm https://raw.githubusercontent.com/m4rs1l/openbutler/main/install.ps1 | iex
```

The installer verifies the signed release manifest (Ed25519, key pinned in
the installer) and the download against the hashes inside it, records
`install.json` for the updater, and records the execution boundary once
(docker when the engine is running, the OS-native sandbox where one exists,
otherwise an approval gate). macOS install sets are not published yet.

The production shape is three parts: the daemon on your server, the
executor on each machine whose folders the agent works in, and clients on
any device. Every installer places the executor in the same bin directory
(never downgrading a newer installed copy) and the executor registers
itself to start at sign-in. `openbutler executor status` tells you whether
this machine's executor is running.

Any single component can also be installed straight from its own
repository at a chosen version.

## Components

- [openbutler-daemon](https://github.com/m4rs1l/openbutler-daemon) - the
  host: sessions, the agent loop, tool execution, sandboxes, and the API.
- `openbutler-executor` (ships from the daemon repository) - the
  per-machine agent that runs tool calls on the machine holding the
  workspace, inside that machine's OS-native sandbox where one exists.
- [openbutler-cli](https://github.com/m4rs1l/openbutler-cli) - the
  terminal client.
- [openbutler-protocol](https://github.com/m4rs1l/openbutler-protocol) -
  the wire contract both sides speak.

Status: pre-release.

## License

Apache License 2.0 - see [LICENSE](LICENSE).

---

Built with ❤️ and patience (mostly...) by M4rs1l.
