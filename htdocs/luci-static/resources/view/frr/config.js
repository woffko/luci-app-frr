'use strict';
'require view';
'require form';
'require uci';
'require ui';
'require view.frr.api as api';

/* ---------- validation ---------- */
var OCT = '(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)';
var RE4 = new RegExp('^(?:' + OCT + '\\.){3}' + OCT + '$');
var RE4C = new RegExp('^(?:' + OCT + '\\.){3}' + OCT + '/(?:3[0-2]|[12]?\\d)$');
var REH16 = /^[0-9a-fA-F]{1,4}$/;
var RE_IDENT = /^[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}$/;
var RE_IFACE = /^[A-Za-z0-9_.:@-]{1,32}$/;

function intRange(min, max) {
	return function(sid, val) {
		if (val === '') return true;
		if (!/^\d+$/.test(val) || Number(val) < min || Number(val) > max)
			return _('Must be an integer between %d and %d').format(min, max);
		return true;
	};
}

function v4(v) { return RE4.test(v); }
function v4c(v) { return RE4C.test(v); }
function hexgrp(x) { return REH16.test(x); }

function v6(v) {
	if (!v || v.indexOf(':') < 0) return false;
	if (v.indexOf('::') !== v.lastIndexOf('::')) return false;
	var halves = v.split('::');
	if (halves.length === 2) {
		var l = halves[0] ? halves[0].split(':') : [];
		var r = halves[1] ? halves[1].split(':') : [];
		return l.every(hexgrp) && r.every(hexgrp) && (l.length + r.length) <= 7;
	}
	var all = v.split(':');
	return all.length === 8 && all.every(hexgrp);
}

function v6c(v) {
	var p = v.split('/');
	if (p.length !== 2 || !/^\d{1,3}$/.test(p[1]) || Number(p[1]) > 128) return false;
	return v6(p[0]);
}

function v46(v) { return v4(v) || v6(v); }
function area(v) { return (/^\d+$/.test(v) && Number(v) <= 4294967295) || v4(v); }

function validIdent(sid, val) {
	if (val === '') return true;
	return RE_IDENT.test(val) || _('Invalid identifier (allowed: A-Z, a-z, 0-9, _ . : -)');
}

function validDesc(sid, val) {
	if (val === '') return true;
	if (/[\r\n\x00-\x1f\x7f]/.test(val)) return _('Control characters and line breaks are not allowed');
	if (val.charAt(0) === '!') return _('Description cannot start with "!"');
	if (val.length > 80) return _('Maximum 80 characters');
	return true;
}

function validSecret(maxLength) {
	return function(sid, val) {
		if (val === '') return true;
		if (/[\x00-\x20\x7f]/.test(val)) return _('Secret cannot contain whitespace or control characters');
		var max = maxLength.call(this, sid);
		if (new Blob([ val ]).size > max) return _('Maximum %d characters').format(max);
		return true;
	};
}

var REDIST_SRC = {
	ospf:  'babel bgp connected eigrp isis kernel local nhrp openfabric ospf rip static',
	rip:   'babel bgp connected eigrp isis kernel local nhrp openfabric ospf static table',
	ripng: 'babel bgp connected isis kernel local nhrp openfabric ospf6 static table table-direct',
	eigrp: 'babel bgp connected isis kernel local nhrp openfabric ospf rip static table',
	isis:  'babel bgp connected eigrp kernel local nhrp openfabric ospf ospf6 rip ripng static'
};
var REDIST_UNION = 'babel bgp connected eigrp isis kernel local nhrp openfabric ospf ospf6 ' +
	'rip ripng static table table-direct';
var REDIST_RE = {};

function redistValidator(proto) {
	if (!REDIST_RE[proto]) {
		var src = REDIST_SRC[proto] || REDIST_UNION;
		if (proto === 'eigrp')
			REDIST_RE[proto] = new RegExp('^(' + src.split(' ').join('|') +
				')(?::\\d{1,10}(?:,\\d{1,10}){4})?$');
		else if (proto === 'isis')
			REDIST_RE[proto] = new RegExp('^(' + src.split(' ').join('|') +
				')(?::\\d{1,10}(?::[A-Za-z0-9_.-]+)?)?$');
		else
			REDIST_RE[proto] = new RegExp('^(' + src.split(' ').join('|') +
				')(:(?:\\d{1,10}|\\d+(?:,\\d+){1,4})(:[A-Za-z0-9_.-]+)?)?$');
	}
	var re = REDIST_RE[proto];
	return function(sid, val) {
		if (val === '') return true;
		if (proto === 'eigrp')
			return re.test(val) || _('Format: protocol[:b,d,r,l,mtu]');
		return re.test(val) || _('Format: protocol[:metric[:route-map]]');
	};
}

/* A stored value that was allowed before must not block saving. */
function keepStored(check) {
	return function(sid, val) { return val === uci.get('frr', sid, this.option) || check.call(this, sid, val); };
}

function free(o) { o.optional = true; return o; }
function freeKeep(o) { o.optional = true; o.retain = true; return o; }

/* LuCI does not store a Flag whose value equals its default, and frr-uci-export
 * reads a missing option as off unless it says otherwise. A default of '1' is
 * therefore right only where the generator takes a missing option as on
 * (disable_tcp_vty, a BFD peer's enabled, preempt of VRRP). */

/* Add a BGP neighbor that is activated from the start. The section is created
 * after the form was parsed: parsing drops options of a section not rendered
 * yet, and a parse that fails then leaves no section behind. */
function addActiveNeighbor(ev, name) {
	var map = this.map, conf = this.uciconfig || map.config, type = this.sectiontype;
	return map.save(function() { map.data.set(conf, map.data.add(conf, type, name), 'activate', '1'); }, true);
}

/* Write-only secret field: never fetches or displays existing secrets in the browser.
 *
 * The option <uciOpt>_ref holds the random ID of the secret in the store. A new
 * secret gets a new ID, so it is staged, applied and reverted together with the
 * other changes, and it goes with its section. The backend deletes secrets that
 * are no longer in use once the changes are applied. */
function addSecretField(section, prefix, uciOpt, title, desc, secretMap, dependsList, maxLength) {
	var refOpt = uciOpt + '_ref';

	/* Is there an entry 1.1.0-r1 saved under the section ID? It is in use only if
	 * the section has a name of its own, and the reference "none" switches it off. */
	function oldEntry(section_id) {
		return secretMap[prefix + ':' + section_id] && !(uci.get('frr', section_id) || {})['.anonymous'];
	}

	var o = freeKeep(section.option(form.Value, '_sec_' + uciOpt, title, desc));
	o.password = true;
	o.validate = validSecret(maxLength);
	if (dependsList) {
		dependsList.forEach(function(dep) { o.depends(dep[0], dep[1]); });
	}
	o.cfgvalue = function() {
		return '';
	};
	o.renderWidget = function(section_id, option_index, cfgvalue) {
		var ref = uci.get('frr', section_id, refOpt);
		if (ref === 'none')
			this.placeholder = _('Not set');
		else if (ref && !secretMap[ref] && !secretMap.unread)
			this.placeholder = _('Saved secret is missing, enter it again');
		else if (ref || oldEntry(section_id) || uci.get('frr', section_id, uciOpt))
			this.placeholder = _('Secret is set (leave blank to keep)');
		else
			this.placeholder = _('Not set');
		return form.Value.prototype.renderWidget.call(this, section_id, option_index, '');
	};
	o.write = function(section_id, formvalue) {
		if (!formvalue)
			return;
		section.map.afterParse.push(function() {
			return api.setSecret(formvalue).then(function(res) {
				if (!res || !res.ok)
					throw new Error((res && res.error) || _('Failed to save secret'));
				return function() {
					secretMap[res.id] = true;
					uci.set('frr', section_id, refOpt, res.id);
					uci.unset('frr', section_id, uciOpt);
				};
			});
		});
	};
	o.remove = function() {
		// Leaving the field empty preserves the stored secret.
	};

	var clr = freeKeep(section.option(form.Flag, '_clr_' + uciOpt, _('Clear saved %s').format(title.toLowerCase())));
	if (dependsList) {
		dependsList.forEach(function(dep) { clr.depends(dep[0], dep[1]); });
	}
	clr.cfgvalue = function() { return '0'; };
	clr.write = function(section_id, formvalue) {
		if (formvalue === '1' && !o.formvalue(section_id)) {
			section.map.afterParse.push(function() {
				return function() {
					if (oldEntry(section_id))
						uci.set('frr', section_id, refOpt, 'none');
					else
						uci.unset('frr', section_id, refOpt);
					uci.unset('frr', section_id, uciOpt);
				};
			});
		}
	};
	clr.remove = function() {};
	return o;
}

return view.extend({
	load: function() {
		api.ensureCss();
		return Promise.all([
			uci.load('frr'),
			api.interfaces().catch(function() { return []; }),
			api.status().catch(function() { return {}; })
		]);
	},

	handleAdoptManual: function() {
		return ui.showModal(_('Adopt UCI management for FRR?'), [
			E('p', {}, [
				_('This will back up any existing /etc/frr/frr.conf and /etc/frr/daemons to *.manual.bak, disable manual mode, and generate FRR configuration from UCI.')
			]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.hideModal }, [ _('Cancel') ]),
				' ',
				E('button', {
					'class': 'cbi-button cbi-button-positive',
					click: ui.createHandlerFn(this, function() {
						ui.hideModal();
						return api.adoptManual().then(function(res) {
							if (!res || !res.ok) {
								ui.addNotification(null, E('p', {}, [
									(res && res.message) || _('Failed to adopt FRR configuration.')
								]), 'error');
								return;
							}
							var msg = res.backup
								? _('UCI management enabled. Previous config backed up to %s.').format(res.backup)
								: _('UCI management enabled and applied.');
							ui.addNotification(null, E('p', {}, [ msg ]), 'info');
							window.location.reload();
						});
					})
				}, [ _('Back up and adopt') ])
			])
		]);
	},

	render: function(res) {
		var self = this;
		var devnames = (res[1] || []).slice();
		var st = res[2] || {};
		var secretMap = {};

		uci.sections('frr', null, function(sec) {
			[].concat(
				sec.ifname || [],
				sec.interface || [],
				sec.interfaces || [],
				sec.passive_interface || [],
				sec['.type'] === 'babel' ? (sec.network || []) : []
			).forEach(function(n) {
				if (n && n !== 'default' && devnames.indexOf(n) < 0)
					devnames.push(n);
			});
		});
		devnames.sort();

		function ifaceValue(section, optname, title, desc) {
			var ov = free(section.option(form.ListValue, optname || 'ifname', title || _('Interface'), desc));
			ov.value('', _('-- Select interface --'));
			devnames.forEach(function(n) { ov.value(n, n); });
			return ov;
		}

		function ifaceMulti(section, option, title, desc) {
			var ov = free(section.option(form.MultiValue, option, title, desc));
			devnames.forEach(function(n) { ov.value(n, n); });
			return ov;
		}

		var m, s, o, sub;

		m = new form.Map('frr', _('FRR Routing Configuration'),
			_('Configure FRRouting protocols via UCI. Changes are validated with vtysh before replacing /etc/frr/frr.conf and automatically rolled back if FRR fails to start.'));
		m.tabbed = true;
		// UCI is read again after every save, so the list of secrets has to be too
		m.load = function() {
			return api.secretStatus().catch(function() { return { unread: true }; }).then(function(set) {
				Object.keys(secretMap).forEach(function(id) { delete secretMap[id]; });
				Object.assign(secretMap, set);
				return form.Map.prototype.load.call(m);
			});
		};

		/* ================= Global ================= */
		s = m.section(form.NamedSection, 'global', 'frr', _('Global'));

		if (!st.installed) {
			o = s.option(form.DummyValue, '_missing', _('Package status'));
			o.rawhtml = false;
			o.cfgvalue = function() {
				return _('FRR is not installed (install frr, frr-zebra, frr-watchfrr, frr-staticd).');
			};
		}

		if (st.manual || st.manual_file_detected) {
			o = s.option(form.Button, '_adopt', _('Manual configuration protection'),
				st.manual
					? _('Manual mode is active so hand-edited /etc/frr/frr.conf files are preserved. Click below to back up existing files and switch to UCI management.')
					: _('A hand-edited /etc/frr/frr.conf was detected. Click below to back it up and allow UCI management.'));
			o.inputtitle = _('Back up & adopt UCI management');
			o.inputstyle = 'apply';
			o.onclick = L.bind(self.handleAdoptManual, self);
		}

		o = s.option(form.Flag, 'enabled', _('Enable FRR'), _('When disabled, all FRR daemons are stopped.'));
		o = s.option(form.Flag, 'manual', _('Manual configuration mode'),
			_('Keep hand-edited /etc/frr/frr.conf and /etc/frr/daemons untouched. Disable only when you want LuCI to manage FRR configuration.'));
		o = free(s.option(form.Value, 'hostname', _('Hostname'), _('Leave empty to use the system hostname.')));
		o.validate = validIdent;
		o = s.option(form.ListValue, 'log_level', _('Log level'));
		['emergencies', 'alerts', 'critical', 'errors', 'warnings', 'notifications', 'informational', 'debugging']
			.forEach(function(v) { o.value(v, v); });
		o.default = 'informational';
		o = s.option(form.Flag, 'disable_tcp_vty', _('Disable local TCP VTY ports (-P 0)'),
			_('Recommended. Disables 127.0.0.1:26xx telnet vty ports and uses local Unix sockets via vtysh only.'));
		o.default = '1';
		o = s.option(form.Flag, 'nhrpd', _('Enable NHRP daemon (nhrpd)'),
			_('Requires frr-nhrpd. Configure directives under Raw Config.'));
		o = s.option(form.Flag, 'pbrd', _('Enable Policy-Based Routing daemon (pbrd)'),
			_('Requires frr-pbrd. Configure directives under Raw Config.'));
		o = s.option(form.Flag, 'fabricd', _('Enable OpenFabric daemon (fabricd)'),
			_('Requires frr-fabricd. Configure directives under Raw Config.'));

		/* ================= OSPFv2 ================= */
		s = m.section(form.NamedSection, 'ospf', 'ospf', _('OSPFv2'));
		s.tab('general', _('General'));
		s.tab('areas', _('Areas'));
		s.tab('networks', _('Networks'));
		s.tab('interfaces', _('Interfaces'));
		s.tab('advanced', _('Advanced'));

		o = s.taboption('general', form.Flag, 'enabled', _('Enable OSPFv2'));
		o = free(s.taboption('general', form.Value, 'router_id', _('Router ID'),
			_('IPv4 router ID. Leave empty for automatic selection.')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };

		o = free(s.taboption('advanced', form.Value, 'distance_intra', _('Intra-area distance')));
		o.default = '110';
		o.validate = intRange(1, 255);
		o = free(s.taboption('advanced', form.Value, 'distance_inter', _('Inter-area distance')));
		o.default = '110';
		o.validate = intRange(1, 255);
		o = free(s.taboption('advanced', form.Value, 'distance_external', _('External distance')));
		o.default = '110';
		o.validate = intRange(1, 255);
		o = free(s.taboption('advanced', form.Value, 'maxpath', _('Maximum ECMP paths')));
		o.validate = intRange(1, 64);
		o = s.taboption('advanced', form.Flag, 'rfc1583', _('RFC 1583 compatibility'));
		o = free(s.taboption('advanced', form.Value, 'spf_delay', _('SPF throttle delay (ms)'), _('Default: 200')));
		o.validate = intRange(0, 600000);
		o = free(s.taboption('advanced', form.Value, 'spf_hold', _('SPF throttle hold (ms)'), _('Default: 1000')));
		o.validate = intRange(0, 600000);
		o = free(s.taboption('advanced', form.Value, 'spf_max', _('SPF throttle max (ms)'), _('Default: 5000')));
		o.validate = intRange(0, 600000);
		o = free(s.taboption('advanced', form.DynamicList, 'redistribute', _('Redistribute'),
			_('Format: protocol[:metric[:route-map]], e.g. connected or static:20')));
		o.validate = redistValidator('ospf');
		o = s.taboption('advanced', form.Flag, 'default_originate', _('Originate default route'));
		o = freeKeep(s.taboption('advanced', form.Flag, 'always', _('Always originate')));
		o.depends('default_originate', '1');
		o = freeKeep(s.taboption('advanced', form.Value, 'default_metric', _('Default route metric')));
		o.depends('default_originate', '1');
		o.validate = intRange(0, 16777214);

		o = s.taboption('areas', form.SectionValue, '_areas', form.TypedSection, 'ospf_area', _('OSPF Areas'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		o = free(sub.option(form.Value, 'area', _('Area ID'), _('Integer or dotted IPv4, e.g. 0 or 0.0.0.0')));
		o.validate = function(sid, val) { return val === '' || area(val) || _('Invalid area ID'); };
		o = free(sub.option(form.ListValue, 'type', _('Area type')));
		o.value('', _('Normal'));
		o.value('stub', _('Stub'));
		o.value('nssa', _('NSSA'));
		o = sub.option(form.Flag, 'no_summary', _('No summary (totally stubby)'));
		o = free(sub.option(form.Value, 'virtual_link', _('Virtual link peer router ID')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };

		o = s.taboption('networks', form.SectionValue, '_nets', form.TypedSection, 'ospf_network', _('Advertised Networks'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		o = free(sub.option(form.Value, 'cidr', _('Network CIDR'), _('e.g. 10.99.0.0/30')));
		o.validate = function(sid, val) { return val === '' || v4c(val) || _('Invalid IPv4 CIDR'); };
		o = free(sub.option(form.Value, 'area', _('Area ID')));
		o.default = '0';
		o.validate = function(sid, val) { return val === '' || area(val) || _('Invalid area ID'); };

		o = s.taboption('interfaces', form.SectionValue, '_ifaces', form.TypedSection, 'ospf_interface', _('OSPF Interfaces'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		ifaceValue(sub, 'ifname', _('Interface'));
		o = free(sub.option(form.Value, 'cost', _('Cost')));
		o.validate = intRange(1, 65535);
		o = free(sub.option(form.Value, 'priority', _('DR priority'), _('0-255; 0 disables DR election.')));
		o.validate = intRange(0, 255);
		o = free(sub.option(form.ListValue, 'network_type', _('Network type')));
		o.value('', _('Default'));
		['broadcast', 'point-to-point', 'non-broadcast', 'point-to-multipoint'].forEach(function(v) { o.value(v, v); });
		o = free(sub.option(form.ListValue, 'auth', _('Authentication')));
		o.value('', _('None'));
		o.value('simple', _('Simple text'));
		o.value('md5', _('MD5'));
		addSecretField(sub, 'ospf', 'auth_key', _('Authentication key'),
			_('Stored in /etc/frr/luci-secrets.json (0600) and never returned to the browser.'),
			secretMap, [['auth', 'simple'], ['auth', 'md5']], function() { return 128; });
		o = sub.option(form.Flag, 'passive', _('Passive interface'));
		o = sub.option(form.Flag, 'bfd', _('Enable BFD'), _('Requires frr-bfdd.'));

		/* ================= BGP ================= */
		s = m.section(form.NamedSection, 'bgp', 'bgp', _('BGP'));
		s.tab('general', _('General'));
		s.tab('neighbors', _('Neighbors'));
		s.tab('prefixlists', _('Prefix Lists'));
		s.tab('networks4', _('IPv4 Unicast'));
		s.tab('networks6', _('IPv6 Unicast'));
		s.tab('aggregates', _('Aggregates'));
		s.tab('advanced', _('Advanced'));

		o = s.taboption('general', form.Flag, 'enabled', _('Enable BGP'));
		o = free(s.taboption('general', form.Value, 'as', _('Local AS number'),
			_('Required for BGP configuration (1-4294967295).')));
		o.validate = intRange(1, 4294967295);
		o = free(s.taboption('general', form.Value, 'router_id', _('Router ID'),
			_('IPv4 router ID. Leave empty for automatic selection.')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };

		o = free(s.taboption('advanced', form.Value, 'keepalive', _('Keepalive interval (s)')));
		o.default = '60';
		o.validate = intRange(0, 65535);
		o = free(s.taboption('advanced', form.Value, 'holdtime', _('Hold time (s)')));
		o.default = '180';
		o.validate = intRange(0, 65535);
		o = s.taboption('advanced', form.Flag, 'gr', _('Graceful restart'));
		o = freeKeep(s.taboption('advanced', form.Value, 'gr_period', _('Graceful restart period (s)')));
		o.depends('gr', '1');
		o.default = '120';
		o.validate = intRange(1, 3600);
		o = free(s.taboption('advanced', form.Value, 'distance_ebgp', _('eBGP distance')));
		o.default = '20';
		o.validate = intRange(1, 255);
		o = free(s.taboption('advanced', form.Value, 'distance_ibgp', _('iBGP distance')));
		o.default = '200';
		o.validate = intRange(1, 255);
		o = free(s.taboption('advanced', form.Value, 'distance_local', _('Local distance')));
		o.default = '200';
		o.validate = intRange(1, 255);
		o = free(s.taboption('advanced', form.Value, 'maxpath_ebgp', _('eBGP maximum paths')));
		o.default = '8';
		o.validate = intRange(1, 256);
		o = free(s.taboption('advanced', form.Value, 'maxpath_ibgp', _('iBGP maximum paths')));
		o.default = '8';
		o.validate = intRange(1, 256);

		o = s.taboption('neighbors', form.SectionValue, '_neighbors', form.TypedSection, 'bgp_neighbor', _('BGP Neighbors'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		sub.handleAdd = addActiveNeighbor;
		o = free(sub.option(form.Value, 'address', _('Neighbor address')));
		o.validate = function(sid, val) { return val === '' || v46(val) || _('Invalid IPv4/IPv6 address'); };
		o = free(sub.option(form.Value, 'remote_as', _('Remote AS')));
		o.validate = intRange(1, 4294967295);
		o = free(sub.option(form.Value, 'description', _('Description')));
		o.validate = validDesc;
		addSecretField(sub, 'bgp', 'password', _('TCP MD5 password'),
			_('Stored in /etc/frr/luci-secrets.json (0600) and never returned to the browser.'),
			secretMap, null, function() { return 80; });
		o = free(sub.option(form.Value, 'update_source', _('Update source'), _('Local IP address or interface name.')));
		o.validate = function(sid, val) {
			return val === '' || v46(val) || RE_IFACE.test(val) || _('Must be an IP address or interface name');
		};
		o = free(sub.option(form.Value, 'ebgp_multihop', _('eBGP multihop TTL')));
		o.validate = intRange(1, 255);
		o = sub.option(form.Flag, 'bfd', _('Enable BFD'), _('Requires frr-bfdd.'));
		o = sub.option(form.Flag, 'activate', _('Activate in address-family'));
		o = free(sub.option(form.Value, 'prefix_list_in', _('Inbound prefix-list')));
		o.validate = validIdent;
		o = free(sub.option(form.Value, 'prefix_list_out', _('Outbound prefix-list')));
		o.validate = validIdent;
		o = free(sub.option(form.Value, 'route_map_in', _('Inbound route-map')));
		o.validate = validIdent;
		o = free(sub.option(form.Value, 'route_map_out', _('Outbound route-map')));
		o.validate = validIdent;

		o = s.taboption('prefixlists', form.SectionValue, '_prefixlists', form.TypedSection, 'bgp_prefix_list', _('Prefix Lists'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		o = free(sub.option(form.Value, 'name', _('List name')));
		o.validate = validIdent;
		o = free(sub.option(form.ListValue, 'family', _('Address family')));
		o.value('4', 'IPv4');
		o.value('6', 'IPv6');
		o.default = '4';
		o = free(sub.option(form.Value, 'seq', _('Sequence')));
		o.validate = intRange(1, 4294967295);
		o = free(sub.option(form.ListValue, 'action', _('Action')));
		o.value('permit', _('Permit'));
		o.value('deny', _('Deny'));
		o.default = 'permit';
		o = free(sub.option(form.Value, 'prefix', _('Prefix'), _('CIDR or "any"')));
		o.validate = function(sid, val) {
			if (val === '' || val === 'any') return true;
			var fam = this.formvalue(sid, 'family') || '4';
			return (fam === '6' ? v6c(val) : v4c(val)) || _('Invalid CIDR prefix');
		};
		o = free(sub.option(form.Value, 'ge', _('Min prefix length (ge)')));
		o.validate = intRange(1, 128);
		o = free(sub.option(form.Value, 'le', _('Max prefix length (le)')));
		o.validate = intRange(1, 128);

		o = free(s.taboption('networks4', form.DynamicList, 'network4', _('Advertised IPv4 networks')));
		o.validate = function(sid, val) { return val === '' || v4c(val) || _('Invalid IPv4 CIDR'); };
		o = free(s.taboption('networks4', form.DynamicList, 'redistribute4', _('Redistribute'),
			_('Format: protocol[:metric[:route-map]]')));
		o.validate = redistValidator('bgp');
		o = free(s.taboption('networks6', form.DynamicList, 'network6', _('Advertised IPv6 networks')));
		o.validate = function(sid, val) { return val === '' || v6c(val) || _('Invalid IPv6 CIDR'); };
		o = free(s.taboption('networks6', form.DynamicList, 'redistribute6', _('Redistribute'),
			_('Format: protocol[:metric[:route-map]]')));
		o.validate = redistValidator('bgp');

		o = s.taboption('aggregates', form.SectionValue, '_aggregates', form.TypedSection, 'bgp_aggregate', _('BGP Aggregates'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		o = free(sub.option(form.ListValue, 'family', _('Address family')));
		o.value('4', 'IPv4');
		o.value('6', 'IPv6');
		o = free(sub.option(form.Value, 'prefix', _('Aggregate prefix')));
		o.validate = function(sid, val) {
			if (val === '') return true;
			var fam = this.formvalue(sid, 'family');
			if (fam === '4' && v4c(val)) return true;
			if (fam === '6' && v6c(val)) return true;
			return _('Invalid CIDR prefix');
		};
		o = sub.option(form.Flag, 'as_set', _('Generate AS-SET'));
		o = sub.option(form.Flag, 'summary_only', _('Summary only'));

		/* ================= BFD ================= */
		s = m.section(form.TypedSection, 'bfd', _('BFD'));
		s.anonymous = true;
		s.addremove = true;
		o = free(s.option(form.Value, 'peer', _('Peer address')));
		o.validate = function(sid, val) { return val === '' || v46(val) || _('Invalid IPv4/IPv6 address'); };
		o = free(s.option(form.Value, 'localaddr', _('Local address')));
		o.validate = function(sid, val) { return val === '' || v46(val) || _('Invalid IPv4/IPv6 address'); };
		ifaceValue(s, 'interface', _('Interface'));
		o = free(s.option(form.Value, 'multiplier', _('Detect multiplier'), _('Default: 3')));
		o.validate = intRange(1, 255);
		o = free(s.option(form.Value, 'min_tx', _('Transmit interval (ms)'), _('Default: 300')));
		o.validate = intRange(10, 60000);
		o = free(s.option(form.Value, 'min_rx', _('Receive interval (ms)'), _('Default: 300')));
		o.validate = intRange(10, 60000);
		o = s.option(form.Flag, 'enabled', _('Enabled'), _('Uncheck to shut down this BFD peer.'));
		o.default = '1';

		/* ================= OSPFv3 ================= */
		s = m.section(form.NamedSection, 'ospf6', 'ospf6', _('OSPFv3'));
		o = s.option(form.Flag, 'enabled', _('Enable OSPFv3'));
		o = free(s.option(form.Value, 'router_id', _('Router ID'), _('Required for OSPFv3.')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };
		o = free(s.option(form.DynamicList, 'redistribute', _('Redistribute'),
			_('Format: protocol[:metric[:route-map]]')));
		o.validate = redistValidator('ospf6');
		o = s.option(form.Flag, 'always', _('Always originate default route'));

		/* ================= RIP ================= */
		s = m.section(form.NamedSection, 'rip', 'rip', _('RIP'));
		s.tab('general', _('General'));
		s.tab('networks', _('Networks & Redistribute'));
		s.tab('interfaces', _('Interfaces'));
		s.tab('advanced', _('Advanced'));

		o = s.taboption('general', form.Flag, 'enabled', _('Enable RIP'));
		o = free(s.taboption('general', form.ListValue, 'version', _('Version')));
		o.value('1', 'RIPv1');
		o.value('2', 'RIPv2');

		o = free(s.taboption('networks', form.DynamicList, 'network', _('Networks')));
		o.validate = function(sid, val) { return val === '' || v4c(val) || _('Invalid IPv4 CIDR'); };
		o = free(s.taboption('networks', form.DynamicList, 'neighbor', _('Unicast neighbors')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };
		o = free(s.taboption('networks', form.DynamicList, 'redistribute', _('Redistribute'),
			_('Format: protocol[:metric[:route-map]]')));
		o.validate = redistValidator('rip');
		o = s.taboption('networks', form.Flag, 'default_originate', _('Originate default route'));

		o = free(s.taboption('advanced', form.Value, 'distance', _('Administrative distance')));
		o.default = '120';
		o.validate = intRange(1, 255);
		o = free(s.taboption('advanced', form.Value, 'default_metric', _('Default metric')));
		o.validate = intRange(1, 16);
		o = free(s.taboption('advanced', form.Value, 'maxpath', _('Maximum paths')));
		o.validate = keepStored(intRange(1, 16));
		o = free(s.taboption('advanced', form.Value, 'update_timer', _('Update timer (s)')));
		o.validate = intRange(1, 65535);
		o = free(s.taboption('advanced', form.Value, 'timeout_timer', _('Timeout timer (s)')));
		o.validate = intRange(1, 65535);
		o = free(s.taboption('advanced', form.Value, 'flush_timer', _('Flush timer (s)')));
		o.validate = intRange(1, 65535);

		o = s.taboption('interfaces', form.SectionValue, '_ripif', form.TypedSection, 'rip_interface', _('RIP Interfaces'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		ifaceValue(sub, 'ifname', _('Interface'));
		o = sub.option(form.Flag, 'passive', _('Passive interface'));
		o = free(sub.option(form.ListValue, 'auth_mode', _('Authentication')));
		o.value('', _('None'));
		o.value('text', _('Plain text'));
		o.value('md5', _('MD5'));
		addSecretField(sub, 'rip', 'auth_key', _('Authentication key'),
			_('Stored in /etc/frr/luci-secrets.json (0600) and never returned to the browser.'),
			secretMap, [['auth_mode', 'text'], ['auth_mode', 'md5']], function(sid) {
				return this.section.formvalue(sid, 'auth_mode') === 'text' ? 16 : 128;
			});

		/* ================= RIPng ================= */
		s = m.section(form.NamedSection, 'ripng', 'ripng', _('RIPng'));
		o = s.option(form.Flag, 'enabled', _('Enable RIPng'));
		o = free(s.option(form.Value, 'update_timer', _('Update timer (s)')));
		o.validate = intRange(1, 65535);
		o = free(s.option(form.Value, 'timeout_timer', _('Timeout timer (s)')));
		o.validate = intRange(1, 65535);
		o = free(s.option(form.Value, 'flush_timer', _('Flush timer (s)')));
		o.validate = intRange(1, 65535);
		o = free(s.option(form.DynamicList, 'network', _('IPv6 networks')));
		o.validate = function(sid, val) { return val === '' || v6c(val) || _('Invalid IPv6 CIDR'); };
		o = free(s.option(form.DynamicList, 'redistribute', _('Redistribute'),
			_('Format: protocol[:metric[:route-map]]')));
		o.validate = redistValidator('ripng');
		o = s.option(form.Flag, 'default_originate', _('Originate default route'));

		/* ================= IS-IS ================= */
		s = m.section(form.NamedSection, 'isis', 'isis', _('IS-IS'));
		s.tab('general', _('General'));
		s.tab('interfaces', _('Interfaces'));
		s.tab('redistribute', _('Redistribute'));
		s.tab('advanced', _('Advanced'));

		o = s.taboption('general', form.Flag, 'enabled', _('Enable IS-IS'));
		o = free(s.taboption('general', form.Value, 'name', _('Process tag')));
		o.validate = validIdent;
		o = free(s.taboption('general', form.DynamicList, 'net', _('NET address'),
			_('e.g. 49.0001.0000.0000.0001.00')));
		o.validate = function(sid, val) { return val === '' || /^[0-9a-fA-F.]+$/.test(val) || _('Invalid NET address'); };
		o = free(s.taboption('general', form.ListValue, 'is_type', _('IS type')));
		o.value('level-1', 'Level-1');
		o.value('level-2', 'Level-2');
		o.value('level-1-2', 'Level-1-2');
		o.load = function(sid) {
			var v = uci.get('frr', sid, this.option);
			return v === 'level-2-only' ? 'level-2' : v;
		};
		o = free(s.taboption('advanced', form.ListValue, 'metric_style', _('Metric style')));
		o.value('', _('Default'));
		o.value('narrow', 'Narrow');
		o.value('wide', 'Wide');
		o.value('both', 'Both');
		o.load = function(sid) {
			var v = uci.get('frr', sid, this.option);
			return v === 'transition' ? 'both' : v;
		};
		o = free(s.taboption('redistribute', form.DynamicList, 'redistribute', _('Redistribute')));
		o.validate = redistValidator('isis');

		o = s.taboption('interfaces', form.SectionValue, '_isisif', form.TypedSection, 'isis_interface', _('IS-IS Interfaces'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		ifaceValue(sub, 'ifname', _('Interface'));
		o = free(sub.option(form.Value, 'area_tag', _('Process tag')));
		o.validate = validIdent;
		o = sub.option(form.Flag, 'p2p', _('Point-to-point'));
		o = free(sub.option(form.ListValue, 'circuit_type', _('Circuit type')));
		o.value('', _('Default'));
		o.value('level-1', 'Level-1');
		o.value('level-2', 'Level-2');
		o.value('level-1-2', 'Level-1-2');
		o.load = function(sid) {
			var v = uci.get('frr', sid, this.option);
			return v === 'level-2-only' ? 'level-2' : v;
		};

		/* ================= EIGRP ================= */
		s = m.section(form.NamedSection, 'eigrp', 'eigrp', _('EIGRP'));
		o = s.option(form.Flag, 'enabled', _('Enable EIGRP'));
		o = free(s.option(form.Value, 'name', _('AS number')));
		o.validate = keepStored(intRange(1, 65535));
		o = free(s.option(form.DynamicList, 'network', _('Networks')));
		o.validate = function(sid, val) { return val === '' || v4c(val) || _('Invalid IPv4 CIDR'); };
		o = free(s.option(form.DynamicList, 'redistribute', _('Redistribute'),
			_('Format: protocol[:b,d,r,l,mtu]')));
		o.validate = redistValidator('eigrp');
		o = ifaceMulti(s, 'passive_interface', _('Passive interfaces'));
		o = free(s.option(form.Value, 'variance', _('Variance')));
		o.validate = intRange(1, 128);

		/* ================= Babel ================= */
		s = m.section(form.NamedSection, 'babel', 'babel', _('Babel'));
		o = s.option(form.Flag, 'enabled', _('Enable Babel'));
		o = ifaceMulti(s, 'network', _('Interfaces'));
		o = free(s.option(form.DynamicList, 'redistribute', _('Redistribute'),
			_('Format: ipv4|ipv6:protocol[:metric]')));
		o.validate = function(sid, val) {
			return val === '' || /^(ipv4|ipv6):(kernel|static|connected|rip|ripng|bgp|ospf|ospf6)(:\d+)?$/.test(val) ||
				_('Format: ipv4|ipv6:protocol[:metric]');
		};
		o = s.option(form.SectionValue, '_babelif', form.TypedSection, 'babel_interface', _('Babel Interfaces'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		ifaceValue(sub, 'ifname', _('Interface'));
		o = free(sub.option(form.ListValue, 'type', _('Interface type')));
		o.value('', _('Default'));
		o.value('wired', _('Wired'));
		o.value('wireless', _('Wireless'));

		/* ================= PIM ================= */
		s = m.section(form.NamedSection, 'pim', 'pim', _('PIM'));
		s.tab('general', _('General'));
		s.tab('interfaces', _('Interfaces'));
		o = s.taboption('general', form.Flag, 'enabled', _('Enable PIM (IPv4)'));
		o = free(s.taboption('general', form.DynamicList, 'rp_address', _('RP address (IPv4)')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };
		o = s.taboption('interfaces', form.SectionValue, '_pimif', form.TypedSection, 'pim_interface', _('PIM Interfaces'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		ifaceValue(sub, 'ifname', _('Interface'));
		o = sub.option(form.Flag, 'pim', _('Enable PIM'));
		o = sub.option(form.Flag, 'igmp', _('Enable IGMP'));

		o = s.taboption('general', form.SectionValue, '_pim6', form.NamedSection, 'pim6', 'pim6', _('PIM (IPv6)'));
		sub = o.subsection;
		o = sub.option(form.Flag, 'enabled', _('Enable PIM (IPv6)'));
		o = free(sub.option(form.DynamicList, 'rp_address', _('RP address (IPv6)')));
		o.validate = function(sid, val) { return val === '' || v6(val) || _('Invalid IPv6 address'); };

		/* ================= LDP ================= */
		s = m.section(form.NamedSection, 'ldp', 'ldp', _('LDP'));
		o = s.option(form.Flag, 'enabled', _('Enable LDP'));
		o = free(s.option(form.Value, 'router_id', _('Router ID')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };
		o = free(s.option(form.Value, 'transport_address', _('Discovery transport address')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };
		o = ifaceMulti(s, 'interfaces', _('Interfaces'));

		/* ================= Segment-Routing ================= */
		s = m.section(form.NamedSection, 'sr', 'sr', _('Segment Routing'));
		s.tab('general', _('General'));
		s.tab('prefix', _('Prefix SID'));
		s.tab('te', _('SR-TE Policy'));
		s.tab('seglist', _('Segment Lists'));

		o = s.taboption('general', form.Flag, 'enabled', _('Enable Segment Routing'));
		o = free(s.taboption('general', form.Value, 'gb_lower', _('SRGB lower bound')));
		o.default = '16000';
		o.validate = intRange(16, 1048575);
		o = free(s.taboption('general', form.Value, 'gb_upper', _('SRGB upper bound')));
		o.default = '16999';
		o.validate = intRange(16, 1048575);
		o = free(s.taboption('general', form.Value, 'lb_lower', _('Local block lower bound')));
		o.validate = intRange(16, 1048575);
		o = free(s.taboption('general', form.Value, 'lb_upper', _('Local block upper bound')));
		o.validate = intRange(16, 1048575);
		o = free(s.taboption('general', form.Value, 'node_msd', _('Node MSD')));
		o.validate = intRange(1, 16);
		o = s.taboption('general', form.Flag, 'mpls_te', _('Enable SR-TE (pathd)'));
		o = free(s.taboption('general', form.ListValue, 'ted_import', _('TED import')));
		o.value('', _('None'));
		o.value('ospfv2', 'OSPFv2');
		o.value('isis', 'IS-IS');

		o = s.taboption('prefix', form.SectionValue, '_srprefix', form.TypedSection, 'sr_prefix', _('Prefix SID'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		o = free(sub.option(form.Value, 'prefix', _('Prefix')));
		o.validate = function(sid, val) { return val === '' || v4c(val) || v6c(val) || _('Invalid CIDR prefix'); };
		o = free(sub.option(form.ListValue, 'sid_type', _('SID type')));
		o.value('absolute', _('Absolute'));
		o.value('index', _('Index'));
		o = free(sub.option(form.Value, 'sid_value', _('SID value')));
		o.validate = intRange(0, 1048575);
		o = free(sub.option(form.Value, 'algorithm', _('Algorithm')));
		o.validate = intRange(128, 255);
		o = sub.option(form.Flag, 'explicit_null', _('Explicit null'));
		o = sub.option(form.Flag, 'no_php_flag', _('No PHP flag'));
		o = sub.option(form.Flag, 'n_flag_clear', _('Clear N flag'));

		o = s.taboption('te', form.SectionValue, '_srpolicy', form.TypedSection, 'sr_policy', _('SR-TE Policies'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		o = free(sub.option(form.Value, 'color', _('Color')));
		o.validate = intRange(0, 4294967295);
		o = free(sub.option(form.Value, 'endpoint', _('Endpoint')));
		o.validate = function(sid, val) { return val === '' || v46(val) || _('Invalid IPv4/IPv6 address'); };
		o = free(sub.option(form.Value, 'name', _('Name')));
		o.validate = validIdent;
		o = free(sub.option(form.Value, 'binding_sid', _('Binding SID')));
		o.validate = intRange(16, 1048575);
		o = free(sub.option(form.DynamicList, 'candidate', _('Candidate paths')));

		o = s.taboption('seglist', form.SectionValue, '_srseglist', form.TypedSection, 'sr_seglist', _('Segment Lists'));
		sub = o.subsection;
		sub.anonymous = true;
		sub.addremove = true;
		o = free(sub.option(form.Value, 'name', _('Name')));
		o.validate = validIdent;
		o = free(sub.option(form.DynamicList, 'entry', _('Segment entries')));

		/* ================= VRRP ================= */
		s = m.section(form.TypedSection, 'vrrp', _('VRRP'));
		s.anonymous = true;
		s.addremove = true;
		ifaceValue(s, 'ifname', _('Interface'));
		o = free(s.option(form.Value, 'vrid', _('VRID')));
		o.validate = intRange(1, 255);
		o = free(s.option(form.Value, 'priority', _('Priority')));
		o.default = '100';
		o.validate = intRange(1, 254);
		o = free(s.option(form.Value, 'addr', _('Virtual IP')));
		o.validate = function(sid, val) { return val === '' || v4(val) || _('Invalid IPv4 address'); };
		o = free(s.option(form.Value, 'advertise_interval', _('Advertisement interval (ms)'),
			_('Default: 1000. Use a multiple of 10. With version 2 use whole seconds, the same on all routers.')));
		o.validate = intRange(10, 40950);
		o = free(s.option(form.ListValue, 'version', _('Version'),
			_('Must be the same on all routers of the group. Up to 1.1.0-r1 this setting had no effect and version 3 was used.')));
		o.value('2', 'VRRPv2');
		o.value('3', 'VRRPv3');
		o = s.option(form.Flag, 'preempt', _('Preempt'));
		o.default = '1';
		o = s.option(form.Flag, 'shutdown', _('Shutdown'));

		/* ================= Raw Config ================= */
		s = m.section(form.TypedSection, 'raw', _('Raw Config'));
		s.anonymous = true;
		s.addremove = true;
		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o = free(s.option(form.DynamicList, 'lines', _('FRR configuration lines'),
			_('Additional raw vtysh lines (such as route-maps, NHRP, PBR, or OpenFabric). Validated with vtysh -C before applying.')));
		o.allowduplicates = true;
		// LuCI drops text still in the input box if the list has the same line
		o.formvalue = function(sid) {
			var v = form.DynamicList.prototype.formvalue.call(this, sid), el = this.getUIElement(sid);
			var inp = el && el.node.querySelector('.add-item > input[type="text"]');
			if (inp && /\S/.test(inp.value) && v.length === el.node.querySelectorAll('.item').length)
				v.push(inp.value);
			return v;
		};

		/* A failed apply reports back only if it ends before LuCI reloads the page. */
		if (st.installed && !st.manual && !st.manual_file_detected && st.uci_in_sync === false) {
			var note = ui.addNotification(null, E('div', {}, [
				E('p', {}, [ _('FRR does not run the saved settings. The last apply failed, or an update of this app changed the generated configuration. See the preview on the Status page before you apply.') ]),
				L.hasViewPermission() ? E('button', {
					'class': 'cbi-button cbi-button-apply',
					click: ui.createHandlerFn(api, function() {
						return this.exportNow().then(function(res) {
							if (res && res.ok)
								note.remove();
						});
					})
				}, [ _('Apply again') ]) : ''
			]), 'warning');
		}

		api.bindApply(m);
		api.bindEvents();
		return m.render();
	}
});
