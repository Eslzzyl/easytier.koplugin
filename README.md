# EasyTier KOReader plugin

A KOReader main-menu plugin for managing an EasyTier process, its native TOML
configuration, status, and log. It does not install startup scripts.

The plugin interface follows KOReader's language setting and includes a
Simplified Chinese translation. Plugin log entries use the language active
when they are written.

## Installation

1. Download the release archive for your device architecture. The Linux
   archives include the official EasyTier v2.6.4 executable; `armv7` uses
   soft-float and `armv7hf` uses hard-float. The universal archive requires
   a compatible executable supplied separately.
   Set its full path in the plugin menu if it is not in `bin/easytier-core`.
2. Copy the `easytier.koplugin` directory to KOReader's `plugins` directory.
   Ensure the executable has its executable bit set. If the filesystem is
   mounted `noexec` (common on removable/FAT storage), move the executable to
   an executable filesystem and set its full path in the plugin menu.
3. Restart KOReader. Open **Settings → Network → EasyTier → Basic network settings** or
   **Edit TOML configuration** and enter values for your network.
4. Use **Start**, **Status**, and **View log** from the EasyTier menu.

The plugin creates runtime files beneath KOReader's data directory in
`easytier/`: `config.toml`, `settings.lua`, `easytier.pid`, and `easytier.log`.
It attempts to set the config file to owner-only permissions (mode `0600`) and
does not install binaries or modify Kindle startup scripts.

The bundled EasyTier executable is distributed under its
[license](https://github.com/EasyTier/EasyTier/blob/v2.6.4/LICENSE); its
[source code](https://github.com/EasyTier/EasyTier/tree/v2.6.4) is available
from the EasyTier project. Release archives and `SHA256SUMS` are built by
GitHub Actions when a `v*` tag is pushed. A manual workflow run uploads the
same archives as an Actions artifact.

## TOML configuration

The editor writes EasyTier's native TOML. The initial template contains no
assumed peers, listeners, network name, or secret:

```toml
instance_name = "kindle"

[flags]
no_tun = true
```

The template defaults to no TUN, but the plugin does not force or validate
`no_tun`: the raw TOML editor can change it and the launch command does not
override native configuration. TUN use still depends on kernel/device support.

**Basic network settings** updates `network_identity.network_name`,
`network_identity.network_secret`, `peer`, `ipv4`, and `port_forward` while
leaving unrelated TOML settings intact. The network-secret input is masked.
Peer URIs are one per line; additional fields on unchanged `[[peer]]` entries
are preserved. Use the raw editor for other peer TOML representations.

**More network settings** provides device and instance names, automatic IPv4,
TUN and MTU, listener addresses, connection protocol, P2P, latency priority,
encryption, private mode, SOCKS5, and subnet proxy networks. Enter listener
addresses and subnet CIDRs one per line. An empty listener list disables
listeners; an empty SOCKS5 address disables the proxy. SOCKS5 addresses include
the listening host and port, for example `socks5://127.0.0.1:1080`.
TUN and subnet proxy operation depends on device and system support, and TUN
may require elevated privileges. Edit inline `proxy_network` entries or
entries with multiline fields in the TOML editor.

Forward rules are one per line as `tcp | bind-address | destination` or
`udp | bind-address | destination`. For example, the native table form is:

```toml
[[port_forward]]
bind_addr = "0.0.0.0:12345"
dst_addr = "192.0.2.1:2345"
proto = "tcp"
```

Use EasyTier's supported TOML keys for listeners and any advanced settings.
After editing a running instance, stop and start it again to apply changes.

Treat the TOML file as sensitive if it contains credentials. Status messages do
not print configuration values, secrets are not put in the launch command line,
and the log viewer redacts the configured `network_secret` value. EasyTier's
stdout and stderr are discarded because this core version logs the full TOML,
including secrets. The plugin log therefore contains lifecycle messages and
launch failure summaries, not daemon diagnostics.

## Process and lifecycle controls

The main menu provides **Start**, **Stop**, **Status**, **Basic network
settings**, **Edit TOML configuration**, **Set executable path**, and
**View log**. **Start on KOReader launch** defaults to off; **Stop on KOReader
exit** defaults to on. Autostart runs when KOReader loads the plugin
in its file manager at application launch. KOReader restart keeps EasyTier
running. KOReader exit invokes the plugin exit handler; when the option is on,
the handler stops EasyTier. Document close does not trigger it.

The start command waits briefly and checks the launched process so immediate
exec failures (including a `noexec` mount) are reported and written to the log.
The PID file is only a candidate identifier: before signaling it, the plugin
checks `/proc/<pid>/cmdline` for the configured executable path and its private
config path. A stale or unrelated PID is not signaled. Stop sends `TERM`,
waits briefly for the matching process to exit, and sends `KILL` if it remains.

