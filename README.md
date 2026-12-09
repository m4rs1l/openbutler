# OpenButler

**Chatbots talk. Coding tools code. OpenButler works.** It runs your tasks
and automations on your own machines, inside boundaries you control,
reachable from any device you're on.

OpenButler is one daemon plus the clients around it: a terminal CLI today,
browser and phone clients next, all attached to the same running session
and the same memory.

## Install

The daemon (Linux or macOS):

```sh
curl -fsSL https://raw.githubusercontent.com/m4rs1l/openbutler-daemon/main/install.sh | sh
```

The daemon (Windows PowerShell):

```powershell
irm https://raw.githubusercontent.com/m4rs1l/openbutler-daemon/main/install.ps1 | iex
```

The CLI: download `openbutler-*` for your platform from the
[cli releases](https://github.com/m4rs1l/openbutler-cli/releases).

Any single component can also be installed straight from its own
repository at a chosen version.

## Components

- [openbutler-daemon](https://github.com/m4rs1l/openbutler-daemon) - the
  host: sessions, the agent loop, tool execution, sandboxes, and the API.
- [openbutler-cli](https://github.com/m4rs1l/openbutler-cli) - the
  terminal client.
- [openbutler-protocol](https://github.com/m4rs1l/openbutler-protocol) -
  the wire contract both sides speak.

Status: pre-release.

## License

Apache License 2.0 - see [LICENSE](LICENSE).

---

Built with ❤️ and patience by M4rs1l... mostly.
