'use strict';
'require view';
'require form';
'require fs';
'require uci';
'require poll';

var STATUS_CMD = '/usr/sbin/wifirepeater';
var lastStatus = null;
var availableLeds = [];

var STATE_LABELS = {
	disabled: '未启用',
	connecting: '正在连接上游节点',
	connected: '已连接',
	degraded: '连接不稳定，正在确认',
	waiting: '所有节点不可用，等待重试',
	no_nodes: '没有可用的上游节点',
	error: '配置错误',
	stopped: '守护进程未运行'
};

var ERROR_LABELS = {
	radio_missing: '请选择用于中继的网卡（radio）',
	radio_disabled: '所选网卡当前被禁用',
	no_nodes: '请在页面底部添加至少一个可用的上游节点',
	probe_failed: '节点探活失败',
	all_nodes_offline: '所有节点均不可用，稍后会自动重试',
	node_offline: '当前节点离线，已触发切换',
	apply_failed: '写入无线配置失败，请查看系统日志',
	manual: '已手动重新选择节点'
};

function esc(v) {
	return String(v == null ? '' : v).replace(/[&<>"']/g, function(ch) {
		return ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch];
	});
}

function pad2(n) {
	return (n < 10 ? '0' : '') + n;
}

function fmtTime(ts) {
	if (!ts || Number(ts) <= 0)
		return '—';
	var d = new Date(Number(ts) * 1000);
	if (isNaN(d.getTime()))
		return '—';
	return (d.getMonth() + 1) + '月' + d.getDate() + '日 ' +
		pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
}

function fmtClock(ts) {
	if (!ts || Number(ts) <= 0)
		return '—';
	var d = new Date(Number(ts) * 1000);
	if (isNaN(d.getTime()))
		return '—';
	return pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
}

function stateLabel(st) {
	if (!st.running)
		return _('守护进程未运行');
	return _(STATE_LABELS[st.state] || st.state || '未知状态');
}

function errorLabel(code) {
	if (!code || code === 'none')
		return '';
	return _(ERROR_LABELS[code] || code);
}

var STATUS_STYLE = [
	'<style>',
	'#cbi-wifirepeater-main-__status{display:block!important;width:100%!important;max-width:100%!important;margin-left:0!important;padding-left:0!important}',
	'#cbi-wifirepeater-main-__status>.cbi-value-title{display:none!important;width:0!important;padding:0!important;margin:0!important}',
	'#cbi-wifirepeater-main-__status>.cbi-value-field{margin-left:0!important;width:100%!important;max-width:100%!important;float:none!important;padding-left:0!important}',
	'div.cbi-value:has(#wifirepeater-status){display:block!important}',
	'div.cbi-value:has(#wifirepeater-status)>.cbi-value-title{display:none!important}',
	'div.cbi-value:has(#wifirepeater-status)>.cbi-value-field{margin-left:0!important;width:100%!important;max-width:100%!important;float:none!important;padding-left:0!important}',
	'#wifirepeater-status{text-align:left;container-type:inline-size}',
	'#wifirepeater-status *{box-sizing:border-box}',
	'#wifirepeater-status .wfr-status-table{width:100%;border-collapse:collapse;margin-top:4px;text-align:left}',
	'#wifirepeater-status .wfr-status-table td{padding:12px;border-top:1px solid rgba(127,127,127,.18);vertical-align:middle;text-align:left;line-height:1.45;font-size:14px}',
	'#wifirepeater-status .wfr-status-table tr:last-child td{border-bottom:1px solid rgba(127,127,127,.18)}',
	'#wifirepeater-status .wfr-status-table tr:nth-child(even){background:rgba(127,127,127,.045)}',
	'#wifirepeater-status .wfr-status-table td.wfr-status-key{width:50%;font-weight:500}',
	'#wifirepeater-status .wfr-status-table td.wfr-status-val{width:50%;font-weight:500}',
	'@container (max-width:460px){#wifirepeater-status .wfr-status-table td{padding:9px 8px;font-size:13px}#wifirepeater-status .wfr-status-table td.wfr-status-key{width:42%}#wifirepeater-status .wfr-status-table td.wfr-status-val{width:58%}}',
	'</style>'
].join('');

var NODE_GRID_STYLE = [
	'#cbi-wifirepeater-node{overflow-x:auto}',
	'#cbi-wifirepeater-node table.cbi-section-table{display:table!important;width:100%!important;min-width:700px!important;table-layout:auto!important;border-collapse:collapse!important}',
	'#cbi-wifirepeater-node table.cbi-section-table thead{display:table-header-group!important}',
	'#cbi-wifirepeater-node table.cbi-section-table tbody{display:table-row-group!important}',
	'#cbi-wifirepeater-node table.cbi-section-table tbody tr.cbi-section-table-row{display:table-row!important;width:auto!important;min-width:0!important;margin:0!important;padding:0!important;border:0!important;border-radius:0!important;background:rgba(127,127,127,.04)!important;white-space:normal!important}',
	'#cbi-wifirepeater-node table.cbi-section-table tbody tr.cbi-section-table-row>td.cbi-value-field{display:table-cell!important;width:auto!important;min-width:0!important;max-width:none!important;padding:10px 8px!important;margin:0!important;border:0!important;border-bottom:1px solid rgba(127,127,127,.15)!important;border-radius:0!important;text-align:center!important;vertical-align:middle!important;background:transparent!important;white-space:normal!important;font-size:14px!important;font-weight:400!important;line-height:1.35!important}',
	'#cbi-wifirepeater-node table.cbi-section-table tbody tr.cbi-section-table-row>td.cbi-value-field::before{content:none!important;display:none!important}',
	'#cbi-wifirepeater-node table.cbi-section-table thead tr{display:table-row!important;width:auto!important;margin:0!important;padding:0!important}',
	'#cbi-wifirepeater-node table.cbi-section-table thead tr>th{display:table-cell!important;width:auto!important;min-width:0!important;padding:10px 8px!important;text-align:center!important;vertical-align:middle!important;white-space:nowrap!important}',
	'#cbi-wifirepeater-node table.cbi-section-table thead tr>th.cbi-section-actions{width:161px!important;min-width:161px!important}',
	'#cbi-wifirepeater-node table.cbi-section-table tbody tr.cbi-section-table-row>td.cbi-section-actions{display:table-cell!important;width:161px!important;min-width:161px!important;padding:6px 8px!important;border:0!important;border-bottom:1px solid rgba(127,127,127,.15)!important;border-radius:0!important;text-align:right!important;vertical-align:middle!important;white-space:nowrap!important}',
	'#cbi-wifirepeater-node table.cbi-section-table tbody tr.cbi-section-table-row>td.cbi-section-actions>div{display:inline-flex!important;align-items:center!important;justify-content:flex-end!important;gap:6px!important;white-space:nowrap!important}',
	'#cbi-wifirepeater-node table.cbi-section-table tbody tr.cbi-section-table-row>td.cbi-section-actions .drag-handle{margin-right:0!important}',
	'#cbi-wifirepeater-node table.cbi-section-table tbody tr.cbi-section-table-row>td[data-name="_switch"]{padding:6px 6px!important;text-align:center!important;white-space:nowrap!important}',
	'#cbi-wifirepeater-node table.cbi-section-table thead tr>th[data-widget="CBI.DummyValue"]{width:90px!important;min-width:90px!important;text-align:center!important}',
	'#cbi-wifirepeater-node .wfr-node-switch{min-width:64px!important;white-space:nowrap!important}',
	'.wfr-scan-table{width:100%!important;table-layout:auto!important}',
	'.wfr-scan-table th,.wfr-scan-table td{white-space:nowrap!important}',
	'.wfr-scan-table td.wfr-scan-ssid{white-space:normal!important;overflow-wrap:anywhere!important;text-align:left!important}',
	'.wfr-scan-table .wfr-scan-action{width:1%!important;text-align:right!important}',
	'.wfr-scan-table .wfr-scan-choose{display:inline-flex!important;align-items:center!important;justify-content:center!important;white-space:nowrap!important;word-break:keep-all!important;min-width:72px!important;height:auto!important;padding:6px 16px!important;line-height:1.4!important}'
].join('\n');

function injectViewStyles() {
	var style = document.getElementById('wifirepeater-node-style');
	if (!style) {
		style = document.createElement('style');
		style.id = 'wifirepeater-node-style';
		document.head.appendChild(style);
	}
	style.textContent = NODE_GRID_STYLE;
}

function renderStatus(st) {
	var err = errorLabel(st.error);
	var accent = '#888';

	if (!st.running)
		accent = '#c62828';
	else if (st.state === 'connected')
		accent = '#2e7d32';
	else if (st.state === 'connecting')
		accent = '#1565c0';
	else if (st.state === 'degraded' || st.state === 'waiting')
		accent = '#ef6c00';
	else if (st.state === 'error' || st.state === 'stopped')
		accent = '#c62828';

	var stateValue = '<span style="color:' + accent + '">' + esc(stateLabel(st)) + '</span>';
	if (err)
		stateValue += ' <span style="color:' + accent + '">' + esc(err) + '</span>';
	else if (!st.running)
		stateValue += ' <span style="opacity:.7">' + _('请检查服务是否已启动。') + '</span>';

	var currentValue = st.current_name ? esc(st.current_name) : '—';
	if (st.current_ssid && st.current_ssid !== st.current_name)
		currentValue += ' <span style="opacity:.7">(' + esc(st.current_ssid) + ')</span>';
	if (st.current_name && st.signal !== null && typeof st.signal !== 'undefined')
		currentValue += ' <span style="opacity:.72">· ' + esc(st.signal) + ' dBm</span>';
	var rows = [
		[ _('当前状态'), stateValue ],
		[ _('当前上游'), currentValue ],
		[ _('中继网卡'), esc(st.radio || '—') ],
		[ _('连续失败'), esc(st.fails || 0) + ' / ' + esc(st.failure_threshold || 0) ],
		[ _('上次探活'), esc(fmtClock(st.last_probe)) ],
		[ _('上次切换'), esc(fmtTime(st.last_switch)) ]
	];

	var html = [ '<div id="wifirepeater-status">', STATUS_STYLE,
		'<table class="wfr-status-table"><tbody>' ];
	rows.forEach(function(row) {
		html.push('<tr><td class="wfr-status-key">' + row[0] +
			'</td><td class="wfr-status-val">' + row[1] + '</td></tr>');
	});
	html.push('</tbody></table>');
	html.push('</div>');
	return html.join('');
}

function pollStatus() {
	return fs.exec(STATUS_CMD, [ 'status' ]).then(function(res) {
		var el = document.getElementById('wifirepeater-status');
		if (!el)
			return;
		if (!res || res.code !== 0) {
			el.innerHTML = '<p style="color:#c00">' + esc(_('读取状态失败') +
				(res && res.stderr ? '：' + res.stderr : '')) + '</p>';
			return;
		}
		var st;
		try {
			st = JSON.parse(res.stdout);
		} catch (e) {
			el.innerHTML = '<p style="color:#c00">' + esc(_('状态数据解析失败')) + '</p>';
			return;
		}
		lastStatus = st;
		el.innerHTML = renderStatus(st);
		updateSwitchButtons();
	}).catch(function(e) {
		var el = document.getElementById('wifirepeater-status');
		if (el)
			el.innerHTML = '<p style="color:#c00">' + esc(_('读取状态失败：') + (e && e.message ? e.message : e)) + '</p>';
	});
}

function findStatusNode(st, sectionId) {
	var nodes = (st && st.nodes) || [];
	for (var i = 0; i < nodes.length; i++) {
		if (nodes[i] && (nodes[i].id === sectionId || nodes[i].section === sectionId))
			return nodes[i];
	}
	return null;
}

function updateSwitchButtons() {
	var buttons = document.querySelectorAll('#cbi-wifirepeater-node .wfr-node-switch');
	for (var i = 0; i < buttons.length; i++) {
		var button = buttons[i];
		if (button.dataset.busy === '1')
			continue;
		var node = findStatusNode(lastStatus, button.dataset.nodeRef);
		var active = !!(node && node.active);
		button.disabled = active;
		button.textContent = active ? _('当前') : _('切换');
		button.title = active ? _('当前正在使用的上游节点') : _('手动切换到这个节点');
	}
}

function requestNodeSwitch(button, sectionId) {
	if (button.dataset.busy === '1')
		return;
	button.dataset.busy = '1';
	button.disabled = true;
	button.textContent = _('切换中…');
	fs.exec(STATUS_CMD, [ 'switch', sectionId ]).then(function(res) {
		if (!res || res.code !== 0) {
			button.dataset.busy = '0';
			updateSwitchButtons();
			window.alert((res && res.stderr) ? String(res.stderr).replace(/^\s+|\s+$/g, '') : _('切换失败'));
			return;
		}
		var tries = 0;
		function checkSwitch() {
			pollStatus().then(function() {
				var node = findStatusNode(lastStatus, sectionId);
				if (node && node.active) {
					button.dataset.busy = '0';
					updateSwitchButtons();
					return;
				}
				if (++tries < 20) {
					window.setTimeout(checkSwitch, 1000);
					return;
				}
				button.dataset.busy = '0';
				updateSwitchButtons();
			});
		}
		checkSwitch();
	}).catch(function(e) {
		button.dataset.busy = '0';
		updateSwitchButtons();
		window.alert(_('切换失败：') + (e && e.message ? e.message : e));
	});
}

function radioName(r) {
	return r['.name'] || r.name || '';
}

function validateSsid(sectionId, value) {
	if (!value)
		return _('SSID 不能为空');
	if (value.length > 32)
		return _('SSID 不能超过 32 个字符');
	return true;
}

function validateOptionalBssid(sectionId, value) {
	if (!value)
		return true;
	if (!/^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$/.test(value))
		return _('BSSID 格式应类似 00:11:22:33:44:55');
	return true;
}

var SCAN_ERROR_LABELS = {
	invalid_radio: '中继网卡参数无效',
	radio_missing: '在无线配置中找不到所选网卡',
	radio_disabled: '所选网卡在无线设置中被禁用',
	no_device: '所选网卡当前不可用（未找到无线接口或 phy 设备）',
	scan_failed: '扫描失败，请确认网卡已启用且驱动支持扫描。'
};

// Convert an iwinfo scan result's encryption object into the encryption
// value used by the upstream-node UCI option.
function scanEncryptionInfo(r) {
	var enc = r && r.encryption;
	if (!enc || !enc.enabled)
		return { uci: 'none', label: _('开放网络'), supported: true };

	var wpa = Array.isArray(enc.wpa) ? enc.wpa.map(Number) : [];
	var auth = Array.isArray(enc.authentication)
		? enc.authentication.map(function(a) { return String(a).toLowerCase(); })
		: [];

	function has(value) {
		return auth.indexOf(value) !== -1;
	}

	if (has('owe'))
		return { uci: 'owe', label: 'OWE', supported: true };

	var sae = has('sae') || has('ft-sae') || has('sae-ext') || has('sae-ext-key');
	var psk = has('psk') || has('ft-psk');

	if (sae && psk)
		return { uci: 'sae-mixed', label: _('WPA2/WPA3 混合'), supported: true };
	if (sae)
		return { uci: 'sae', label: 'WPA3-SAE', supported: true };
	if (psk) {
		var hasWpa1 = wpa.indexOf(1) !== -1;
		var hasWpa2 = wpa.indexOf(2) !== -1;
		if (hasWpa1 && hasWpa2)
			return { uci: 'psk-mixed', label: _('WPA/WPA2-PSK 混合'), supported: true };
		if (hasWpa2)
			return { uci: 'psk2', label: 'WPA2-PSK', supported: true };
		if (hasWpa1)
			return { uci: 'psk', label: 'WPA-PSK', supported: true };
		return { uci: 'psk2', label: 'WPA2-PSK', supported: true };
	}

	var detail = '';
	if (auth.length > 0)
		detail = ' (' + auth.join(', ') + ')';
	else if (Array.isArray(enc.wep))
		detail = ' (WEP)';
	return { uci: '', label: _('不支持') + detail, supported: false };
}

function setScanField(opt, sectionId, value) {
	if (!opt)
		return;
	var el = opt.getUIElement(sectionId);
	if (!el)
		return;
	el.setValue(value == null ? '' : value);

	var node = el.node;
	var input = null;
	if (node) {
		if (node.matches && node.matches('input,select,textarea'))
			input = node;
		else if (node.querySelector)
			input = node.querySelector('input,select,textarea');
	}
	if (!input) {
		var byId = document.getElementById(opt.cbid(sectionId));
		if (byId) {
			if (byId.matches && byId.matches('input,select,textarea'))
				input = byId;
			else if (byId.querySelector)
				input = byId.querySelector('input,select,textarea');
		}
	}
	if (input) {
		input.dispatchEvent(new Event('input', { bubbles: true }));
		input.dispatchEvent(new Event('change', { bubbles: true }));
	}
}

function applyScanResult(sectionId, r, info, opts) {
	setScanField(opts.ssid, sectionId, r.ssid);
	setScanField(opts.encryption, sectionId, info.uci);
	setScanField(opts.bssid, sectionId, r.bssid || '');

	if (opts.name) {
		var name = opts.name.formvalue(sectionId);
		if (!name)
			setScanField(opts.name, sectionId, r.ssid);
	}
}

function renderScanResults(container, results, statusEl, onSelect) {
	var visible = (results || []).filter(function(r) {
		return r && typeof r.ssid === 'string' && r.ssid.length > 0 &&
			(!r.mode || r.mode === 'Master' || r.mode === 'AP');
	});
	visible.sort(function(a, b) {
		var as = (a.signal == null) ? -999 : Number(a.signal);
		var bs = (b.signal == null) ? -999 : Number(b.signal);
		return bs - as;
	});

	statusEl.textContent = _('共扫描到') + ' ' + visible.length + ' ' + _('个可见 WiFi（按信号强度排序）');
	if (visible.length === 0) {
		container.innerHTML = '';
		container.appendChild(E('em', {}, _('没有扫描到可见的 WiFi。')));
		return;
	}

	var tbody = E('tbody');
	visible.forEach(function(r) {
		var info = scanEncryptionInfo(r);
		var choose = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action wfr-scan-choose'
		}, _('选择'));

		if (!info.supported) {
			choose.disabled = true;
			choose.title = _('当前插件不支持该加密方式');
		} else {
			choose.addEventListener('click', function() {
				onSelect(r, info);
			});
		}

		var band = '';
		if (Number(r.band) === 2)
			band = '2.4G';
		else if (Number(r.band) === 5)
			band = '5G';
		else if (Number(r.band) === 6)
			band = '6G';
		var channel = (r.channel != null ? String(r.channel) : '—') + (band ? ' / ' + band : '');
		var signal = (r.signal != null) ? (String(r.signal) + ' dBm') : '—';

		tbody.appendChild(E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td wfr-scan-ssid' }, r.ssid),
			E('td', { 'class': 'td' }, info.label),
			E('td', { 'class': 'td', 'style': 'white-space:nowrap' }, signal),
			E('td', { 'class': 'td', 'style': 'white-space:nowrap' }, channel),
			E('td', { 'class': 'td' }, r.bssid || '—'),
			E('td', { 'class': 'td right wfr-scan-action' }, choose)
		]));
	});

	container.innerHTML = '';
	container.appendChild(E('table', { 'class': 'table wfr-scan-table' }, [
		E('thead', {}, E('tr', { 'class': 'tr table-titles' }, [
			E('th', { 'class': 'th' }, _('SSID')),
			E('th', { 'class': 'th' }, _('加密方式')),
			E('th', { 'class': 'th' }, _('信号')),
			E('th', { 'class': 'th' }, _('信道 / 频段')),
			E('th', { 'class': 'th' }, _('BSSID')),
			E('th', { 'class': 'th right wfr-scan-action' }, ' ')
		])),
		tbody
	]));
}

function findScanModal(node) {
	while (node && node.nodeType === 1) {
		if (node.classList && node.classList.contains('modal'))
			return node;
		node = node.parentNode;
	}
	return null;
}

function getSelectedRadio() {
	var el = document.getElementById('cbid.wifirepeater.main.radio');
	if (el) {
		if (typeof el.value === 'string' && el.value)
			return el.value;
		var widget = el.querySelector('select,input');
		if (widget && widget.value)
			return widget.value;
	}
	var widgetById = document.getElementById('widget.cbid.wifirepeater.main.radio');
	if (widgetById && widgetById.value)
		return widgetById.value;
	return String(uci.get('wifirepeater', 'main', 'radio') || '');
}

function insertScanPanel(modal, panel) {
	var old = modal.querySelectorAll('.wifirepeater-scan-panel');
	for (var i = 0; i < old.length; i++)
		if (old[i].parentNode)
			old[i].parentNode.removeChild(old[i]);
	var row = modal.querySelector('.button-row');
	if (row && row.parentNode === modal)
		modal.insertBefore(panel, row);
	else
		modal.appendChild(panel);
	try { panel.scrollIntoView({ block: 'nearest' }); } catch (e) {}
}

function showInlineScanMessage(scanButton, message) {
	var modal = findScanModal(scanButton);
	if (!modal)
		return;
	var notice = E('div', {
		'class': 'wifirepeater-scan-panel',
		'style': 'margin:10px 0;padding:8px 10px;border:1px solid #ccd;border-radius:4px'
	}, [
		E('p', {}, message),
		E('div', { 'class': 'right' }, E('button', {
			'type': 'button',
			'class': 'btn',
			'click': function() { if (notice.parentNode) notice.parentNode.removeChild(notice); }
		}, _('关闭')))
	]);
	insertScanPanel(modal, notice);
}

// Show scan results inside the currently open node edit dialog. It must not
// replace that dialog with ui.showModal(), otherwise the unfinished node
// fields and the Save button disappear after choosing a network.
function openScanPanel(sectionId, radio, opts, scanButton) {
	var modal = findScanModal(scanButton);
	if (!modal) {
		showInlineScanMessage(scanButton, _('未找到节点编辑窗口，请关闭后重新打开节点编辑。'));
		return;
	}

	var statusEl = E('div', { 'style': 'margin:6px 0' });
	var resultsEl = E('div', { 'style': 'max-height:45vh; overflow:auto; margin-top:6px' });
	var rescanBtn = E('button', {
		'type': 'button',
		'class': 'btn cbi-button cbi-button-action'
	}, _('重新扫描'));
	var closeBtn = E('button', {
		'type': 'button',
		'class': 'btn'
	}, _('关闭结果'));
	var panel = E('div', {
		'class': 'wifirepeater-scan-panel',
		'style': 'margin:10px 0;padding:10px;border:1px solid #ccd;border-radius:4px'
	}, [
		E('h5', { 'style': 'margin:0 0 6px 0' }, _('扫描附近 WiFi') + ' · ' + radio),
		E('p', { 'style': 'margin:4px 0' }, _('点击“选择”会将该 WiFi 的 SSID、加密方式和 BSSID 填入当前节点，密码仍需手动填写。')),
		statusEl,
		resultsEl,
		E('div', { 'class': 'right', 'style': 'margin-top:8px' }, [ rescanBtn, ' ', closeBtn ])
	]);

	function onSelect(r, info) {
		applyScanResult(sectionId, r, info, opts);
		if (panel.parentNode)
			panel.parentNode.removeChild(panel);
		if (modal.parentNode && modal.parentNode.scrollTo) {
			try { modal.parentNode.scrollTo(0, 0); } catch (e) {}
		}
		try {
			var ssidEl = opts.ssid.getUIElement(sectionId);
			if (ssidEl && ssidEl.node && ssidEl.node.scrollIntoView)
				ssidEl.node.scrollIntoView({ block: 'center' });
		} catch (e) {}
	}

	function load() {
		rescanBtn.disabled = true;
		scanButton.disabled = true;
		statusEl.textContent = _('正在扫描，请稍候…');
		resultsEl.innerHTML = '';

		fs.exec(STATUS_CMD, [ 'scan', radio ]).then(function(res) {
			rescanBtn.disabled = false;
			scanButton.disabled = false;

			var data = null;
			try {
				data = JSON.parse((res && res.stdout) || '{}');
			} catch (e) {
				data = null;
			}
			if (!data) {
				statusEl.textContent = _('扫描返回数据无法解析');
				return;
			}
			if (data.error) {
				statusEl.textContent = _(SCAN_ERROR_LABELS[data.error] || data.error);
				return;
			}
			renderScanResults(resultsEl, data.results || [], statusEl, onSelect);
		}).catch(function(e) {
			rescanBtn.disabled = false;
			scanButton.disabled = false;
			statusEl.textContent = _('扫描失败：') + (e && e.message ? e.message : e);
		});
	}

	closeBtn.addEventListener('click', function() {
		if (panel.parentNode)
			panel.parentNode.removeChild(panel);
	});
	rescanBtn.addEventListener('click', load);
	insertScanPanel(modal, panel);
	load();
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('wifirepeater'),
			uci.load('wireless'),
			fs.exec(STATUS_CMD, [ 'leds' ])
				.then(function(res) {
					var out = (res && res.code === 0) ? String(res.stdout || '') : '';
					var seen = {};
					availableLeds = [];
					out.split(/\r?\n/).forEach(function(name) {
						name = name.replace(/^\s+|\s+$/g, '');
						if (name && !seen[name]) {
							seen[name] = true;
							availableLeds.push(name);
						}
					});
					availableLeds.sort();
				})
				.catch(function() {
					availableLeds = [];
				})
		]);
	},

	render: function() {
		var m, s, o;
		var radios = uci.sections('wireless', 'wifi-device') || [];
		var currentLed = uci.get('wifirepeater', 'main', 'status_led');
		if (currentLed && availableLeds.indexOf(currentLed) < 0)
			availableLeds.push(currentLed);

		m = new form.Map('wifirepeater', _('WiFi 中继'),
			_('选择一张无线网卡作为中继的上联 STA，并配置多个上游节点；当前节点离线时按优先级自动切换。AP 和信道等无线设置由 OpenWrt 自带的“网络 → 无线”管理。'));

		s = m.section(form.NamedSection, 'main', 'wifirepeater', _('基本设置'));
		s.anonymous = true;

		o = s.option(form.DummyValue, '__status', _('当前状态'));
		o.rawhtml = true;
		o.cfgvalue = function() {
			return '<div id="wifirepeater-status">' + esc(_('正在读取状态…')) + '</div>';
		};

		o = s.option(form.Flag, 'enabled', _('启用 WiFi 中继'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.ListValue, 'status_led', _('连接正常时点亮 LED'));
		o.value('', _('不使用'));
		availableLeds.forEach(function(name) {
			o.value(name, name);
		});
		o.default = '';
		o.rmempty = true;
		o.description = _('选择系统自带的 LED（/sys/class/leds）。上游节点连接正常时点亮，断开、切换中或插件停用时熄灭；停用插件后恢复该 LED 原来的触发方式。');

		o = s.option(form.ListValue, 'radio', _('中继网卡（上行 WiFi 设备）'));
		if (radios.length === 0) {
			o.value('', _('未找到无线射频（wifi-device）'));
		} else {
			radios.forEach(function(r) {
				var name = radioName(r);
				var parts = [ name ];
				if (r.band)
					parts.push(r.band);
				if (r.path)
					parts.push(String(r.path));
				else if (r.macaddr_base)
					parts.push(String(r.macaddr_base));
				if (r.disabled === '1')
					parts.push(_('已禁用'));
				o.value(name, parts.join(' · '));
			});
		}
		o.rmempty = false;
		o.description = _('插入多张 USB 网卡时，每张网卡会对应一个 radio（radio2、radio3…）；这里选择要用来做中继上联的那一张。插件只在这个 radio 上创建自己的 STA 接口，不会创建或修改 AP；AP、SSID、加密、信道等请继续在“网络 → 无线”中配置。');

		o = s.option(form.Value, 'check_interval', _('节点探活间隔（秒）'));
		o.datatype = 'range(3,300)';
		o.default = '10';
		o.rmempty = false;

		o = s.option(form.Value, 'failure_threshold', _('连续失败多少次后切换'));
		o.datatype = 'range(1,20)';
		o.default = '3';
		o.rmempty = false;

		o = s.option(form.ListValue, 'probe_mode', _('节点探活方式'));
		o.value('gateway', _('检查连接 + ping 默认网关（推荐）'));
		o.value('link', _('仅检查 STA 无线关联'));
		o.value('target', _('检查连接 + ping 指定目标'));
		o.default = 'gateway';
		o.rmempty = false;

		o = s.option(form.Value, 'probe_target', _('自定义探活目标'));
		o.placeholder = '223.5.5.5';
		o.description = _('仅在探活方式为“指定目标”时使用，可以是 IPv4 地址或主机名。');

		o = s.option(form.Value, 'probe_timeout', _('ping 超时（秒）'));
		o.datatype = 'range(1,10)';
		o.default = '2';
		o.rmempty = false;

		o = s.option(form.Value, 'cooldown', _('节点失败后的冷却时间（秒）'));
		o.datatype = 'range(0,86400)';
		o.default = '120';
		o.rmempty = false;
		o.description = _('刚失败的节点在冷却期内不会马上被再次选中。');

		o = s.option(form.Value, 'retry_wait', _('全部节点失败后的重试等待（秒）'));
		o.datatype = 'range(1,3600)';
		o.default = '30';
		o.rmempty = false;

		o = s.option(form.Value, 'settle_delay', _('切换节点后的等待时间（秒）'));
		o.datatype = 'range(0,120)';
		o.default = '6';
		o.rmempty = false;

		s = m.section(form.GridSection, 'node', _('上游节点（按优先级从低到高尝试）'));
		s.anonymous = true;
		s.addremove = true;
		s.sortable = true;

		o = s.option(form.Flag, 'enabled', _('启用'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'priority', _('优先级'));
		o.datatype = 'uinteger';
		o.default = '100';
		o.placeholder = '100';
		o.rmempty = false;

		o = s.option(form.Value, 'name', _('名称'));
		o.placeholder = 'Office';

		o = s.option(form.DummyValue, '_scan', _('扫描'));
		o.modalonly = true;
		o.renderWidget = function(sectionId) {
			var option = this;
			var btn = E('button', {
				'type': 'button',
				'class': 'btn cbi-button cbi-button-action'
			}, _('扫描'));
			btn.addEventListener('click', function() {
				var radio = getSelectedRadio();
				if (!radio) {
					showInlineScanMessage(btn, _('请先关闭节点编辑，在上方“中继网卡（上行 WiFi 设备）”中选择一张网卡并保存，然后再扫描。'));
					return;
				}
				var fields = {};
				var children = (option.section && option.section.children) || [];
				for (var i = 0; i < children.length; i++) {
					var child = children[i];
					if (child && (child.option === 'ssid' || child.option === 'encryption' ||
						child.option === 'bssid' || child.option === 'name'))
						fields[child.option] = child;
				}
				openScanPanel(sectionId, radio, {
					ssid: fields.ssid,
					encryption: fields.encryption,
					bssid: fields.bssid,
					name: fields.name
				}, btn);
			});
			return btn;
		};
		o.parse = function() { return Promise.resolve(); };

		o = s.option(form.Value, 'ssid', _('上游 SSID'));
		o.rmempty = false;
		o.validate = validateSsid;

		o = s.option(form.DummyValue, '_switch', _('切换'));
		o.modalonly = false;
		o.editable = true;
		o.width = 90;
		o.renderWidget = function(sectionId) {
			var btn = E('button', {
				'type': 'button',
				'class': 'btn cbi-button cbi-button-action wfr-node-switch',
				'data-node-ref': sectionId
			}, _('切换'));
			btn.title = _('手动切换到这个节点');
			btn.addEventListener('click', function() {
				requestNodeSwitch(btn, sectionId);
			});
			return btn;
		};
		o.parse = function() { return Promise.resolve(); };

		o = s.option(form.ListValue, 'encryption', _('上游加密方式'));
		o.modalonly = true;
		o.value('psk2', 'WPA2-PSK (psk2)');
		o.value('psk-mixed', 'WPA/WPA2-PSK (psk-mixed)');
		o.value('sae', 'WPA3-SAE (sae)');
		o.value('sae-mixed', 'WPA2/WPA3 (sae-mixed)');
		o.value('psk', 'WPA-PSK (psk)');
		o.value('owe', 'OWE (owe)');
		o.value('none', _('开放网络 (none)'));
		o.default = 'psk2';
		o.rmempty = false;

		o = s.option(form.Value, 'key', _('上游密码'));
		o.modalonly = true;
		o.password = true;

		o = s.option(form.Value, 'bssid', _('锁定 BSSID（可选）'));
		o.modalonly = true;
		o.placeholder = '00:11:22:33:44:55';
		o.validate = validateOptionalBssid;

		o = s.option(form.Flag, 'hidden', _('上游隐藏 SSID'));
		o.modalonly = true;
		o.default = '0';

		return Promise.resolve(m.render()).then(function(el) {
			injectViewStyles();
			pollStatus();
			poll.add(pollStatus, 3);
			return el;
		});
	}
});
