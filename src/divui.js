/* DivUI page script (served from the router next to the status files) */
/* The router's web server sends .css files with a type browsers refuse as a stylesheet,
   so the stylesheet is fetched and applied here (fetch does not care about the type). */
(function () {
	if (window.DV_CSS) { var s0 = document.createElement('style'); s0.id = 'dv-css'; s0.textContent = window.DV_CSS; document.head.appendChild(s0); return; }
	var me = document.currentScript, src = me && me.src ? me.src : '';
	if (!src) return;
	var url = src.replace(/divui\.js(\?.*)?$/, 'divui.css$1');
	fetch(url, { credentials: 'same-origin' }).then(function (r) { return r.ok ? r.text() : ''; }).then(function (t) {
		if (!t || document.getElementById('dv-css')) return;
		var st = document.createElement('style'); st.id = 'dv-css'; st.textContent = t;
		document.head.appendChild(st);
	}).catch(function () {});
})();
var DV = { base: null, st: null, lists: { allow: [], deny: [], wc: [] }, busy: false, tab: 'dash', sel: {}, lastTest: null };
var LISTS = {
	allow: { name: 'Allowlist', help: 'Domains here are never blocked (with Diversion 6, their subdomains too). Changes apply right away.' },
	deny: { name: 'Denylist', help: 'Extra domains you want blocked. With Diversion 6 this also blocks their subdomains.' },
	wc: { name: 'Wildcard denylist', help: 'Blocks a domain and every subdomain (e.g. example.com also blocks ads.example.com). Applies at the next Diversion list update.' }
};
function el(id) { return document.getElementById(id); }
// text placed inside a quoted string in an onclick: escape for JavaScript, then for the HTML attribute
function jq(s) { return esc(String(s == null ? '' : s).replace(/\\/g, '\\\\').replace(/'/g, "\\'").replace(/[\r\n\u2028\u2029]/g, ' ')); }
function esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
var NF = (window.Intl && Intl.NumberFormat) ? new Intl.NumberFormat('en-US') : null;
function fmt(n) { n = +n || 0; return NF ? NF.format(n) : n.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ','); }
/* ----- dialogs (replace confirm / prompt / alert) ----- */
function dvDialog(o) {
	return new Promise(function (resolve) {
		var d = el('dv-dlg');
		if (!d || !d.showModal) {
			if (o.input) { resolve(window.prompt(o.msg, o.value || '')); return; }
			if (o.info) { window.alert(o.msg); resolve(true); return; }
			resolve(window.confirm(o.msg)); return;
		}
		el('dv-dlg-t').textContent = o.title || (o.info ? 'Note' : (o.input ? 'Enter a name' : 'Please confirm'));
		el('dv-dlg-m').textContent = o.msg;
		var inp = el('dv-dlg-in');
		inp.hidden = !o.input; inp.value = o.value || '';
		el('dv-dlg-ok').textContent = o.ok || (o.info ? 'OK' : (o.input ? 'Save' : 'Continue'));
		el('dv-dlg-ok').className = 'btn ' + (o.danger ? 'r' : 'g');
		el('dv-dlg-no').hidden = !!o.info;
		var back = document.activeElement;
		d.onclose = function () {
			var ok = d.returnValue === 'ok';
			if (back && back.focus) try { back.focus({ preventScroll: true }); } catch (e) {}
			resolve(o.input ? (ok ? inp.value : null) : ok);
		};
		d.returnValue = '';
		d.showModal();
		(o.input ? inp : el('dv-dlg-ok')).focus();
	});
}
function ask(msg, opts) { opts = opts || {}; opts.msg = msg; return dvDialog(opts); }
function askName(msg, value) { return dvDialog({ msg: msg, input: true, value: value }); }
function note(btn) { dvDialog({ msg: btn.getAttribute('data-note') || '', info: true }); }
/* ----- one click handler for data-act buttons (no quoting inside onclick strings) ----- */
var ACTS = {};
document.addEventListener('click', function (e) {
	var t = e.target.closest ? e.target.closest('[data-act]') : null;
	if (!t || !document.getElementById('dv').contains(t)) return;
	var f = ACTS[t.getAttribute('data-act')];
	if (f) { e.preventDefault(); f(t, e); }
});
ACTS.tab = function (b) { go(b.getAttribute('data-tab')); };
ACTS.group = function (b) { goGroup(b.getAttribute('data-group')); };
ACTS.note = function (b) { note(b); };
function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }

function getFile(name) {
	return fetch(DV.base + name + '?t=' + Date.now(), { cache: 'no-store', credentials: 'same-origin' })
		.then(function (r) { if (!r.ok) throw new Error('HTTP ' + r.status); return r.text(); });
}
function findBase() {
	var c = ['/ext/divui/', '/user/divui/'], i = 0;
	return new Promise(function (res) {
		(function next() {
			if (i >= c.length) { DV.base = c[0]; return res(false); }
			var b = c[i++];
			fetch(b + 'status.htm?t=' + Date.now(), { cache: 'no-store', credentials: 'same-origin' })
				.then(function (r) { if (!r.ok) throw 0; return r.text(); })
				.then(function (t) { DV.st0 = JSON.parse(t); DV.base = b; res(true); })
				.catch(next);
		})();
	});
}

/* Send one command to the router through the Merlin Addons API */
function send(op, list, items, ackLimit, onPosted, extra) {
	var id = String(Date.now()).slice(-9);
	custom_settings.divui_cmd = id + ';' + op + ';' + (list || '-') + ';' + (items || '-');
	if (extra) custom_settings.divui_d1 = id + ':' + extra; else delete custom_settings.divui_d1;
	var page = location.pathname.replace(/^\//, '');
	var p = new URLSearchParams();
	p.append('current_page', page); p.append('next_page', page);
	p.append('action_mode', 'apply'); p.append('action_wait', '1');
	p.append('action_script', 'start_divuirun');
	p.append('amng_custom', JSON.stringify(custom_settings));
	return fetch('/start_apply.htm', { method: 'POST', body: p, credentials: 'same-origin' })
		.then(function () { if (onPosted) onPosted(); return op === 'up_chunk' ? pollAck(id, 0, ackLimit || 150) : poll(id, 0); });
}
function pollAck(id, n, lim) {
	return sleep(n ? 200 : 150).then(function () {
		return getFile('ack.htm').then(function (t) { return JSON.parse(t); }).catch(function () { return null; });
	}).then(function (a) {
		if (a && String(a.id) === id) return { req: { ok: a.ok !== false, id: id }, n: a.n };
		if (n > lim) { var e = new Error('The router did not answer in time. Reload the page and try again.'); e.noAck = true; throw e; }
		return pollAck(id, n + 1, lim);
	});
}
function poll(id, n) {
	return sleep(n ? 700 : 500).then(function () {
		return getFile('status.htm').then(function (t) { return JSON.parse(t); }).catch(function () { return null; });
	}).then(function (st) {
		if (st && st.req && String(st.req.id) === id) { DV.st = st; return st; }
		if (n > 85) throw new Error('The router did not answer in time. Make sure DivUI is installed, then reload this page.');
		return poll(id, n + 1);
	});
}
function loadLists() {
	return Promise.all(['allow', 'deny', 'wc'].map(function (k) {
		return getFile(k + '.htm').then(function (t) { DV.lists[k] = t.split('\n').filter(Boolean); }).catch(function () { DV.lists[k] = []; });
	}));
}
function setBusy(b, text) {
	DV.busy = b; DV.busyQuiet = b && text === '';
	lockBtns();
	if (b && text !== '') showMsg('info', text || 'Working…');
}
// buttons are locked while a command the person started is running (not during a quiet refresh)
function lockBtns() {
	var lock = DV.busy && !DV.busyQuiet, bs = document.querySelectorAll('#dv-body .btn');
	for (var i = 0; i < bs.length; i++) if (!bs[i].hasAttribute('data-keep')) bs[i].disabled = lock;
}
function showMsg(kind, text) { var m = el('dv-msg'); m.className = 'msg ' + kind; m.textContent = text; }

function waitIdle(n) { return DV.busy && n < 300 ? sleep(300).then(function () { return waitIdle(n + 1); }) : Promise.resolve(); }
function run(op, list, items, busyText) {
	if (!DV.busy) return runNow(op, list, items, busyText);
	if (busyText === null) return Promise.resolve(null);   // a quiet refresh is not needed while something else runs
	if (busyText) showMsg('info', 'Waiting for the router… then: ' + busyText);
	return waitIdle(0).then(function () { return DV.busy ? null : runNow(op, list, items, busyText); });
}
function runNow(op, list, items, busyText) {
	var quiet = busyText === null;
	setBusy(true, quiet ? '' : busyText);
	return send(op, list, items).then(function (st) {
		return Promise.all([loadLists(), fetchSources(), fetchServices(), loadDevices(), loadAlerts()]).then(function () {
			setBusy(false);
			if (!quiet || !st.req.ok) showMsg(st.req.ok ? 'ok' : 'bad', st.req.msg || 'Done');
			render();
			return st;
		});
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); return null; });
}

/* Split long lists into small batches (custom settings are size-limited) */
function batches(arr) {
	var out = [], cur = [], len = 0;
	arr.forEach(function (d) {
		if (len + d.length + 1 > 1400 && cur.length) { out.push(cur); cur = []; len = 0; }
		cur.push(d); len += d.length + 1;
	});
	if (cur.length) out.push(cur);
	return out;
}
function editList(op, list, domains) {
	if (!domains.length) return Promise.resolve();
	if (DV.busy) return waitIdle(0).then(function () { return DV.busy ? null : editList(op, list, domains); });
	var bs = batches(domains), tot = { n: 0, skip: 0, bad: 0 }, i = 0, okAll = true, lastMsg = '';
	setBusy(true, (op === 'add' ? 'Adding ' : 'Removing ') + domains.length + ' domain(s)…');
	function step() {
		if (i >= bs.length) return Promise.resolve();
		var b = bs[i++];
		if (bs.length > 1) showMsg('info', 'Batch ' + i + ' of ' + bs.length + '…');
		return send(op, list, b.join(',')).then(function (st) {
			tot.n += st.req.n; tot.skip += st.req.skip; tot.bad += st.req.bad;
			if (!st.req.ok) okAll = false; lastMsg = st.req.msg;
			return step();
		});
	}
	return step().then(loadLists).then(function () {
		setBusy(false);
		var word = op === 'add' ? 'Added ' : 'Removed ';
		var m = bs.length > 1 ? word + tot.n + (tot.skip ? ', ' + tot.skip + ' already handled' : '') + (tot.bad ? ', ' + tot.bad + ' invalid' : '') : lastMsg;
		showMsg(okAll ? 'ok' : 'bad', m + (okAll ? '' : ''));
		DV.sel = {};
		render();
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); });
}

function parseDomains(text) {
	var seen = {}, good = [], bad = [];
	text.replace(/#.*$/gm, '').split(/[\s,;]+/).forEach(function (t) {
		if (!t || /^(0\.0\.0\.0|127\.0\.0\.1|::1?|::)$/.test(t)) return;
		var d = t.toLowerCase().replace(/^\|\|/, '').replace(/\^.*$/, '').replace(/^[a-z]+:\/\//, '')
			.replace(/[\/?#:].*$/, '').replace(/^\*\./, '').replace(/^\.+|\.+$/g, '');
		if (d.length <= 253 && /^[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?)+$/.test(d)) {
			if (!seen[d]) { seen[d] = 1; good.push(d); }
		} else bad.push(t);
	});
	return { good: good, bad: bad };
}

/* ---------- rendering ---------- */
var GROUPS = [
	['home', 'Overview', [['dash', 'Dashboard']]],
	['family', 'Family', [['dev', 'Devices'], ['sched', 'Schedules'], ['ss', 'Safe Search']]],
	['block', 'Blocking', [['svc', 'Services'], ['lists', 'Block lists'], ['deny', 'Denylist'], ['allow', 'Allowlist'], ['wc', 'Wildcard']]],
	['insight', 'Insights', [['act', 'Activity'], ['log', 'Live log']]],
	['sys', 'System', [['health', 'Health'], ['divx', 'Diversion'], ['upd', 'Backup & update']]]
];
DV.lastIn = {};
function groupOf(t) { for (var i = 0; i < GROUPS.length; i++) for (var j = 0; j < GROUPS[i][2].length; j++) if (GROUPS[i][2][j][0] === t) return GROUPS[i]; return GROUPS[0]; }
function subTabs(g) {
	var t = g[2];
	if (DV.st && DV.st.lists && !DV.st.lists.wc.path) t = t.filter(function (x) { return x[0] !== 'wc'; });
	return t;
}
function tabs() {
	var cur = groupOf(DV.tab), h = '<div class="tabs" role="tablist" aria-label="DivUI sections" onkeydown="tabKey(event)">';
	GROUPS.forEach(function (g) {
		var on = g === cur;
		h += '<button type="button" role="tab" class="tab' + (on ? ' on' : '') + '" aria-selected="' + on + '" tabindex="' + (on ? 0 : -1) + '" data-act="group" data-group="' + g[0] + '">' + g[1] + '</button>';
	});
	h += '</div>';
	var st = subTabs(cur);
	if (st.length > 1) {
		h += '<div class="subtabs" role="tablist" aria-label="' + cur[1] + '" onkeydown="tabKey(event)">';
		st.forEach(function (x) {
			var on = x[0] === DV.tab;
			h += '<button type="button" role="tab" class="stab' + (on ? ' on' : '') + '" aria-selected="' + on + '" tabindex="' + (on ? 0 : -1) + '" data-act="tab" data-tab="' + x[0] + '">' + esc(x[1]) + '</button>';
		});
		h += '</div>';
	}
	return h;
}
// arrow keys move between tabs (WAI-ARIA tab pattern)
function tabKey(e) {
	var k = e.key, list = e.currentTarget, bs = [].slice.call(list.querySelectorAll('[role=tab]')), i = bs.indexOf(document.activeElement);
	if (i < 0) return;
	var n = k === 'ArrowRight' ? i + 1 : k === 'ArrowLeft' ? i - 1 : k === 'Home' ? 0 : k === 'End' ? bs.length - 1 : -1;
	if (n < 0 && k !== 'ArrowLeft') return;
	e.preventDefault();
	n = (n + bs.length) % bs.length;
	bs[n].click();
	setTimeout(function () { var x = document.querySelector('#dv [role=tablist] [aria-selected=true][data-' + (bs[n].hasAttribute('data-group') ? 'group' : 'tab') + ']'); if (x) x.focus(); }, 0);
}
function goGroup(gid) {
	var g = GROUPS.filter(function (x) { return x[0] === gid; })[0] || GROUPS[0];
	var st = subTabs(g), t = DV.lastIn[gid] && st.some(function (x) { return x[0] === DV.lastIn[gid]; }) ? DV.lastIn[gid] : st[0][0];
	go(t);
}
function tabFromHash() {
	var h = (location.hash || '').replace('#', ''), ok = false;
	GROUPS.forEach(function (g) { g[2].forEach(function (x) { if (x[0] === h) ok = true; }); });
	return ok ? h : 'dash';
}
window.addEventListener('hashchange', function () { var t = tabFromHash(); if (t !== DV.tab) go(t); });
function schDirty() {
	if (!DV.schEdit || !DV.sched) return false;
	var a = DV.sched.items.map(function (x) { return [x.id, x.name.replace(/_/g, ' '), x.days, x.start, x.end, !!x.on, x.svcs || ''].join('|'); });
	var b = DV.schEdit.map(function (x) { return [x.id, x.name, x.days, x.start, x.end, !!x.on, x.svcs.join('+')].join('|'); });
	return a.join('\n') !== b.join('\n');
}
function go(t) {
	if (DV.tab === 'sched' && t !== 'sched' && schDirty()) {
		ask('You have unsaved schedule changes. Leave without saving? (They stay here until you reload the page.)', { ok: 'Leave', danger: 1 }).then(function (o) { if (o) goNow(t); });
		return;
	}
	if (DV.tab === 'dev' && t !== 'dev' && DV.devSel && DV.devSel.dirty) {
		ask('You have unsaved changes to people and devices. Leave without saving?', { ok: 'Leave', danger: 1 }).then(function (o) { if (o) { DV.devSel = null; goNow(t); } });
		return;
	}
	if (DV.tab === 'svc' && t !== 'svc' && svcDirty()) {
		ask('You have unsaved service changes. Leave without saving?', { ok: 'Leave', danger: 1 }).then(function (o) { if (o) { DV.svcSel = null; goNow(t); } });
		return;
	}
	goNow(t);
}
function goNow(t) {
	var prev = DV.tab;
	if (DV.tab === 'svc' && t !== 'svc') DV.svcSel = null;
	if (prev !== t) touchedClear();
	DV.tab = t; DV.sel = {}; DV.lastIn[groupOf(t)[0]] = t;
	if (location.hash !== '#' + t) { try { history.replaceState(null, '', '#' + t); } catch (e) { location.hash = t; } }
	render();
	if (t === 'act' && DV.st && DV.st.log_on && !DV.stats) loadStats();
	if (t === 'lists') loadSources();
	if (t === 'svc' || t === 'sched') loadServices();
	if (t === 'sched') loadSched();
	if (t === 'log') { loadDevices(); loadLog(); }
	if (t === 'dev' && prev !== 'dev') run('refresh', '-', '-', null);
	if (t === 'health' && !DV.health) runHealth();
	if (t === 'upd') loadBackups();
	if (t === 'divx') run('refresh', '-', '-', null);
	if (t === 'dash') loadReport();
	if (t === 'act' && !DV.devs) loadDevices();
	if (t !== 'log') stopLive();
}

// redraw without losing the keyboard position or the scroll position
function focusKey(n) {
	if (!n || !el('dv-body').contains(n)) return null;
	if (n.id) return { id: n.id };
	var all = el('dv-body').querySelectorAll('button,input,select,textarea,a[href],[tabindex]');
	for (var i = 0; i < all.length; i++) if (all[i] === n) return { i: i, tag: n.tagName, act: n.getAttribute('data-act') };
	return null;
}
function focusRestore(k) {
	if (!k) return;
	var n = k.id ? el(k.id) : el('dv-body').querySelectorAll('button,input,select,textarea,a[href],[tabindex]')[k.i];
	if (n && (k.id || n.tagName === k.tag)) try { n.focus({ preventScroll: true }); } catch (e) {}
}
function render() {
	var fk = focusKey(document.activeElement), sx = window.pageXOffset, sy = window.pageYOffset;
	renderNow();
	focusRestore(fk);
	if (window.pageYOffset !== sy) window.scrollTo(sx, sy);
}
DV.touched = {};
document.addEventListener('input', touch, true); document.addEventListener('change', touch, true);
function touch(e) {
	var t = e.target;
	if (!t || !t.id || !t.closest || !t.closest('#dv-body') || t.hasAttribute('onchange') || t.hasAttribute('oninput')) return;
	DV.touched[t.id] = t.type === 'checkbox' || t.type === 'radio' ? { c: t.checked } : { v: t.value };
}
function touchedRestore() {
	Object.keys(DV.touched).forEach(function (id) {
		var t = el(id), x = DV.touched[id]; if (!t) return;
		if ('c' in x) t.checked = x.c; else if (t.value !== x.v) t.value = x.v;
	});
}
function touchedClear(prefix) { Object.keys(DV.touched).forEach(function (k) { if (!prefix || k.indexOf(prefix) === 0) delete DV.touched[k]; }); }
function renderNow() {
	var s = DV.st, h = '';
	h += tabs();
	if (!s) { el('dv-body').innerHTML = h + '<div class="muted">Loading…</div>'; return; }
	if (s.broken) { el('dv-body').innerHTML = h + '<div class="box"><h3>DivUI hit a problem</h3>DivUI could not read the router\'s status. Blocking keeps working. Press <b>Health</b> or send the router log (<span class="mono">grep divui /tmp/syslog.log</span>) so it can be fixed.</div>'; return; }
	if (DV.tab === 'dash') h += alertBar(s) + statusHero(s) + pauseBar(s) + viewDash(s);
	else if (DV.tab === 'act') h += viewAct(s);
	else if (DV.tab === 'lists') h += viewSources();
	else if (DV.tab === 'svc') h += viewServices();
	else if (DV.tab === 'sched') h += viewSched();
	else if (DV.tab === 'ss') h += viewSS(s);
	else if (DV.tab === 'log') h += viewLog();
	else if (DV.tab === 'dev') h += viewDevices(s);
	else if (DV.tab === 'health') h += viewHealth();
	else if (DV.tab === 'upd') h += viewUpdate(s);
	else if (DV.tab === 'divx') h += viewDiversion(s);
	else h += viewList(DV.tab, s);
	el('dv-body').innerHTML = h;
	touchedRestore();
	if (LISTS[DV.tab]) drawItems(DV.tab);
	lockBtns();
	var sub = el('dv-sub');
	if (sub) sub.textContent = 'Diversion ' + (s.div.version || '') + ' · DivUI ' + s.addon + ' · updated ' + s.time;
}

function card(k, v, cls, tone) { return '<div class="card' + (tone ? ' t-' + tone : '') + '"><div class="k">' + k + '</div><div class="v ' + (cls || '') + '">' + v + '</div></div>'; }
function statusHero(s) {
	var c = s.counts || {}, paused = (+s.paused || 0) > 0, on = s.div.active && s.dns.running && !paused;
	var prof = 0; (DV.devs || []).forEach(function (d) { if (d.prof) prof++; });
	var word = !s.div.installed ? 'Diversion not found' : !s.dns.running ? 'DNS is stopped' : paused ? 'Blocking paused' : s.div.active ? 'Protected' : 'Not blocking';
	var facts = [];
	if (s.log_state !== 'off') facts.push(fmt(c.day || 0) + ' blocked today');
	facts.push(fmt(s.blocking.count) + ' domains on the block list');
	if (prof) facts.push(prof + ' device' + (prof === 1 ? '' : 's') + ' with own rules');
	if (s.svc) facts.push(s.svc + ' service' + (s.svc === 1 ? '' : 's') + ' blocked');
	return '<div class="hero ' + (on ? 'ok' : (paused ? 'warn' : 'bad')) + '" role="status"><span class="dot" aria-hidden="true"></span><div><div class="hero-w">' + word + '</div><div class="hero-f">' + facts.join(' · ') + '</div></div></div>';
}
function viewDash(s) {
	var h = '';
	if (!s.div.installed) h += '<div class="msg bad db">Diversion was not found at ' + esc(s.div.dir) + '. Is the USB drive mounted and Diversion installed?</div>';
	h += divNote(s);
	h += kidCards(s);
	h += countCards(s);
	h += reportBox();
	h += testBox(true);
	h += '<div class="box"><h3>Actions</h3><div class="row">';
	h += '<button class="btn" onclick="run(\'refresh\',\'-\',\'-\',\'Refreshing…\')">Refresh</button>';
	h += '<button class="btn" onclick="run(\'apply\',\'-\',\'-\',\'Restarting DNS…\')">Restart DNS</button>';
	if (s.rebuild) h += '<button class="btn" onclick="ask(\'Run Diversion\\\'s blocking list update now?\').then(function(o){if(o)run(\'rebuild\',\'-\',\'-\',\'Starting list update…\')})">Update Blocking List</button>';
	h += '</div><div class="muted mt2">Restart DNS reloads all lists. Update Blocking List runs Diversion\'s own scheduled update. More numbers are in System › Health.</div></div>';
	return h;
}
// one card per person: are they online, what is on for them now, and quick controls
var KOFF_LEN = [[30, '30 min'], [60, '1 hr'], [120, '2 hr'], [240, '4 hr'], ['morning', 'Until 7:00 AM']];
function kidCards(s) {
	var ppl = DV.people || []; if (!ppl.length) return '';
	var bed = bedMap(s.bed_now), foc = bedMap(s.focus_now), off = bedMap(s.koff), bx = bedMap(s.bed_x);
	var h = '<div class="box"><div class="row jb fw g8"><h3 class="m0">Your family</h3><a href="#dev" class="sm" data-act="tab" data-tab="dev">Manage people</a></div><div class="kids mt2">';
	ppl.forEach(function (p) {
		var id = esc(p.id), mine = (DV.devs || []).filter(function (d) { return d.person === p.id; });
		var on = mine.filter(function (d) { return d.ip && d.ip !== '-'; }).length;
		var state, tone, act = '';
		if (off[p.id]) { state = 'Internet off until ' + clockAt(+off[p.id] * 1000); tone = 'bad'; act = '<button type="button" class="btn g" onclick="kidOff(\'' + id + '\',0)">Turn internet back on</button>'; }
		else if (bed[p.id]) { state = 'Bedtime until ' + hhmm(bed[p.id]); tone = 'bad'; act = '<button type="button" class="btn" onclick="run(\'bedx\',\'-\',\'' + id + ':30\',\'Giving 30 more minutes…\')">+30 min</button><button type="button" class="btn" onclick="run(\'bedx\',\'-\',\'' + id + ':60\',\'Giving 1 more hour…\')">+1 hr</button>'; }
		else {
			state = foc[p.id] ? 'Focus time until ' + hhmm(foc[p.id]) : (bx[p.id] ? 'Extra time until ' + clockAt(+bx[p.id] * 1000) : 'Internet on');
			tone = foc[p.id] || bx[p.id] ? 'warn' : 'ok';
			act = '<select id="ko-' + id + '" aria-label="How long to turn off internet for ' + esc(p.name) + '">' + KOFF_LEN.map(function (o) { return '<option value="' + o[0] + '">' + o[1] + '</option>'; }).join('') + '</select><button type="button" class="btn r" onclick="kidOff(\'' + id + '\',el(\'ko-' + id + '\').value)">Turn internet off</button>';
		}
		h += '<div class="kid ' + tone + '"><div class="row jb g8"><b class="kid-n">' + esc(p.name) + '</b><span class="pill ' + (p.prof || 'normal') + '">' + profName(p.prof) + '</span></div>';
		h += '<div class="kid-s">' + state + '</div>';
		h += '<div class="muted sm">' + (mine.length ? on + ' of ' + mine.length + ' device' + (mine.length === 1 ? '' : 's') + ' online' : 'No devices yet') + '</div>';
		h += '<div class="row g6 mt2 fw">' + act + '</div></div>';
	});
	return h + '</div></div>';
}
function kidOff(id, v) {
	var p = (DV.people || []).filter(function (x) { return x.id === id; })[0], nm = p ? p.name : 'this person';
	if (String(v) === '0') { run('koff', '-', id + ':0', 'Turning internet back on for ' + nm + '…'); return; }
	var lbl = v === 'morning' ? 'until 7:00 AM' : 'for ' + durWords(+v);
	ask('Turn the internet off on all of ' + nm + '\'s devices ' + lbl + '?', { ok: 'Turn off', danger: 1 }).then(function (o) {
		if (o) run('koff', '-', id + ':' + v, 'Turning internet off for ' + nm + '…');
	});
}
// the technical numbers that used to sit on the Dashboard
function sysNumbers(s) {
	var h = '<div class="box"><h3>System numbers</h3><div class="cards">';
	h += card('Ad blocking', s.div.active ? 'Active' : 'Inactive', s.div.active ? 'ok' : 'bad');
	h += card('DNS service', s.dns.running ? 'Running' : 'Stopped', s.dns.running ? 'ok' : 'bad');
	h += card('Blocked domains', fmt(s.blocking.count));
	h += card('List updated', esc(s.blocking.updated || '—'));
	h += card('Allowlist', fmt(s.lists.allow.count));
	h += card('Denylist', fmt(s.lists.deny.count));
	h += card('Wildcard', fmt(s.lists.wc.count));
	h += card('Extra block lists', fmt((s.extra || {}).exact + (s.extra || {}).wild));
	h += card('Services blocked', fmt(s.svc || 0)) + card('DNS memory', s.dns_mb ? esc(s.dns_mb) + '&nbsp;MB' : '—') + card('Safe Search', /1|2/.test(s.ss || '') ? 'On' : 'Off', /1|2/.test(s.ss || '') ? 'ok' : '') + card('Schedules active', fmt(s.sched_active || 0));
	h += '</div><details class="mt1"><summary>Files in use</summary><table class="t">';
	(s.blocking.files || []).forEach(function (f) { h += '<tr><td>Blocking</td><td class="mono" translate="no">' + esc(f) + '</td></tr>'; });
	['allow', 'deny', 'wc'].forEach(function (k) {
		var L = s.lists[k];
		h += '<tr><td>' + LISTS[k].name + '</td><td class="mono" translate="no">' + (L.path ? esc(L.path) + ' <span class="muted">(' + L.format + ')</span>' : '<span class="bad">not found</span>') + '</td></tr>';
	});
	return h + '</table></details></div>';
}

/* ----- Test a website / app domain ----- */
function testBox(full) {
	var h = '<div class="box"><h3>Is it blocked?</h3>';
	h += '<div class="row"><input class="in" id="dv-test-in" style="flex:1;min-width:220px" placeholder="example.com or https://example.com/page" onkeydown="if(event.key===\'Enter\')doTest()" value="' + esc(DV.testing || (DV.lastTest ? DV.lastTest.DOMAIN : '')) + '"/>';
	h += '<button class="btn g" onclick="doTest()">Test</button></div>';
	h += '<div id="dv-test-out">' + testResult() + '</div>';
	if (full) h += '<div class="muted mt3">Testing an app? Apps use many hidden domains. Open the app on your phone, then check <a href="#" onclick="go(\'act\');return false" style="color:#FFCC00">Activity → Recently blocked</a> to see what it tried to reach, and allow it from there.</div>';
	return h + '</div>';
}
function doTest() {
	var v = (el('dv-test-in').value || '').trim();
	var p = parseDomains(v);
	if (!p.good.length) { showMsg('bad', 'Enter a website like example.com'); return; }
	DV.testing = p.good[0];
	run('test', '-', p.good[0], 'Testing ' + p.good[0] + '…').then(function (st) {
		DV.testing = '';
		if (!st || !st.req.ok) return;
		return getFile('test.htm').then(function (t) {
			var r = {};
			t.split('\n').forEach(function (l) { var i = l.indexOf('|'); if (i > 0) r[l.slice(0, i)] = l.slice(i + 1); });
			DV.lastTest = r; render();
		});
	});
}
function testResult() {
	var r = DV.lastTest; if (!r) return '';
	var v = r.VERDICT, cls = v === 'BLOCKED' ? 'bad' : (v === 'NOT BLOCKED' ? 'ok' : 'warn');
	var d = r.DOMAIN, inA = DV.lists.allow.indexOf(d) >= 0, inD = DV.lists.deny.indexOf(d) >= 0;
	var h = '<div class="mt3"><div class="verdict ' + cls + '">' + esc(d) + ': ' + esc(v) + '</div>';
	h += '<table class="t">';
	h += '<tr><td>Router DNS answer</td><td class="mono">' + esc(r.ANSWER || '—') + '</td></tr>';
	h += '<tr><td>In blocking list</td><td>' + esc(r.HOSTS) + '</td></tr>';
	h += '<tr><td>In your allowlist</td><td>' + (inA ? '<span class="ok">yes</span>' : 'no') + '</td></tr>';
	h += '<tr><td>In your denylist</td><td>' + (inD ? '<span class="bad">yes</span>' : 'no') + '</td></tr>';
	h += '<tr><td>Wildcard match</td><td>' + esc(r.WC) + '</td></tr>';
	h += '<tr><td>In block lists</td><td>' + esc(r.LISTS || 'no') + '</td></tr>';
	h += '<tr><td>Blocked service</td><td>' + esc(r.SERVICES || 'no') + '</td></tr>';
	h += '</table><div class="row mt3">';
	h += inA ? '<button class="btn" onclick="quick(\'remove\',\'allow\')">Remove from allowlist</button>'
		: '<button class="btn g" onclick="quick(\'add\',\'allow\')">✓ Allow (whitelist)</button>';
	h += inD ? '<button class="btn" onclick="quick(\'remove\',\'deny\')">Remove from denylist</button>'
		: '<button class="btn r" onclick="quick(\'add\',\'deny\')">⛔ Block (blacklist)</button>';
	h += '<button class="btn" onclick="quick(\'add\',\'wc\')">Block + all subdomains</button>';
	h += '</div><div class="muted mt1">Devices may cache DNS for a few minutes. If a change doesn\'t show, turn Wi-Fi off and on, or clear the browser cache.</div></div>';
	return h;
}
function quick(op, list) {
	var d = DV.lastTest && DV.lastTest.DOMAIN; if (!d) return;
	editList(op, list, [d]).then(function () { if (list !== 'wc') setTimeout(function () { el('dv-test-in').value = d; doTest(); }, 300); });
}

/* ----- List editor ----- */
function viewList(k, s) {
	var L = LISTS[k], info = s.lists[k], h = '';
	h += testBox(false);
	h += '<div class="box"><h3>' + L.name + ' <span class="muted fwn">(' + fmt(info.count) + ')</span></h3>';
	h += '<div class="muted mb2">' + L.help + '</div>';
	if (!info.path) return h + '<div class="bad">This list file was not found on the router.</div></div>';
	h += '<textarea id="dv-add" placeholder="Add domains: one per line, or paste a list. URLs, *.domain and 0.0.0.0 lines are cleaned up for you."></textarea>';
	h += '<div class="row mt1"><button class="btn g" onclick="addFromBox(\'' + k + '\')">Add to ' + L.name + '</button>';
	h += '<span class="f1"></span><button class="btn" onclick="download(\'' + k + '\')">Download</button></div></div>';
	h += '<div class="box"><div class="row"><input class="in" id="dv-q" placeholder="Search…" oninput="drawItems(\'' + k + '\')" style="flex:1"/>';
	h += '<button class="btn s" onclick="selAll(\'' + k + '\')">Select shown</button>';
	h += '<button class="btn s r" onclick="removeSel(\'' + k + '\')">Remove selected</button></div>';
	h += '<div class="list" id="dv-items"></div><div class="muted mt1" id="dv-shown"></div></div>';
	return h;
}
function shown(k) {
	var q = ((el('dv-q') || {}).value || '').toLowerCase().trim();
	return DV.lists[k].filter(function (d) { return !q || d.indexOf(q) >= 0; });
}
function drawItems(k) {
	var box = el('dv-items'); if (!box) return;
	var arr = shown(k), max = 1500, h = '';
	if (!arr.length) h = '<div class="it muted">' + (DV.lists[k].length ? 'No matches' : 'This list is empty') + '</div>';
	arr.slice(0, max).forEach(function (d) {
		h += '<div class="it"><input type="checkbox" ' + (DV.sel[d] ? 'checked ' : '') + 'onchange="DV.sel[\'' + jq(d) + '\']=this.checked"/>' +
			'<span class="d">' + esc(d) + '</span>' +
			'<button class="btn s" onclick="testThis(\'' + jq(d) + '\')">Test</button>' +
			'<button class="btn s r" onclick="editList(\'remove\',\'' + k + '\',[\'' + jq(d) + '\'])">✕</button></div>';
	});
	box.innerHTML = h;
	el('dv-shown').textContent = arr.length > max ? 'Showing first ' + max + ' of ' + fmt(arr.length) + '. Use search to narrow down.' : '';
}
function testThis(d) { el('dv-test-in').value = d; doTest(); window.scrollTo(0, 0); }
function addFromBox(k) {
	var p = parseDomains(el('dv-add').value);
	if (!p.good.length) { showMsg('bad', 'No valid domains found.'); return; }
	if (p.bad.length) { ask(p.bad.length + ' item(s) are not valid domains and will be skipped:\n' + p.bad.slice(0, 8).join('\n'), { ok: 'Add the rest' }).then(function (o) { if (o) editList('add', k, p.good); }); return; }
	editList('add', k, p.good);
}
function selAll(k) { shown(k).forEach(function (d) { DV.sel[d] = true; }); drawItems(k); }
function removeSel(k) {
	var arr = DV.lists[k].filter(function (d) { return DV.sel[d]; });
	if (!arr.length) { showMsg('bad', 'Nothing selected.'); return; }
	ask('Remove ' + arr.length + ' domain(s) from the ' + LISTS[k].name + '?', { ok: 'Remove', danger: 1 }).then(function (o) { if (o) editList('remove', k, arr); });
}
function download(k) {
	var a = document.createElement('a');
	a.href = URL.createObjectURL(new Blob([DV.lists[k].join('\n') + '\n'], { type: 'text/plain' }));
	a.download = 'diversion-' + k + '.txt'; document.body.appendChild(a); a.click(); a.remove();
}

/* ----- Activity ----- */
function loadStats() {
	return run('stats', '-', '-', 'Reading DNS log…').then(function (st) {
		if (!st || !st.req.ok) return;
		return getFile('stats.htm').then(function (t) {
			var S = { Q: 0, B: 0, D: [], R: [], C: [] };
			t.split('\n').forEach(function (l) {
				var p = l.split('|');
				if (p[0] === 'Q' || p[0] === 'B') S[p[0]] = +p[1];
				else if (S[p[0]]) S[p[0]].push(p.slice(1));
			});
			DV.stats = S; render();
		});
	});
}
function actRow(d, n) {
	var inA = DV.lists.allow.indexOf(d) >= 0;
	return '<tr><td class="mono">' + esc(d) + '</td>' + (n != null ? '<td class="n">' + esc(n) + '</td>' : '') +
		'<td style="width:112px;text-align:right">' + (inA ? '<span class="ok">allowed</span>' :
		'<button class="btn s" onclick="testThis2(\'' + jq(d) + '\')">Test</button> <button class="btn s g" onclick="editList(\'add\',\'allow\',[\'' + jq(d) + '\'])">Allow</button>') + '</td></tr>';
}
function testThis2(d) { DV.tab = 'dash'; render(); el('dv-test-in').value = d; window.scrollTo(0, 0); doTest(); }
function viewAct(s) {
	var top = topSitesBox();
	if (!s.log_on) return top + logBar(s) + '<div class="muted">The rest of Activity needs the full query log. Turn it on for an hour, use the internet for a few minutes, then come back.</div>';
	var S = DV.stats, h = top + '<div class="row mb3"><button class="btn" onclick="loadStats()">Refresh activity</button><span class="muted">From the last 30,000 log lines</span></div>';
	if (!S) return h + '<div class="muted">Loading…</div>';
	var pct = S.Q ? Math.round(S.B * 100 / S.Q) : 0;
	h += '<div class="cards">' + card('DNS queries', fmt(S.Q)) + card('Blocked', fmt(S.B), 'bad') + card('Blocked %', pct + '%') + card('Busiest device', esc(devName((S.C[0] || [])[1] || '—'))) + '</div>';
	h += '<div class="two"><div class="box"><h3>Recently blocked</h3><div class="muted mb1">Newest first. If an app or site broke, its domain is probably near the top.</div><table class="t">';
	S.R.forEach(function (r) { h += actRow(r[1]); });
	if (!S.R.length) h += '<tr><td class="muted">Nothing blocked yet</td></tr>';
	h += '</table></div><div class="box"><h3>Most blocked</h3><table class="t">';
	S.D.forEach(function (r) { h += actRow(r[1], fmt(+r[0])); });
	h += '</table></div></div>';
	h += '<div class="box"><h3>Busiest devices</h3><table class="t">';
	S.C.forEach(function (r) { h += '<tr><td>' + devLabel(r[1]) + '</td><td class="n">' + fmt(+r[0]) + '</td><td style="width:90px;text-align:right"><button class="btn s" onclick="DV.logF.ip=\'' + jq(r[1]) + '\';go(\'log\')">View log</button></td></tr>'; });
	return h + '</table></div>';
}


/* ----- Block lists (curated sources) ----- */
var CATS = ['Ads & trackers', 'Security', 'Device tracking', 'Content filters', 'Allowlists', 'Custom lists'];
function fetchSources() {
	return getFile('sources.htm').then(function (t) { DV.src = JSON.parse(t); }).catch(function () {});
}
function loadSources() {
	return fetchSources().then(function () { render(); if (DV.src && DV.src.updating) watchJob(); });
}
function watchJob() {
	if (DV.watching) return; DV.watching = true;
	(function tick() {
		Promise.all([fetchSources(), getFile('srclog.htm').then(function (t) { DV.srclog = t; }).catch(function () {})]).then(function () {
			if (DV.tab === 'lists') render();
			if (DV.src && DV.src.updating) setTimeout(tick, 2000);
			else {
				DV.watching = false;
				send('refresh', '-', '-').then(function () { return Promise.all([loadLists(), fetchServices()]); }).then(function () { showMsg('ok', 'Block lists are up to date.'); render(); }).catch(function () {});
			}
		});
	})();
}
function srcCmd(op, list, items, text) {
	return run(op, list, items, text).then(function (st) { if (st && st.req.ok) setTimeout(watchJob, 800); });
}
function toggleSrc(id, on) {
	var x = (DV.src.sources || []).filter(function (s) { return s.id === id; })[0];
	if (on && x && /^hz_(light|promini|multi|pro)$/.test(id)) {
		var other = DV.src.sources.filter(function (s) { return s.on && s.id !== id && /^hz_(light|promini|multi|pro)$/.test(s.id); });
		if (other.length) {
			ask('HaGeZi tiers overlap. ' + other.map(function (o) { return o.name; }).join(', ') + ' is already on. Turn this one on anyway?', { ok: 'Turn on' }).then(function (o) {
				if (o) srcCmd('src_on', '-', id, 'Turning on ' + (x ? x.name : id) + '…'); else render();
			});
			return;
		}
	}
	srcCmd(on ? 'src_on' : 'src_off', '-', id, (on ? 'Turning on ' : 'Turning off ') + (x ? x.name : id) + '…');
}
function viewSources() {
	var S = DV.src, h = '';
	if (!S) return '<div class="muted">Loading…</div>';
	if (!S.data_ok) h += '<div class="msg bad db">The USB drive is not mounted, so block lists can\'t be stored.</div>';
	var t = (S.totals || '0|0').split('|'), ex = +t[0] || 0, wi = +t[1] || 0;
	var load = Math.round((ex / 400000 + wi / 150000) * 100), col = load < 60 ? '#2E9E5B' : (load < 90 ? '#D9A520' : '#C2554F');
	h += '<div class="box"><h3>Extra block lists</h3>';
	h += '<div class="row jb"><div>' + fmt(ex) + ' exact domains · ' + fmt(wi) + ' wildcard rules</div><div class="muted">Router load ' + load + '%</div></div>';
	h += '<div class="gauge"><div style="width:' + Math.min(load, 100) + '%;background:' + col + '"></div></div>';
	h += '<div class="muted">Rough guide for an RT-AC87U. Stay in the green. Wildcard rules use more memory than exact domains. These lists add to Diversion\'s own blocking list.</div>';
	var st = DV.st || {}, L = (st.lean || '').split('|'), leanOn = st.lean_on !== false;
	h += '<div class="src" style="margin-top:8px;border-top:1px solid #3A474B;padding-top:10px"><label class="sw"><input type="checkbox"' + (leanOn ? ' checked' : '') + (S.updating ? ' disabled' : '') + ' onchange="srcCmd(\'lean\',\'-\',this.checked?\'on\':\'off\',\'Rebuilding lists…\')"/><span></span></label>';
	h += '<div class="bd"><div class="nm">Lean mode <span class="badge rec">saves memory</span></div><div class="muted">Skips rules that would have no effect: domains Diversion already blocks, and subdomains already covered by a broader rule.</div>';
	if (L.length >= 6 && leanOn) {
		var before = (+L[0] || 0) + (+L[1] || 0), after = (+L[2] || 0) + (+L[3] || 0), cut = before - after;
		h += '<div style="font-size:12px;margin-top:3px"><span class="ok">' + fmt(cut) + ' duplicate rules skipped</span> (' + fmt(+L[4] || 0) + ' already in Diversion, ' + fmt(+L[5] || 0) + ' under a broader rule) · ' + fmt(before) + ' → ' + fmt(after) + (before ? ' (' + Math.round(cut * 100 / before) + '% smaller)' : '') + '</div>';
	}
	if (st.dns_mb) h += '<div style="font-size:12px;margin-top:2px" class="muted">DNS server memory now: ' + esc(st.dns_mb) + ' MB</div>';
	h += '</div></div>';
	h += '<div class="row mt3"><button class="btn g" onclick="srcCmd(\'src_update\',\'-\',\'-\',\'Starting update…\')"' + (S.updating ? ' disabled' : '') + '>Update all now</button>';
	h += '<span class="muted" style="margin-left:8px">Automatic updates</span><select class="in" onchange="run(\'src_sched\',\'-\',this.value,\'Saving…\')">';
	['daily', 'weekly', 'off'].forEach(function (o) { h += '<option value="' + o + '"' + (S.schedule === o ? ' selected' : '') + '>' + { daily: 'Daily (4:40 am)', weekly: 'Weekly (Sunday)', off: 'Off' }[o] + '</option>'; });
	h += '</select></div>';
	if (S.updating || DV.srclog) h += '<pre style="margin-top:10px;max-height:150px;overflow:auto">' + (S.updating ? 'Working…\n' : '') + esc(DV.srclog || '') + '</pre>';
	h += '</div>';
	CATS.forEach(function (c) {
		var items = (S.sources || []).filter(function (s) { return s.cat === c; });
		if (!items.length && c !== 'Custom lists') return;
		h += '<div class="box"><h3>' + esc(c) + '</h3>';
		if (c === 'Allowlists') h += '<div class="muted" style="margin-bottom:4px">Domains from these lists are copied into your Diversion allowlist, and taken out again when you turn a list off.</div>';
		items.forEach(function (x) {
			var st = '';
			if (x.on || x.count) {
				st = x.count ? fmt(x.count) + ' domains' + (x.updated ? ' · updated ' + esc(x.updated) : '') : 'Not downloaded yet';
				if (!x.ok) st = '<span class="bad">' + esc(x.msg) + '</span>' + (x.count ? ' · using last good copy (' + fmt(x.count) + ')' : '');
				else if (/certificate/.test(x.msg)) st += ' <span class="warn">· certificate not checked</span>';
			}
			h += '<div class="src"><label class="sw"><input type="checkbox"' + (x.on ? ' checked' : '') + (S.updating || DV.busy ? ' disabled' : '') + ' onchange="toggleSrc(\'' + x.id + '\',this.checked)"/><span></span></label>';
			h += '<div class="bd"><div class="nm">' + esc(x.name) + (x.rec ? '<span class="badge rec">Recommended</span>' : '') + (x.type === 'allow' ? '<span class="badge al">Allowlist</span>' : '') + (x.kind === 'wild' ? '<span class="badge w">Wildcard</span>' : '') + (x.size && x.size !== '?' ? '<span class="badge">~' + esc(x.size) + '</span>' : '') + '</div>';
			h += '<div class="muted">' + esc(x.desc) + '</div>' + (st ? '<div style="font-size:12px;margin-top:3px">' + st + '</div>' : '') + '</div>';
			if (/^c\d/.test(x.id)) h += '<button class="btn s r" onclick="ask(\'Delete this list?\',{danger:1,ok:\'Delete\'}).then(function(o){if(o)srcCmd(\'src_del\',\'-\',\'' + x.id + '\',\'Deleting…\')})">Delete</button>';
			h += '</div>';
		});
		if (c === 'Custom lists') {
			if (!items.length) h += '<div class="muted">Add any list by URL. Hosts files, plain domain lists and AdGuard-style lists all work.</div>';
			h += '<div class="row mt3"><input class="in" id="cl-name" placeholder="Name" style="width:130px"/><input class="in" id="cl-url" placeholder="https://… list URL" style="flex:1;min-width:200px"/></div>';
			h += '<div class="row mt1"><select class="in" id="cl-type"><option value="block">Block these domains</option><option value="allow">Allow these domains</option></select>';
			h += '<select class="in" id="cl-kind"><option value="exact">Exact domains</option><option value="wild">Wildcard (domain + subdomains)</option></select>';
			h += '<button class="btn g" onclick="addCustom()">Add list</button></div>';
		}
		h += '</div>';
	});
	return h;
}
function addCustom() {
	var n = el('cl-name').value.trim(), u = el('cl-url').value.trim();
	if (!/^https?:\/\/\S+$/.test(u)) { showMsg('bad', 'Enter a full URL starting with https://'); return; }
	srcCmd('src_add', el('cl-type').value, el('cl-kind').value + ',' + encodeURIComponent(n || 'Custom list') + ',' + encodeURIComponent(u), 'Adding list…');
}


/* ----- Service blocking ----- */
var SVC_CATS = ['Social media', 'Messaging & calls', 'Video & streaming', 'Music & audio', 'Gaming', 'Dating', 'Adult content', 'Shopping', 'Gambling', 'VPN & proxy', 'File sharing'];
function fetchServices() {
	return getFile('services.htm').then(function (t) { DV.svc = JSON.parse(t); DV.svcErr = ''; })
		.catch(function (e) { DV.svcErr = (e && e.message) || 'unknown error'; });
}
function loadServices() {
	return fetchServices().then(function () { if (!DV.svcSel) svcReset(); render(); });
}
function svcReset() {
	DV.svcSel = {};
	((DV.svc && DV.svc.on) || []).forEach(function (id) { DV.svcSel[id] = true; });
}
function svcSaved(id) { return ((DV.svc && DV.svc.on) || []).indexOf(id) >= 0; }
function svcDirty() {
	if (!DV.svc || !DV.svcSel) return false;
	return (DV.svc.services || []).some(function (x) { return !!DV.svcSel[x.id] !== svcSaved(x.id); });
}
function svcShown() {
	var q = ((el('svq') || {}).value || DV.svcQ || '').toLowerCase().trim(), f = DV.svcF || 'all';
	return (DV.svc.services || []).filter(function (x) {
		if (q && x.name.toLowerCase().indexOf(q) < 0 && x.cat.toLowerCase().indexOf(q) < 0) return false;
		if (f === 'on' && !DV.svcSel[x.id]) return false;
		if (f === 'off' && DV.svcSel[x.id]) return false;
		return true;
	});
}
function viewServices() {
	var S = DV.svc;
	if (!S && DV.svcErr) return '<div class="msg bad db">The router has not produced the service list yet (' + esc(DV.svcErr) + '). Tap Refresh on the Dashboard, then come back. If this keeps happening, run <span class="mono">sh /jffs/addons/divui/divui.sh status</span> over SSH and send the output.</div>';
	if (!S) return '<div class="muted">Loading…</div>';
	if (!DV.svcSel) svcReset();
	var nOn = (S.services || []).filter(function (x) { return DV.svcSel[x.id]; }).length, dirty = svcDirty();
	var h = '<div class="svbar"><div class="row">';
	h += '<input class="in" id="svq" placeholder="Search services…" value="' + esc(DV.svcQ || '') + '" oninput="DV.svcQ=this.value;svcDraw()" style="flex:1;min-width:160px"/>';
	h += '<select class="in" onchange="DV.svcF=this.value;svcDraw()">';
	[['all', 'All services'], ['on', 'Blocked'], ['off', 'Not blocked']].forEach(function (o) { h += '<option value="' + o[0] + '"' + ((DV.svcF || 'all') === o[0] ? ' selected' : '') + '>' + o[1] + '</option>'; });
	h += '</select>';
	h += '<button class="btn" onclick="svcReset();render()"' + (dirty ? '' : ' disabled') + '>Undo changes</button>';
	h += '<button class="btn g" id="svsave" onclick="svcSave()"' + (dirty ? '' : ' disabled') + '>Save</button></div>';
	h += '<div class="muted mt1" id="svsum">' + svcSummary(nOn, dirty) + '</div></div>';
	if ((S.conflicts || []).length) {
		h += '<div class="msg info db">These allowlist entries keep parts of blocked services working: ' + S.conflicts.map(esc).join(', ') + '. Remove them in the Allowlist tab if you want the block to be complete.</div>';
	}
	h += '<div id="svbody"></div>';
	h += '<div class="row" style="justify-content:flex-end;margin:4px 0 8px"><button class="btn g" onclick="svcSave()"' + (dirty ? '' : ' disabled') + '>Save</button></div>';
	h += '<div class="muted">Blocking applies to every device on your network. Ticked services are blocked; untick to allow again. Items marked <span class="badge" style="background:#6B5A2A">partial</span> can only be partly blocked with DNS (tap the label for why). Turn on <b>Encrypted DNS (DoH) servers</b> in Block lists so phones can\'t bypass these blocks.</div>';
	setTimeout(svcDraw, 0);
	return h;
}
function svcSummary(nOn, dirty) {
	return '<b>' + nOn + '</b> of ' + (DV.svc.services || []).length + ' services ticked · ' + fmt(DV.svc.rules) + ' domain rules active' + (dirty ? ' · <span class="warn">unsaved changes</span>' : '');
}
function svcDraw() {
	var box = el('svbody'); if (!box || !DV.svc) return;
	var items = svcShown(), h = '';
	SVC_CATS.forEach(function (c) {
		var list = items.filter(function (x) { return x.cat === c; });
		if (!list.length) return;
		var all = (DV.svc.services || []).filter(function (x) { return x.cat === c; });
		var on = all.filter(function (x) { return DV.svcSel[x.id]; }).length;
		h += '<div class="box"><div class="svhd"><h3 class="m0">' + esc(c) + ' <span class="muted fwn">(' + on + '/' + all.length + ' blocked)</span></h3>';
		h += '<span class="row g6"><button type="button" class="btn s r" onclick="svcCat(\'' + jq(c) + '\',true)">Block all</button><button type="button" class="btn s" onclick="svcCat(\'' + jq(c) + '\',false)">Allow all</button></span></div><div class="svgrid">';
		list.forEach(function (x) {
			var sel = !!DV.svcSel[x.id], chg = sel !== svcSaved(x.id);
			var tag = '';
			if (x.flag === 'partial') tag = '<button type="button" class="p" data-act="note" data-note="' + esc(x.note) + '" aria-label="About partial blocking: ' + esc(x.note) + '">partial</button>';
			else if (/^list:/.test(x.flag)) tag = '<button type="button" class="l" data-act="note" data-note="' + esc(x.note) + '" aria-label="About this list: ' + esc(x.note) + '">list</button>';
			else if (x.note) tag = '<button type="button" class="l" data-act="note" data-note="' + esc(x.note) + '" aria-label="Note: ' + esc(x.note) + '">i</button>';
			h += '<label class="svit' + (sel ? ' on' : '') + (chg ? ' chg' : '') + '" title="' + esc(x.n ? x.n + ' domains' : x.note) + '"><input type="checkbox"' + (sel ? ' checked' : '') + ' onchange="svcTick(\'' + x.id + '\',this.checked)"/><span class="nm2">' + esc(x.name) + '</span>' + tag + '</label>';
		});
		h += '</div></div>';
	});
	if (!h) h = '<div class="box muted">No services match.</div>';
	box.innerHTML = h;
	svcBar();
}
function svcBar() {
	var dirty = svcDirty(), nOn = (DV.svc.services || []).filter(function (x) { return DV.svcSel[x.id]; }).length;
	var sum = el('svsum'); if (sum) sum.innerHTML = svcSummary(nOn, dirty);
	var bs = document.querySelectorAll('#dv .svbar .btn, #dv .row .btn.g');
	for (var i = 0; i < bs.length; i++) if (/Save|Undo/.test(bs[i].textContent)) bs[i].disabled = !dirty || DV.busy;
}
function svcTick(id, on) { if (on) DV.svcSel[id] = true; else delete DV.svcSel[id]; svcDraw(); }
function svcCat(c, on) {
	svcShown().forEach(function (x) { if (x.cat === c) { if (on) DV.svcSel[x.id] = true; else delete DV.svcSel[x.id]; } });
	svcDraw();
}
function svcSave() {
	if (DV.busy || !svcDirty()) return;
	var ids = Object.keys(DV.svcSel).filter(function (k) { return DV.svcSel[k]; });
	var bs = batches(ids), i = 0;
	setBusy(true, 'Saving service blocks…');
	function next() {
		if (i >= bs.length) return Promise.resolve();
		var b = bs[i++];
		return send('svc_part', '-', b.join(',')).then(next);
	}
	send('svc_begin', '-', '-').then(next).then(function () { return send('svc_commit', '-', '-'); }).then(function (st) {
		return Promise.all([fetchServices(), fetchSources(), loadLists()]).then(function () {
			setBusy(false);
			showMsg(st.req.ok ? 'ok' : 'bad', st.req.msg);
			if (st.req.ok) { svcReset(); if (/background/.test(st.req.msg)) setTimeout(watchJob, 800); }
			render();
		});
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); });
}


/* ===== 2.5: device names ===== */
DV.dev = {};
function loadDevices() {
	return getFile('devices.htm').then(function (t) {
		var m = {}, all = [];
		t.split('\n').forEach(function (l) {
			var p = l.split('|'); if (!p[0]) return;
			var d = { ip: p[0], name: p[1] || '', mac: p[2] || '', maker: p[3] || '', prof: p[4] === 'normal' ? '' : (p[4] || ''), person: p[5] || '' };
			if (p[0] !== '-') m[p[0]] = d;
			if (d.mac) all.push(d);
		});
		DV.dev = m; DV.devs = all;
		return getFile('names.htm').catch(function () { return ''; }).then(function (t) {
			t.split('\n').forEach(function (l) {
				var i = l.indexOf('|'); if (i < 0) return;
				var mac = l.slice(0, i), nm = l.slice(i + 1); try { nm = decodeURIComponent(nm); } catch (e) {}
				all.forEach(function (d) { if (d.mac === mac) { d.rname = d.name; d.name = nm; d.own = true; } });
			});
			return getFile('people.htm');
		}).then(function (t) {
			var pl = [];
			t.split('\n').forEach(function (l) {
				var p = l.split('|'); if (!p[0] || !p[1]) return;
				var nm = p[1]; try { nm = decodeURIComponent(p[1]); } catch (e) {}
				pl.push({ id: p[0], name: nm, prof: p[2] === 'normal' ? '' : (p[2] || '') });
			});
			DV.people = pl;
			return getFile('bedtime.htm').then(function (t) {
				var bd = {};
				t.split('\n').forEach(function (l) {
					var p = l.split('|'); if (!p[0] || p.length < 5) return;
					var days = {}; p[1].split('').forEach(function (d) { days[d] = 1; });
					bd[p[0]] = { on: p[4] === '1', st: p[2].slice(0, 2) + ':' + p[2].slice(2), en: p[3].slice(0, 2) + ':' + p[3].slice(2), days: days };
				});
				DV.bed = bd;
				return getFile('focus.htm').then(function (t) {
					var fo = {}, fc = null;
					t.split('\n').forEach(function (l) {
						var p = l.split('|'); if (!p[0]) return;
						if (p[0] === 'c') { if (p[2] === 'set') fc = p[1]; return; }
						if (p.length < 5) return;
						var days = {}; p[1].split('').forEach(function (d) { days[d] = 1; });
						fo[p[0]] = { on: p[4] === '1', st: p[2].slice(0, 2) + ':' + p[2].slice(2), en: p[3].slice(0, 2) + ':' + p[3].slice(2), days: days };
					});
					DV.focus = fo; DV.focusCats = fc;
				}).catch(function () { DV.focus = {}; DV.focusCats = null; });
			}).catch(function () { DV.bed = {}; });
		}).catch(function () { DV.people = []; });
	}).catch(function () {});
}
function devGuess(d) {
	if (!d) return '';
	if (d.name) return d.name;
	if (d.maker) return d.maker + ' device ' + d.mac.slice(-5).replace(':', '');
	return '';
}
function devName(ip) { var g = devGuess(DV.dev[ip]); return g || ip; }
function devLabel(ip) { var g = devGuess(DV.dev[ip]); return g ? esc(g) + ' <span class="muted">' + esc(ip) + '</span>' : esc(ip); }

/* ===== 2.5: pause ===== */
var PAUSE_QUICK = [[10, '10 min'], [30, '30 min'], [60, '1 hr']];
var PAUSE_MORE = [[120, '2 hr'], [180, '3 hr'], [240, '4 hr'], [300, '5 hr'], [360, '6 hr'], [480, '8 hr'], [720, '12 hr'], [1440, '24 hr']];
function clockAt(ms) { var d = new Date(ms); return ('0' + d.getHours()).slice(-2) + ':' + ('0' + d.getMinutes()).slice(-2); }
function durWords(min) { min = Math.max(1, Math.round(min)); var h = Math.floor(min / 60), m = min % 60; return (h ? h + ' h' : '') + (h && m ? ' ' : '') + (m ? m + ' min' : ''); }
function minsToMorning() { var n = new Date(), t = new Date(n); t.setHours(7, 0, 0, 0); if (t <= n) t.setDate(t.getDate() + 1); return Math.round((t - n) / 60000); }
function pauseGo(v, label) {
	DV.pauseMore = false;
	run('pause', '-', String(v), label === 'resume' ? 'Turning blocking back on…' : 'Pausing blocking ' + label + '…');
}
function pauseBtn(v, txt, sub) {
	var lbl = v === 'morning' ? 'until 7:00 AM' : 'for ' + txt;
	return '<button type="button" class="btn" style="min-height:36px" onclick="pauseGo(\'' + v + '\',\'' + lbl + '\')" title="Ends at ' + sub + '">' + txt + '</button>';
}
function pauseGrid() {
	var now = Date.now(), h = '<div class="pausegrid" role="group" aria-label="Pause length">';
	PAUSE_QUICK.concat(PAUSE_MORE).forEach(function (o) { h += pauseBtn(o[0], o[1], clockAt(now + o[0] * 60000)); });
	var mm = minsToMorning();
	h += '<button type="button" class="btn" style="min-height:36px;grid-column:span 2" onclick="pauseGo(\'morning\',\'until 7:00 AM\')">Until 7:00 AM <span class="muted sm">(' + durWords(mm) + ')</span></button>';
	h += '</div><div class="muted sm mt1">While paused, ads and trackers are not blocked. Strict devices keep their category blocks and Safe Search, and bedtimes still apply. Blocking turns back on by itself.</div>';
	return h;
}
function pauseBar(s) {
	var left = +s.paused || 0, h;
	if (left > 0) {
		var until = s.pause_until ? +s.pause_until * 1000 : Date.now() + left * 1000;
		h = '<div class="pausebar on" role="status"><b>Blocking is paused</b><span>until ' + clockAt(until) + ' · ' + durWords(left / 60) + ' left</span><span class="f1"></span>';
		h += '<button type="button" class="btn" aria-expanded="' + !!DV.pauseMore + '" onclick="DV.pauseMore=!DV.pauseMore;render()">' + (DV.pauseMore ? 'Close' : 'Change') + '</button>';
		h += '<button type="button" class="btn g" onclick="pauseGo(0,\'resume\')">Resume now</button></div>';
		if (DV.pauseMore) h += '<div class="box" style="margin-top:-6px">Pause again from now for:' + pauseGrid() + '</div>';
		return h;
	}
	h = '<div class="pausebar"><b>Pause blocking</b><span class="muted">for when a site or app breaks</span><span class="f1"></span>';
	var now = Date.now();
	if (!DV.pauseMore) PAUSE_QUICK.forEach(function (o) { h += pauseBtn(o[0], o[1], clockAt(now + o[0] * 60000)); });
	h += '<button type="button" class="btn" aria-expanded="' + !!DV.pauseMore + '" onclick="DV.pauseMore=!DV.pauseMore;render()">' + (DV.pauseMore ? 'Close' : 'More…') + '</button></div>';
	if (DV.pauseMore) h += '<div class="box" style="margin-top:-6px"><b>Pause for</b>' + pauseGrid() + '</div>';
	return h;
}

/* ===== 2.5: live query log ===== */
DV.logF = { ip: '', q: '', mode: '' };
function loadLog() {
	var f = DV.logF;
	return run('qlog', '-', f.ip + ',' + f.q.replace(/[^a-z0-9._-]/g, '') + ',' + f.mode, DV.live ? null : 'Reading DNS log…').then(function (st) {
		if (!st) return;
		return getFile('qlog.htm').then(function (t) { DV.qlog = t.split('\n').filter(Boolean).map(function (l) { return l.split('|'); }); render(); });
	});
}
function stopLive() { if (DV.liveT) { clearInterval(DV.liveT); DV.liveT = null; } DV.live = false; }
function toggleLive(on) {
	stopLive();
	if (on) { DV.live = true; DV.liveT = setInterval(function () { if (!DV.busy && DV.tab === 'log') loadLog(); }, 10000); }
	render();
}
function viewLog() {
	var h = '<div class="box"><div class="row">';
	h += '<select class="in" onchange="DV.logF.ip=this.value;loadLog()"><option value="">All devices</option>';
	Object.keys(DV.dev).sort(function (a, b) { return devName(a).localeCompare(devName(b)); }).forEach(function (ip) {
		if (ip === '127.0.0.1') return;
		h += '<option value="' + esc(ip) + '"' + (DV.logF.ip === ip ? ' selected' : '') + '>' + esc(devName(ip)) + (DV.dev[ip].name ? ' (' + esc(ip) + ')' : '') + '</option>';
	});
	h += '</select><input class="in" placeholder="Filter by domain…" value="' + esc(DV.logF.q) + '" onkeydown="if(event.key===\'Enter\'){DV.logF.q=this.value.toLowerCase();loadLog()}" style="flex:1;min-width:140px"/>';
	h += '<select class="in" onchange="DV.logF.mode=this.value;loadLog()">';
	[['', 'All'], ['blocked', 'Blocked'], ['allowed', 'Allowed']].forEach(function (o) { h += '<option value="' + o[0] + '"' + (DV.logF.mode === o[0] ? ' selected' : '') + '>' + o[1] + '</option>'; });
	h += '</select><button class="btn" onclick="loadLog()">Refresh</button>';
	h += '<label class="muted" style="display:flex;align-items:center;gap:4px"><input type="checkbox"' + (DV.live ? ' checked' : '') + ' onchange="toggleLive(this.checked)"/> Live (10 s)</label></div></div>';
	h += logBar(DV.st || {});
	if (DV.st && !DV.st.log_on) return h;
	if (!DV.qlog) return h + '<div class="muted">Loading…</div>';
	h += '<div class="box" style="padding:6px"><table class="t lg">';
	if (!DV.qlog.length) h += '<tr><td class="muted">No matching lookups in the recent log.</td></tr>';
	DV.qlog.forEach(function (r) {
		var tm = r[0], ip = r[1], ty = r[2], d = r[3], stt = r[4];
		var act = stt === 'blocked'
			? '<button class="btn s g" onclick="editList(\'add\',\'allow\',[\'' + jq(d) + '\'])">Allow</button>'
			: '<button class="btn s r" onclick="editList(\'add\',\'deny\',[\'' + jq(d) + '\'])">Block</button>';
		h += '<tr><td class="muted" style="width:62px">' + esc(tm) + '</td><td style="width:150px">' + devLabel(ip) + '</td><td class="mono">' + esc(d) + ' <span class="muted">' + esc(ty) + '</span></td>';
		h += '<td style="width:60px"><span class="st ' + esc(stt) + '">' + esc(stt) + '</span></td><td style="width:60px;text-align:right">' + act + '</td></tr>';
	});
	return h + '</table><div class="muted mt1">Newest first, up to 300 lookups. Device names come from the router\'s client list.</div></div>';
}

/* ===== 2.5: schedules ===== */
var DAYS = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];
function loadSched() {
	return getFile('sched.htm').then(function (t) {
		DV.sched = JSON.parse(t);
		if (!DV.schEdit) DV.schEdit = DV.sched.items.map(function (x) { return { id: x.id, name: x.name.replace(/_/g, ' '), days: x.days, start: x.start, end: x.end, on: x.on, svcs: x.svcs ? x.svcs.split('+') : [], active: x.active }; });
		render();
	}).catch(function () { DV.sched = { items: [], active: [], now: '' }; if (!DV.schEdit) DV.schEdit = []; render(); });
}
function hhmm(v) { return v.slice(0, 2) + ':' + v.slice(2, 4); }
function svcNameById(id) { var x = ((DV.svc && DV.svc.services) || []).filter(function (s) { return s.id === id; })[0]; return x ? x.name : id; }
function viewSched() {
	if (!DV.schEdit || !DV.svc) return '<div class="muted">Loading…</div>';
	var h = '<div class="box"><div class="row jb"><div><b>Block services at set times</b><div class="muted">Router time now: ' + esc((DV.sched && DV.sched.now) || '') + '. Applies to every device. Overnight times (e.g. 22:00 to 06:00) work.</div></div>';
	h += '<div class="row"><button class="btn" onclick="schAdd()">+ Add schedule</button><button class="btn g" onclick="schSave()">Save schedules</button></div></div></div>';
	if (!DV.schEdit.length) h += '<div class="box muted">No schedules yet. Example: block Gaming and Social media on school nights from 22:00 to 06:00.</div>';
	DV.schEdit.forEach(function (x, i) {
		h += '<div class="box"><div class="row jb">';
		h += '<div class="row"><label class="sw"><input type="checkbox"' + (x.on ? ' checked' : '') + ' onchange="DV.schEdit[' + i + '].on=this.checked;render()"/><span></span></label>';
		h += '<input class="in" value="' + esc(x.name) + '" maxlength="40" onchange="DV.schEdit[' + i + '].name=this.value" style="width:200px"/>';
		if (x.active) h += '<span class="badge rec">Active now</span>';
		h += '</div><button class="btn s r" onclick="ask(\'Delete this schedule?\',{danger:1,ok:\'Delete\'}).then(function(o){if(o){DV.schEdit.splice(' + i + ',1);render()}})">Delete</button></div>';
		h += '<div style="margin:8px 0">';
		DAYS.forEach(function (d, k) { h += '<span class="day' + (x.days.indexOf(String(k)) >= 0 ? ' on' : '') + '" onclick="schDay(' + i + ',' + k + ')">' + d + '</span>'; });
		h += ' <span class="muted" style="margin:0 6px">from</span><input type="time" value="' + hhmm(x.start) + '" onchange="DV.schEdit[' + i + '].start=this.value.replace(\':\',\'\')"/>';
		h += ' <span class="muted" style="margin:0 6px">to</span><input type="time" value="' + hhmm(x.end) + '" onchange="DV.schEdit[' + i + '].end=this.value.replace(\':\',\'\')"/></div>';
		h += '<div><b>' + x.svcs.length + ' service(s):</b> <span class="muted">' + (x.svcs.length ? x.svcs.map(svcNameById).map(esc).join(', ') : 'none picked yet') + '</span> ';
		h += '<a style="color:#FFCC00;cursor:pointer;text-decoration:underline" onclick="DV.schPick=(DV.schPick===' + i + '?-1:' + i + ');render()">' + (DV.schPick === i ? 'Done' : 'Choose services') + '</a></div>';
		if (DV.schPick === i) h += schPicker(i);
		h += '</div>';
	});
	if (DV.schEdit.length) h += '<div class="row" style="justify-content:flex-end"><button class="btn g" onclick="schSave()">Save schedules</button></div>';
	return h;
}
function schPicker(i) {
	var x = DV.schEdit[i], h = '<div class="mt2 bt pt2">';
	SVC_CATS.forEach(function (c) {
		var list = (DV.svc.services || []).filter(function (s) { return s.cat === c && !/^list:/.test(s.flag); });
		if (!list.length) return;
		h += '<div class="svhd mt1"><b>' + esc(c) + '</b><span class="row g6"><button type="button" class="btn s" onclick="schCat(' + i + ',\'' + jq(c) + '\',true)">All</button><button type="button" class="btn s" onclick="schCat(' + i + ',\'' + jq(c) + '\',false)">None</button></span></div><div class="svgrid">';
		list.forEach(function (s) {
			var on = x.svcs.indexOf(s.id) >= 0;
			h += '<label class="svit' + (on ? ' on' : '') + '"><input type="checkbox"' + (on ? ' checked' : '') + ' onchange="schSvc(' + i + ',\'' + s.id + '\',this.checked)"/><span class="nm2">' + esc(s.name) + '</span></label>';
		});
		h += '</div>';
	});
	return h + '</div>';
}
function schDay(i, k) { var x = DV.schEdit[i], d = String(k); x.days = x.days.indexOf(d) >= 0 ? x.days.replace(d, '') : (x.days + d).split('').sort().join(''); render(); }
function schSvc(i, id, on) { var a = DV.schEdit[i].svcs, k = a.indexOf(id); if (on && k < 0) a.push(id); if (!on && k >= 0) a.splice(k, 1); render(); }
function schCat(i, c, on) { (DV.svc.services || []).forEach(function (s) { if (s.cat === c && !/^list:/.test(s.flag)) schSvc(i, s.id, on); }); }
function schAdd() { DV.schEdit.push({ id: 's' + String(Date.now()).slice(-7), name: 'Bedtime', days: '01234', start: '2200', end: '0600', on: true, svcs: [] }); DV.schPick = DV.schEdit.length - 1; render(); }
function schSave() {
	if (DV.busy) { waitIdle(0).then(function () { if (!DV.busy) schSave(); }); return; }
	for (var i = 0; i < DV.schEdit.length; i++) {
		var x = DV.schEdit[i];
		if (!x.days) { showMsg('bad', '"' + x.name + '" has no days picked.'); return; }
		if (x.start === x.end) { showMsg('bad', '"' + x.name + '" starts and ends at the same time.'); return; }
	}
	var payload = DV.schEdit.map(function (x) {
		return [x.id, (x.name || 'Schedule').replace(/[^A-Za-z0-9 _-]/g, '').replace(/ /g, '_'), x.days, x.start, x.end, x.on ? '1' : '0', x.svcs.join('+')].join('~');
	}).join('^');
	var parts = [], k;
	for (k = 0; k < payload.length; k += 1400) parts.push(payload.substr(k, 1400));
	setBusy(true, 'Saving schedules…');
	var i2 = 0;
	function next() { if (i2 >= parts.length) return Promise.resolve(); return send('sch_part', '-', parts[i2++]).then(next); }
	send('sch_begin', '-', '-').then(next).then(function () { return send('sch_commit', '-', '-'); }).then(function (st) {
		DV.schEdit = null;
		return Promise.all([loadSched(), fetchServices()]).then(function () { setBusy(false); showMsg(st.req.ok ? 'ok' : 'bad', st.req.msg); render(); });
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); });
}

/* ===== 2.5: Safe Search ===== */
function viewSS(s) {
	var v = (s.ss || '').split(''), g = v[0] === '1', y = +(v[1] || 0), b = v[2] === '1', d = v[3] === '1';
	var h = '<div class="box"><h3>Safe Search</h3><div class="muted mb3">Forces filtered search results on every device in your home, even if someone turns the setting off in their browser. Stays on while blocking is paused.</div>';
	h += '<div class="src"><label class="sw"><input type="checkbox" id="ss-g"' + (g ? ' checked' : '') + '/><span></span></label><div class="bd"><div class="nm">Google SafeSearch</div><div class="muted">Hides explicit images, videos and websites in Google results.</div></div></div>';
	h += '<div class="src"><div style="width:38px"></div><div class="bd"><div class="nm">YouTube Restricted Mode</div><div class="muted">Hides mature videos and comments. Strict hides more.</div>';
	h += '<select class="in mt1" id="ss-y">' + ['Off', 'Moderate', 'Strict'].map(function (o, k) { return '<option value="' + k + '"' + (y === k ? ' selected' : '') + '>' + o + '</option>'; }).join('') + '</select></div></div>';
	h += '<div class="src"><label class="sw"><input type="checkbox" id="ss-b"' + (b ? ' checked' : '') + '/><span></span></label><div class="bd"><div class="nm">Bing strict SafeSearch</div><div class="muted">Also covers Bing results inside Microsoft apps.</div></div></div>';
	h += '<div class="src"><label class="sw"><input type="checkbox" id="ss-d"' + (d ? ' checked' : '') + '/><span></span></label><div class="bd"><div class="nm">DuckDuckGo safe search</div></div></div>';
	h += '<div class="row mt3"><button class="btn g" onclick="ssSave()">Save</button></div></div>';
	h += '<div class="box muted">To check it works, search on Google: you should see "SafeSearch is on" and can\'t turn it off. On YouTube, Restricted Mode shows as locked. For it to hold, also turn on <b>Encrypted DNS (DoH) servers</b> in Block lists, so browsers can\'t use their own DNS.</div>';
	return h;
}
function ssSave() {
	var v = (el('ss-g').checked ? '1' : '0') + ',' + el('ss-y').value + ',' + (el('ss-b').checked ? '1' : '0') + ',' + (el('ss-d').checked ? '1' : '0');
	run('ss', '-', v, 'Saving Safe Search…').then(function (st) { if (st && st.req.ok) { touchedClear('ss-'); render(); } });
}

/* ===== 2.5: health check ===== */
function runHealth() {
	return run('health', '-', '-', 'Running health check (about 10 seconds)…').then(function (st) {
		if (!st) return;
		return getFile('health.htm').then(function (t) { DV.health = t.split('\n').filter(Boolean).map(function (l) { return l.split('|'); }); render(); });
	});
}
/* ===== 2.8: counters, logging, swap, devices ===== */
function pct(a, b) { return b > 0 ? Math.round(a * 100 / b) + '% of ' + fmt(b) + ' lookups' : 'no lookups yet'; }
function countCards(s) {
	var c = s.counts || {}, h = '<div class="cards kpi">';
	var off = s.log_state === 'off';
	h += card('Blocked today', off && !c.day ? '—' : fmt(c.day || 0), 'acc', 'teal') .replace('</div></div>', '</div><div class="muted sm">' + (off ? 'counting is off' : pct(c.day || 0, c.dayq || 0)) + '</div></div>');
	h += card('Blocked this month', off && !c.month ? '—' : fmt(c.month || 0), 'amb', 'amber').replace('</div></div>', '</div><div class="muted sm">' + (off ? 'counting is off' : pct(c.month || 0, c.monthq || 0)) + '</div></div>');
	var y = (c.yday || '').split(' ');
	if (y[0]) h += card('Yesterday', fmt(+y[1] || 0), 'blu', 'blue').replace('</div></div>', '</div><div class="muted sm">' + pct(+y[1] || 0, +y[2] || 0) + '</div></div>');
	h += '</div>';
	if (off) h += '<div class="muted" style="margin:-4px 0 8px">Counters are off. Turn on "Count blocked lookups" in the Health tab.</div>';
	else h += '<div class="muted" style="margin:-4px 0 8px">Counted every 5 minutes. A lookup is one request from a device; a blocked site can mean several.</div>';
	return h;
}
function logBar(s) {
	var h = '<div class="box">';
	if (s.log_on) {
		var m = Math.ceil((+s.log_left || 0) / 60);
		h += '<div class="row jb"><span><b>Full query log is on</b> <span class="muted">' + (s.log_mode === 'always' ? 'always' : m + ' minute' + (m === 1 ? '' : 's') + ' left') + '</span></span>';
		if (s.log_mode !== 'always') h += '<button class="btn s" onclick="run(\'logmode\',\'-\',\'' + (s.log_mode === 'off' ? 'off' : 'count') + '\',\'Turning the full log off…\')">Turn off now</button>';
	} else {
		h += '<div class="row jb"><span><b>The full query log is off</b> <span class="muted">to save CPU and the USB drive. Blocked counts still work.</span></span>';
		h += '<button class="btn g" onclick="run(\'logmode\',\'-\',\'hour\',\'Turning on the full log for an hour (DNS restarts)…\').then(function(){loadLog()})">Log for 1 hour</button>';
	}
	return h + '</div></div>';
}
function logBox() {
	var st = DV.st || {}, mode = st.log_mode || 'count';
	var h = '<div class="box"><b>Query logging</b><div class="muted">Counting keeps a small log in memory, adds it up every 5 minutes and throws it away. The full log writes every lookup to the USB drive (needed for the Live log and Activity tabs). Now: ' + esc(st.log_state === 'full' ? 'full log' : (st.log_state === 'count' ? 'counting only' : 'off')) + ', log file ' + esc(st.log_mb || 0) + ' MB.</div>';
	h += '<div class="row mt2"><select id="log-mode">';
	[['count', 'Count blocked lookups only (recommended)'], ['always', 'Full log, always on'], ['off', 'Off (no counters)']].forEach(function (o) { h += '<option value="' + o[0] + '"' + (o[0] === mode ? ' selected' : '') + '>' + o[1] + '</option>'; });
	h += '</select><button class="btn g" onclick="run(\'logmode\',\'-\',el(\'log-mode\').value,\'Saving (DNS restarts)…\')">Save</button>';
	if (!st.log_on) h += '<button class="btn" onclick="run(\'logmode\',\'-\',\'hour\',\'Turning on the full log for an hour…\')">Full log for 1 hour</button>';
	return h + '</div></div>';
}
function swapBox() {
	var st = DV.st || {};
	if (+st.swap_mb > 0 && !st.swap_job) return '';
	var h = '<div class="box"><b>Swap file</b><div class="muted">' + (st.swap_job ? 'Creating a 1 GB swap file on the USB drive… this takes 2 to 5 minutes. Refresh to check.' : 'No swap is set up. A 1 GB swap file on the USB drive stops big block-list updates from running out of memory. Needs 1.5 GB free.') + '</div>';
	if (!st.swap_job) h += '<div class="row mt2"><button class="btn g" onclick="ask(\'Create a 1 GB swap file on the USB drive?\',{ok:\'Create swap file\'}).then(function(o){if(o)run(\'swap\',\'-\',\'-\',\'Starting…\')})">Create swap file</button></div>';
	return h + '</div>';
}
var SCATS = ['Adult content', 'Dating', 'Gambling', 'VPN & proxy', 'Social media', 'Gaming', 'Video & streaming', 'Messaging & calls', 'Music & audio', 'Shopping', 'File sharing'];
var PROFS = [['', 'Normal'], ['strict', 'Strict (kids)'], ['open', 'No ad blocking']];
function profName(p) { return p === 'strict' ? 'Strict' : (p === 'open' ? 'No ad blocking' : 'Normal'); }
function devSelInit(s) {
	if (DV.devSel && DV.devSel.dirty) return;   // never throw away unsaved changes
	var p = {}, who = {}, people = {};
	(DV.people || []).forEach(function (x) { people[x.id] = { name: x.name, prof: x.prof }; });
	(DV.devs || []).forEach(function (d) { if (d.prof) p[d.mac] = d.prof; if (d.person && people[d.person]) who[d.mac] = d.person; });
	var sp = (s.strict || '|').split('|'), cats = {};
	if (sp[0] === '' && sp[1] === '') [0, 1, 2, 3].forEach(function (i) { cats[i] = 1; });
	else sp[0].split('.').forEach(function (i) { if (i !== '') cats[+i] = 1; });
	var bed = {};
	Object.keys(people).forEach(function (id) {
		var b = (DV.bed || {})[id];
		bed[id] = b ? { on: b.on, st: b.st, en: b.en, days: Object.assign({}, b.days) } : { on: false, st: '21:00', en: '06:30', days: { 0: 1, 1: 1, 2: 1, 3: 1, 4: 1 } };
	});
	var focus = {}, fcats = {};
	Object.keys(people).forEach(function (id) {
		var f = (DV.focus || {})[id];
		focus[id] = f ? { on: f.on, st: f.st, en: f.en, days: Object.assign({}, f.days) } : { on: false, st: '16:00', en: '19:00', days: { 0: 1, 1: 1, 2: 1, 3: 1, 4: 1 } };
	});
	(DV.focusCats === null || DV.focusCats === undefined ? '4.5.6' : DV.focusCats).split('.').forEach(function (i) { if (i !== '') fcats[+i] = 1; });
	DV.devSel = { p: p, who: who, people: people, bed: bed, focus: focus, fcats: fcats, cats: cats, ss: sp[1] === '' ? true : sp[1] === '1', fd: s.fdns || '00', dirty: false };
}
// a device in a person's group follows the person's rule
function effProf(mac) { var S = DV.devSel, w = S.who[mac]; return w && S.people[w] ? S.people[w].prof : (S.p[mac] || ''); }
function devDirty() { DV.devSel.dirty = true; var d = el('dev-dirty'); if (d) d.textContent = 'Unsaved changes'; }
function devRow(d, compact) {
	var S = DV.devSel, w = S.who[d.mac] || '', ep = effProf(d.mac), mac = esc(d.mac);
	var h = '<tr><td>' + (d.name ? esc(d.name) : '<span class="muted">' + esc(devGuess(d) || 'Unknown') + '</span>') + ' <button type="button" class="btn s lnk" data-keep onclick="devRename(\'' + mac + '\')" aria-label="Rename ' + esc(devGuess(d) || d.mac) + '">Rename</button>' + (compact ? '' : '<div class="muted sm">' + esc(d.maker || '') + '</div>') + '</td>';
	h += '<td class="mono sm">' + (d.ip === '-' ? '<span class="muted">offline</span>' : esc(d.ip)) + '<br><span class="muted">' + mac + '</span></td>';
	// person
	h += '<td><label class="muted sm db">Person</label><select class="dev-sel" aria-label="Person for ' + esc(devGuess(d) || d.mac) + '" onchange="devSetWho(\'' + mac + '\',this.value)"><option value="">— none —</option>';
	Object.keys(S.people).forEach(function (id) { h += '<option value="' + id + '"' + (id === w ? ' selected' : '') + '>' + esc(S.people[id].name) + '</option>'; });
	h += '<option value="+">+ New person…</option></select></td>';
	// rule
	h += '<td><label class="muted sm db">Rule</label>';
	if (w) h += '<span class="pill ' + (ep || 'normal') + '" title="Set by ' + esc(S.people[w].name) + '\'s profile">' + profName(ep) + '</span> <span class="muted sm">from ' + esc(S.people[w].name) + '</span>';
	else {
		h += '<select class="dev-sel" aria-label="Rule for ' + esc(devGuess(d) || d.mac) + '" onchange="DV.devSel.p[\'' + mac + '\']=this.value;devDirty();render()">';
		PROFS.forEach(function (o) { h += '<option value="' + o[0] + '"' + (o[0] === ep ? ' selected' : '') + '>' + o[1] + '</option>'; });
		h += '</select>';
	}
	h += '</td><td>' + dpCell(d, DV.st || {}) + '</td>';
	return h + '</tr>';
}
function dpCell(d, s) {
	var m = bedMap(s.dpause), mac = esc(d.mac);
	if (m[d.mac]) {
		var t = new Date(+m[d.mac] * 1000), tt = ('0' + t.getHours()).slice(-2) + ':' + ('0' + t.getMinutes()).slice(-2);
		return '<label class="muted sm db">Blocking</label><span class="pill open">Paused until ' + tt + '</span> <button type="button" class="btn s" onclick="run(\'dpause\',\'-\',\'' + mac + ':0\',\'Turning blocking back on…\')">Resume</button>';
	}
	return '<label class="muted" style="font-size:12px;display:block" for="dp-' + mac + '">Pause blocking</label><span class="row" style="gap:4px"><select id="dp-' + mac + '" aria-label="Pause length">' + PAUSE_QUICK.concat(PAUSE_MORE).map(function (o) { return '<option value="' + o[0] + '"' + (o[0] === 30 ? ' selected' : '') + '>' + o[1] + '</option>'; }).join('') + '<option value="morning">Until 7:00 AM</option></select><button type="button" class="btn s" onclick="var v=el(\'dp-' + mac + '\').value;run(\'dpause\',\'-\',\'' + mac + ':\'+(v===\'morning\'?minsToMorning():v),\'Pausing blocking on this device…\')">Pause</button></span>';
}
function devRename(mac) {
	var d = (DV.devs || []).filter(function (x) { return x.mac === mac; })[0]; if (!d) return;
	askName('Name for this device (leave empty to use the router\'s name again):', d.own ? d.name : (d.name || '')).then(function (nm) {
		if (nm === null || nm === undefined) return;
		nm = String(nm).replace(/[|,;=]/g, ' ').trim().slice(0, 24);
		if (d.own && nm === d.name) return;
		var enc = encodeURIComponent(nm).replace(/[!'()*]/g, function (ch) { return '%' + ch.charCodeAt(0).toString(16).toUpperCase(); });
		run('dname', '-', mac + '=' + enc, nm ? 'Renaming device…' : 'Removing the name…');
	});
}
function devSetWho(mac, v) {
	if (v === '+') {
		personAdd(function (id) { if (id) DV.devSel.who[mac] = id; devDirty(); render(); });
		return;
	}
	if (v) DV.devSel.who[mac] = v; else delete DV.devSel.who[mac];
	devDirty(); render();
}
// asks for a name, then calls done(id) with the new person's id ('' when cancelled)
function personAdd(done) {
	askName('Name for this person (for example a child\'s name):', '').then(function (nm) {
		if (!DV.devSel) return;
		var id = personNew(nm);
		if (done) done(id); else if (id) render();
	});
}
function personNew(nm) {
	nm = (nm || '').replace(/[|,;=]/g, ' ').trim().slice(0, 24);
	if (!nm) return '';
	var S = DV.devSel, id = 1;
	Object.keys(S.people).forEach(function (k) { if (+k >= id) id = +k + 1; });
	S.people[String(id)] = { name: nm, prof: 'strict' };
	S.bed[String(id)] = { on: false, st: '21:00', en: '06:30', days: { 0: 1, 1: 1, 2: 1, 3: 1, 4: 1 } };
	S.focus[String(id)] = { on: false, st: '16:00', en: '19:00', days: { 0: 1, 1: 1, 2: 1, 3: 1, 4: 1 } };
	devDirty();
	return String(id);
}
function personSet(id, prof) { DV.devSel.people[id].prof = prof; devDirty(); render(); }
function personRename(id) {
	var S = DV.devSel;
	askName('New name:', S.people[id].name).then(function (nm) {
		nm = (nm || '').replace(/[|,;=]/g, ' ').trim().slice(0, 24);
		if (nm) { S.people[id].name = nm; devDirty(); render(); }
	});
}
function personDel(id) {
	var S = DV.devSel;
	ask('Remove ' + S.people[id].name + '? Their devices go back to Normal.', { ok: 'Remove', danger: 1 }).then(function (o) {
		if (!o) return;
		Object.keys(S.who).forEach(function (m) { if (S.who[m] === id) { delete S.who[m]; delete S.p[m]; } });
		delete S.people[id]; delete S.bed[id]; delete S.focus[id]; devDirty(); render();
	});
}
function devSortName(a, b) { return (devGuess(a) || a.ip).toLowerCase().localeCompare((devGuess(b) || b.ip).toLowerCase()); }
function viewDevices(s) {
	devSelInit(s);
	var S = DV.devSel, h = '', all = (DV.devs || []).slice().sort(devSortName);
	// save bar
	h += '<div class="box" style="position:sticky;top:0;z-index:2"><div class="row jb"><span><b>Devices &amp; people</b> <span id="dev-dirty" class="dirty">' + (S.dirty ? 'Unsaved changes' : '') + '</span></span><span class="row"><button class="btn" onclick="personAdd()">+ Add person</button><button class="btn g" onclick="devSave()">Save devices</button></span></div></div>';
	// people with their devices
	var ids = Object.keys(S.people);
	h += '<div class="box"><h3>People</h3><div class="muted">Give each child a profile, then assign all of their devices to it. Changing the person\'s rule changes every device they own. Bedtime turns the internet off on all their devices at set times; the router checks every 5 minutes.</div>';
	if (!ids.length) h += '<div class="muted mt2">No people yet. Press <b>+ Add person</b>, or pick “+ New person…” next to a device below.</div>';
	ids.forEach(function (id) {
		var P = S.people[id], mine = all.filter(function (d) { return S.who[d.mac] === id; });
		h += '<div class="pcard ' + (P.prof || 'normal') + '"><div class="row jb fw g8"><span><b style="font-size:14px">' + esc(P.name) + '</b> <span class="muted">' + mine.length + ' device' + (mine.length === 1 ? '' : 's') + '</span></span>';
		h += '<span class="row"><label class="muted" for="pp-' + id + '">Rule</label><select id="pp-' + id + '" class="dev-sel" onchange="personSet(\'' + id + '\',this.value)">';
		PROFS.forEach(function (o) { h += '<option value="' + o[0] + '"' + (o[0] === P.prof ? ' selected' : '') + '>' + o[1] + '</option>'; });
		h += '</select><button class="btn s" onclick="personRename(\'' + id + '\')">Rename</button><button class="btn s" onclick="personDel(\'' + id + '\')">Remove</button></span></div>';
		h += bedBlock(id, s) + focusBlock(id, s);
		if (mine.length) {
			h += '<div class="tw"><table class="t mt1">';
			mine.forEach(function (d) { h += devRow(d, true); });
			h += '</table></div>';
		} else h += '<div class="muted mt1">No devices yet. Choose ' + esc(P.name) + ' in the Person column below.</div>';
		h += '</div>';
	});
	h += '</div>';
	// devices with their own rule, not in a person
	var solo = all.filter(function (d) { return !S.who[d.mac] && S.p[d.mac]; });
	h += '<div class="box"><h3>Devices with their own rule (' + solo.length + ')</h3>';
	if (solo.length) { h += '<div class="tw"><table class="t">'; solo.forEach(function (d) { h += devRow(d, false); }); h += '</table></div>'; }
	else h += '<div class="muted">None. Devices you set to Strict or No ad blocking without a person show up here.</div>';
	h += '</div>';
	// all devices
	h += '<div class="box"><h3>All devices (' + all.length + ')</h3>';
	h += '<div class="muted my1">Names come from the router\'s client list, then the network map, then the device itself. Rename devices in the router\'s Network Map to make them easier to spot.</div>';
	var q = (DV.devQ || '').toLowerCase().trim(), hit = function (d) { return !q || [devGuess(d), d.ip, d.mac, d.maker].join(' ').toLowerCase().indexOf(q) >= 0; };
	var onl = all.filter(function (d) { return d.ip !== '-' && hit(d); }), offl = all.filter(function (d) { return d.ip === '-' && hit(d); });
	h += '<input class="in mt1" id="dev-q" type="search" placeholder="Find a device by name, IP or maker" aria-label="Find a device" value="' + esc(DV.devQ || '') + '" oninput="DV.devQ=this.value;render()" style="width:100%;max-width:420px"/>';
	h += '<div class="tw mt2"><table class="t">';
	onl.forEach(function (d) { h += devRow(d, false); });
	if (!onl.length) h += '<tr><td class="muted">' + (q ? 'No online device matches.' : 'No devices online.') + '</td></tr>';
	h += '</table></div>';
	if (offl.length) {
		h += '<details class="mt2"' + (q || DV.devOffOpen ? ' open' : '') + ' ontoggle="DV.devOffOpen=this.open"><summary>Offline devices (' + offl.length + ')</summary><div class="tw"><table class="t">';
		offl.forEach(function (d) { h += devRow(d, false); });
		h += '</table></div></details>';
	}
	h += '<div class="muted mt1">Rules match each device\'s Wi-Fi address (MAC). Phones with a "private" address keep it per network, so it stays the same at home.</div></div>';
	// strict profile settings
	h += '<div class="box"><h3>What Strict blocks</h3><div class="muted">Applies to every Strict person and device. Normal ad blocking still applies.' + (s.prof && s.prof.indexOf('s') >= 0 ? ' <span class="ok">Running.</span>' : '') + '</div><div class="svgrid mt2">';
	SCATS.forEach(function (c, i) { h += '<label class="row g6"><input type="checkbox"' + (S.cats[i] ? ' checked' : '') + ' onchange="DV.devSel.cats[' + i + ']=this.checked?1:0;devDirty()"/>' + esc(c) + '</label>'; });
	h += '</div><label class="row mt1"><input type="checkbox"' + (S.ss ? ' checked' : '') + ' onchange="DV.devSel.ss=this.checked;devDirty()"/> Force Safe Search</label></div>';
	h += '<div class="box"><h3>What Focus time blocks</h3><div class="muted">During a person\'s focus time (homework time, for example) these are blocked on all their devices, together with everything Strict blocks and Safe Search. School and search sites keep working.' + (s.prof && s.prof.indexOf('f') >= 0 ? ' <span class="ok">Focus time is on now.</span>' : '') + '</div><div class="svgrid mt2">';
	SCATS.forEach(function (c, i) { h += '<label class="row g6"><input type="checkbox"' + (S.fcats[i] ? ' checked' : '') + ' onchange="DV.devSel.fcats[' + i + ']=this.checked?1:0;devDirty()"/>' + esc(c) + '</label>'; });
	h += '</div></div>';
	// bypass protection
	h += '<div class="box"><h3>Stop devices from skipping the ad blocker</h3>';
	h += '<label class="row"><input type="checkbox" id="fd-dns"' + (S.fd.charAt(0) === '1' ? ' checked' : '') + '/> Every device uses the router\'s DNS <span class="muted">(catches devices set to 8.8.8.8 and similar)</span></label>';
	h += '<label class="row"><input type="checkbox" id="fd-dot"' + (S.fd.charAt(1) === '1' ? ' checked' : '') + '/> Block encrypted DNS on port 853 <span class="muted">(Android "Private DNS" and similar)</span></label>';
	h += '<div class="muted">Status: ' + (s.fdns_on ? '<span class="ok">DNS redirect active</span>' : 'DNS redirect off') + '. For browsers using DNS over HTTPS, also turn on "Encrypted DNS (DoH) servers" in Block lists.</div>';
	h += '<div class="row mt2"><button class="btn g" onclick="fdSave()">Save</button></div></div>';
	return h;
}
function fdSave() {
	var v = (el('fd-dns').checked ? '1' : '0') + ',' + (el('fd-dot').checked ? '1' : '0');
	DV.devSel.fd = v.replace(',', '');
	run('fdns', '-', v, 'Saving (the router firewall restarts)…');
}
function devSave() {
	var S = DV.devSel, parts = [], c = [];
	SCATS.forEach(function (x, i) { if (S.cats[i]) c.push(i); });
	parts.push('c=' + c.join('.')); parts.push('ss=' + (S.ss ? 1 : 0));
	Object.keys(S.people).forEach(function (id) {
		var nm = encodeURIComponent(S.people[id].name).replace(/[!'()*]/g, function (ch) { return '%' + ch.charCodeAt(0).toString(16).toUpperCase(); });
		parts.push('p' + id + '=' + nm + ':' + (S.people[id].prof || 'normal'));
	});
	var macs = {};
	Object.keys(S.p).forEach(function (m) { macs[m] = 1; });
	Object.keys(S.who).forEach(function (m) { macs[m] = 1; });
	Object.keys(macs).forEach(function (m) {
		var w = S.who[m] || '', r = effProf(m) || 'normal';
		if (r === 'normal' && !w) return;
		parts.push(m + '=' + r + (w ? ':' + w : ''));
	});
	var items = parts.join(',');
	if (items.length > 1400) { showMsg('bad', 'Too many devices and people to save at once (about 40 devices is the limit).'); return; }
	var bed = [];
	Object.keys(S.people).forEach(function (id) {
		var b = S.bed[id]; if (!b) return;
		bed.push(id + '=' + Object.keys(b.days).filter(function (d) { return b.days[d]; }).sort().join('') + '.' + b.st.replace(':', '') + '.' + b.en.replace(':', '') + '.' + (b.on ? 1 : 0));
	});
	var foc = [];
	Object.keys(S.people).forEach(function (id) {
		var f = S.focus[id]; if (!f) return;
		foc.push(id + '=' + Object.keys(f.days).filter(function (d) { return f.days[d]; }).sort().join('') + '.' + f.st.replace(':', '') + '.' + f.en.replace(':', '') + '.' + (f.on ? 1 : 0));
	});
	var fc = []; SCATS.forEach(function (x, i) { if (S.fcats[i]) fc.push(i); }); foc.push('c=' + fc.join('.'));
	function need(st) { if (!st) throw new Error('The router did not take the change. Your edits are still here; press Save devices again.'); return st; }
	run('devp', '-', items, 'Saving device rules…').then(need).then(function () {
		return run('bed', '-', bed.join(',') || '-', 'Saving bedtimes…');
	}).then(need).then(function () {
		return run('focus', '-', foc.join(','), 'Saving focus times…');
	}).then(need).then(function (st) {
		DV.devSel = null; render();
		if (st.req.ok) showMsg('ok', 'Saved: ' + Object.keys(S.people).length + ' person(s), ' + (items.split(',').length - 2 - Object.keys(S.people).length) + ' device rule(s).');
	}).catch(function (e) { showMsg('bad', e.message); render(); });
}

/* ===== 4.0: focus time, weekly report, top sites, email alerts ===== */
function focusBlock(id, s) {
	var b = DV.devSel.focus[id], now = bedMap(s.focus_now), h = '<div class="bed mt2 pt2 bt">';
	var set = 'DV.devSel.focus[\'' + id + '\']';
	h += '<div class="row fw g8"><label class="row g6"><input type="checkbox"' + (b.on ? ' checked' : '') + ' onchange="' + set + '.on=this.checked;devDirty();render()"/> <b>Focus time</b></label>';
	h += '<span class="muted">distractions blocked from</span><input type="time" aria-label="Focus time starts" value="' + esc(b.st) + '" onchange="' + set + '.st=this.value||\'16:00\';devDirty()"' + (b.on ? '' : ' disabled') + '/>';
	h += '<span class="muted">to</span><input type="time" aria-label="Focus time ends" value="' + esc(b.en) + '" onchange="' + set + '.en=this.value||\'19:00\';devDirty()"' + (b.on ? '' : ' disabled') + '/></div>';
	h += '<div class="row" style="flex-wrap:wrap;gap:4px;margin-top:6px"><span class="muted" style="font-size:12px;margin-right:4px">On</span>';
	DAYS.forEach(function (d, i) {
		var on = !!b.days[i];
		h += '<button type="button" class="btn s' + (on ? ' g' : '') + '" aria-pressed="' + on + '"' + (b.on ? '' : ' disabled') + ' onclick="var B=' + set + ';B.days[' + i + ']=B.days[' + i + ']?0:1;devDirty();render()">' + d + '</button>';
	});
	h += '<button type="button" class="btn s"' + (b.on ? '' : ' disabled') + ' onclick="' + set + '.days={0:1,1:1,2:1,3:1,4:1};devDirty();render()">School days</button></div>';
	if (now[id]) h += '<div class="row mt2" role="status"><span class="pill open">Focus time now · until ' + esc(hhmm(now[id])) + '</span></div>';
	if (b.on && b.st === b.en) h += '<div class="bad mt0 sm">Start and end times are the same.</div>';
	return h + '</div>';
}
function loadReport() {
	return getFile('report.htm').then(function (t) {
		var R = { w: null, p: [], top: {} };
		t.split('\n').forEach(function (l) {
			var p = l.split('|');
			if (p[0] === 'W') R.w = { from: p[1], to: p[2], made: p[3] };
			else if (p[0] === 'P') R.p.push({ id: p[1], b: +p[2], q: +p[3], bed: +p[4], x: +p[5] });
			else if (p[0] === 'T') (R.top[p[1]] = R.top[p[1]] || []).push([p[2], +p[3]]);
		});
		DV.report = R.w ? R : null; render();
	}).catch(function () { DV.report = null; });
}
function reportBox() {
	var R = DV.report, h = '<div class="box"><div class="row jb fw g8"><h3 class="m0">Last 7 days per person</h3><button type="button" class="btn s" onclick="run(\'report\',\'-\',\'-\',\'Updating the report…\').then(loadReport)">Update report</button></div>';
	if (!R) return h + '<div class="muted mt1">No report yet. It builds every morning; press Update report to make one now.</div></div>';
	var names = {}; (DV.people || []).forEach(function (p) { names[p.id] = p.name; });
	h += '<div class="muted" style="font-size:12px;margin:4px 0 8px">' + esc(R.w.from) + ' to ' + esc(R.w.to) + ' · made ' + esc(R.w.made) + '</div><div class="cards">';
	R.p.filter(function (p) { return p.id === '-' ? p.q > 0 : true; }).forEach(function (p) {
		var nm = p.id === '-' ? 'Other devices' : (names[p.id] || 'Person ' + p.id), top = (R.top[p.id] || []).slice(0, 3);
		var sub = (p.q ? Math.round(p.b * 100 / p.q) + '% of ' + fmt(p.q) + ' lookups' : 'no lookups counted');
		if (p.bed) sub += ' · bedtime ' + Math.floor(p.bed / 60) + 'h ' + (p.bed % 60) + 'm';
		if (p.x) sub += ' · extra time ' + p.x + ' min';
		h += '<div class="card t-' + ['teal', 'amber', 'blue', 'rose', 'green'][R.p.indexOf(p) % 5] + '"><div class="k">' + esc(nm) + '</div><div class="v acc">' + fmt(p.b) + ' <span class="muted sm">blocked</span></div><div class="muted sm">' + sub + '</div>';
		if (top.length) h += '<div class="muted sm mt0">Top: ' + top.map(function (x) { return esc(x[0]); }).join(', ') + '</div>';
		h += '</div>';
	});
	return h + '</div></div>';
}
function topSitesBox() {
	var devs = (DV.devs || []).slice().sort(devSortName), sel = DV.topDev || (devs[0] && devs[0].mac) || '';
	var h = '<div class="box"><h3>Top sites per device</h3><div class="muted sm">What one device looks up most, and what was blocked. Works with counting only, no full log needed. Lookups from Strict, Focus and paused devices are included.</div>';
	h += '<div class="row mt2 g8 fw"><label class="muted" for="ts-dev">Device</label><select id="ts-dev">';
	devs.forEach(function (d) { h += '<option value="' + esc(d.mac) + '"' + (d.mac === sel ? ' selected' : '') + '>' + esc(devGuess(d) || d.ip) + (d.ip !== '-' ? ' (' + esc(d.ip) + ')' : '') + '</option>'; });
	h += '</select><select id="ts-days" aria-label="Period"><option value="1"' + (DV.topDays === 7 ? '' : ' selected') + '>Today</option><option value="7"' + (DV.topDays === 7 ? ' selected' : '') + '>Last 7 days</option></select>';
	h += '<button type="button" class="btn g" onclick="topLoad()">Show</button></div>';
	var T = DV.top;
	if (T && T.mac === sel) {
		h += '<div class="row" style="gap:16px;align-items:flex-start;flex-wrap:wrap;margin-top:10px"><div style="flex:1;min-width:280px"><b>Most looked up</b><div class="tw"><table class="t">';
		if (!T.q.length) h += '<tr><td class="muted">Nothing counted yet.</td></tr>';
		T.q.forEach(function (r) { h += '<tr><td class="mono sm">' + esc(r[0]) + '</td><td>' + fmt(r[1]) + '</td><td><button type="button" class="btn s" onclick="topBlock(\'' + jq(r[0]) + '\')">Block</button></td></tr>'; });
		h += '</table></div></div><div style="flex:1;min-width:280px"><b>Most blocked</b><div class="tw"><table class="t">';
		if (!T.b.length) h += '<tr><td class="muted">Nothing blocked yet.</td></tr>';
		T.b.forEach(function (r) { h += '<tr><td class="mono sm">' + esc(r[0]) + (r[3] ? '<div class="muted" style="font-family:inherit">part of ' + esc(r[3]) + '</div>' : '') + '</td><td>' + fmt(r[1]) + '</td><td>' + (r[2] ? '<button type="button" class="btn s" onclick="ask(\'Block all of ' + esc(r[3]) + ' for every device?\',{ok:\'Block\'}).then(function(o){if(o)run(\'svc_on\',\'-\',\'' + jq(r[2]) + '\',\'Blocking ' + esc(r[3]) + '…\')})">Block ' + esc(r[3]) + '</button>' : '') + '</td></tr>'; });
		h += '</table></div></div></div>';
	}
	return h + '</div>';
}
function topLoad() {
	var mac = el('ts-dev').value, days = +el('ts-days').value;
	DV.topDev = mac; DV.topDays = days;
	run('devstats', '-', mac + ':' + days, 'Counting this device\'s lookups…').then(function () {
		return getFile('devstats.htm').then(function (t) {
			var q = [], b = [];
			t.split('\n').forEach(function (l) {
				var p = l.split('|');
				if (p[0] === 'Q') q.push([p[1], +p[2]]);
				else if (p[0] === 'B') b.push([p[1], +p[2], p[3] || '', p[4] || '']);
			});
			DV.top = { mac: mac, q: q, b: b }; render();
		});
	});
}
function topBlock(d) {
	ask('Add ' + d + ' to the denylist? It will be blocked for every device.', { ok: 'Block' }).then(function (o) {
		if (o) editList('add', 'deny', [d]).then(function () { topLoad(); });
	});
}
function notifyBox() {
	var st = DV.st || {}, on = String(st.notify || '').charAt(0) === '1', boot = String(st.notify || '').charAt(1) === '1';
	var h = '<div class="box"><b>Email alerts</b><div class="muted">Sends an email when something needs attention: a device profile stops, a list update fails, DNS had to be undone, or the router restarted. Uses the email you set up in amtm (option em). Also sends the weekly report on Sunday morning.</div>';
	if (!st.mail_ready) h += '<div class="bad sm mt1">Email is not set up in amtm yet. In SSH run <span class="mono">amtm</span>, choose <b>em</b>, then come back and press Send test email.</div>';
	h += '<div class="row" style="margin-top:8px;gap:12px;flex-wrap:wrap"><label class="row g6"><input type="checkbox" id="nt-on"' + (on ? ' checked' : '') + '/> Email me alerts</label><label class="row g6"><input type="checkbox" id="nt-boot"' + (boot ? ' checked' : '') + '/> Also when the router restarts</label>';
	h += '<button type="button" class="btn g" onclick="run(\'notify\',\'-\',(el(\'nt-on\').checked?1:0)+\',\'+(el(\'nt-boot\').checked?1:0),\'Saving…\')">Save</button><button type="button" class="btn" onclick="run(\'notify\',\'-\',\'test\',\'Sending a test email…\')">Send test email</button></div>';
	return h + '</div>';
}

/* ===== 3.0: bedtime ===== */
var DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
function bedMap(str) { var m = {}; String(str || '').split(' ').forEach(function (x) { var p = x.split('@'); if (p[0]) m[p[0]] = p[1]; }); return m; }
function hhmm(t) { t = String(t || ''); return t.length === 4 ? t.slice(0, 2) + ':' + t.slice(2) : t; }
function bedBlock(id, s) {
	var b = DV.devSel.bed[id], now = bedMap(s.bed_now), ex = bedMap(s.bed_x), h = '<div class="bed mt2 pt2 bt">';
	h += '<div class="row fw g8"><label class="row g6"><input type="checkbox"' + (b.on ? ' checked' : '') + ' onchange="DV.devSel.bed[\'' + id + '\'].on=this.checked;devDirty();render()"/> <b>Bedtime</b></label>';
	h += '<span class="muted">internet off from</span><input type="time" aria-label="Bedtime starts" value="' + esc(b.st) + '" onchange="DV.devSel.bed[\'' + id + '\'].st=this.value||\'21:00\';devDirty()"' + (b.on ? '' : ' disabled') + '/>';
	h += '<span class="muted">to</span><input type="time" aria-label="Bedtime ends" value="' + esc(b.en) + '" onchange="DV.devSel.bed[\'' + id + '\'].en=this.value||\'06:30\';devDirty()"' + (b.on ? '' : ' disabled') + '/></div>';
	h += '<div class="row" style="flex-wrap:wrap;gap:4px;margin-top:6px"><span class="muted" style="font-size:12px;margin-right:4px">Nights starting on</span>';
	DAYS.forEach(function (d, i) {
		var on = !!b.days[i];
		h += '<button type="button" class="btn s' + (on ? ' g' : '') + '" aria-pressed="' + on + '"' + (b.on ? '' : ' disabled') + ' onclick="var B=DV.devSel.bed[\'' + id + '\'];B.days[' + i + ']=B.days[' + i + ']?0:1;devDirty();render()">' + d + '</button>';
	});
	h += '<button type="button" class="btn s"' + (b.on ? '' : ' disabled') + ' onclick="DV.devSel.bed[\'' + id + '\'].days={0:1,1:1,2:1,3:1,4:1};devDirty();render()">School nights</button>';
	h += '<button type="button" class="btn s"' + (b.on ? '' : ' disabled') + ' onclick="DV.devSel.bed[\'' + id + '\'].days={0:1,1:1,2:1,3:1,4:1,5:1,6:1};devDirty();render()">Every night</button></div>';
	if (now[id]) {
		h += '<div class="row mt2 g8 fw" role="status"><span class="pill strict">Bedtime now · internet off until ' + esc(hhmm(now[id])) + '</span>';
		h += '<button class="btn s" onclick="run(\'bedx\',\'-\',\'' + id + ':30\',\'Giving 30 more minutes…\')">+30 min</button><button class="btn s" onclick="run(\'bedx\',\'-\',\'' + id + ':60\',\'Giving 1 more hour…\')">+1 hour</button></div>';
	} else if (ex[id]) {
		var t = new Date(+ex[id] * 1000), tt = ('0' + t.getHours()).slice(-2) + ':' + ('0' + t.getMinutes()).slice(-2);
		h += '<div class="row mt2 g8" role="status"><span class="pill open">Extra time until ' + tt + '</span><button class="btn s" onclick="run(\'bedx\',\'-\',\'' + id + ':0\',\'Ending extra time…\')">End extra time now</button></div>';
	}
	if (b.on && b.st === b.en) h += '<div class="bad mt0 sm">Start and end times are the same.</div>';
	return h + '</div>';
}

/* ===== 3.2: Diversion tab ===== */
function dvNum(x) { var n = parseInt(String(x || '').replace(/[^0-9]/g, ''), 10); return isNaN(n) ? '—' : fmt(n); }
function dvAct(w, v, busy, after) {
	var p = run('dvact', '-', w + ':' + v, busy);
	// Diversion applies changes in the background; read its settings again shortly after
	p.then(function () { setTimeout(function () { run('refresh', '-', '-', null); }, after || 8000); });
	return p;
}
function dvSwitch(label, help, on, w, onV, offV) {
	return '<div class="row jb py2 bt fw g8"><span><b>' + label + '</b> <span class="muted sm">' + help + '</span></span>' +
		'<span class="row g8"><span class="pill ' + (on ? 'open' : 'normal') + '">' + (on ? 'On' : 'Off') + '</span>' +
		'<button type="button" class="btn' + (on ? '' : ' g') + '" onclick="ask(\'' + (on ? 'Turn off ' : 'Turn on ') + label.toLowerCase() + '? DNS restarts.\').then(function(o){if(o)dvAct(\'' + w + '\',\'' + (on ? offV : onV) + '\',\'Applying in Diversion…\')})">' + (on ? 'Turn off' : 'Turn on') + '</button></span></div>';
}
var DV_DAYS = ['Daily', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday', 'Monday, Thursday', 'Tuesday, Friday', 'Wednesday, Saturday', 'Thursday, Sunday', 'Friday, Monday', 'Saturday, Tuesday', 'Sunday, Wednesday'];
function viewDiversion(s) {
	var d = s.div || {}, v = s.dv || {}, h = '';
	if (!d.installed) return '<div class="box"><h3>Diversion</h3>Diversion is not installed. Install it from amtm.</div>' + divBox(s);
	var en = v.st === 'enabled';
	// header
	h += '<div class="box"><div class="row jb fw g8"><h3 class="m0">Diversion ' + esc(d.version || '') + '</h3><span class="pill ' + (en ? 'open' : 'strict') + '">' + (en ? 'Enabled' : 'Disabled') + '</span></div>';
	h += '<div class="cards mt2">';
	h += card('Blocked domains', dvNum(v.bld), 'acc');
	h += card('Ads blocked · total', dvNum(v.ads), 'ok');
	h += card('This week', dvNum(v.adsw), 'ok');
	h += card('New', dvNum(v.adsn), 'ok');
	h += '</div><div class="row jb fw g8"><span class="muted sm">Counted since ' + esc(v.since || '—') + (v.last ? ' · last count ' + esc(v.last) : '') + '</span>';
	h += '<button type="button" class="btn" onclick="dvAct(\'countads\',\'1\',\'Asking Diversion to count…\',12000)">Count ads now</button></div></div>';
	// switches
	h += '<div class="box"><h3>Settings</h3>';
	if (!v.web) h += '<div class="muted">Diversion\'s web page is not installed, so these switches are read-only. Change them in amtm.</div>';
	h += dvSwitch('Diversion', 'the whole ad blocker', en, 'state', 'enabled', 'disabled');
	h += dvSwitch('Ad-blocking', 'Dnsmasq NXDOMAIN', v.ab === 'on', 'adblocking', 'on', 'off');
	h += dvSwitch('Logging', 'Diversion\'s dnsmasq.log. DivUI\'s counters work either way', v.lg === 'on', 'logging', 'on', 'off');
	h += '<div class="row jb py2 bt fw g8"><span><b>Restart Diversion</b> <span class="muted sm">reloads its lists and DNS</span></span><button type="button" class="btn" onclick="ask(\'Restart Diversion? DNS restarts.\',{ok:\'Restart\'}).then(function(o){if(o)dvAct(\'restart\',\'1\',\'Restarting Diversion…\')})">Restart</button></div></div>';
	// blocking list
	var opts = String(v.bfopts || v.bf || '').split(',').filter(function (x) { return x; });
	h += '<div class="box"><h3>Blocking list</h3><div class="muted sm">' + dvNum(v.bfd) + ' domains in the ' + esc(v.bf || '—') + ' list · last update ' + esc(v.bflast || '—') + (v.blupd ? ' · <b>updating: ' + esc(v.blupd) + '</b>' : '') + '</div>';
	if (v.bferr) h += '<div class="bad sm mt0">Last update error: ' + esc(v.bferr) + '</div>';
	h += '<div class="row mt2 g8 fw"><label class="muted" for="dv-bf">Size</label><select id="dv-bf">';
	opts.forEach(function (o) { h += '<option value="' + esc(o) + '"' + (o === v.bf ? ' selected' : '') + (o === 'Custom' ? ' disabled' : '') + '>' + esc(o) + (o === 'Custom' ? ' (set up on Diversion\'s page)' : '') + '</option>'; });
	h += '</select><button type="button" class="btn g" onclick="var x=el(\'dv-bf\').value;if(x===DV.st.dv.bf){showMsg(\'ok\',\'That list is already in use.\');return;}ask(\'Switch Diversion to the \'+x+\' list? It downloads the new list now.\').then(function(o){if(o)dvAct(\'bftype\',x,\'Switching list…\',20000)})">Use this list</button>';
	h += '<button type="button" class="btn" onclick="dvAct(\'blupdate\',\'1\',\'Starting the list update…\',20000)">Update now</button></div>';
	h += '<div class="row mt2 g8 fw"><label class="muted" for="dv-day">Updates on</label><select id="dv-day">';
	DV_DAYS.forEach(function (o) { h += '<option' + (o === v.bfday ? ' selected' : '') + '>' + o + '</option>'; });
	h += '</select><label class="muted" for="dv-hr">at</label><select id="dv-hr">';
	for (var i = 0; i < 24; i++) h += '<option value="' + i + '"' + (String(i) === String(v.bfhour) ? ' selected' : '') + '>' + ('0' + i).slice(-2) + ':10</option>';
	h += '</select><button type="button" class="btn" onclick="var a=el(\'dv-day\').value,b=el(\'dv-hr\').value;var p=Promise.resolve();if(a!==DV.st.dv.bfday)p=p.then(function(){return run(\'dvact\',\'-\',\'bfday:\'+a,\'Saving the update day…\')});if(b!==String(DV.st.dv.bfhour))p=p.then(function(){return run(\'dvact\',\'-\',\'bfhour:\'+b,\'Saving the update hour…\')});p.then(function(){setTimeout(function(){run(\'refresh\',\'-\',\'-\',null)},8000)})">Save schedule</button></div></div>';
	// lists, communication, log
	h += '<div class="box"><h3>Lists &amp; more</h3><div class="row g8 fw"><span class="pill open">' + fmt(v.al || 0) + ' allowed</span><span class="pill strict">' + fmt(v.dn || 0) + ' denied</span>';
	h += '<button type="button" class="btn s" onclick="go(\'allow\')">Edit allowlist</button><button type="button" class="btn s" onclick="go(\'deny\')">Edit denylist</button>';
	h += '<button type="button" class="btn s" onclick="go(\'log\')">Follow DNS log</button></div>';
	h += '<div class="muted sm mt2">Communication (stats, backup and blocking-list emails) goes out on ' + esc(v.comm || '—') + '. Email setup stays in amtm (Diversion → c).</div></div>';
	return h + divBox(s);
}

/* ===== 2.9: Diversion updates ===== */
function divChk(s) { var p = String(s.divcheck || '').split('|'); return { st: p[0] || '', when: p[1] || '', ver: p[2] || '', note: p.slice(3).join('|') }; }
function divNote(s) {
	var c = divChk(s);
	if (c.st !== 'yes' || s.divup) return '';
	return '<div class="box" role="status"><div class="row jb"><span><b>Diversion update available</b> <span class="muted">you have ' + esc((s.div && s.div.version) || c.ver) + '</span></span><button class="btn g" onclick="DV.tab=\'divx\';render()">See update</button></div></div>';
}
function divBox(s) {
	var c = divChk(s), cur = (s.div && s.div.version) || c.ver || 'unknown';
	var h = '<div class="box"><h3>Update Diversion</h3><div>Installed version: <b>' + esc(cur) + '</b></div>';
	if (s.divup) {
		h += '<div class="muted my1">Updating… DNS restarts during the update, so the internet may pause for a few seconds. Do not unplug the router.</div><pre id="dv-up-log" class="mono" style="white-space:pre-wrap;max-height:260px;overflow:auto;background:#1E2B30;padding:8px;border-radius:4px">Starting…</pre>';
		if (!DV.dvPolling) { DV.dvPolling = true; setTimeout(divPoll, 2500); }
		return h + '</div>';
	}
	if (c.st === 'yes') h += '<div class="mt1"><span class="pill strict">Update available</span> <span class="muted">checked ' + esc(c.when) + '</span></div>';
	else if (c.st === 'no') h += '<div class="mt1"><span class="pill normal">Up to date</span> <span class="muted">checked ' + esc(c.when) + '</span></div>';
	else if (c.st === 'err') h += '<div class="muted mt1">' + esc(c.note) + '</div>';
	else h += '<div class="muted mt1">Not checked yet. DivUI also checks once a day by itself.</div>';
	if (c.note && c.st !== 'err') h += '<div class="muted mt0 sm">' + esc(c.note) + '</div>';
	h += '<div class="muted mt1">Uses the same update command as amtm. A DivUI backup is saved to the USB drive first, and DivUI reconnects itself to Diversion afterwards.</div>';
	h += '<div class="row mt2"><button class="btn" onclick="run(\'divcheck\',\'-\',\'-\',\'Checking for a Diversion update…\')">Check for update</button>';
	h += '<button class="btn g"' + (c.st === 'yes' ? '' : ' disabled title="Check for an update first"') + ' onclick="ask(\'Update Diversion now? DNS restarts during the update.\',{ok:\'Update Diversion\'}).then(function(o){if(o)run(\'divupdate\',\'-\',\'-\',\'Starting the Diversion update…\')})">Update Diversion</button></div>';
	if (DV.dvLog) h += '<pre class="mono" style="white-space:pre-wrap;max-height:200px;overflow:auto;background:#1E2B30;padding:8px;border-radius:4px;margin-top:8px">' + esc(DV.dvLog) + '</pre>';
	return h + '</div>';
}
function divPoll() {
	if (DV.tab !== 'divx') { DV.dvPolling = false; return; }
	Promise.all([getFile('divup.htm').catch(function () { return ''; }), getFile('divup.out.htm').catch(function () { return ''; }), getFile('status.htm').then(JSON.parse).catch(function () { return null; })]).then(function (r) {
		var log = r[0] + (r[1] ? '\n— Diversion output —\n' + r[1] : '');
		DV.dvLog = log;
		var p = el('dv-up-log'); if (p) { p.textContent = log || 'Starting…'; p.scrollTop = p.scrollHeight; }
		if (r[2]) {
			var was = DV.st && DV.st.divup;
			DV.st = r[2];
			if (!r[2].divup) { DV.dvPolling = false; if (was) showMsg('ok', 'Diversion update finished. See the log below.'); render(); return; }
		}
		setTimeout(divPoll, 3000);
	});
}

/* ===== 2.7.2: DNS cache size ===== */
function cacheBox() {
	var st = DV.st || {}, set = String(st.cache_set || '0'), now = st.cache_now || '';
	var opts = [['0', 'Firmware default' + (set === '0' && now ? ' (' + now + ')' : '')], ['1500', '1,500 entries'], ['4096', '4,096 entries (recommended)'], ['8192', '8,192 entries'], ['10000', '10,000 entries (maximum)']];
	var h = '<div class="box"><b>DNS cache</b><div class="muted">The router remembers recent lookups so repeat visits answer instantly. A bigger cache uses a little more memory (about 1 MB per 4,000 entries). If the router\'s DNS stops answering after a change, the previous size comes back by itself.</div>';
	h += '<div class="row mt2"><select id="cache-sz">';
	opts.forEach(function (o) { h += '<option value="' + o[0] + '"' + (o[0] === set ? ' selected' : '') + '>' + o[1] + '</option>'; });
	h += '</select><button class="btn g" onclick="cacheSave()">Save</button><span class="muted">In use now: ' + esc(now || 'unknown') + ' entries</span></div></div>';
	return h;
}
function cacheSave() {
	var v = el('cache-sz').value;
	run('cache', '-', v, 'Restarting DNS with the new cache size (up to 45 seconds)…').then(function () { render(); });
}

function viewHealth() {
	var h = '<div class="box"><div class="row jb"><div><b>Health check</b><div class="muted">Checks DNS, memory, the USB drive, ways devices can bypass blocking, and tests the router commands DivUI depends on.</div></div><button class="btn g" onclick="runHealth()">Run check</button></div></div>';
	h += sysNumbers(DV.st || {}) + notifyBox() + cacheBox() + logBox() + swapBox();
	if (!DV.health) return h + '<div class="muted">Running…</div>';
	var rows = DV.health.filter(function (r) { return r[0] === 'ok' || r[0] === 'warn' || r[0] === 'bad'; });
	var self = DV.health.filter(function (r) { return r[0] === 'SELF'; });
	var tm = DV.health.filter(function (r) { return r[0] === 'TIME'; })[0];
	var order = { bad: 0, warn: 1, ok: 2 };
	rows.sort(function (a, b) { return order[a[0]] - order[b[0]]; });
	h += '<div class="box">';
	rows.forEach(function (r) {
		var ic = r[0] === 'ok' ? '<span class="ok">✓</span>' : (r[0] === 'warn' ? '<span class="warn">!</span>' : '<span class="bad">✕</span>');
		h += '<div class="hc"><div class="ic">' + ic + '</div><div class="tt">' + esc(r[1]) + '</div><div>' + esc(r[2]) + '</div></div>';
	});
	h += '<div class="muted mt1">Checked ' + esc(tm ? tm[1] : '') + '</div></div>';
	var fails = self.filter(function (r) { return r[2] !== '1'; });
	h += '<div class="box"><h3>Router self-test <span class="muted fwn">' + (self.length - fails.length) + ' of ' + self.length + ' passed</span></h3>';
	if (fails.length) h += '<div class="msg bad db">These router commands behaved unexpectedly: ' + fails.map(function (r) { return esc(r[1]); }).join(', ') + '. Some DivUI features may not work. Send this list to whoever maintains your DivUI.</div>';
	h += '<div class="muted">' + self.map(function (r) { return (r[2] === '1' ? '✓ ' : '✕ ') + esc(r[1]); }).join(' · ') + '</div></div>';
	return h;
}

/* ===== 2.5: backup & restore ===== */
function doBackup() {
	run('backup', '-', '-', 'Preparing backup…').then(function (st) {
		if (!st || !st.req.ok) return;
		return getFile('backup.htm').then(function (t) {
			var a = document.createElement('a');
			a.href = URL.createObjectURL(new Blob([t], { type: 'text/plain' }));
			a.download = 'divui-backup-' + new Date().toISOString().slice(0, 10) + '.txt';
			document.body.appendChild(a); a.click(); a.remove();
			showMsg('ok', 'Backup downloaded. Keep the file somewhere safe.');
		});
	});
}
function doRestore() {
	var f = el('rs-file').files[0];
	if (!f) { showMsg('bad', 'Choose a backup file first.'); return; }
	f.text().then(function (t) {
		if (!/^#DIVUI-BACKUP 1 /.test(t) || !/\n\[end\]\s*$/.test(t)) { showMsg('bad', 'That is not a complete DivUI backup file.'); return; }
		ask('Restore this backup? Block lists, services, schedules and Safe Search will be replaced, and allowlist/denylist entries added.', { ok: 'Restore', danger: 1 }).then(function (o) {
			if (!o) return;
			uploadB64(b64FromBytes(new TextEncoder().encode(t)), 'raw', 'restore_finish', function (st) {
				if (st.req.ok) { DV.svcSel = null; DV.schEdit = null; setTimeout(watchJob, 800); }
			});
		});
	});
}


/* ===== 2.7: alerts, safe mode, router backups ===== */
function loadAlerts() {
	return getFile('alerts.htm').then(function (t) { DV.alerts = t.split('\n').filter(Boolean).map(function (l) { return l.split('|'); }).reverse(); }).catch(function () { DV.alerts = []; });
}
function alertBar(s) {
	var h = '';
	if (s.safemode) {
		h += '<div class="msg bad db"><b>Safe mode is on.</b> DNS failed with DivUI\'s rules loaded, so they are switched off to keep your internet working. Diversion\'s own blocking still works. ';
		h += '<button class="btn s" onclick="run(\'safemode_off\',\'-\',\'-\',\'Trying DivUI rules again (up to 45 seconds)…\')">Try again</button></div>';
	}
	var a = DV.alerts || [];
	if (a.length) {
		h += '<div class="box alertbox"><div class="row jb"><b>Alerts (' + a.length + ')</b>';
		h += '<button class="btn s" onclick="run(\'alerts_clear\',\'-\',\'-\',\'Clearing…\')">Dismiss all</button></div>';
		a.slice(0, 5).forEach(function (r) {
			h += '<div class="mt1 sm"><span class="' + (r[1] === 'bad' ? 'bad' : 'warn') + '">' + (r[1] === 'bad' ? '✕' : '!') + '</span> <span class="muted">' + esc(r[0]) + '</span> ' + esc(r[2]) + '</div>';
		});
		if (a.length > 5) h += '<div class="muted mt0">and ' + (a.length - 5) + ' older</div>';
		h += '</div>';
	}
	return h;
}
function loadBackups() {
	return run('backups', '-', '-', null).then(function () {
		return getFile('backups.htm').then(function (t) { DV.bk = t.split('\n').filter(Boolean).map(function (l) { return l.split('|'); }); render(); });
	}).catch(function () {});
}
function bkLabel(n) { var m = /(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})/.exec(n); return m ? m[1] + '-' + m[2] + '-' + m[3] + ' ' + m[4] + ':' + m[5] : n; }
function bkDownload(n) {
	run('backup_get', '-', n, 'Preparing download…').then(function (st) {
		if (!st || !st.req.ok) return;
		return getFile('backup.htm').then(function (t) {
			var a = document.createElement('a');
			a.href = URL.createObjectURL(new Blob([t], { type: 'text/plain' })); a.download = n;
			document.body.appendChild(a); a.click(); a.remove();
		});
	});
}
function bkRestore(n) {
	ask('Restore the backup from ' + bkLabel(n) + '? Block lists, services, schedules and Safe Search will be replaced, and allowlist/denylist entries added.', { ok: 'Restore', danger: 1 }).then(function (o) {
		if (o) run('restore_local', '-', n, 'Restoring…').then(function (st) { if (st && st.req.ok) { DV.svcSel = null; DV.schEdit = null; setTimeout(watchJob, 800); } });
	});
}
function viewRouterBackups() {
	var h = '<div class="box"><h3>Backups on the router</h3><div class="muted mb2">DivUI saves a backup to the USB drive every week and keeps the last 4.</div>';
	var b = DV.bk || [];
	if (!b.length) h += '<div class="muted">No router backups yet.</div>';
	else {
		h += '<table class="t">';
		b.forEach(function (r) {
			h += '<tr><td>' + esc(bkLabel(r[0])) + '</td><td class="n">' + fmt(Math.round((+r[1] || 0) / 1024)) + ' KB</td><td style="text-align:right;width:170px"><button class="btn s" onclick="bkDownload(\'' + jq(r[0]) + '\')">Download</button> <button class="btn s g" onclick="bkRestore(\'' + jq(r[0]) + '\')">Restore</button></td></tr>';
		});
		h += '</table>';
	}
	h += '<div class="row mt2"><button class="btn" onclick="run(\'backup_now\',\'-\',\'-\',\'Saving backup…\').then(loadBackups)">Back up now</button></div></div>';
	return h;
}

/* ----- Update DivUI from the browser ----- */
function viewUpdate(s) {
	var h = '<div class="box"><h3>Backup</h3><div class="muted mb2">One file with your allowlist, denylist, block lists, custom lists, services, schedules, Safe Search and settings. Make one before big changes or a router reset.</div>';
	h += '<button class="btn g" onclick="doBackup()">Download backup</button></div>';
	h += viewRouterBackups();
	h += '<div class="box"><h3>Restore</h3><div class="muted mb2">Choose a DivUI backup file. Allowlist and denylist entries are added to what is there; everything else is replaced.</div>';
	h += '<input type="file" id="rs-file" accept=".txt" style="color:#fff"/> <button class="btn" onclick="doRestore()">Restore backup</button></div>';
	h += '<div class="box"><h3>Update DivUI</h3><div>Installed version: <b>' + esc(s.addon) + '</b></div>';
	h += '<div class="muted mt0">Your lists and settings are kept. The page reloads by itself when the update is done.</div></div>';
	h += ghBox(s);
	h += '<div class="box"><h3>Option 2: upload installer file</h3><div class="muted mb1">Choose <span class="mono">divui-install.sh</span> from your phone or computer (for example when the router can\'t reach GitHub).</div>';
	h += '<input type="file" id="up-file" style="color:#fff"/><div class="row mt1"><button class="btn g" onclick="updFromFile()">Upload and install</button></div></div>';
	h += '<div id="up-prog"></div>';
	return h;
}
// Option 1: the router downloads the newest DivUI from GitHub itself
var GH_REPO = 'https://github.com/DivTeam2/DivUI';
function ghBox(s) {
	var g = String(s.gh || '').split('|'), latest = g[0] || '', when = +g[1] || 0, err = g[2] || '';
	var newer = latest && verGt(latest, s.addon);
	var h = '<div class="box"><h3>Option 1: update from GitHub</h3><div class="muted mb2">The router downloads the newest DivUI from <a href="' + GH_REPO + '" target="_blank" rel="noopener" class="sm">' + GH_REPO.replace('https://', '') + '</a> and installs it. Needs the router to be online.</div>';
	if (err) h += '<div class="msg bad db mb2">Last check failed: ' + esc(err) + '</div>';
	else if (latest) h += '<div class="mb2">' + (newer ? '<span class="pill strict">Update available</span> DivUI <b>' + esc(latest) + '</b> (you have ' + esc(s.addon) + ')' : '<span class="ok">You have the newest version (' + esc(s.addon) + ').</span>') + (when ? ' <span class="muted sm">Checked ' + esc(clockAt(when * 1000)) + '</span>' : '') + '</div>';
	h += '<div class="row"><button class="btn" onclick="run(\'ghcheck\',\'-\',\'-\',\'Checking GitHub…\')">Check for updates</button>';
	if (newer) h += '<button class="btn g" onclick="ghUpdate(\'' + jq(latest) + '\')">Install DivUI ' + esc(latest) + '</button>';
	return h + '</div></div>';
}
function verGt(a, b) {
	var x = String(a).split('.'), y = String(b).split('.');
	for (var i = 0; i < Math.max(x.length, y.length); i++) { var p = +x[i] || 0, q = +y[i] || 0; if (p !== q) return p > q; }
	return false;
}
function ghUpdate(v) {
	ask('Download DivUI ' + v + ' from GitHub and install it now? Your lists and settings are kept.', { ok: 'Install' }).then(function (o) {
		if (!o) return;
		run('ghupdate', '-', '-', 'Downloading DivUI ' + v + ' from GitHub…').then(function (st) {
			if (st && st.req.ok) { var p = el('up-prog'); if (p) p.innerHTML = '<div class="box">Installing… the page will reload.</div>'; setTimeout(function () { location.reload(); }, 20000); }
		});
	});
}
function b64FromBytes(u8) {
	var bin = '', i, CH = 0x8000;
	for (i = 0; i < u8.length; i += CH) bin += String.fromCharCode.apply(null, u8.subarray(i, i + CH));
	return btoa(bin);
}
function extractB64(text) {
	var lines = text.split(/\r?\n/).map(function (l) { return l.trim(); }).filter(function (l) { return /^[A-Za-z0-9+\/=]{8,}$/.test(l); });
	return lines.join('');
}
function updFromFile() {
	var f = el('up-file').files[0];
	if (!f) { showMsg('bad', 'Choose a file first.'); return; }
	f.arrayBuffer().then(function (buf) {
		var u8 = new Uint8Array(buf);
		if (u8[0] === 0x1f && u8[1] === 0x8b) return uploadB64(b64FromBytes(u8), 'gz');
		var text = new TextDecoder().decode(u8);
		if (/^#!\/bin\/sh/.test(text)) {
			if (window.CompressionStream) {
				return new Response(new Blob([u8]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer()
					.then(function (gz) { return uploadB64(b64FromBytes(new Uint8Array(gz)), 'gz'); });
			}
			return uploadB64(b64FromBytes(u8), 'raw');
		}
		var b = extractB64(text);
		if (/^H4sI/.test(b)) return uploadB64(b, 'gz');
		showMsg('bad', 'That file is not a DivUI installer.');
	});
}
function uploadB64(b, kind, finishOp, done) {
	finishOp = finishOp || 'up_finish';
	if (DV.busy) { waitIdle(0).then(function () { if (!DV.busy) uploadB64(b, kind, finishOp, done); }); return; }
	// big pieces first; if the router does not take them, drop to the size that always works
	var size = 2900, SAFE = 1800, pos = 0, tries = 0, t0 = Date.now(), np = 0, tPost = 0;
	// a second piece rides along in its own setting, as long as all settings stay well under the router's 8 KB
	var room = 7400 - JSON.stringify(Object.assign({}, custom_settings, { divui_cmd: '', divui_d1: '' })).length - 3000;
	var dbl = Math.min(2900, room > 600 ? room : 0);
	setBusy(true, 'Uploading update…');
	var prog = function (t) { var p = el('up-prog'); if (p) p.innerHTML = '<div class="box">' + t + '</div>'; };
	function next() {
		if (pos >= b.length) return Promise.resolve();
		var part = b.substr(pos, size), part2 = dbl && size > SAFE ? b.substr(pos + part.length, dbl) : '';
		var left = '';
		if (np > 1) { var per = (Date.now() - t0) / np, rest = Math.ceil((b.length - pos) / (size + (part2 ? dbl : 0))); left = ' · about ' + Math.max(1, Math.round(per * rest / 60000)) + ' min left · ' + (per / 1000).toFixed(1) + ' s per piece'; }
		prog('Uploading… ' + Math.round(pos * 100 / b.length) + '%' + left + '<div class="gauge"><div style="width:' + Math.round(pos * 100 / b.length) + '%;background:#2E9E5B"></div></div>');
		var ts = Date.now();
		return send('up_chunk', '-', pos + ':' + part, size > SAFE ? 40 : 150, function () { tPost += Date.now() - ts; }, part2).then(function (st) {
			np++;
			if (st.req.ok) {
				var want = pos + part.length + part2.length;
				// an older router script ignores the second piece: carry on from what it stored
				if (part2 && typeof st.n === 'number' && st.n !== want) { dbl = 0; pos = st.n >= pos && st.n <= want ? st.n : pos + part.length; }
				else pos = want;
				tries = 0; return next();
			}
			// the router has a different amount stored: carry on from there with safe pieces
			if (typeof st.n === 'number' && st.n >= 0 && st.n <= b.length) { pos = st.n; size = SAFE; if (++tries > 5) throw new Error('The upload keeps getting out of step. Reload the page and try again.'); return next(); }
			throw new Error('The upload got out of step. Reload the page and try again.');
		}, function (e) {
			if (e.noAck && dbl) { dbl = 0; return next(); }
			if (e.noAck && size > SAFE) { size = SAFE; return next(); }
			throw e;
		});
	}
	send('up_begin', '-', '-').then(next).then(function () { return send(finishOp, kind, String(b.length)); }).then(function (st) {
		setBusy(false);
		var tt = (Date.now() - t0) / 1000, sum = ' Upload: ' + Math.round(tt) + ' s, ' + np + ' pieces, ' + (np ? (tt / np).toFixed(1) : 0) + ' s each (sending ' + (np ? (tPost / np / 1000).toFixed(1) : 0) + ' s, router ' + (np ? ((tt * 1000 - tPost) / np / 1000).toFixed(1) : 0) + ' s).';
		try { console.log('DivUI' + sum); } catch (e) {}
		showMsg(st.req.ok ? 'ok' : 'bad', st.req.msg + sum);
		if (done) { prog(''); done(st); return Promise.all([loadLists(), fetchSources(), fetchServices()]).then(render); }
		if (st.req.ok) { prog('Installing… the page will reload.'); setTimeout(function () { location.reload(); }, 15000); }
		else prog('');
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); prog(''); });
}

function initial() {
	try { localStorage.removeItem('divui-phone'); } catch (e) {}
	show_menu();
	render();
	DV.tab = tabFromHash(); DV.lastIn[groupOf(DV.tab)[0]] = DV.tab;
	findBase().then(function () {
		var s0 = DV.st0; DV.st0 = null;
		// show what the router saved last time straight away, then bring it up to date quietly
		if (s0 && !s0.broken && s0.div && s0.req) {
			DV.st = s0;
			return Promise.all([loadLists(), fetchSources(), fetchServices(), loadDevices(), loadAlerts()]).then(function () {
				goNow(DV.tab);
				var sub = el('dv-sub'); if (sub) sub.textContent += ' · checking for changes…';
				return run('refresh', '-', '-', null);
			});
		}
		return run('refresh', '-', '-', 'Connecting to Diversion…').then(function () { return loadDevices(); }).then(function () { goNow(DV.tab); });
	}).then(function () { if (DV.src && DV.src.updating) watchJob(); });
}
window.DV_LOADED = true;
