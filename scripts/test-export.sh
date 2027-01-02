#!/bin/sh
# test-export.sh — offline regression suite for frr-uci-export
# Exercises config rendering, validation, injection rejection, BFD blocks,
# prefix-lists, manual-mode protection, staged reload/restart, and rollback.
set -u

SRC=$(cd "$(dirname "$0")/.." && pwd)
GEN=${GEN:-$SRC/root/usr/sbin/frr-uci-export}
[ -x "$GEN" ] || chmod +x "$GEN" 2>/dev/null || true
[ -x "$GEN" ] || { echo "Generator not found: $GEN" >&2; exit 2; }

BASE=$(mktemp -d "${TMPDIR:-/tmp}/frr-export-test.XXXXXX") || exit 2
BIN=$BASE/bin
mkdir -p "$BIN" "$BASE/conf"
trap '[ -n "${KEEP:-}" ] || rm -rf "$BASE"' EXIT INT TERM

for d in zebra mgmtd staticd bgpd ospfd ospf6d ripd ripngd isisd eigrpd babeld \
         pimd pim6d ldpd nhrpd pathd pbrd fabricd vrrpd bfdd watchfrr; do
	: > "$BIN/$d"
	chmod 0755 "$BIN/$d"
done

cat > "$BIN/uci" <<'UCIEOF'
#!/bin/sh
db=${FRR_TEST_DB:?FRR_TEST_DB not set}
[ "$1" = "-q" ] && shift
case "$1" in
get)
	awk -v k="$2=" 'index($0,k)==1 { sub(/^[^=]*=/,""); print; exit }' "$db" \
		| sed "s/^'//; s/'$//; s/[[:space:]]*$//"
	;;
show)
	case "${2:-}" in
	''|frr) cat "$db" ;;
	*)      awk -v k="$2=" 'index($0,k)==1' "$db" ;;
	esac
	;;
set|commit)
	exit 0
	;;
esac
UCIEOF
chmod 0755 "$BIN/uci"

cat > "$BIN/python3" <<'PYEOF'
#!/bin/sh
echo "python3 $*" >> "$FRR_TEST_SVCLOG"
exit "${FRR_TEST_PY_RC:-0}"
PYEOF
chmod 0755 "$BIN/python3"
: > "$BIN/frr-reload.py"
chmod 0755 "$BIN/frr-reload.py"

cat > "$BIN/pidof" <<'PIDEOF'
#!/bin/sh
exit "${FRR_TEST_PIDOF_RC:-0}"
PIDEOF
chmod 0755 "$BIN/pidof"

cat > "$BIN/vtysh" <<'VTYEOF'
#!/bin/sh
if [ "${FRR_TEST_BADCONF:-0}" = 1 ]; then
	echo "line 3: % Unknown command[25]:  bad directive"
	echo "Configuration file[/etc/frr/frr.conf] processing failure: 2"
	exit 2
fi
exit 0
VTYEOF
chmod 0755 "$BIN/vtysh"

cat > "$BIN/service" <<'SVCEOF'
#!/bin/sh
echo "service $*" >> "$FRR_TEST_SVCLOG"
exit "${FRR_TEST_SVC_RC:-0}"
SVCEOF
chmod 0755 "$BIN/service"

export PATH="$BIN:$PATH"
export FRR_TEST_SVCLOG="$BASE/service.log"

pass=0
fail=0
ok()      { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad()     { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
want()    { if grep -qF -- "$2" "$3"; then ok "$1"; else bad "$1 -- expected [$2]"; fi; }
wantnot() { if grep -qF -- "$2" "$3"; then bad "$1 -- unexpected [$2]"; else ok "$1"; fi; }
wantre()  { if grep -qE -- "$2" "$3"; then ok "$1"; else bad "$1 -- expected /$2/"; fi; }

gen() {
	db="$1"
	shift
	FRR_TEST_DB="$db" FRR_TEST_SVCLOG="$FRR_TEST_SVCLOG" \
	RELOAD_PY="$BIN/frr-reload.py" VTYSH="$BIN/vtysh" \
	CONFDIR="$BASE/conf" DAEMONS="$BASE/conf/daemons" FFCONF="$BASE/conf/frr.conf" \
	SECRETS_FILE="$BASE/conf/secrets.json" \
	UCICONF="$BASE/conf/uci" LOG="$BASE/export.log" BINDIR="$BIN" \
	"$GEN" "$@" > "$BASE/stdout.txt" 2> "$BASE/stderr.txt"
}

conf=$BASE/conf/frr.conf
daemons=$BASE/conf/daemons

echo "== A. Basic OSPF, BGP, Prefix Lists, BFD, and -P 0 hardening =="
cat > "$BASE/a.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.global.hostname='router-a'
frr.global.disable_tcp_vty='1'
frr.bgp=bgp
frr.bgp.enabled='1'
frr.bgp.as='65001'
frr.bgp.router_id='10.99.0.1'
frr.bgp.network4='10.10.0.0/24'
frr.pl1=bgp_prefix_list
frr.pl1.name='PL-OUT'
frr.pl1.family='4'
frr.pl1.seq='10'
frr.pl1.action='permit'
frr.pl1.prefix='10.10.0.0/24'
frr.n1=bgp_neighbor
frr.n1.address='10.99.0.2'
frr.n1.remote_as='65002'
frr.n1.description='Peer B'
frr.n1.bfd='1'
frr.n1.activate='1'
frr.n1.prefix_list_out='PL-OUT'
frr.ospf=ospf
frr.ospf.enabled='1'
frr.ospf.router_id='10.99.0.1'
frr.on1=ospf_network
frr.on1.cidr='10.99.0.0/30'
frr.on1.area='0'
frr.oi1=ospf_interface
frr.oi1.ifname='eth2'
frr.oi1.cost='10'
frr.oi1.bfd='1'
frr.bfd1=bfd
frr.bfd1.peer='10.99.0.2'
frr.bfd1.localaddr='10.99.0.1'
frr.bfd1.interface='eth2'
frr.bfd1.multiplier='3'
frr.bfd1.min_tx='300'
frr.bfd1.min_rx='300'
frr.bfd1.enabled='1'
EOF
if gen "$BASE/a.db"; then ok "generator exited 0"; else bad "generator failed: $(cat "$BASE/stderr.txt")"; fi
want "prefix-list emitted"              "ip prefix-list PL-OUT seq 10 permit 10.10.0.0/24" "$conf"
want "BGP neighbor bfd emitted"         " neighbor 10.99.0.2 bfd"                         "$conf"
want "BGP prefix-list out emitted"      "  neighbor 10.99.0.2 prefix-list PL-OUT out"     "$conf"
want "OSPF router-id emitted"           " ospf router-id 10.99.0.1"                       "$conf"
want "OSPF interface bfd emitted"       " ip ospf bfd"                                    "$conf"
want "BFD wrapped in bfd block"         "bfd"                                             "$conf"
want "BFD peer syntax"                  " peer 10.99.0.2 local-address 10.99.0.1 interface eth2" "$conf"
want "BFD detect-multiplier"            "  detect-multiplier 3"                           "$conf"
want "BFD transmit-interval"            "  transmit-interval 300"                         "$conf"
want "BFD receive-interval"             "  receive-interval 300"                          "$conf"
want "daemons enables -P 0"             "-P 0"                                            "$daemons"
want "daemons enables bfdd=yes"         "bfdd=yes"                                        "$daemons"

echo "== B. Secret redaction in --preview =="
cat > "$BASE/b.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.bgp=bgp
frr.bgp.enabled='1'
frr.bgp.as='65001'
frr.n1=bgp_neighbor
frr.n1.address='10.99.0.2'
frr.n1.remote_as='65002'
frr.n1.password='SuperSecret99'
frr.n1.activate='1'
EOF
if gen "$BASE/b.db" --preview; then ok "--preview exited 0"; else bad "--preview failed"; fi
want    "preview contains masked secret" "neighbor 10.99.0.2 password ********" "$BASE/stdout.txt"
wantnot "preview hides real secret"      "SuperSecret99"                        "$BASE/stdout.txt"

echo "== C. Manual configuration protection and --adopt =="
printf '! custom hand-edited config\nhostname custom-box\n' > "$conf"
cat > "$BASE/c.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='1'
EOF
if gen "$BASE/c.db"; then ok "manual=1 exited 0"; else bad "manual=1 failed"; fi
want "manual=1 preserved hand-edited file" "hostname custom-box" "$conf"

cat > "$BASE/c2.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
EOF
gen "$BASE/c2.db"
rc=$?
if [ "$rc" = 3 ]; then ok "hand-edited file without --adopt refused with rc=3"; else bad "expected rc=3, got $rc"; fi
want "refusal preserved hand-edited file" "hostname custom-box" "$conf"

if gen "$BASE/c2.db" --adopt; then ok "--adopt succeeded"; else bad "--adopt failed: $(cat "$BASE/stderr.txt")"; fi
if [ -f "$conf.manual.bak" ]; then ok "--adopt created manual backup"; else bad "missing $conf.manual.bak"; fi
want "manual backup contains original config" "hostname custom-box" "$conf.manual.bak"

echo "== D. Server-side validation rejects hostile input and injection =="
cat > "$BASE/d_bad_ip.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.bgp=bgp
frr.bgp.enabled='1'
frr.bgp.as='65001'
frr.n1=bgp_neighbor
frr.n1.address='10.99.0.2; rm -rf /'
frr.n1.remote_as='65002'
EOF
if ! gen "$BASE/d_bad_ip.db" --stdout; then ok "rejected shell injection in neighbor address"; else bad "accepted hostile address"; fi

cat > "$BASE/d_bad_desc.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.bgp=bgp
frr.bgp.enabled='1'
frr.bgp.as='65001'
frr.n1=bgp_neighbor
frr.n1.address='10.99.0.2'
frr.n1.remote_as='65002'
frr.n1.description='!injected comment'
EOF
if ! gen "$BASE/d_bad_desc.db" --stdout; then ok "rejected leading ! in description"; else bad "accepted leading ! in description"; fi

cat > "$BASE/d_bad_host.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.global.hostname='bad host; $(id)'
EOF
if ! gen "$BASE/d_bad_host.db" --stdout; then ok "rejected hostile hostname"; else bad "accepted hostile hostname"; fi

echo "== E. vtysh -C failure rejects bad config even when FRR is stopped =="
gen "$BASE/a.db" >/dev/null
BEFORE=$(md5sum "$conf" | cut -d' ' -f1)
cat > "$BASE/e_bad.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.global.hostname='router-bad'
EOF
if ! FRR_TEST_BADCONF=1 FRR_TEST_PIDOF_RC=1 gen "$BASE/e_bad.db"; then ok "vtysh -C rejected bad config while stopped"; else bad "accepted bad config while stopped"; fi
if [ "$(md5sum "$conf" | cut -d' ' -f1)" = "$BEFORE" ]; then ok "previous config untouched after vtysh failure"; else bad "config was overwritten"; fi

echo "== F. Automatic rollback when FRR fails to apply/start =="
gen "$BASE/a.db" >/dev/null
GOOD_MD5=$(md5sum "$conf" | cut -d' ' -f1)
: > "$FRR_TEST_SVCLOG"
if ! FRR_TEST_PY_RC=1 FRR_TEST_SVC_RC=1 gen "$BASE/e_bad.db"; then ok "failed service start returned non-zero"; else bad "expected non-zero on service failure"; fi
if [ "$(md5sum "$conf" | cut -d' ' -f1)" = "$GOOD_MD5" ]; then ok "rolled back frr.conf to lastgood"; else bad "failed to roll back frr.conf"; fi

echo "== G. Staged apply: delta vs reload vs restart =="
cat > "$BASE/g1.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.ospf=ospf
frr.ospf.enabled='1'
frr.ospf.router_id='10.99.0.1'
EOF
cat > "$BASE/g2.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.ospf=ospf
frr.ospf.enabled='1'
frr.ospf.router_id='10.99.0.9'
EOF
gen "$BASE/g1.db" >/dev/null
: > "$FRR_TEST_SVCLOG"
gen "$BASE/g2.db" >/dev/null
wantre "config-only change uses frr-reload.py" "^python3 .*--reload" "$FRR_TEST_SVCLOG"

echo "== H. A switch missing from UCI means the same to the form and the generator =="
# LuCI removes a switch from UCI when its value equals the form's default, so
# the default has to be what the generator assumes when the option is missing.
cat > "$BASE/h.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.bgp=bgp
frr.bgp.enabled='1'
frr.bgp.as='65001'
frr.n1=bgp_neighbor
frr.n1.address='10.99.0.2'
frr.n1.remote_as='65002'
frr.n1.activate='1'
frr.n2=bgp_neighbor
frr.n2.address='10.99.0.6'
frr.n2.remote_as='65003'
frr.bfd1=bfd
frr.bfd1.peer='10.99.0.2'
EOF
if gen "$BASE/h.db"; then ok "missing manual means managed by UCI"; else bad "generator failed: $(cat "$BASE/stderr.txt")"; fi
want    "neighbor with activate=1 is activated"   "  neighbor 10.99.0.2 activate" "$conf"
wantnot "neighbor without activate is not"        "  neighbor 10.99.0.6 activate" "$conf"
want    "missing disable_tcp_vty closes the VTYs" "-P 0"                          "$daemons"
wantnot "missing BFD enabled leaves the peer up"  "shutdown"                      "$conf"

FORM=$SRC/htdocs/luci-static/resources/view/frr/config.js
on_by_default=$(awk -v q="'" '
	/form\.Flag, / { split($0, part, q); name = ""; for (i in part) if (part[i] ~ /form\.Flag, $/) name = part[i + 1]; next }
	/^[[:space:]]*o = / { name = "" }
	index($0, "o.default = " q "1" q) && name != "" { print name }' "$FORM" | sort | tr '\n' ' ')
if [ "$on_by_default" = "disable_tcp_vty enabled " ]; then
	ok "only switches that are on when missing default to on in the form"
else
	bad "switches that default to on in the form: $on_by_default"
fi
want "the neighbor section uses addActiveNeighbor" "sub.handleAdd = addActiveNeighbor;" "$FORM"
want "activate is set after the parse, inside the save" \
	"return map.save(function() { map.data.set(conf, map.data.add(conf, type, name), 'activate', '1'); }, true);" "$FORM"

echo
printf 'Passed %d, Failed %d\n' "$pass" "$fail"
[ -n "${KEEP:-}" ] && echo "Workdir kept at $BASE (KEEP=1)"
if [ "$fail" = 0 ]; then
	echo "== ALL PASSED =="
	exit 0
else
	echo "== FAILED =="
	exit 1
fi
