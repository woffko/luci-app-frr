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
  uses FRR syntax for BFD peers, the OSPFv3 router ID, BGP graceful restart,
  PIM rendezvous points, RIP equal paths and IS-IS redistribution.
- Manual files stay in place until you take over. The app backs them up
  and restores the last working configuration if FRR rejects a change
  or fails to start.
- Passwords entered in the form are kept in a separate file and are never
  sent back to the browser. The page can run only a fixed set of commands
  and local TCP consoles are off by default.

If you already have 1.1.0-r1, read
[what to check after the update](#update-from-110-r1).

UCI settings of the original still work. Passwords saved with it stay in
use and stay readable in `/etc/config/frr` until you enter them again. The
page shows **Secret is set (leave blank to keep)** for them. Use the
original if you need the Chinese interface, `frr-status` or support for
earlier OpenWrt versions.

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

## Update from 1.1.0-r1

The update itself does not change the running FRR. Some settings had no
effect in 1.1.0-r1 or were refused by FRR. They take effect with the next
apply. Open **Network → FRR Routing → Configuration** and check the points
below. Then press **Save & Apply**. If you changed nothing and the page
shows a warning with **Apply again**, press that button instead.

- **Passwords.** A password entered in 1.1.0-r1 did not reach FRR if the
  BGP neighbor or the OSPF or RIP interface was added in the form. FRR
  runs without it and the field now shows **Not set**. Enter the password
  again and set it on the other router at the same time. The connection
  fails while only one side uses it.
- **Raw Config.** Each save in 1.1.0-r1 kept only the first of several
  equal lines in a block. A `permit` entry of a route map that lost its
  `match` line accepts every route, and interface blocks can lose commands.
  Compare each block with a backup and add the missing lines. A new line
  goes to the end of the list, so drag it to its place.
- **Interfaces.** Each save in 1.1.0-r1 also removed interfaces that did
  not exist at that moment, such as a PPPoE link or a tunnel that was down.
  The entry then has no effect, and OSPF, for example, may run there without
  authentication. A BFD peer stays active without its interface. Select the
  missing interfaces again, also in the lists of Babel, EIGRP and LDP.
- **BGP neighbors.** A neighbor saved with 1.1.0-r1 may show **Activate in
  address-family** as off. Switch it on, otherwise no routes are exchanged.
- **VRRP.** 1.1.0-r1 always used version 3. A group set to version 2
  changes to version 2 with the next apply, even if you changed something
  else. Update all routers of the group and apply on them together.
  1.1.0-r1 labeled the interval as centiseconds, but FRR reads it as
  milliseconds. Check the value. 1.1.0-r1 also ignored a cleared
  **Preempt** switch, which now shows as on. Clear it again if you do not
  want preemption.
- **Settings that FRR refused.** 1.1.0-r1 could not apply anything while
  an enabled protocol had one of these settings: BGP graceful restart, a PIM
  RP address, **Maximum paths** for RIP, **Distance** for EIGRP, IS-IS
  redistribution or the IS-IS metric style **Both**. FRR may still run older
  settings then. The next apply brings in everything saved since, so read
  **Preview generated config** on **Status** first. If BGP graceful restart
  is already switched on, this apply also resets all BGP sessions once. Each
  later change of that switch does the same. The EIGRP distance is now
  ignored.
- **EIGRP and RIP.** The EIGRP **AS number** must be a number from 1 to
  65535 and **Maximum paths** for RIP at most 16. While the protocol is on,
  another value stops the apply. So does an EIGRP redistribution entry with
  a single metric or a route map. The choice **default (all
  interfaces)** for EIGRP passive interfaces never had an effect and is
  gone. Select the interfaces one by one.
- **Global.** Saving the form in 1.1.0-r1 could set **Log level** to
  `errors` and switch **Manual configuration mode** off. Check both.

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

If **Configuration** shows the warning **FRR does not run the saved
settings**, the last apply failed or an update of this app changed the
generated configuration. Read the syntax check under **Preview generated
config** on **Status**. If the settings are right, press **Apply again** on
**Configuration**. Otherwise correct them and press **Save & Apply**. The
warning appears only while the app manages the files.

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

| Form | Settings and limits |
|---|---|
| Global | Service, host name, log level and local TCP consoles. |
| OSPFv2 | Router ID, normal, stub and NSSA areas, virtual links, networks, redistribution, default route, timers, distances and equal paths. Set cost, priority, network type, passive mode, plain or MD5 authentication and BFD per interface. |
| OSPFv3 | Router ID, redistribution and default route. Add interfaces and areas in Raw Config before expecting neighbors. |
| BGP | IPv4 and IPv6 neighbor fields, MD5, source, multihop, BFD, prefix lists and route maps in each direction. Networks, redistribution, aggregates, timers, graceful restart, distances and equal paths. Prefix lists require BGP enabled with an AS number. Define the route maps in Raw Config. |
| BFD | Peer address, interface and timers. Using BFD for a neighbor or interface also starts `bfdd` when installed. |
| RIP | Version, networks, neighbors, passive interfaces, plain or MD5 authentication, timers, distance, up to 16 equal paths, redistribution and default route. |
| RIPng | Networks, timers, redistribution and default route. |
| IS-IS | NET, level, metric style, redistribution, circuit type and point-to-point links. Redistribution is written for IPv4, IPv6 or both, depending on the source, and for the levels selected under **IS type**. |
| EIGRP | AS number from 1 to 65535, networks, passive interfaces, redistribution and variance. A redistribution entry has either no metric or all five numbers: bandwidth, delay, reliability, load and MTU. It cannot use a route map. |
| Babel | Wired and wireless interfaces and redistribution. |
| IPv4 PIM | PIM and IGMP per interface, one static rendezvous point (RP) for all groups. |
| IPv6 PIM | Turns the daemon on and sets one static RP. The form has no interface fields. Add interfaces with `ipv6 pim` and `ipv6 mld` in Raw Config. |
| LDP | Router ID and transport address. Interfaces are written only with a transport address. |
| Segment routing | IS-IS label ranges and prefix SIDs. Traffic engineering policies with segment lists require `pathd`. |
| VRRP | Interface, ID, priority, one IPv4 address, interval in milliseconds, version 2 or 3 and preemption. All routers of a group need the same version. With version 2 set the interval in whole seconds, the same on all routers. |
| NHRP, PBR and OpenFabric | Daemon switches only. Enter settings in Raw Config. |

**Raw Config** accepts [FRR commands](https://docs.frrouting.org/) in
blocks you can switch on and off. Use it for static routes too.

For [VRRP](https://docs.frrouting.org/en/latest/vrrp.html), install
`frr-vrrpd` and `kmod-macvlan`, and create a macvlan device in bridge mode
with the virtual MAC and shared address on each participating interface.
Neither FRR nor this app creates this device, and VRRP does not work
without it. VRRP moves the address. To share settings and DHCP leases
between two routers, see the separate
[ha-cluster package](https://github.com/woffko/openwrt-ha-feed). It is outside OpenWrt and optional here.

## Configuration files and passwords

- The app recognizes its own files by the first line. Changes made by hand
  below that line are overwritten on the next apply.
- Password fields store values in `/etc/frr/luci-secrets.json`, mode
  `0600`, retained by `sysupgrade`. `/etc/config/frr` gets only a
  reference to each one. The browser cannot read them back. FRR still
  needs them in `/etc/frr/frr.conf`, also mode `0600`. Passwords in Raw
  Config remain visible even in the preview.
- To copy the settings to another router, copy both `/etc/config/frr` and
  `/etc/frr/luci-secrets.json` before you apply there. Without the second
  file the app refuses to apply and names the neighbor or interface whose
  password is missing. ha-cluster copies only files in `/etc/config`.
- Passwords cannot contain spaces. A BGP password can have up to 80
  characters and a plain text RIP key up to 16.
- Read and write permissions are separate. By default `-P 0` closes the
  local TCP consoles. `vtysh` uses Unix sockets. Check any tools that
  depend on the TCP ports before migrating.
- If you edit UCI on the command line, check the preview. An invalid
  redistribution entry of IS-IS or EIGRP stops the apply. In other lists an
  invalid item can be left out together with everything after it. The router runs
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

From the repository root, run the offline tests. The tests of the password
store need `ucode` and are skipped without it. Set `UCODE` to its path if it
is not in `PATH`.

```sh
sh scripts/test-export.sh
```

## Credits

kunxiang1 wrote the original app, protocol tabs, generator, syntax check
and staged reload.

## License

GNU General Public License v3.0 or later — see [LICENSE](LICENSE).
