'use strict';
'require rpc';
'require ui';
'require uci';

var callStatus = rpc.declare({
	object: 'luci.frr',
	method: 'status',
	expect: {}
});

var callOspf = rpc.declare({
	object: 'luci.frr',
	method: 'ospf',
	expect: {}
});

var callBgp = rpc.declare({
	object: 'luci.frr',
	method: 'bgp',
	expect: {}
});

var callBfd = rpc.declare({
	object: 'luci.frr',
	method: 'bfd',
	expect: {}
});

var callRoutes = rpc.declare({
	object: 'luci.frr',
	method: 'routes',
	params: ['family', 'limit', 'offset', 'filter'],
	expect: {}
});

var callInterfaces = rpc.declare({
	object: 'luci.frr',
	method: 'interfaces',
	expect: { interfaces: [] }
});

var callPreview = rpc.declare({
	object: 'luci.frr',
	method: 'preview',
	expect: {}
});

var callSecretStatus = rpc.declare({
	object: 'luci.frr',
	method: 'secret_status',
	expect: { set: {} },
	reject: true
});

var callSetSecret = rpc.declare({
	object: 'luci.frr',
	method: 'set_secret',
	params: ['value'],
	expect: {}
});

var callApply = rpc.declare({
	object: 'luci.frr',
	method: 'apply',
	expect: {}
});

var callAdoptManual = rpc.declare({
	object: 'luci.frr',
	method: 'adopt_manual',
	expect: {}
});

var pendingSaveNotice = null;

function ensureCss() {
	if (!document.querySelector('link[data-frrcss]')) {
		document.head.appendChild(E('link', {
			rel: 'stylesheet',
			'data-frrcss': '1',
			href: L.resource('frr.css')
		}));
	}
}

return L.Class.extend({
	ensureCss: ensureCss,
	status: callStatus,
	ospf: callOspf,
	bgp: callBgp,
	bfd: callBfd,
	routes: callRoutes,
	interfaces: callInterfaces,
	preview: callPreview,
	secretStatus: callSecretStatus,
	setSecret: callSetSecret,
	apply: callApply,
	adoptManual: callAdoptManual,

	changes: function() {
		return uci.changes().then(function(ch) {
			return (ch && ch.changes && typeof(ch.changes) === 'object') ? ch.changes : (ch || {});
		});
	},

	exportNow: function() {
		if (pendingSaveNotice !== null) {
			window.clearTimeout(pendingSaveNotice);
			pendingSaveNotice = null;
		}
		return callApply().then(function(res) {
			if (!res || !res.ok) {
				var msg = (res && res.message) ? res.message : _('Failed to apply FRR configuration.');
				ui.addNotification(null, E('p', {}, [ msg ]), 'error');
				return res;
			}
			if (res.manual) {
				ui.addNotification(null, E('p', {}, [
					_('Settings saved in UCI. Manual mode is active, so /etc/frr/frr.conf was not modified.')
				]), 'info');
			}
			else {
				ui.addNotification(null, E('p', {}, [
					_('FRR configuration validated and applied.')
				]), 'info');
			}
			return res;
		}).catch(function(e) {
			ui.addNotification(null, E('p', {}, [ e && e.message ? e.message : String(e) ]), 'error');
		});
	},

	exportWhenApplied: function() {
		var self = this;
		var tries = 0;
		var wait = function() {
			return self.changes().then(function(ch) {
				if (!Object.keys(ch).length || ++tries > 20)
					return;
				return new Promise(function(resolve) {
					window.setTimeout(function() { resolve(wait()); }, 500);
				});
			});
		};
		return Promise.resolve(wait()).then(function() {
			if (ui.changes && typeof(ui.changes.setIndicator) === 'function')
				ui.changes.setIndicator(0);
			return self.exportNow();
		});
	},

	/* Fields push work to m.afterParse that must not be done if the form turns
	 * out to be invalid: LuCI writes every valid field before it reports that.
	 * Each job returns a function with its changes to the page's copy of UCI.
	 * They run only if no job failed, so a refused save leaves nothing behind. */
	bindApply: function(m) {
		var origSave = m.save.bind(m);
		m.save = function(cb, silent) {
			m.afterParse = [];
			return origSave(function() {
				return Promise.all(m.afterParse.map(function(f) { return f(); })).then(function(stage) {
					stage.forEach(function(f) { f(); });
				}).then(cb);
			}, silent).then(function() {
				if (pendingSaveNotice !== null)
					window.clearTimeout(pendingSaveNotice);
				pendingSaveNotice = window.setTimeout(function() {
					pendingSaveNotice = null;
					ui.addNotification(null, E('p', {}, [
						_('Changes are staged in UCI and have not been written to FRR yet. Click "Save & Apply".')
					]), 'warning');
				}, 1500);
				return null;
			});
		};
	},

	bindEvents: function() {
		var self = this;
		if (document.__frrEventsBound)
			return;
		document.__frrEventsBound = true;
		document.addEventListener('uci-applied', function() { self.exportNow(); });
		document.addEventListener('uci-reverted', function() { self.exportNow(); });

		var origApply = ui.changes && ui.changes.apply;
		if (typeof(origApply) === 'function') {
			ui.changes.apply = function(checked) {
				if (pendingSaveNotice !== null) {
					window.clearTimeout(pendingSaveNotice);
					pendingSaveNotice = null;
				}
				var res = origApply.apply(this, arguments);
				if (!checked)
					self.exportWhenApplied();
				return res;
			};
		}
	}
});
