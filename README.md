# OpenButler

**Chatbots talk. Coding tools code. OpenButler works.** It runs your tasks
and automations on your own machines, inside boundaries you control,
reachable from any device you're on.

OpenButler is one daemon plus the clients around it: a terminal CLI today,
browser and phone clients next, all attached to the same running session
and the same memory. This repository is the product's front door - the
installation entry point, the license, and the map of components.

## Install

The umbrella installer arrives with the first umbrella release: one
download for the daemon and its client together, one checksum (see the
release workflow in `WORKFLOW.md` on the project side). Until that release,
install the components directly:

**The daemon** (Linux or macOS):

```sh
curl -fsSL https://raw.githubusercontent.com/m4rs1l/openbutler-daemon/main/install.sh | sh
```

**The daemon** (Windows PowerShell):

```powershell
irm https://raw.githubusercontent.com/m4rs1l/openbutler-daemon/main/install.ps1 | iex
```

**The CLI**: grab `openbutler-*` for your platform from the
[cli releases](https://github.com/m4rs1l/openbutler-cli/releases).

Advanced users can install any single component straight from its own
repository at a chosen version.

## Components

- [openbutler-daemon](https://github.com/m4rs1l/openbutler-daemon) - the
  host: sessions, the agent loop, tool execution, sandboxes, and the
  HTTP/WebSocket API.
- [openbutler-cli](https://github.com/m4rs1l/openbutler-cli) - the
  terminal client.
- [openbutler-protocol](https://github.com/m4rs1l/openbutler-protocol) -
  the wire contract both sides speak; consumed as a pinned git revision.

Status: pre-release. The wire may still change; embedders pin a git
revision of the protocol.

## License

Apache License 2.0 - see [LICENSE](LICENSE).

---

Built with ❤️ and patience by M4rs1l... mostly.
