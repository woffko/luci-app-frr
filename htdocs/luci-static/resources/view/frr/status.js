'use strict';
'require view';
'require uci';
'require ui';
'require poll';
'require view.frr.api as api';

var PROTOS = [
	['bgp', 'bgpd', 'BGP'],
	['ospf', 'ospfd', 'OSPFv2'],
	['ospf6', 'ospf6d', 'OSPFv3'],
	['rip', 'ripd', 'RIP'],
	['ripng', 'ripngd', 'RIPng'],
	['isis', 'isisd', 'IS-IS'],
	['eigrp', 'eigrpd', 'EIGRP'],
	['babel', 'babeld', 'Babel'],
	['pim', 'pimd', 'PIM (IPv4)'],
	['pim6', 'pim6d', 'PIM (IPv6)'],
	['ldp', 'ldpd', 'LDP'],
	['vrrp', 'vrrpd', 'VRRP'],
	['bfd', 'bfdd', 'BFD']
];

var PROTOS_HINT = {
	bgp: ['as', 'Local AS number'],
	ospf6: ['router_id', 'Router ID'],
	isis: ['net', 'NET address'],
	eigrp: ['name', 'AS / process name']
};

function txtCell(val, cls) {
	return E('td', cls ? { 'class': cls } : {}, [ String(val == null ? '' : val) ]);
}

function makeTable(headers, rows, emptyText) {
	if (!rows.length) {
		return E('p', { 'class': 'cbi-value-description' }, [ emptyText ]);
	}
	return E('div', { 'class': 'frr-table-wrap' }, [
		E('table', { 'class': 'table cbi-section-table' }, [
			E('tr', { 'class': 'tr table-titles' }, headers.map(function(h) {
				return E('th', { 'class': 'th' }, [ h ]);
			}))
		].concat(rows))
	]);
}

function formatMs(ms) {
	if (!ms || ms <= 0)
		return '-';
	return (ms / 1000).toFixed(1) + ' s';
}

function formatSecs(s) {
	if (!s || s <= 0)
		return '0 s';
	var h = Math.floor(s / 3600);
	var m = Math.floor((s % 3600) / 60);
	var sec = s % 60;
	if (h > 0)
		return '%dh %dm %ds'.format(h, m, sec);
	if (m > 0)
		return '%dm %ds'.format(m, sec);
	return '%ds'.format(sec);
}

return view.extend({
	routeFamily: 'ipv4',
	routeFilter: '',
	routeOffset: 0,
	routeLimit: 100,

	load: function() {
		api.ensureCss();
		return Promise.all([
			uci.load('frr').catch(function() { return null; }),
			api.status().catch(function() { return {}; }),
			api.ospf().catch(function() { return {}; }),
			api.bgp().catch(function() { return {}; }),
			api.bfd().catch(function() { return {}; }),
			api.routes('ipv4', 100, 0, '').catch(function() { return { routes: [], total: 0 }; })
		]);
	},

	renderBanner: function(st) {
		if (!st || !st.installed) {
			return E('div', { 'class': 'frr-banner frr-banner-err' }, [
				E('strong', {}, [ _('FRR is not installed. ') ]),
				_('Install the base packages (frr, frr-zebra, frr-watchfrr, frr-staticd) and desired protocol daemons (for example frr-ospfd, frr-bgpd, frr-bfdd).')
			]);
		}
		if (st.manual) {
			return E('div', { 'class': 'frr-banner frr-banner-warn' }, [
				E('strong', {}, [ _('Manual configuration mode is active. ') ]),
				_('LuCI will not overwrite /etc/frr/frr.conf until you adopt UCI management on the Configuration page.')
			]);
		}
		if (st.manual_file_detected) {
			return E('div', { 'class': 'frr-banner frr-banner-warn' }, [
				E('strong', {}, [ _('Hand-edited /etc/frr/frr.conf detected. ') ]),
				_('Go to the Configuration page to review and adopt UCI management (the existing file will be backed up first).')
			]);
		}
		if (!st.running && st.enabled) {
			return E('div', { 'class': 'frr-banner frr-banner-err' }, [
				E('strong', {}, [ _('FRR is enabled in UCI but watchfrr is not running. ') ]),
				_('Check system logs or apply the configuration from the Configuration page.')
			]);
		}
		return E('div', {});
	},

	renderCards: function(st) {
		var svcState = !st.installed ? _('Not installed')
			: (st.running ? _('Running') : (st.enabled ? _('Stopped') : _('Disabled')));
		var svcCls = !st.installed ? 'frr-status-off'
			: (st.running ? 'frr-status-ok' : (st.enabled ? 'frr-status-off' : 'frr-status-warn'));
		var modeText = st.manual ? _('Manual (/etc/frr)') : _('UCI managed');
		var reloadMode = st.pythontools ? _('Incremental (frr-reload.py)') : _('Service restart');

		return E('div', { 'class': 'frr-cards' }, [
			E('div', { 'class': 'frr-card' }, [
				E('div', { 'class': 'frr-card-label' }, [ _('Service State') ]),
				E('div', { 'class': 'frr-card-val ' + svcCls }, [ svcState ])
			]),
			E('div', { 'class': 'frr-card' }, [
				E('div', { 'class': 'frr-card-label' }, [ _('FRR Version') ]),
				E('div', { 'class': 'frr-card-val' }, [ st.version || '-' ])
			]),
			E('div', { 'class': 'frr-card' }, [
				E('div', { 'class': 'frr-card-label' }, [ _('Management Mode') ]),
				E('div', { 'class': 'frr-card-val' }, [ modeText ])
			]),
			E('div', { 'class': 'frr-card' }, [
				E('div', { 'class': 'frr-card-label' }, [ _('Apply Method') ]),
				E('div', { 'class': 'frr-card-val' }, [ reloadMode ])
			])
		]);
	},

	renderDaemons: function(st) {
		var runningSet = {};
		(st.daemons || []).forEach(function(d) { runningSet[d] = true; });
		(st.pids || []).forEach(function(d) { runningSet[d] = true; });
		var instMap = st.installed_daemons || {};

		var rows = PROTOS.map(function(p) {
			var en;
			if (p[0] === 'vrrp') {
				en = (uci.sections('frr', 'vrrp') || []).length > 0;
			}
			else if (p[0] === 'bfd') {
				en = (uci.sections('frr', 'bfd') || []).length > 0 ||
					(uci.sections('frr', 'bgp_neighbor') || []).some(function(s) { return s.bfd === '1'; }) ||
					(uci.sections('frr', 'ospf_interface') || []).some(function(s) { return s.bfd === '1'; });
			}
			else {
				en = uci.get('frr', p[0], 'enabled') === '1';
			}
			var installed = !!instMap[p[1]];
			var run = !!runningSet[p[1]];
			var note = '-';
			var hint = PROTOS_HINT[p[0]];
			if (en && !installed) {
				note = _('Package for %s is not installed').format(p[1]);
			}
			else if (en && hint && !uci.get('frr', p[0], hint[0])) {
				note = _('Missing %s').format(_(hint[1]));
			}
			return E('tr', { 'class': 'tr' }, [
				txtCell(p[2], 'td'),
				txtCell(installed ? _('Installed') : _('Not installed'), 'td'),
				txtCell(en ? _('Enabled') : _('Disabled'), 'td'),
				E('td', { 'class': 'td' }, [
					E('span', { 'class': run ? 'frr-status-ok' : 'frr-status-off' }, [
						run ? _('Running') : _('Stopped')
					])
				]),
				txtCell(note, 'td')
			]);
		});

		return makeTable(
			[_('Protocol'), _('Package'), _('UCI Config'), _('Daemon'), _('Notes')],
			rows,
			_('No protocol information available.')
		);
	},

	renderOspf: function(ospf) {
		var neighbors = (ospf && Array.isArray(ospf.neighbors)) ? ospf.neighbors : [];
		var rows = neighbors.map(function(n) {
			var full = /^Full/i.test(n.state || '');
			return E('tr', { 'class': 'tr' }, [
				txtCell(n.router_id || '-', 'td'),
				txtCell(n.priority, 'td'),
				E('td', { 'class': 'td' }, [
					E('span', { 'class': full ? 'frr-status-ok' : 'frr-status-warn' }, [ n.state || '-' ])
				]),
				txtCell(formatMs(n.dead_time_msec), 'td'),
				txtCell(n.address || '-', 'td'),
				txtCell(n.interface || '-', 'td'),
				txtCell(n.bfd_status || '-', 'td')
			]);
		});

		return makeTable(
			[_('Neighbor ID'), _('Priority'), _('State'), _('Dead Time'), _('Address'), _('Interface'), _('BFD')],
			rows,
			_('No OSPFv2 neighbors.')
		);
	},

	renderBgp: function(bgp) {
		var families = (bgp && bgp.families) ? bgp.families : {};
		var nodes = [];
		['ipv4Unicast', 'ipv6Unicast'].forEach(function(af) {
			var blk = families[af];
			if (!blk || !Array.isArray(blk.peers) || !blk.peers.length)
				return;
			var title = (af === 'ipv4Unicast') ? _('IPv4 Unicast') : _('IPv6 Unicast');
			var rows = blk.peers.map(function(p) {
				var est = (p.state === 'Established');
				return E('tr', { 'class': 'tr' }, [
					txtCell(p.address, 'td'),
					txtCell(p.remote_as, 'td'),
					E('td', { 'class': 'td' }, [
						E('span', { 'class': est ? 'frr-status-ok' : 'frr-status-off' }, [ p.state || '-' ])
					]),
					txtCell(p.uptime || '-', 'td'),
					txtCell(p.pfx_rcd, 'td'),
					txtCell(p.pfx_snt, 'td'),
					txtCell('%d / %d'.format(p.msg_rcvd || 0, p.msg_sent || 0), 'td'),
					txtCell(p.desc || '-', 'td')
				]);
			});
			nodes.push(E('h4', {}, [
				'%s — AS %s, Router ID %s'.format(title, String(blk.as || '-'), String(blk.router_id || '-'))
			]));
			nodes.push(makeTable(
				[_('Neighbor'), _('Remote AS'), _('State'), _('Uptime'), _('Pfx Rcvd'), _('Pfx Sent'), _('Msg Rcvd / Sent'), _('Description')],
				rows,
				_('No BGP sessions.')
			));
		});
		if (!nodes.length)
			return E('p', { 'class': 'cbi-value-description' }, [ _('No BGP sessions.') ]);
		return E('div', {}, nodes);
	},

	renderBfd: function(bfd) {
		var peers = (bfd && Array.isArray(bfd.peers)) ? bfd.peers : [];
		var rows = peers.map(function(p) {
			var up = (p.status === 'up');
			return E('tr', { 'class': 'tr' }, [
				txtCell(p.peer || '-', 'td'),
				txtCell(p.local || '-', 'td'),
				txtCell(p.interface || '-', 'td'),
				E('td', { 'class': 'td' }, [
					E('span', { 'class': up ? 'frr-status-ok' : 'frr-status-off' }, [ p.status || '-' ])
				]),
				txtCell(up ? formatSecs(p.uptime) : formatSecs(p.downtime), 'td'),
				txtCell('%d / %d ms (x%d)'.format(p.tx_interval || 0, p.rx_interval || 0, p.multiplier || 0), 'td'),
				txtCell(p.diagnostic || '-', 'td')
			]);
		});
		return makeTable(
			[_('Peer'), _('Local'), _('Interface'), _('Status'), _('Up / Down Time'), _('TX / RX (Multiplier)'), _('Diagnostic')],
			rows,
			_('No BFD peers.')
		);
	},

	renderRoutesTable: function(rt) {
		var list = (rt && Array.isArray(rt.routes)) ? rt.routes : [];
		var total = (rt && rt.total) || 0;
		var offset = (rt && rt.offset) || 0;
		var limit = (rt && rt.limit) || this.routeLimit;

		var rows = list.map(function(r) {
			return E('tr', { 'class': 'tr' }, [
				txtCell(r.protocol || '-', 'td'),
				txtCell(r.prefix || '-', 'td'),
				txtCell('%d / %d'.format(r.distance || 0, r.metric || 0), 'td'),
				txtCell(r.nexthop || '-', 'td'),
				txtCell(r.interface || '-', 'td'),
				txtCell(r.installed ? _('FIB') : (r.selected ? _('RIB') : '-'), 'td'),
				txtCell(r.uptime || '-', 'td')
			]);
		});

		var info = E('div', { 'class': 'frr-toolbar' }, [
			E('span', {}, [
				total > 0
					? _('Showing %d-%d of %d routes').format(offset + 1, Math.min(offset + list.length, total), total)
					: _('0 routes')
			])
		]);

		if (offset > 0) {
			info.appendChild(E('button', {
				'class': 'cbi-button',
				click: ui.createHandlerFn(this, function() {
					this.routeOffset = Math.max(0, this.routeOffset - this.routeLimit);
					return this.refreshRoutes();
				})
			}, [ _('Previous') ]));
		}
		if (offset + list.length < total) {
			info.appendChild(E('button', {
				'class': 'cbi-button',
				click: ui.createHandlerFn(this, function() {
					this.routeOffset += this.routeLimit;
					return this.refreshRoutes();
				})
			}, [ _('Next') ]));
		}

		return E('div', {}, [
			info,
			makeTable(
				[_('Protocol'), _('Prefix'), _('AD / Metric'), _('Next Hop'), _('Interface'), _('Table'), _('Uptime')],
				rows,
				_('No routes matching filter.')
			)
		]);
	},

	refreshRoutes: function() {
		var self = this;
		return api.routes(this.routeFamily, this.routeLimit, this.routeOffset, this.routeFilter)
			.then(function(rt) {
				var box = document.getElementById('frr-routes-container');
				if (box)
					L.dom.content(box, self.renderRoutesTable(rt));
			})
			.catch(function() {});
	},

	refreshAll: function() {
		var self = this;
		return Promise.all([
			api.status().catch(function() { return {}; }),
			api.ospf().catch(function() { return {}; }),
			api.bgp().catch(function() { return {}; }),
			api.bfd().catch(function() { return {}; }),
			api.routes(this.routeFamily, this.routeLimit, this.routeOffset, this.routeFilter)
				.catch(function() { return { routes: [], total: 0 }; })
		]).then(function(res) {
			var banner = document.getElementById('frr-banner-container');
			var cards = document.getElementById('frr-cards-container');
			var daemons = document.getElementById('frr-daemons-container');
			var ospf = document.getElementById('frr-ospf-container');
			var bgp = document.getElementById('frr-bgp-container');
			var bfd = document.getElementById('frr-bfd-container');
			var routes = document.getElementById('frr-routes-container');

			if (banner) L.dom.content(banner, self.renderBanner(res[0]));
			if (cards) L.dom.content(cards, self.renderCards(res[0]));
			if (daemons) L.dom.content(daemons, self.renderDaemons(res[0]));
			if (ospf) L.dom.content(ospf, self.renderOspf(res[1]));
			if (bgp) L.dom.content(bgp, self.renderBgp(res[2]));
			if (bfd) L.dom.content(bfd, self.renderBfd(res[3]));
			if (routes) L.dom.content(routes, self.renderRoutesTable(res[4]));
		});
	},

	handlePreview: function() {
		return api.preview().then(function(res) {
			var badge = res.valid
				? E('div', { 'class': 'frr-banner frr-banner-ok' }, [ _('vtysh syntax validation passed.') ])
				: E('div', { 'class': 'frr-banner frr-banner-err' }, [
					_('Validation failed: %s').format(res.error || _('unknown error'))
				]);
			ui.showModal(_('Generated FRR Configuration (secrets redacted)'), [
				badge,
				E('pre', { 'class': 'frr-pre' }, [ res.config || '' ]),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.hideModal }, [ _('Close') ])
				])
			]);
		}).catch(function(e) {
			ui.addNotification(null, E('p', {}, [ e && e.message ? e.message : String(e) ]), 'error');
		});
	},

	render: function(res) {
		var self = this;
		var st = res[1] || {};
		var ospf = res[2] || {};
		var bgp = res[3] || {};
		var bfd = res[4] || {};
		var rt = res[5] || { routes: [], total: 0 };

		var famSelect = E('select', {
			'class': 'cbi-input-select',
			change: function(ev) {
				self.routeFamily = ev.target.value;
				self.routeOffset = 0;
				self.refreshRoutes();
			}
		}, [
			E('option', { value: 'ipv4' }, [ 'IPv4' ]),
			E('option', { value: 'ipv6' }, [ 'IPv6' ])
		]);

		var filterInput = E('input', {
			type: 'text',
			'class': 'cbi-input-text',
			placeholder: _('Filter prefix, protocol, next hop, interface…'),
			keydown: function(ev) {
				if (ev.key === 'Enter') {
					self.routeFilter = ev.target.value.trim();
					self.routeOffset = 0;
					self.refreshRoutes();
				}
			}
		});

		var viewNode = E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, [ _('FRR Routing Status') ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				_('Live operational state for FRRouting daemons, OSPF neighbors, BGP sessions, BFD peers, and routing tables.')
			]),
			E('div', { 'class': 'frr-toolbar' }, [
				E('button', {
					'class': 'cbi-button cbi-button-action',
					click: ui.createHandlerFn(this, 'refreshAll')
				}, [ _('Refresh now') ]),
				E('button', {
					'class': 'cbi-button',
					click: ui.createHandlerFn(this, 'handlePreview')
				}, [ _('Preview generated config') ])
			]),
			E('div', { id: 'frr-banner-container' }, [ this.renderBanner(st) ]),
			E('div', { id: 'frr-cards-container' }, [ this.renderCards(st) ]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('OSPFv2 Neighbors') ]),
				E('div', { id: 'frr-ospf-container' }, [ this.renderOspf(ospf) ])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('BGP Sessions') ]),
				E('div', { id: 'frr-bgp-container' }, [ this.renderBgp(bgp) ])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('BFD Peers') ]),
				E('div', { id: 'frr-bfd-container' }, [ this.renderBfd(bfd) ])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('Routing Table') ]),
				E('div', { 'class': 'frr-toolbar' }, [
					famSelect,
					filterInput,
					E('button', {
						'class': 'cbi-button',
						click: ui.createHandlerFn(this, function() {
							this.routeFilter = filterInput.value.trim();
							this.routeOffset = 0;
							return this.refreshRoutes();
						})
					}, [ _('Filter') ])
				]),
				E('div', { id: 'frr-routes-container' }, [ this.renderRoutesTable(rt) ])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('Protocol Daemons') ]),
				E('div', { id: 'frr-daemons-container' }, [ this.renderDaemons(st) ])
			])
		]);

		poll.add(L.bind(this.refreshAll, this), 5);
		return viewNode;
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
