# luci-app-frr

Configure [FRRouting (FRR)](https://frrouting.org/) on OpenWrt 25.12 or
later and check which neighbors and routes the router sees. This is a
fork of [kunxiang1's LuCI app](https://github.com/kunxiang1/luci-app-frr).

**Before taking over an existing router, make your own backup.** The app
replaces `/etc/frr/frr.conf` with the form settings. It cannot import the
existing file. Taking over with FRR disabled stops the service.

## Differences from the original

Compared with kunxiang1's 1.0.0, this fork adds these changes in 1.1.0.

- There are separate **Status** and **Configuration** pages in English.
  Status shows OSPFv2 neighbors, BGP sessions, BFD peers and searchable routes.
- You can select BGP prefix lists, use route maps for IPv6 neighbors
  and request BFD for BGP neighbors and OSPFv2 interfaces. The generator
  uses FRR syntax for BFD peers and the OSPFv3 router ID.
- Manual files stay in place until you take over. The app backs them up
  and restores the last working configuration if FRR rejects a change
  or fails to start.
- Passwords entered in the form are kept in a separate file and are never
  sent back to the browser. The page can run only a fixed set of commands
  and local TCP consoles are off by default.

Existing UCI settings still work. Old passwords stay readable in
`/etc/config/frr` until entered again, even if the page shows **Not set**.
Use the original if you need the Chinese interface, `frr-status` or
support for earlier OpenWrt versions.

## Install

There are no ready-made packages. Build the app with the OpenWrt SDK,
then install it with the FRR daemons for your protocols. A protocol
without its daemon is left out.

From the root of an [OpenWrt SDK](https://openwrt.org/docs/guide-developer/toolchain/using_the_sdk)
for your router, run

```sh
./scripts/feeds update -a
./scripts/feeds install -a
git clone https://github.com/woffko/luci-app-frr.git package/luci-app-frr
make package/luci-app-frr/compile
```

Copy the APK from `bin/packages/` to the router. On the router, run the
following in the directory that holds the APK.

This example installs the core packages, OSPFv2 (`frr-ospfd`), BGP
(`frr-bgpd`) and BFD (`frr-bfdd`). With the optional `frr-pythontools`
package, FRR can apply changed lines without a restart.

```sh
apk add frr frr-zebra frr-watchfrr frr-staticd frr-ospfd frr-bgpd frr-bfdd
apk add --allow-untrusted ./luci-app-frr-*.apk
```

The LuCI app also runs in [luci-rs](https://github.com/woffko/luci-rs), an alternative web interface for OpenWrt.

## First steps with OSPFv2

1. Open **Network → FRR Routing → Configuration**. On **Global**, enable
   FRR. It starts disabled with `frr.global.manual=1`.
2. Select **Enable OSPFv2**. On a test network without authentication,
   enter the router ID, add the area used by your neighbor and associate
   the connected network with that area.
3. Press **Save & Apply**. In manual mode this stores the settings only.
   On **Status** use **Preview generated config** and read the syntax check.
4. Return to **Global** and select **Back up & adopt UCI management**.
   This applies the saved settings and reloads the page. Unsaved input is
   lost. FRR's `frr.conf` and `daemons` backups use the suffix
   `.manual.bak`. Existing copies are never refreshed.
5. Check on **Status** that `ospfd` is running, the expected neighbor
   appears and the routing table contains the expected prefixes.

## Status

See the FRR version and service state, who manages the files and whether
changes use reload or restart. The daemon table shows installed, enabled
and running daemons and missing required fields. OSPFv2 neighbors, BGP
sessions and BFD peers refresh every five seconds. Filter IPv4 or IPv6
routes and page through them, 100 rows at a time.
A multipath route shows only the first next hop.

## Protocol settings

**Set inbound and outbound filters for external BGP neighbors.** The
generated configuration includes `no bgp ebgp-requires-policy`. Without
filters an active session can accept and advertise all eligible routes.
Check the generated file and verify routing on both ends.

A BGP neighbor saved with 1.1.0-r1 may show **Activate in address-family**
as off. Switch it on and save, otherwise no routes are exchanged.

| Form | Settings and limits |
|---|---|
| Global | Service, host name, log level and local TCP consoles. |
| OSPFv2 | Router ID, normal, stub and NSSA areas, virtual links, networks, redistribution, default route, timers, distances and equal paths. Set cost, priority, network type, passive mode, plain or MD5 authentication and BFD per interface. |
| OSPFv3 | Router ID, redistribution and default route. Add interfaces and areas in Raw Config before expecting neighbors. |
| BGP | IPv4 and IPv6 neighbor fields, MD5, source, multihop, BFD, prefix lists and route maps in each direction. Networks, redistribution, aggregates, timers, distances and equal paths. Prefix lists require BGP enabled with an AS number. Define the route maps in Raw Config. |
| BFD | Peer address, interface and timers. Using BFD for a neighbor or interface also starts `bfdd` when installed. |
| RIP | Version, networks, neighbors, passive interfaces, plain or MD5 authentication, timers, distance, redistribution and default route. |
| RIPng | Networks, timers, redistribution and default route. |
| IS-IS | NET, level, metric style, redistribution, circuit type and point-to-point links. |
| EIGRP | Networks, passive interfaces, redistribution, distance and variance. |
| Babel | Wired and wireless interfaces and redistribution. |
| IPv4 PIM | PIM and IGMP per interface. |
| IPv6 PIM | Turns the daemon on. The form has no interface fields. Add interfaces with `ipv6 pim` and `ipv6 mld` in Raw Config. |
| LDP | Router ID and transport address. Interfaces are written only with a transport address. |
| Segment routing | IS-IS label ranges and prefix SIDs. Traffic engineering policies with segment lists require `pathd`. |
| VRRP | Interface, ID, priority, one IPv4 address, interval, version 2 or 3 and preemption. |
| NHRP, PBR and OpenFabric | Daemon switches only. Enter settings in Raw Config. |

**Raw Config** accepts [FRR commands](https://docs.frrouting.org/) in
blocks you can switch on and off. Use it for static routes too.

For [VRRP](https://docs.frrouting.org/en/latest/vrrp.html), install
`frr-vrrpd` and create a macvlan device in bridge mode with the virtual
MAC and shared address on each participating interface. Neither FRR nor
this app creates this device, and VRRP does not work without it. VRRP
moves the address. To share settings and DHCP leases between two routers,
see the separate
[ha-cluster package](https://github.com/woffko/openwrt-ha-feed). It is outside OpenWrt and optional here.

## Configuration files and passwords

- The app recognizes its own files by the first line. Changes made by hand
  below that line are overwritten on the next apply.
- Password fields store values in `/etc/frr/luci-secrets.json`, mode
  `0600`, retained by `sysupgrade`. The browser cannot read them back.
  FRR still needs them in `/etc/frr/frr.conf`, also mode `0600`. Passwords
  in Raw Config remain visible even in the preview.
- Read and write permissions are separate. By default `-P 0` closes the
  local TCP consoles. `vtysh` uses Unix sockets. Check any tools that
  depend on the TCP ports before migrating.
- If you edit UCI on the command line, one invalid list item can be left
  out together with everything after it. Check the preview. The router runs
  `vtysh -C -f` before replacing the file in one operation.
- With `frr-pythontools`, `frr-reload.py` can apply changed lines.
  Without it FRR restarts. Disabling a protocol or changing daemon
  options always restarts FRR. If FRR does not start or rejects the change,
  the app puts back the last working configuration (`.lastgood`). It does
  not notice a lost neighbor or a wrong route.

## Command line

```sh
frr-uci-export --check
frr-uci-export --preview
```

`--check` exits with 0 when the installed `frr.conf` and `daemons` match
what the saved settings would generate. `--validate` runs the syntax check.
Prefer `--preview` to `--stdout`, which prints passwords. Without an option
the command checks and applies the saved settings. In manual mode it leaves
the files alone. `--adopt` replaces manual files under the same conditions
as the button.

## Testing

From the repository root, run the offline generator tests.

```sh
sh scripts/test-export.sh
```

## Credits

kunxiang1 wrote the original app, protocol tabs, generator, syntax check
and staged reload.

## License

GNU General Public License v3.0 or later — see [LICENSE](LICENSE).
