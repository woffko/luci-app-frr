#!/bin/sh
# test-export.sh — offline regression suite for frr-uci-export
# Exercises config rendering, validation, injection rejection, BFD blocks,
# prefix-lists, manual-mode protection, staged reload/restart, and rollback,
# and the secret store of the rpcd backend if ucode is installed.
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

# The generator reads the secret store with ucode. Without it, this stands in:
# it prints one string of a flat JSON file.
REAL_UCODE=$(command -v "${UCODE:-ucode}" || true)
if [ -n "$REAL_UCODE" ]; then
	printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_UCODE" > "$BIN/ucode"
else
	cat > "$BIN/ucode" <<'UCEOF'
#!/bin/sh
awk -v k="\"$4\": \"" '{ i = index($0, k) } i { s = substr($0, i + length(k)); sub(/",?[[:space:]]*$/, "", s); printf "%s", s; exit }' "$3"
UCEOF
fi
chmod 0755 "$BIN/ucode"

cat > "$BIN/vtysh" <<'VTYEOF'
#!/bin/sh
if [ "${FRR_TEST_ECHOCONF:-0}" = 1 ]; then
	grep 'from-ref' "$3" | sed 's/^/line 9: % Unknown command[25]: /'
	exit 2
fi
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

if gen "$BASE/a.db" --check; then ok "--check: in sync"; else bad "--check: not in sync after an apply"; fi
sed "s/router-a/router-x/" "$BASE/a.db" > "$BASE/a2.db"
if gen "$BASE/a2.db" --check; then bad "--check misses a difference"; else ok "--check sees a difference"; fi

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
if [ "$on_by_default" = "disable_tcp_vty enabled preempt " ]; then
	ok "only switches that are on when missing default to on in the form"
else
	bad "switches that default to on in the form: $on_by_default"
fi
want "the neighbor section uses addActiveNeighbor" "sub.handleAdd = addActiveNeighbor;" "$FORM"
want "activate is set after the parse, inside the save" \
	"return map.save(function() { map.data.set(conf, map.data.add(conf, type, name), 'activate', '1'); }, true);" "$FORM"

echo "== I. Secrets follow their section =="
# LuCI files a secret under a random ID and keeps that ID in <option>_ref.
# uci shows an anonymous section by position, and LuCI knows it by an ID that
# changes with the position, so neither may decide whose secret it is.
cat > "$BASE/conf/secrets.json" <<'EOF'
{
  "00000000000000a1": "first-key",
  "00000000000000a2": "second-key",
  "00000000000000a3": "ospf-key",
  "00000000000000a4": "rip-key",
  "bgp:cfg0e8c6b": "stale-key",
  "bgp:peer1": "named-key"
}
EOF
cat > "$BASE/i.head" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.bgp=bgp
frr.bgp.enabled='1'
frr.bgp.as='65001'
EOF
cat "$BASE/i.head" - > "$BASE/i1.db" <<'EOF'
frr.@bgp_neighbor[0]=bgp_neighbor
frr.@bgp_neighbor[0].address='10.99.0.2'
frr.@bgp_neighbor[0].remote_as='65002'
frr.@bgp_neighbor[0].password_ref='00000000000000a1'
frr.@bgp_neighbor[1]=bgp_neighbor
frr.@bgp_neighbor[1].address='10.99.0.6'
frr.@bgp_neighbor[1].remote_as='65003'
frr.@bgp_neighbor[1].password_ref='00000000000000a2'
frr.peer1=bgp_neighbor
frr.peer1.address='10.99.0.10'
frr.peer1.remote_as='65004'
frr.peer2=bgp_neighbor
frr.peer2.address='10.99.0.14'
frr.peer2.remote_as='65005'
frr.peer2.password='plain-key'
frr.ospf=ospf
frr.ospf.enabled='1'
frr.@ospf_interface[0]=ospf_interface
frr.@ospf_interface[0].ifname='eth2'
frr.@ospf_interface[0].auth='md5'
frr.@ospf_interface[0].auth_key_ref='00000000000000a3'
frr.@ospf_interface[1]=ospf_interface
frr.@ospf_interface[1].ifname='eth3'
frr.@ospf_interface[1].cost='5'
frr.@ospf_interface[1].auth_key_ref='00000000000000ff'
frr.rip=rip
frr.rip.enabled='1'
frr.@rip_interface[0]=rip_interface
frr.@rip_interface[0].ifname='eth4'
frr.@rip_interface[0].auth_mode='md5'
frr.@rip_interface[0].auth_key_ref='00000000000000a4'
EOF
if gen "$BASE/i1.db"; then ok "generator exited 0"; else bad "generator failed: $(cat "$BASE/stderr.txt")"; fi
want "first neighbor has its password"            " neighbor 10.99.0.2 password first-key"      "$conf"
want "second neighbor has its password"           " neighbor 10.99.0.6 password second-key"     "$conf"
want "named section saved by 1.1.0-r1 still works" " neighbor 10.99.0.10 password named-key"    "$conf"
want "password as a UCI option still works"       " neighbor 10.99.0.14 password plain-key"     "$conf"
want "OSPF key"                                   " ip ospf message-digest-key 1 md5 ospf-key"  "$conf"
want "RIP key chain"                              "  key-string rip-key"                        "$conf"
want "key of an interface without authentication is not looked up" " ip ospf cost 5"            "$conf"

cat "$BASE/i.head" - > "$BASE/i2.db" <<'EOF'
frr.@bgp_neighbor[0]=bgp_neighbor
frr.@bgp_neighbor[0].address='10.99.0.6'
frr.@bgp_neighbor[0].remote_as='65003'
frr.@bgp_neighbor[0].password_ref='00000000000000a2'
frr.@bgp_neighbor[1]=bgp_neighbor
frr.@bgp_neighbor[1].address='10.99.0.18'
frr.@bgp_neighbor[1].remote_as='65006'
EOF
gen "$BASE/i2.db" || bad "generator failed: $(cat "$BASE/stderr.txt")"
want    "a neighbor that moved up keeps its password" " neighbor 10.99.0.6 password second-key" "$conf"
wantnot "a neighbor without a password gets none"     " neighbor 10.99.0.18 password"           "$conf"
wantnot "an entry under a volatile section ID is not used" "stale-key"                          "$conf"
gen "$BASE/i2.db" --preview
want    "preview masks a stored secret" " neighbor 10.99.0.6 password ********" "$BASE/stdout.txt"

BEFORE=$(md5sum "$conf" | cut -d' ' -f1)
sed 's/00000000000000a2/00000000000000ff/' "$BASE/i2.db" > "$BASE/i3.db"
if gen "$BASE/i3.db"; then bad "a missing secret was ignored"; else ok "a missing secret stops the export"; fi
want "the message names the neighbor" "bgp 10.99.0.6: the saved password is missing" "$BASE/stderr.txt"
if [ "$(md5sum "$conf" | cut -d' ' -f1)" = "$BEFORE" ]; then ok "config untouched after a missing secret"; else bad "config was overwritten"; fi

# A named section with all three forms: the reference wins, then the entry of
# 1.1.0-r1, then the UCI option. A lost reference never falls back to the others.
secret_db() { # <type> <mode option> <mode> <option> [ref]
	cat "$BASE/i.head"
	printf "frr.ospf=ospf\nfrr.ospf.enabled='1'\nfrr.rip=rip\nfrr.rip.enabled='1'\n"
	printf "frr.x1=%s\nfrr.x1.address='10.99.0.2'\nfrr.x1.remote_as='65002'\nfrr.x1.ifname='eth7'\n" "$1"
	printf "frr.x1.%s='%s'\nfrr.x1.%s='from-uci'\n" "$2" "$3" "$4"
	[ -z "${5:-}" ] || printf "frr.x1.%s_ref='%s'\n" "$4" "$5"
}
printf '{\n  "00000000000000a1": "from-ref",\n  "bgp:x1": "from-r1",\n  "ospf:x1": "from-r1",\n  "rip:x1": "from-r1"\n}\n' > "$BASE/conf/secrets.json"
while read -r type mopt mode opt; do
	secret_db "$type" "$mopt" "$mode" "$opt" 00000000000000a1 > "$BASE/s.db"
	gen "$BASE/s.db" --stdout
	want "$type $mode: the reference wins" "from-ref" "$BASE/stdout.txt"
	wantnot "$type $mode: nothing else is used" "from-r1" "$BASE/stdout.txt"
	gen "$BASE/s.db" --preview
	if grep -qF '********' "$BASE/stdout.txt" && ! grep -q "from-" "$BASE/stdout.txt"; then ok "$type $mode: the preview masks it"; else bad "$type $mode: the preview shows it"; fi
	FRR_TEST_ECHOCONF=1 gen "$BASE/s.db" --validate
	if grep -qE ' [*]{8}$' "$BASE/stderr.txt" && ! grep -q "from-ref" "$BASE/stderr.txt" "$BASE/export.log"; then ok "$type $mode: a refused line masks it"; else bad "$type $mode: a refused line shows it"; fi
	secret_db "$type" "$mopt" "$mode" "$opt" > "$BASE/s.db"
	gen "$BASE/s.db" --stdout
	want "$type $mode: an entry of 1.1.0-r1 comes before the UCI option" "from-r1" "$BASE/stdout.txt"
	secret_db "$type" "$mopt" "$mode" "$opt" 00000000000000ff > "$BASE/s.db"
	if gen "$BASE/s.db" --stdout; then bad "$type $mode: a missing secret was ignored"; else ok "$type $mode: a missing secret stops the export"; fi
	if grep -q "from-" "$BASE/stderr.txt"; then bad "$type $mode: the message shows a secret"; else ok "$type $mode: the message shows no secret"; fi
done <<'EOF'
bgp_neighbor activate 1 password
ospf_interface auth simple auth_key
ospf_interface auth md5 auth_key
rip_interface auth_mode text auth_key
rip_interface auth_mode md5 auth_key
EOF

# The form, the backend and the package have to agree on the names.
APIJS=$SRC/htdocs/luci-static/resources/view/frr/api.js
if [ "$(sed -n "/method: 'set_secret'/,/expect/s/.*params: //p" "$APIJS")" = "['value']," ]; then ok "the form sends the value only"; else bad "parameters of set_secret"; fi
ACL=$SRC/root/usr/share/rpcd/acl.d/luci-app-frr.json
want "the form stages the reference the backend gave" "uci.set('frr', section_id, refOpt, res.id);" "$FORM"
if [ "$(grep -c 'section.map.afterParse.push(function() {' "$FORM")" = 2 ]; then ok "a refused save stages no secret and no Clear"; else bad "secret fields write before the form is known to be valid"; fi
want "Clear switches an entry of 1.1.0-r1 off"          "uci.set('frr', section_id, refOpt, 'none');"        "$FORM"
want "an entry of an anonymous section is not in use"  "{})['.anonymous'];"                                 "$FORM"
want "a failed set_secret stops the save"               "throw new Error((res && res.error)"                 "$FORM"
want "the secret field hides its value"                 "o.password = true;"                                 "$FORM"
want "the form knows the limit of bgpd"                 "secretMap, null, function() { return 80; });"       "$FORM"
want "the form knows the limit of ripd"                 "'auth_mode') === 'text' ? 16 : 128;"                "$FORM"
want "the map saves through bindApply"                  "api.bindApply(m);"                                  "$FORM"
if [ "$(grep -c "uci.unset('frr', section_id, uciOpt);" "$FORM")" = 2 ]; then ok "a new secret and Clear both remove a plain UCI password"; else bad "a plain UCI password stays in UCI"; fi
want "every save starts with an empty queue"            "m.afterParse = [];"                                 "$APIJS"
want "secrets are staged only after all of them are stored" "stage.forEach(function(f) { f(); });" "$APIJS"
if [ "$(grep -c '^				return function() {$' "$FORM")" = 2 ]; then ok "a failed save leaves no password and no Clear behind"; else bad "secret fields stage before every secret is stored"; fi
want "a failed secret_status is noticed"                "reject: true"                                       "$APIJS"
if [ "$(grep -o "addSecretField(sub, '[a-z]*', '[a-z_]*'" "$FORM" | cut -d"'" -f2,4 | tr '\n' ' ')" = "ospf'auth_key bgp'password rip'auth_key " ]; then ok "the form and the generator name old entries alike"; else bad "names of old entries"; fi
if sed '/"write"/,$d' "$ACL" | grep -qE '"(apply|adopt_manual)"'; then bad "read access may apply"; else ok "read access cannot apply"; fi
if [ "$(grep '"uci"' "$ACL" | sort -u | tr -d '[:space:]')" = '"uci":["frr"],' ]; then ok "access to UCI is limited to frr"; else bad "ACL opens other UCI configs"; fi
want "sysupgrade keeps the store" "/etc/frr/luci-secrets.json" "$SRC/root/lib/upgrade/keep.d/luci-app-frr"
if sed '/"write"/,$d' "$ACL" | grep -q '"set_secret"'; then bad "read access may set secrets"; else ok "read access cannot set secrets"; fi
if sed -n '/"write"/,$p' "$ACL" | grep -q '"set_secret"'; then ok "write access may set secrets"; else bad "set_secret is missing from the ACL"; fi

# vtysh repeats the line it refuses. Neither that nor a temp file may keep a secret.
secret_db rip_interface auth_mode text auth_key 00000000000000a1 > "$BASE/s.db"
gen "$BASE/s.db" --stdout
want "FRR's command for a RIP text key" " ip rip authentication string from-ref" "$BASE/stdout.txt"
mkdir "$BASE/tmp"
FRR_TEST_ECHOCONF=1 TMPDIR=$BASE/tmp gen "$BASE/s.db" --validate && bad "a refused line was accepted"
want    "the refused line is shown"  "ip rip authentication string ********" "$BASE/stderr.txt"
if grep -q "from-ref" "$BASE/stderr.txt" "$BASE/export.log"; then bad "the refused line shows the secret"; else ok "its secret is masked"; fi
secret_db bgp_neighbor activate 1 password 00000000000000ff > "$BASE/s.db"
TMPDIR=$BASE/tmp gen "$BASE/s.db" --validate
TMPDIR=$BASE/tmp gen "$BASE/s.db" --check
if [ -z "$(ls "$BASE/tmp")" ]; then ok "no temp files left behind"; else bad "left behind: $(ls "$BASE/tmp")"; fi
secret_db bgp_neighbor activate 1 password | sed "s/from-uci/$(printf '%081d' 0)/; s/x1/x2/" > "$BASE/s.db"
if gen "$BASE/s.db" --stdout; then bad "accepted a BGP password of 81 characters"; else ok "rejected a BGP password bgpd would refuse"; fi
secret_db rip_interface auth_mode text auth_key | sed "s/from-uci/$(printf '%017d' 0)/; s/x1/x2/" > "$BASE/s.db"
if gen "$BASE/s.db" --stdout; then bad "accepted a RIP text key of 17 characters"; else ok "rejected a RIP text key ripd would refuse"; fi
while read -r type mopt mode opt len; do
	secret_db "$type" "$mopt" "$mode" "$opt" | sed "s/from-uci/$(printf "%0${len}d" 0)/; s/x1/x2/" > "$BASE/s.db"
	if gen "$BASE/s.db" --stdout && grep -q " $(printf "%0${len}d" 0)\$" "$BASE/stdout.txt"; then ok "$type $mode: $len characters are accepted"; else bad "$type $mode: $len characters refused"; fi
done <<'EOT'
bgp_neighbor activate 1 password 80
ospf_interface auth simple auth_key 128
ospf_interface auth md5 auth_key 128
rip_interface auth_mode text auth_key 16
rip_interface auth_mode md5 auth_key 128
EOT
secret_db rip_interface auth_mode md5 auth_key 00000000000000ff | sed '/ifname/d' > "$BASE/s.db"
if gen "$BASE/s.db" --stdout; then ok "an unfinished RIP section stops nothing"; else bad "an unfinished RIP section stops the export"; fi
secret_db bgp_neighbor activate 1 password none > "$BASE/s.db"
if gen "$BASE/s.db" --stdout; then ok "reference none does not stop the export"; else bad "reference none stops the export: $(cat "$BASE/stderr.txt")"; fi
wantnot "reference none means no password" " password " "$BASE/stdout.txt"

echo "== J. VRRP version and preempt =="
cat > "$BASE/j.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.v1=vrrp
frr.v1.ifname='eth5'
frr.v1.vrid='5'
frr.v1.version='2'
frr.v1.preempt='0'
frr.v2=vrrp
frr.v2.ifname='eth6'
frr.v2.vrid='6'
frr.v2.priority='150'
EOF
if gen "$BASE/j.db"; then ok "generator exited 0"; else bad "generator failed: $(cat "$BASE/stderr.txt")"; fi
vrrp_lines() { sed -n 's/^ \(.*vrrp .*\)$/\1/p' "$conf" | tr '\n' ';'; }
if [ "$(vrrp_lines)" = "vrrp 5 version 2;no vrrp 5 preempt;vrrp 6 version 3;vrrp 6 priority 150;" ]; then
	ok "version 2 and no preemption are written, the defaults are version 3 and preemption"
else
	bad "unexpected VRRP lines: $(vrrp_lines)"
fi
sed "s/^frr.v1.version=.*/frr.v1.version='4'/" "$BASE/j.db" > "$BASE/j2.db"
if gen "$BASE/j2.db" --stdout; then bad "accepted VRRP version 4"; else ok "rejected VRRP version 4"; fi

echo "== K. The form offers every log level and starts from the generator's default =="
levels=$(sed -n "/'log_level'/,/o.default/s/.*\[\(.*\)\].*/\1/p" "$FORM" | tr -d "',")
if [ "$levels" = "emergencies alerts critical errors warnings notifications informational debugging" ]; then ok "all eight levels"; else bad "levels in the form: $levels"; fi
for l in $levels; do
	printf "frr.global=frr\nfrr.global.enabled='1'\nfrr.global.log_level='%s'\n" "$l" > "$BASE/k.db"
	gen "$BASE/k.db" --stdout && grep -qx "log syslog $l" "$BASE/stdout.txt" || bad "generator refused log level $l"
done
printf "frr.global=frr\nfrr.global.enabled='1'\n" > "$BASE/k.db"
gen "$BASE/k.db" --stdout
formdef=$(sed -n "/'log_level'/,/o.default/s/.*o.default = '\(.*\)';/\1/p" "$FORM")
want "a missing log level means $formdef to both" "log syslog $formdef" "$BASE/stdout.txt"

echo "== L. Secret store of the rpcd backend =="
if [ -n "$REAL_UCODE" ]; then
	R=$BASE/root
	mkdir -p "$R/etc/frr" "$R/etc/config" "$R/tmp/.uci" "$R/var/run/rpcd/uci-1" "$R/var/run/rpcd/snapshot-files" "$BASE/lib"
	printf '#!/bin/sh\nexit "${FRR_TEST_EXPORT_RC:-0}"\n' > "$R/export"
	chmod 0755 "$R/export"
	sed "s#'/tmp/#'$R/tmp/#g; s#'/etc/#'$R/etc/#g; s#'/var/run/#'$R/var/run/#g; s#'/usr/sbin/frr-uci-export'#'$R/export'#" \
		"$SRC/root/usr/share/rpcd/ucode/luci.frr.uc" > "$BASE/backend.uc"
	cat > "$BASE/lib/uci.uc" <<EOF
import { readfile } from 'fs';
export function cursor() {
	return { get: function(conf, sid, opt) {
		for (let sec in split(readfile('$R/etc/config/' + conf), 'config '))
			if (index(sec, "'" + sid + "'\\n") > 0)
				return opt ? match(sec, regexp('option ' + opt + " '([^']*)'"))?.[1] : 'section';
	} };
};
EOF
	cat > "$BASE/call.uc" <<'EOF'
let m = loadfile(ARGV[0])()['luci.frr'][ARGV[1]];
let res = m.call({ args: json(ARGV[2] || '{}') });
print(ARGV[3] ? res[ARGV[3]] : sprintf('%J', res), '\n');
EOF
	rpc()   { "$REAL_UCODE" -L "$BASE/lib" "$BASE/call.uc" "$BASE/backend.uc" "$@" 2>&1; }
	store() { "$REAL_UCODE" -e 'import { readfile } from "fs"; print(join(" ", sort(values(json(readfile(ARGV[0]))))))' "$R/etc/frr/luci-secrets.json"; }
	is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 -- expected [$3], got [$2]"; fi; }
	printf '{ "bgp:cfg0e8c6b": "volatile", "bgp:peer1": "named", "ospf:gone": "gone" }\n' > "$R/etc/frr/luci-secrets.json"

	a=$(rpc set_secret '{"value":"committed"}' id)
	b=$(rpc set_secret '{"value":"unused"}' id)
	c=$(rpc set_secret '{"value":"staged-luci"}' id)
	d=$(rpc set_secret '{"value":"staged-cli"}' id)
	e=$(rpc set_secret '{"value":"rollback"}' id)
	case "$a$b" in *[!0-9a-f]*) bad "secret ID is not hex: $a $b" ;; ????????????????????????????????) ok "secret IDs are 16 hex digits" ;; *) bad "secret ID length: $a $b" ;; esac
	if [ "$a" != "$b" ]; then ok "every secret gets an ID of its own"; else bad "the same ID twice"; fi
	is "only root can read the store" "$(ls -l "$R/etc/frr/luci-secrets.json" | cut -c1-10)" "-rw-------"
	case "$(rpc set_secret '{"value":"has space"}')" in *'"ok": false'*) ok "rejected a secret with a space" ;; *) bad "accepted a secret with a space" ;; esac
	case "$(rpc secret_status)" in *committed*|*named*) bad "secret_status shows secrets" ;; *"$a"*) ok "secret_status shows IDs only" ;; *) bad "secret_status lacks an ID" ;; esac
	all="committed gone named rollback staged-cli staged-luci unused volatile"
	res=$(trap '' XFSZ; ulimit -f 0; rpc set_secret '{"value":"lost"}')
	case "$res" in *'"ok": false'*) ok "a full disk is reported" ;; *) bad "a full disk was not reported: $res" ;; esac
	is "a full disk leaves the store alone" "$(store)" "$all"
	is "a full disk leaves no temp file" "$(ls -A "$R/etc/frr")" "luci-secrets.json"
	case "$(rpc set_secret "{\"value\":\"$(printf '%0129d' 0)\"}")$(rpc set_secret '{"value":"a\u0001b"}')" in *true*) bad "accepted a secret of 129 characters or with a control character" ;; *) ok "rejected 129 characters and a control character" ;; esac

	conf_with() { printf "config frr 'global'\n\nconfig bgp_neighbor 'peer1'\n\toption address '10.99.0.2'\n%s\nconfig bgp_neighbor\n\toption password_ref '%s'\n" "$1" "$a" > "$R/etc/config/frr"; }
	conf_with ""
	printf "frr.cfg0f8c6b.password_ref='%s'\n" "$c" > "$R/var/run/rpcd/uci-1/frr"
	printf "frr.cfg0f8c6b.password_ref='%s'\n" "$d" > "$R/tmp/.uci/frr"
	printf "config bgp_neighbor\n\toption password_ref '%s'\n" "$e" > "$R/var/run/rpcd/snapshot-files/frr"
	FRR_TEST_EXPORT_RC=1 rpc apply > /dev/null
	is "a failed apply deletes nothing" "$(store)" "$all"
	rpc apply > /dev/null
	is "an apply deletes only what nothing refers to" "$(store)" "committed named rollback staged-cli staged-luci"
	# one process, as in rpcd: a secret that another session has not staged yet
	printf '%s\n' 'let m = loadfile(ARGV[0])()["luci.frr"]; let r = m.set_secret.call({ args: { value: "fresh" } }); m.apply.call({ args: {} });' > "$BASE/fresh.uc"
	"$REAL_UCODE" -L "$BASE/lib" "$BASE/fresh.uc" "$BASE/backend.uc"
	is "a fresh secret survives an apply of another session" "$(store)" "committed fresh named rollback staged-cli staged-luci"
	rpc apply > /dev/null
	conf_with "	option password_ref 'none'"
	rpc apply > /dev/null
	is "a cleared old entry stays while a rollback may need it" "$(store)" "committed named rollback staged-cli staged-luci"
	rm -f "$R/var/run/rpcd/uci-1/frr" "$R/tmp/.uci/frr" "$R/var/run/rpcd/snapshot-files/frr"
	rpc apply > /dev/null
	is "reverted secrets and the cleared entry go with the next apply" "$(store)" "committed"
	cp "$R/etc/frr/luci-secrets.json" "$BASE/keep.json"
	printf '{ "bgp:peer1": "deleted", "ospf:lan": "cleared", "ospf:wan": "in-use", "rip:lan": "other" }\n' > "$R/etc/frr/luci-secrets.json"
	printf "config bgp_neighbor 'broken\n\toption description 'my peer1 and lan'\n" > "$R/etc/config/frr"
	rpc apply > /dev/null
	is "a config with a syntax error deletes no old entry it mentions" "$(store)" "cleared deleted other"
	printf '{ "bgp:peer1": "deleted", "ospf:lan": "cleared", "ospf:wan": "in-use", "rip:lan": "other" }\n' > "$R/etc/frr/luci-secrets.json"
	printf "config frr 'global'\n\nconfig bgp_neighbor 'peer10'\n\nconfig ospf_interface 'lan'\n\toption auth_key_ref 'none'\n\nconfig ospf_interface 'wan'\n" > "$R/etc/config/frr"
	rpc apply > /dev/null
	is "old entries go with their section or when they are replaced" "$(store)" "in-use"
	cp "$BASE/keep.json" "$R/etc/frr/luci-secrets.json"; conf_with ""
	mv "$R/etc/config/frr" "$R/etc/config/frr.away"
	rpc apply > /dev/null
	is "nothing is deleted without a config to compare with" "$(store)" "committed"
else
	echo "  skip  ucode is not installed (set UCODE=/path/to/ucode)"
fi

echo "== M. Stored interfaces stay in the form when links are down =="
want "form collects stored interfaces from UCI" "uci.sections('frr', null, function(sec) {" "$FORM"
for opt in ifname interface interfaces passive_interface; do
	want "form preserves stored $opt" "sec.$opt || []" "$FORM"
done
want "form preserves stored babel network interfaces" "sec['.type'] === 'babel' ? (sec.network || []) : []" "$FORM"

echo "== N. Raw Config preserves repeated lines =="
want "raw lines DynamicList enables allowduplicates" "o.allowduplicates = true;" "$FORM"
cat > "$BASE/n_raw.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.r1=raw
frr.r1.enabled='1'
frr.r1.lines='route-map RM permit 10' ' set community 65001:1' 'route-map RM permit 20' ' set community 65001:1'
EOF
gen "$BASE/n_raw.db" --stdout || bad "raw repeated lines export failed"
if [ "$(grep -cF ' set community 65001:1' "$BASE/stdout.txt")" = 2 ]; then
	ok "generator preserves repeated raw lines"
else
	bad "expected 2 copies of repeated raw line"
fi

echo "== O. BGP graceful restart syntax =="
cat > "$BASE/o_gr.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.bgp=bgp
frr.bgp.enabled='1'
frr.bgp.as='65001'
frr.bgp.gr='1'
frr.bgp.gr_period='120'
EOF
gen "$BASE/o_gr.db" --stdout || bad "BGP graceful restart export failed"
if grep -qxF " bgp graceful-restart" "$BASE/stdout.txt"; then ok "BGP graceful-restart emitted"; else bad "BGP graceful-restart line missing"; fi
want    "BGP graceful-restart restart-time emitted" " bgp graceful-restart restart-time 120" "$BASE/stdout.txt"
wantnot "legacy graceful-restart period omitted"    " graceful-restart period"               "$BASE/stdout.txt"

echo "== P. PIM and PIMv6 static RP syntax =="
cat > "$BASE/p_pim.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.pim=pim
frr.pim.enabled='1'
frr.pim.rp_address='10.99.0.1'
frr.pim6=pim6
frr.pim6.enabled='1'
frr.pim6.rp_address='fd99::1'
EOF
gen "$BASE/p_pim.db" --stdout || bad "PIM/PIM6 RP export failed"
want    "PIM static RP uses rp command"    " rp 10.99.0.1 224.0.0.0/4" "$BASE/stdout.txt"
want    "PIMv6 static RP uses rp command"  " rp fd99::1 ff00::/8" "$BASE/stdout.txt"
wantnot "legacy rp-address command omitted" " rp-address " "$BASE/stdout.txt"

echo "== Q. RIP allow-ecmp syntax and 1-16 bound =="
cat > "$BASE/q_rip.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.rip=rip
frr.rip.enabled='1'
frr.rip.maxpath='4'
EOF
gen "$BASE/q_rip.db" --stdout || bad "RIP allow-ecmp 4 export failed"
want    "RIP emits allow-ecmp 4"            " allow-ecmp 4"    "$BASE/stdout.txt"
wantnot "RIP omits invalid maximum-paths"   " maximum-paths "  "$BASE/stdout.txt"
sed "s/'4'/'16'/" "$BASE/q_rip.db" > "$BASE/q_rip16.db"
if gen "$BASE/q_rip16.db" --stdout; then ok "RIP accepts maxpath 16"; else bad "RIP refused maxpath 16"; fi
sed "s/'4'/'17'/" "$BASE/q_rip.db" > "$BASE/q_rip17.db"
if gen "$BASE/q_rip17.db" --stdout; then bad "RIP accepted maxpath 17"; else ok "RIP rejected maxpath 17"; fi
if sed -n "/'rip', 'rip'/,/'ripng'/p" "$FORM" | grep -A1 "'maxpath'" | grep -q "intRange(1, 16)"; then
	ok "form bounds RIP maxpath to 1-16"
else
	bad "form RIP maxpath is not intRange(1, 16)"
fi

echo "== R. EIGRP AS number, passive-interface default, no distance, and 5-metric redistribute =="
cat > "$BASE/r_eigrp.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.eigrp=eigrp
frr.eigrp.enabled='1'
frr.eigrp.name='100'
frr.eigrp.network='10.99.0.0/30'
frr.eigrp.passive_interface='default' 'eth2'
frr.eigrp.distance='90'
frr.eigrp.variance='2'
frr.eigrp.redistribute='connected' 'static:10000,100,255,1,1500'
EOF
if gen "$BASE/r_eigrp.db" --stdout; then ok "valid EIGRP config exported"; else bad "valid EIGRP export failed: $(cat "$BASE/stderr.txt")"; fi
want    "EIGRP numeric AS emitted"          "router eigrp 100"                              "$BASE/stdout.txt"
want    "EIGRP real passive interface kept" " passive-interface eth2"                       "$BASE/stdout.txt"
wantnot "EIGRP stored default skipped"      " passive-interface default"                    "$BASE/stdout.txt"
wantnot "EIGRP distance not emitted"        " distance 90"                                  "$BASE/stdout.txt"
want    "EIGRP redistribute without metric" " redistribute connected"                       "$BASE/stdout.txt"
want    "EIGRP redistribute with 5 metrics" " redistribute static metric 10000 100 255 1 1500" "$BASE/stdout.txt"

sed "s/frr.eigrp.name='100'/frr.eigrp.name='core'/" "$BASE/r_eigrp.db" > "$BASE/r_eigrp_badname.db"
if gen "$BASE/r_eigrp_badname.db" --stdout; then bad "accepted non-numeric EIGRP AS"; else ok "rejected non-numeric EIGRP AS"; fi
sed "s/frr.eigrp.name='100'/frr.eigrp.name='65536'/" "$BASE/r_eigrp.db" > "$BASE/r_eigrp_bigas.db"
if gen "$BASE/r_eigrp_bigas.db" --stdout; then bad "accepted EIGRP AS 65536"; else ok "rejected EIGRP AS 65536"; fi
sed "s/static:10000,100,255,1,1500/static:10/" "$BASE/r_eigrp.db" > "$BASE/r_eigrp_badmet.db"
if gen "$BASE/r_eigrp_badmet.db" --stdout; then bad "accepted single-number EIGRP metric"; else ok "rejected single-number EIGRP metric"; fi
sed "s/static:10000,100,255,1,1500/static:10000,100,255,1,1500:RM/" "$BASE/r_eigrp.db" > "$BASE/r_eigrp_badrm.db"
if gen "$BASE/r_eigrp_badrm.db" --stdout; then bad "accepted route-map on EIGRP redistribute"; else ok "rejected route-map on EIGRP redistribute"; fi

if sed -n "/'eigrp', 'eigrp'/,/'babel'/p" "$FORM" | grep -q "'distance'"; then
	bad "form still contains EIGRP distance field"
else
	ok "form removed EIGRP distance field"
fi
if sed -n "/'eigrp', 'eigrp'/,/'babel'/p" "$FORM" | grep -q "default (all interfaces)"; then
	bad "form still offers passive-interface default"
else
	ok "form removed passive-interface default choice"
fi
if sed -n "/'eigrp', 'eigrp'/,/'babel'/p" "$FORM" | grep -A1 "'name'" | grep -q "intRange(1, 65535)"; then
	ok "form validates EIGRP AS 1-65535"
else
	bad "form EIGRP AS validator is not intRange(1, 65535)"
fi

echo "== S. IS-IS level-2-only, metric-style transition, and family/level redistribute =="
# LuCI hands the stored value to cfgvalue() as the second argument. An override that
# drops it shows an empty field, and the next save deletes the option.
wantnot "form does not hide stored values from LuCI" "prototype.cfgvalue.call(this, sid)" "$FORM"
cat > "$BASE/s_isis.db" <<'EOF'
frr.global=frr
frr.global.enabled='1'
frr.global.manual='0'
frr.isis=isis
frr.isis.enabled='1'
frr.isis.name='CORE'
frr.isis.net='49.0001.0000.0000.0001.00'
frr.isis.is_type='level-2'
frr.isis.metric_style='both'
frr.isis.redistribute='connected' 'ospf:20:RM4' 'ospf6:30' 'ripng' 'eigrp' 'rip:10'
frr.ii1=isis_interface
frr.ii1.ifname='eth2'
frr.ii1.area_tag='CORE'
frr.ii1.circuit_type='level-2'
EOF
if gen "$BASE/s_isis.db" --stdout; then ok "IS-IS level-2 + transition + redistribute exported"; else bad "IS-IS export failed: $(cat "$BASE/stderr.txt")"; fi
want    "is-type level-2 written as level-2-only"         " is-type level-2-only"                            "$BASE/stdout.txt"
want    "circuit-type level-2 written as level-2-only"    " isis circuit-type level-2-only"                  "$BASE/stdout.txt"
want    "metric-style both written as transition"         " metric-style transition"                         "$BASE/stdout.txt"
want    "connected emits ipv4 level-2"                    " redistribute ipv4 connected level-2"             "$BASE/stdout.txt"
want    "connected emits ipv6 level-2"                    " redistribute ipv6 connected level-2"             "$BASE/stdout.txt"
want    "ospf emits ipv4 level-2 with metric + route-map" " redistribute ipv4 ospf level-2 metric 20 route-map RM4" "$BASE/stdout.txt"
wantnot "ospf does not emit ipv6"                         " redistribute ipv6 ospf "                         "$BASE/stdout.txt"
want    "ospf6 emits ipv6 level-2 with metric"            " redistribute ipv6 ospf6 level-2 metric 30"       "$BASE/stdout.txt"
wantnot "ospf6 does not emit ipv4"                        " redistribute ipv4 ospf6 "                        "$BASE/stdout.txt"
want    "ripng emits ipv6 level-2"                        " redistribute ipv6 ripng level-2"                 "$BASE/stdout.txt"
wantnot "ripng does not emit ipv4"                        " redistribute ipv4 ripng "                        "$BASE/stdout.txt"
want    "eigrp emits ipv4 level-2"                        " redistribute ipv4 eigrp level-2"                 "$BASE/stdout.txt"
wantnot "eigrp does not emit ipv6"                        " redistribute ipv6 eigrp "                        "$BASE/stdout.txt"
want    "rip emits ipv4 level-2 with metric"              " redistribute ipv4 rip level-2 metric 10"         "$BASE/stdout.txt"
wantnot "rip does not emit ipv6"                          " redistribute ipv6 rip "                          "$BASE/stdout.txt"
wantnot "level-2 does not emit level-1"                   " level-1"                                         "$BASE/stdout.txt"

sed "s/is_type='level-2'/is_type='level-1-2'/" "$BASE/s_isis.db" > "$BASE/s_isis12.db"
gen "$BASE/s_isis12.db" --stdout || bad "IS-IS level-1-2 export failed"
want "level-1-2 emits connected ipv4 level-1" " redistribute ipv4 connected level-1" "$BASE/stdout.txt"
want "level-1-2 emits connected ipv4 level-2" " redistribute ipv4 connected level-2" "$BASE/stdout.txt"
want "level-1-2 emits connected ipv6 level-1" " redistribute ipv6 connected level-1" "$BASE/stdout.txt"
want "level-1-2 emits connected ipv6 level-2" " redistribute ipv6 connected level-2" "$BASE/stdout.txt"

sed "s/is_type='level-2'/is_type='level-1'/" "$BASE/s_isis.db" > "$BASE/s_isis1.db"
gen "$BASE/s_isis1.db" --stdout || bad "IS-IS level-1 export failed"
want    "level-1 emits connected ipv4 level-1" " redistribute ipv4 connected level-1" "$BASE/stdout.txt"
if grep "^ redistribute" "$BASE/stdout.txt" | grep -q "level-2"; then bad "level-1 emits level-2 redistribution"; else ok "level-1 emits no level-2 redistribution"; fi

sed "/^frr.isis.is_type=/d" "$BASE/s_isis.db" > "$BASE/s_isis0.db"
gen "$BASE/s_isis0.db" --stdout || bad "IS-IS export without is_type failed"
want "missing is_type emits level-1" " redistribute ipv4 connected level-1" "$BASE/stdout.txt"
want "missing is_type emits level-2" " redistribute ipv4 connected level-2" "$BASE/stdout.txt"

sed "s/is_type='level-2'/is_type='level-2-only'/; s/metric_style='both'/metric_style='transition'/; s/circuit_type='level-2'/circuit_type='level-2-only'/" "$BASE/s_isis.db" > "$BASE/s_isis_frrvals.db"
if gen "$BASE/s_isis_frrvals.db" --stdout; then ok "stored FRR values level-2-only and transition accepted"; else bad "refused level-2-only/transition"; fi
wantnot "level-2-only does not emit level-1" " level-1" "$BASE/stdout.txt"

sed "s/frr.isis.redistribute=.*/frr.isis.redistribute='isis'/" "$BASE/s_isis.db" > "$BASE/s_isis_bad.db"
if gen "$BASE/s_isis_bad.db" --stdout; then bad "accepted isis redistributing isis"; else ok "rejected isis redistributing isis"; fi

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
