# luci-app-frr

LuCI web interface for [FRRouting (FRR)](https://frrouting.org/) on OpenWrt 25.12+.

Forked and hardened from `kunxiang1/luci-app-frr` with an `rpcd` ucode backend, live JSON status views (OSPFv2 neighbors, BGP sessions, BFD peers, and paginated routing tables), BGP prefix-lists, BFD peer/neighbor integration, manual-configuration protection, write-only secret storage, strict server-side validation, and automatic rollback on failed applies.

## Features

- **Status page (`Network -> FRR Routing -> Status`)**:
  - Service state, FRR version, management mode, and apply method (`frr-reload.py` vs service restart).
  - Protocol daemon matrix showing installed packages, UCI enablement, running status, and missing required fields.
  - Live tables (polled every 5 seconds) for **OSPFv2 neighbors**, **BGP sessions** (IPv4/IPv6 unicast), **BFD peers**, and **IPv4/IPv6 routing tables** with search filter and pagination for large tables (1,000+ routes).
  - Redacted configuration preview with live `vtysh -C` syntax validation verdict.
- **Configuration page (`Network -> FRR Routing -> Configuration`)**:
  - **Global**: enable toggle, manual configuration protection (`manual=1` by default), hostname, log level, `-P 0` local TCP VTY hardening, and explicit toggles for `nhrpd`, `pbrd`, and `fabricd`.
  - **OSPFv2**: router ID, areas (normal/stub/NSSA/virtual-link), networks, per-interface cost/priority/network-type/authentication/passive/BFD, timers, distances, redistribution, default origination.
  - **BGP**: local AS, router ID, neighbors (IPv4/IPv6, TCP MD5 password, update-source, multihop, BFD, activate, prefix-lists in/out, route-maps in/out), IPv4/IPv6 prefix-lists, advertised networks, redistribution, aggregates, timers, distances, graceful restart.
  - **BFD**: standalone `bfd` peer blocks (`peer`, `local-address`, `interface`, `detect-multiplier`, `transmit-interval`, `receive-interval`) plus per-neighbor/interface BFD triggers.
  - **Additional protocols**: OSPFv3, RIP, RIPng, IS-IS, EIGRP, Babel, PIM/PIM6, LDP, Segment Routing (IS-IS & SR-TE), VRRP, and raw `vtysh` directives.

## Security and Safety

- **Minimal rpcd ACL**: read and write methods are strictly separated under the `luci.frr` ucode object. No wildcard `file.exec` permissions or arbitrary `vtysh -c *` execution.
- **Write-only secrets**: BGP MD5 passwords and OSPF/RIP authentication keys are stored in `/etc/frr/luci-secrets.json` (mode `0600`, preserved across `sysupgrade`) and are never returned to the browser or included in config previews.
- **Manual configuration protection**: `frr.global.manual` defaults to `1` so hand-edited `/etc/frr/frr.conf` files are never overwritten silently. Adopting UCI management creates `.manual.bak` backups first.
- **Validation and rollback**: every generated configuration is validated server-side and checked with `vtysh -C -f` before replacing `/etc/frr/frr.conf` atomically. If FRR fails to reload or start, the previous `.lastgood` configuration is restored automatically.
- **Local TCP VTY disabled by default**: `-P 0` is passed to FRR daemons so they communicate over local Unix sockets (`vtysh`) without exposing `127.0.0.1:26xx` TCP VTY ports.

## Building

Add this repository to an OpenWrt 25.12+ SDK `feeds.conf`:

```sh
echo "src-git lucifrr https://github.com/woffko/luci-app-frr.git" >> feeds.conf
./scripts/feeds update luci lucifrr
./scripts/feeds install -p lucifrr luci-app-frr
make package/luci-app-frr/compile -j4
```

Install the generated `.apk` on the router together with desired FRR protocol packages:

```sh
apk add frr frr-zebra frr-watchfrr frr-staticd frr-ospfd frr-bgpd frr-bfdd
apk add --allow-untrusted ./luci-app-frr-*.apk
```

Optional: install `frr-pythontools` for hitless incremental reloads via `frr-reload.py`. Without it, `frr-uci-export` falls back cleanly to restarting FRR.

## Testing

Run the offline generator regression test suite:

```sh
sh scripts/test-export.sh
```

## License

GNU General Public License v3.0 or later — see [LICENSE](LICENSE).
