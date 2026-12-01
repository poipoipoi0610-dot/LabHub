'use strict';

const icons = {
  grid:'<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>',
  bell:'<path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4"/>',
  link:'<path d="m10 13 4-4M8 15l-2 2a4 4 0 0 1-6-6l5-5a4 4 0 0 1 6 0m2 3 2-2a4 4 0 0 1 6 6l-5 5a4 4 0 0 1-6 0" transform="translate(1 0)"/>',
  shield:'<path d="m12 3 8 3v6c0 4-5 7-8 9-3-2-8-5-8-9V6l8-3Z"/><path d="m8 12 3 3 5-6"/>',
  refresh:'<path d="M20 7v5h-5M4 17v-5h5"/><path d="M6 7a7 7 0 0 1 12-2l2 3M4 16l2 3a7 7 0 0 0 12-2"/>',
  plus:'<path d="M12 5v14M5 12h14"/>',
  search:'<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 5 5"/>',
  list:'<path d="M9 5h12M9 12h12M9 19h12M3 5h1M3 12h1M3 19h1"/>',
  clock:'<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  disk:'<rect x="3" y="4" width="18" height="16" rx="3"/><path d="M3 14h18M7 17h.01M11 17h.01"/>',
  server:'<rect x="4" y="3" width="16" height="7" rx="2"/><rect x="4" y="14" width="16" height="7" rx="2"/><path d="M8 6.5h.01M8 17.5h.01M12 6.5h5M12 17.5h5"/>',
  memory:'<rect x="3" y="6" width="18" height="12" rx="2"/><path d="M7 10v4M11 10v4M15 10v4M7 3v3M12 3v3M17 3v3M7 18v3M12 18v3M17 18v3"/>',
  cpu:'<rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9 3v3M15 3v3M9 18v3M15 18v3M3 9h3M3 15h3M18 9h3M18 15h3"/><rect x="9" y="9" width="6" height="6" rx="1"/>',
  gpu:'<rect x="3" y="6" width="18" height="12" rx="2"/><circle cx="14" cy="12" r="3"/><path d="M6 10h2M6 14h2M7 18v3M11 18v3"/>',
  warning:'<path d="m10.5 4-8 14a2 2 0 0 0 1.7 3h15.6a2 2 0 0 0 1.7-3l-8-14a1.7 1.7 0 0 0-3 0Z"/><path d="M12 9v4M12 17h.01"/>',
  monitor:'<rect x="3" y="3" width="18" height="13" rx="2"/><path d="M8 21h8M12 16v5"/>',
  laptop:'<path d="M5 16V5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2v11M2 17h20l-2 4H4l-2-4Z"/>',
  apple:'<path d="M15 3c-2 0-3 1-3 3 2 0 3-1 3-3Z"/><path d="M17.5 12c0-2 1.3-3.3 2.5-4-1-1.4-2.4-2-4-2-1.4 0-2.7 1-4 1-1.2 0-2.2-1-3.8-1C5.2 6 3 8.5 3 12c0 3.5 3 9 5.5 9 1.4 0 2-1 3.5-1s2.2 1 3.5 1c2 0 4-3 5-5-2-.8-3-2.2-3-4Z"/>',
  windows:'<path d="m3 5 8-1v7H3V5Zm10-1 8-1v8h-8V4ZM3 13h8v7l-8-1v-6Zm10 0h8v8l-8-1v-7Z"/>',
  network:'<circle cx="12" cy="5" r="2"/><rect x="2" y="17" width="5" height="4" rx="1"/><rect x="17" y="17" width="5" height="4" rx="1"/><path d="M12 7v5M4.5 17v-5h15v5M12 12v5"/><rect x="9.5" y="17" width="5" height="4" rx="1"/>',
  copy:'<rect x="8" y="8" width="12" height="13" rx="2"/><path d="M16 8V3H3v13h5"/>',
  panel:'<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 9h18M15 6.5h.01M18 6.5h.01"/>',
  'arrow-left':'<path d="m10 5-7 7 7 7M3 12h18"/>',
  'arrow-right':'<path d="m14 5 7 7-7 7M3 12h18"/>',
  close:'<path d="m6 6 12 12M6 18 18 6"/>',
  logout:'<path d="M9 3H4v18h5M14 7l5 5-5 5M9 12h11"/>',
  check:'<path d="m5 12 4 4 10-10"/>'
};
const icon = name => `<svg class="icon" viewBox="0 0 24 24" aria-hidden="true">${icons[name] || icons.server}</svg>`;
const $ = selector => document.querySelector(selector);
const escapeHTML = value => String(value ?? '').replace(/[&<>"']/g, character => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[character]));
const finite = value => typeof value === 'number' && Number.isFinite(value);
const percent = value => finite(value) ? Math.min(100, Math.max(0, value)) : 0;
const pct = value => finite(value) ? `${Math.round(percent(value))}%` : '—';
const state = {devices:[], demo:false, loaded:false, view:'overview', filter:'all', query:'', list:false, busy:false, selected:null, updated:null, pollSeconds:5, authenticated:false};
let pollTimer;
let toastTimer;

function mountIcons(root = document) {
  root.querySelectorAll('[data-icon]').forEach(element => {element.innerHTML = icon(element.dataset.icon);});
}
function sizeParts(bytes, base = 1024) {
  if (!finite(bytes) || bytes < 0) return ['—',''];
  const units = base === 1000 ? ['B','kB','MB','GB','TB','PB'] : ['B','KiB','MiB','GiB','TiB','PiB'];
  let value = bytes, unit = 0;
  while (value >= base && unit < units.length - 1) {
    value /= base;
    unit++;
  }
  const digits = unit === 0 ? 0 : base === 1000 ? 2 : value < 10 ? 1 : 0;
  return [new Intl.NumberFormat('zh-CN',{maximumFractionDigits:digits}).format(value),units[unit]];
}
function bytes(value) {return sizeParts(value).join(' ').trim();}
function diskBytes(value) {return sizeParts(value,1000).join(' ').trim();}
function timeAgo(value) {
  if (!value) return '从未上报';
  const seconds = Math.max(0, Math.floor((Date.now() - new Date(value).getTime()) / 1000));
  if (!Number.isFinite(seconds)) return '时间未知';
  if (seconds < 10) return '刚刚';
  if (seconds < 60) return `${seconds} 秒前`;
  if (seconds < 3600) return `${Math.floor(seconds/60)} 分钟前`;
  if (seconds < 86400) return `${Math.floor(seconds/3600)} 小时前`;
  return `${Math.floor(seconds/86400)} 天前`;
}
function dateTime(value) {
  const date = new Date(value);
  return value && !Number.isNaN(date.getTime()) ? date.toLocaleString('zh-CN',{hour12:false}) : '—';
}
function shortTime(value) {
  const date = new Date(value);
  return value && !Number.isNaN(date.getTime()) ? date.toLocaleTimeString('zh-CN',{hour:'2-digit',minute:'2-digit',hour12:false}) : '—';
}
function uptime(seconds) {
  if (!finite(seconds)) return '—';
  const days = Math.floor(seconds / 86400), hours = Math.floor(seconds % 86400 / 3600), minutes = Math.floor(seconds % 3600 / 60);
  return days ? `${days} 天 ${hours} 小时` : hours ? `${hours} 小时 ${minutes} 分钟` : `${minutes} 分钟`;
}
function osName(os) {return ({darwin:'macOS',windows:'Windows',linux:'Linux'})[os] || os || '待识别系统';}
function deviceSystem(device) {
  const os = (device.os || device.snapshot?.os || '').toLowerCase();
  return os === 'macos' ? 'darwin' : os;
}
function osIcon(os) {return os === 'darwin' ? 'apple' : os === 'windows' ? 'windows' : 'server';}
function diskTotals(snapshot) {
  const disks = (snapshot?.disks || []).filter(disk => disk.total > 0);
  return {count:disks.length, total:disks.reduce((sum,disk)=>sum+disk.total,0),free:disks.reduce((sum,disk)=>sum+disk.free,0),used:disks.reduce((sum,disk)=>sum+disk.used,0),max:Math.max(0,...disks.map(disk=>percent(disk.percent)))};
}
const monitoredStatuses = {
  online: {label:'监控正常', tone:'online'},
  pending: {label:'等待采集', tone:'pending', note:'已勾选，等待 Hub 首次读取指标。'},
  offline: {label:'设备离线', tone:'offline', note:'设备在 Tailscale 上离线，重新上线后会继续采集。'},
  collector_unavailable: {label:'采集器未连接', tone:'attention', note:'设备在 Tailscale 上在线。请确认已启动采集器，且 Hub 能访问设备的 TCP 7332 端口。'},
  metrics_unavailable: {label:'指标不可用', tone:'attention', note:'采集器未提供有效的近期指标，请检查设备上的采集器。'},
  discovery_unavailable: {label:'网络状态未知', tone:'attention', note:'Hub 当前无法确认此设备的 Tailscale 状态。'}
};
function isTailDevice(device) {return device.id.startsWith('ts:');}
function deviceStatus(device) {
  if (isTailDevice(device)) return monitoredStatuses[device.status] || monitoredStatuses.discovery_unavailable;
  if (device.status === 'online') return {label:'在线', tone:'online'};
  if (device.status === 'offline') return {label:'离线', tone:'offline'};
  return {label:'待接入', tone:'pending', note:'已配对，等待首次上报'};
}
function statusBadge(device) {
  const {label, tone} = deviceStatus(device);
  return `<span class="device-status ${tone}"><span class="status-dot ${tone}"></span>${label}</span>`;
}
function memoryReading(memory) {
  if (!memory || !memory.total) return {value:'—',unit:'',note:'不可用',percentage:0};
  const used = sizeParts(memory.used);
  return {value:used[0],unit:used[1],note:`/ ${bytes(memory.total)}`,percentage:percent(memory.percent)};
}
function gpuReading(snapshot) {
  const gpus = snapshot?.gpus || [];
  if (!gpus.length) return {value:'—',unit:'',note:'未检测 / 不可用',percentage:0};
  if (gpus.some(gpu=>gpu.memory_kind === 'unified')) {
    const total = gpus.filter(gpu=>gpu.memory_kind === 'unified').reduce((sum,gpu)=>sum+(gpu.memory_total || 0),0);
    return {value:'共享',unit:'',note:total ? `统一内存 ${bytes(total)}` : '统一内存 · 用量未提供',percentage:0,unified:true};
  }
  const total = gpus.reduce((sum,gpu)=>sum+(gpu.memory_total || 0),0);
  const known = gpus.every(gpu=>gpu.memory_used_known === true);
  if (!known) return {value:'—',unit:'',note:total ? `/ ${bytes(total)} · 用量未知` : '显存数据不可用',percentage:0};
  const used = gpus.reduce((sum,gpu)=>sum+(gpu.memory_used || 0),0);
  const value = sizeParts(used);
  return {value:value[0],unit:value[1],note:`/ ${bytes(total)}`,percentage:total ? used/total*100 : 0};
}
function preferredIP(snapshot) {
  const ips = snapshot?.ips || [];
  return ips.find(ip=>/^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\./.test(ip)) || ips.find(ip=>!ip.includes(':')) || ips[0] || 'IP 未提供';
}
function tailAddressLabel(device) {
  if (device.status === 'discovery_unavailable') return '上次发现的 Tailscale IP';
  if (device.status === 'pending') return '最近发现的 Tailscale IP';
  return 'Tailscale IP';
}
function cardAddress(device) {
  const discovered = isTailDevice(device) && device.ips?.length;
  const ips = discovered ? device.ips : device.snapshot?.ips || [];
  const label = discovered ? tailAddressLabel(device) : 'IP';
  return `<div class="card-ip">${icon('network')}<span class="ip-label">${label}</span><span class="ip-address" title="${escapeHTML(ips.join(' / '))}">${escapeHTML(preferredIP({ips}))}</span>${ips.length>1 ? `<span class="ip-extra">+${ips.length-1}</span>` : ''}</div>`;
}
function graph(history, key, width = 260, height = 38) {
  const values = (history || []).filter(point=>finite(point[key]));
  if (values.length < 2) return '<span class="history-empty">等待积累趋势数据</span>';
  const points = values.map((point,index)=>`${(index/(values.length-1)*width).toFixed(1)},${(height-4-percent(point[key])/100*(height-8)).toFixed(1)}`).join(' ');
  const first = points.split(' ')[0].split(',')[0], last = points.split(' ').at(-1).split(',')[0];
  return `<svg viewBox="0 0 ${width} ${height}" preserveAspectRatio="none" role="img" aria-label="CPU 使用率趋势"><path d="M0 ${height-1}H${width}" stroke="#30344a" stroke-width="1" stroke-dasharray="3 4"/><polygon points="${first},${height} ${points} ${last},${height}" fill="#a594e80d"/><polyline points="${points}" fill="none" stroke="#a294da" stroke-width="1.5" vector-effect="non-scaling-stroke"/></svg>`;
}
function statCard(label,value,suffix,footer,name,extra='') {
  return `<div class="stat-card ${extra}"><div class="stat-top"><span>${label}</span><span class="stat-icon">${icon(name)}</span></div><div class="stat-value">${value}<span>${suffix}</span></div><div class="stat-footer">${footer}</div></div>`;
}
function renderStats() {
  const online = state.devices.filter(device=>device.status === 'online' && device.snapshot);
  const totalDisks = online.reduce((sum,device)=>sum+diskTotals(device.snapshot).total,0);
  const free = online.reduce((sum,device)=>sum+diskTotals(device.snapshot).free,0);
  const freeParts = totalDisks ? sizeParts(free,1000) : ['—',''];
  const memTotal = online.reduce((sum,device)=>sum+(device.snapshot.memory?.total||0),0);
  const memUsed = online.reduce((sum,device)=>sum+(device.snapshot.memory?.used||0),0);
  const alerts = state.devices.flatMap(device=>device.alerts||[]);
  const missing = state.devices.length - online.length;
  $('#stats-grid').innerHTML =
    statCard('指标在线',online.length,`/ ${state.devices.length}`,`<span class="status-dot ${online.length ? 'online' : ''}"></span>${missing ? `${missing} 台暂无实时指标` : '已获取实时指标的设备'}`,'server')+
    statCard('可用硬盘空间',freeParts[0],freeParts[1],`在线设备合计 <strong>${totalDisks ? diskBytes(totalDisks) : '—'}</strong>`,'disk')+
    statCard('内存使用率',memTotal ? Math.round(memUsed/memTotal*100) : '—',memTotal ? '%' : '',`在线已用 <strong>${memTotal ? `${bytes(memUsed)} / ${bytes(memTotal)}` : '等待设备数据'}</strong>`,'memory')+
    statCard('需要留意',alerts.length,'项',alerts.length ? `涉及 <strong>${state.devices.filter(device=>(device.alerts||[]).length).length} 台设备</strong>` : '当前没有资源告警','bell',alerts.length?'warning':'');
  $('#device-count').textContent = state.devices.length;
  $('#alert-count').textContent = alerts.length;
  $('#alert-count').hidden = !alerts.length;
}
function deviceCard(device) {
  const snapshot = device.snapshot;
  const system = deviceSystem(device);
  const title = escapeHTML(device.name || device.id);
  const head = `<div class="card-top"><div class="os-icon ${escapeHTML(system)}">${icon(osIcon(system))}</div><div class="device-ident"><h3 class="device-name" title="${title}">${title}</h3><div class="device-subtitle">${device.status === 'discovery_unavailable' ? '上次发现 · ' : ''}${escapeHTML(osName(system))}${snapshot?.arch ? ` <span>·</span> ${escapeHTML(snapshot.arch)}` : ''}</div></div>${statusBadge(device)}</div>`;
  let body;
  if (!snapshot) {
    body = `${head}<div class="pending-placeholder">${icon('link')}<span>${deviceStatus(device).note || '暂无指标'}</span></div>${isTailDevice(device) ? cardAddress(device) : ''}`;
  } else {
    const disk = diskTotals(snapshot), free = disk.count ? sizeParts(disk.free,1000) : ['—',''];
    const severity = disk.max >= 95 ? 'critical' : disk.max >= 85 ? 'warning' : '';
    const mem = memoryReading(snapshot.memory), gpu = gpuReading(snapshot);
    const stale = isTailDevice(device) && device.status !== 'online' ? `<p class="ts-stale">上次成功采集 · ${dateTime(snapshot.timestamp)}</p>` : '';
    body = `${head}${stale}<div class="card-storage"><div class="storage-label">${icon('disk')}硬盘可用空间</div><div class="storage-reading"><span class="storage-value">${free[0]}<span class="unit">${free[1]}</span></span><span class="storage-total">共 ${disk.count ? diskBytes(disk.total) : '—'}</span></div><div class="storage-meter ${severity}"><span style="width:${disk.total?percent(disk.used/disk.total*100):0}%"></span></div><div class="storage-caption"><span>${disk.count ? `${disk.count} 个卷 · 已用 ${Math.round(disk.used/disk.total*100)}%` : '未获取到存储数据'}</span><span class="storage-${severity}">${severity ? (severity === 'critical' ? '容量紧张' : '注意容量') : '磁盘容量'}</span></div></div><div class="card-metrics core-metrics"><div class="metric"><div class="metric-label">${icon('memory')}内存</div><div class="metric-value">${mem.value}<span>${mem.unit}</span></div><div class="metric-note">${mem.note}</div><div class="metric-bar"><span style="width:${percent(mem.percentage)}%"></span></div></div><div class="metric"><div class="metric-label">${icon('gpu')}显存${gpu.unified?' · 统一':''}</div><div class="metric-value">${gpu.value}<span>${gpu.unit}</span></div><div class="metric-note">${gpu.note}</div><div class="metric-bar"><span style="width:${percent(gpu.percentage)}%"></span></div></div><div class="metric cpu-metric"><div class="metric-label">CPU</div><div class="metric-value">${finite(snapshot.cpu_percent) ? Math.round(percent(snapshot.cpu_percent)) : '—'}<span>${finite(snapshot.cpu_percent)?'%':''}</span></div><div class="metric-note">处理器负载</div><div class="metric-bar"><span style="width:${percent(snapshot.cpu_percent)}%"></span></div></div></div>${cardAddress(device)}<div class="card-history">${graph(device.history,'cpu_percent')}</div>`;
  }
  const alert = (device.alerts || [])[0];
  const footer = `<div class="card-footer"><span${alert ? ` class="alert-note ${alert.level==='critical'?'critical-note':''}" title="${escapeHTML(alert.message)}"` : ''}>${alert ? `◷ ${escapeHTML(alert.message)}` : `${icon('clock')}${snapshot ? `已运行 ${uptime(snapshot.uptime_seconds)}` : '采集器尚未连接'}`}</span><span>${isTailDevice(device) ? (device.last_seen ? '最近采集 '+timeAgo(device.last_seen) : '暂无采样') : (device.status==='offline'?'最后上报 ':'')+timeAgo(device.last_seen)}${icon('arrow-right')}</span></div>`;
  return `<article class="device-card ${escapeHTML(device.status)}" tabindex="0" role="button" aria-label="查看 ${title} 的设备详情" data-device-id="${escapeHTML(device.id)}"><div class="card-inner">${body}</div>${footer}</article>`;
}
function renderDevices() {
  if (!state.loaded) {
    $('#device-grid').innerHTML = '<div class="skeleton-card"></div>'.repeat(6);
    return;
  }
  const query = state.query.trim().toLowerCase();
  const rank = {online:0,offline:1,pending:2};
  const devices = state.devices.filter(device=>(state.filter==='all'||deviceSystem(device)===state.filter) && (!query||[device.name,device.source_name,device.id,device.snapshot?.hostname,...(device.ips||[]),...(device.snapshot?.ips||[])].some(value=>String(value||'').toLowerCase().includes(query)))).sort((a,b)=>(rank[a.status]??2)-(rank[b.status]??2)||(a.name||a.id).localeCompare(b.name||b.id));
  $('#visible-count').textContent = `${devices.length} 台`;
  $('#device-grid').classList.toggle('list-mode',state.list);
  if (!state.devices.length) {
    $('#device-grid').innerHTML = `<div class="empty-state">${icon('server')}<h3>你的第一台设备，在等你接入。</h3><p>运行采集器后，硬盘、内存、显存与 IP 会自动出现在这里。</p><button class="button button-primary" data-view="connect">接入第一台设备 ${icon('plus')}</button></div>`;
  } else if (!devices.length) {
    $('#device-grid').innerHTML = `<div class="empty-state">${icon('search')}<h3>没有找到匹配的设备</h3><p>试试其他设备名称、主机名或 IP 地址。</p><button class="button button-secondary" id="clear-filters">清除筛选</button></div>`;
  } else {
    $('#device-grid').innerHTML = devices.map(deviceCard).join('');
  }
}
function renderAlerts() {
  const rows = state.devices.flatMap(device=>(device.alerts||[]).map(alert=>({device,alert}))).sort((a,b)=>(a.alert.level==='critical'?0:1)-(b.alert.level==='critical'?0:1));
  $('#alerts-list').innerHTML = rows.length ? rows.map(({device,alert})=>`<button class="alert-row ${escapeHTML(alert.level)}" data-device-id="${escapeHTML(device.id)}"><span class="alert-symbol">${icon('warning')}</span><span class="alert-body"><strong>${escapeHTML(alert.message)}</strong><p>${escapeHTML(device.name||device.id)} · ${escapeHTML(osName(deviceSystem(device)))} · ${alert.level==='critical'?'严重':'注意'}</p></span><span class="alert-time">${device.last_seen ? `数据更新 ${timeAgo(device.last_seen)}` : '等待上报'}</span>${icon('arrow-right')}</button>`).join('') : `<div class="empty-state">${icon('check')}<h3>${state.devices.length?'目前没有需要处理的提醒':'接入设备后，在这里查看提醒'}</h3><p>${state.devices.length?'设备离线或资源达到告警阈值时，这里会同步展示。':'磁盘空间、内存压力和在线状态会自动汇总。'}</p><button class="button button-secondary" data-view="overview">查看设备总览</button></div>`;
}
function detailChart(history) {
  const points = (history || []).filter(point=>finite(point.cpu_percent)&&finite(point.memory_percent)&&finite(point.disk_percent));
  if (points.length < 2) return '<p class="capability-note">历史趋势正在积累。等待至少两次历史采样后查看。</p>';
  const lines = [['cpu_percent','#a595ed'],['memory_percent','#7cacf3'],['disk_percent','#d3ac6e']].map(([key,color])=>`<polyline points="${points.map((point,index)=>`${(index/(points.length-1)*400).toFixed(1)},${(96-percent(point[key])/100*90).toFixed(1)}`).join(' ')}" stroke="${color}" stroke-width="1.6" fill="none" vector-effect="non-scaling-stroke"/>`).join('');
  return `<div class="history-chart"><svg viewBox="0 0 400 100" preserveAspectRatio="none" role="img" aria-label="CPU、内存与最高磁盘使用率趋势，纵轴 0 至 100%"><path d="M0 6H400M0 51H400M0 96H400" stroke="#30364a" stroke-dasharray="3 4"/>${lines}</svg><div class="chart-axis"><span>${shortTime(points[0].timestamp)}</span><span>${shortTime(points.at(-1).timestamp)}</span></div><div class="chart-legend"><span><i class="legend-dot"></i>CPU</span><span><i class="legend-dot memory"></i>内存</span><span><i class="legend-dot disk"></i>最高磁盘占用</span></div></div>`;
}
function diskDetail(disk) {
  const name = disk.volume_name || disk.path;
  const metadata = [disk.filesystem || disk.device || '磁盘'];
  if (disk.volume_name && disk.path !== name) metadata.push(disk.path);
  const severity = disk.percent >= 95 ? 'critical' : disk.percent >= 85 ? 'warning' : '';
  return `<div class="disk-detail">
    <div class="disk-top"><strong>${escapeHTML(name)}</strong><span>可用 ${diskBytes(disk.free)}</span></div>
    <div class="storage-meter ${severity}"><span style="width:${percent(disk.percent)}%"></span></div>
    <div class="disk-detail-footer"><span>${escapeHTML(metadata.join(' · '))}</span><span>已用 ${diskBytes(disk.used)} / ${diskBytes(disk.total)} · ${pct(disk.percent)}</span></div>
  </div>`;
}
function renderDetail() {
  const device = state.devices.find(device=>device.id===state.selected);
  if (!device) {if ($('#device-dialog').open) $('#device-dialog').close(); return;}
  const snapshot = device.snapshot;
  const existingScroll = $('#device-dialog').scrollTop;
  const tail = isTailDevice(device);
  const system = deviceSystem(device);
  const discoveredAddress = tail ? `<dt>${tailAddressLabel(device)}</dt><dd>${(device.ips || []).map(escapeHTML).join('<br>') || '未提供'}</dd>` : '';
  let content = `<div class="detail-header"><span class="os-icon ${escapeHTML(system)}">${icon(osIcon(system))}</span><div class="detail-heading"><h2 id="detail-title">${escapeHTML(device.name||device.id)}</h2><p>${escapeHTML(osName(system))} ${snapshot?.arch ? `· ${escapeHTML(snapshot.arch)}` : ''} · ${escapeHTML(device.id)}</p></div><button class="icon-button detail-close" id="close-detail" aria-label="关闭设备详情">${icon('close')}</button></div><div class="detail-content"><div class="detail-status-row">${statusBadge(device)}<span>${tail ? '最近采集' : '最后上报'} · ${dateTime(device.last_seen)}</span></div>`;
  content += (device.alerts||[]).map(alert=>`<div class="detail-alert ${escapeHTML(alert.level)}">${icon('warning')}<span>${escapeHTML(alert.message)}</span></div>`).join('');
  if (!snapshot) {
    const status = deviceStatus(device);
    content += `<div class="empty-state">${icon('link')}<h3>${tail ? status.label : '等待首次上报'}</h3><p>${tail ? status.note || '等待获取设备指标。' : '请在此设备上运行已经配对的采集器，并确认能够访问 Hub。'}</p></div>`;
    if (tail) content += `<section class="detail-section"><h3>设备与网络</h3><dl class="detail-meta"><dt>${device.status==='discovery_unavailable' ? '上次发现的系统' : '系统'}</dt><dd>${escapeHTML(osName(system))}</dd>${discoveredAddress}</dl></section>`;
  } else {
    content += `<section class="detail-section"><h3>${device.status==='online' ? '实时负载 <small>最近一次采样</small>' : '历史负载 <small>上次成功采集</small>'}</h3><div class="detail-metrics"><div class="detail-metric"><span>CPU 使用率</span><strong>${pct(snapshot.cpu_percent)}</strong><small>运行时间 ${uptime(snapshot.uptime_seconds)}</small></div><div class="detail-metric"><span>内存使用率</span><strong>${snapshot.memory?.total?pct(snapshot.memory.percent):'—'}</strong><small>${snapshot.memory?.total?`${bytes(snapshot.memory.used)} / ${bytes(snapshot.memory.total)}`:'数据不可用'}</small></div></div></section>`;
    content += `<section class="detail-section"><h3>硬盘空间<small>${snapshot.disks?.length||0} 个卷</small></h3>${(snapshot.disks||[]).map(diskDetail).join('') || '<p class="capability-note">没有可用的磁盘指标。</p>'}</section>`;
    content += `<section class="detail-section"><h3>显存与 GPU<small>可用性取决于系统和驱动</small></h3>${(snapshot.gpus||[]).map(gpu=>`<div class="gpu-detail"><strong>${escapeHTML(gpu.name)}</strong>${gpu.memory_kind==='unified'?`<p>统一内存池 ${bytes(gpu.memory_total)} · GPU 独立用量未提供</p><p>此容量与系统内存共享，不计为额外显存。</p>`:`<p>显存 ${gpu.memory_used_known ? bytes(gpu.memory_used) : '用量未知'} / ${gpu.memory_total?bytes(gpu.memory_total):'总量未知'}</p>`}<p>GPU 利用率 ${pct(gpu.utilization_percent)} · 温度 ${finite(gpu.temperature_c)?`${Math.round(gpu.temperature_c)} °C`:'未提供'}</p></div>`).join('')||'<p class="capability-note">未检测到可读取的 GPU 数据。支持 NVIDIA 驱动提供的指标；不可用不代表显存为零。</p>'}</section>`;
    content += `<section class="detail-section"><h3>资源趋势<small>${(device.history||[]).length} 个采样点</small></h3>${detailChart(device.history)}</section>`;
    content += `<section class="detail-section"><h3>设备与网络</h3><dl class="detail-meta">${discoveredAddress}<dt>主机名</dt><dd>${escapeHTML(snapshot.hostname||'—')}</dd><dt>IP 地址</dt><dd>${(snapshot.ips||[]).map(ip=>escapeHTML(ip)).join('<br>')||'未提供'}</dd><dt>累计接收</dt><dd>${bytes(snapshot.network?.recv_bytes)}</dd><dt>累计发送</dt><dd>${bytes(snapshot.network?.sent_bytes)}</dd><dt>设备采样时间</dt><dd>${dateTime(snapshot.timestamp)}</dd></dl><p class="view-footnote">网络流量为接口累计计数，不代表当前传输速率。</p></section>`;
    if (snapshot.temperatures?.length) content += `<section class="detail-section"><h3>温度传感器</h3><dl class="detail-meta">${snapshot.temperatures.map(sensor=>`<dt>${escapeHTML(sensor.sensor)}</dt><dd>${finite(sensor.celsius)?`${sensor.celsius.toFixed(1)} °C`:'未提供'}</dd>`).join('')}</dl></section>`;
    if (snapshot.warnings?.length) content += `<section class="detail-section"><h3>采集能力说明</h3>${snapshot.warnings.map(warning=>`<p class="capability-note">${escapeHTML(warning)}</p>`).join('')}</section>`;
  }
  $('#device-detail').innerHTML = content + '</div>';
  $('#device-dialog').scrollTop = existingScroll;
}
function updateConnection(connected,text) {
  $('#connection-state').className = `connection-state ${connected?'connected':'error'}`;
  $('#connection-state').innerHTML = `<span class="status-dot"></span><span>${escapeHTML(text)}</span>`;
}
function showError(message) {
  $('#error-message').textContent = message;
  $('#error-banner').hidden = false;
  updateConnection(false,'连接中断');
}
function render() {
  const focusedDevice = document.activeElement?.closest('.device-card')?.dataset.deviceId;
  const focusedDetailControl = document.activeElement?.id === 'close-detail';
  renderStats();renderDevices();renderAlerts();
  if ($('#device-dialog').open) renderDetail();
  if (focusedDevice) document.querySelector(`.device-card[data-device-id="${CSS.escape(focusedDevice)}"]`)?.focus({preventScroll:true});
  if (focusedDetailControl) $('#close-detail')?.focus({preventScroll:true});
  $('#demo-badge').hidden = !state.demo;
  $('#logout-button').hidden = state.demo || !state.authenticated;
  $('#updated-label').textContent = state.updated ? `更新于 ${shortTime(state.updated)}` : '等待首次同步';
  $('#refresh-note').textContent = `每 ${state.pollSeconds} 秒同步一次`;
}
function showLogin(message = '') {
  state.authenticated = false;
  tailscaleView.reset();
  state.devices = [];
  state.loaded = false;
  state.updated = null;
  if ($('#device-dialog').open) $('#device-dialog').close();
  render();
  $('#login-error').textContent = message;
  $('#login-error').hidden = !message;
  if (!$('#login-dialog').open) $('#login-dialog').showModal();
  updateConnection(false,'需要登录');
}
async function fetchWithTimeout(url,options={}) {
  const controller = new AbortController();
  const timeout = setTimeout(()=>controller.abort(),10000);
  try {return await fetch(url,{...options,signal:controller.signal,credentials:'same-origin',cache:'no-store',redirect:'error'});}
  finally {clearTimeout(timeout);}
}
async function refresh(loginMessage = '') {
  if (state.busy || $('#login-dialog').open) return;
  state.busy = true;
  $('#refresh-button').classList.add('spinning');
  $('#refresh-button').disabled = true;
  try {
    const response = await fetchWithTimeout('/api/devices');
    if (response.status===401) {showLogin(loginMessage);return;}
    if (!response.ok) throw new Error(`Hub 返回 ${response.status}`);
    const data = await response.json();
    if ($('#login-dialog').open) return;
    if (!Array.isArray(data.devices)) throw new Error('Hub 返回的数据格式不正确');
    state.devices=data.devices;state.demo=!!data.demo;state.loaded=true;state.authenticated=true;state.updated=new Date();
    state.pollSeconds = Math.max(2,Math.min(60,data.poll_interval_seconds||5));
    $('#app-version').textContent = `v${data.version||'0.1.0'}`;
    $('#error-banner').hidden = true;
    updateConnection(true,state.demo?'演示模式':'已连接 Hub');
    render();
    tailscaleView.sync();
  } catch(error) {
    if (loginMessage) {showLogin(loginMessage);return;}
    const suffix = state.loaded ? `；保留 ${shortTime(state.updated)} 的数据，可能已过期。` : '。请确认 Hub 已启动，且当前设备可以访问它。';
    showError((error.name==='AbortError'?'连接 Hub 超时':error.message||'无法连接 Hub')+suffix);
    if (!state.loaded) $('#device-grid').innerHTML = `<div class="empty-state">${icon('link')}<h3>暂时无法获取设备</h3><p>恢复连接后，控制台会自动同步最新状态。</p><button class="button button-secondary" id="empty-retry">重新连接</button></div>`;
  } finally {
    state.busy=false;
    $('#refresh-button').classList.remove('spinning');
    $('#refresh-button').disabled=false;
    clearTimeout(pollTimer);
    pollTimer=setTimeout(()=>{if(document.hidden){pollTimer=setTimeout(refresh,state.pollSeconds*1000);}else refresh();},state.pollSeconds*1000);
  }
}
function setView(view,changeHash=true) {
  if (!['overview','alerts','tailscale','connect'].includes(view)) view='overview';
  state.view=view;
  document.querySelectorAll('.view').forEach(element=>element.hidden=element.id!==`${view}-view`);
  document.querySelectorAll('.nav-item').forEach(element=>{element.classList.toggle('active',element.dataset.view===view);if(element.dataset.view===view)element.setAttribute('aria-current','page');else element.removeAttribute('aria-current');});
  $('#breadcrumb-view').textContent=({overview:'设备总览',alerts:'状态提醒',tailscale:'Tailscale 设备',connect:'接入与设置'})[view];
  if(changeHash && location.hash!==`#${view}`) history.replaceState(null,'',`#${view}`);
  if (view === 'tailscale') tailscaleView.load();
  window.scrollTo({top:0,behavior:'instant'});
}
function showToast(message) {clearTimeout(toastTimer);$('#toast').textContent=message;$('#toast').hidden=false;toastTimer=setTimeout(()=>$('#toast').hidden=true,3500);}
function openDevice(id) {
  state.selected=id;renderDetail();
  if (!$('#device-dialog').open) {$('#device-dialog').showModal();$('#device-dialog').scrollTop=0;}
}
function setFilter(filter) {
  state.filter=filter;
  document.querySelectorAll('.filter-tab').forEach(element=>{element.classList.toggle('active',element.dataset.filter===filter);element.setAttribute('aria-pressed',String(element.dataset.filter===filter));});
  renderDevices();
}
function setLayout(list) {
  state.list=list;
  $('#list-button').classList.toggle('active',list);$('#grid-button').classList.toggle('active',!list);
  $('#list-button').setAttribute('aria-pressed',String(list));$('#grid-button').setAttribute('aria-pressed',String(!list));
  renderDevices();
}

document.addEventListener('click',async event=>{
  const navigation=event.target.closest('[data-view]');
  if(navigation){setView(navigation.dataset.view);return;}
  const filter=event.target.closest('[data-filter]');
  if(filter){setFilter(filter.dataset.filter);return;}
  const device=event.target.closest('[data-device-id]');
  if(device){openDevice(device.dataset.deviceId);return;}
  const copy=event.target.closest('[data-copy]');
  if(copy){try{await navigator.clipboard.writeText(document.getElementById(copy.dataset.copy).textContent);showToast('命令已复制');}catch{const range=document.createRange();range.selectNodeContents(document.getElementById(copy.dataset.copy));const selection=window.getSelection();selection.removeAllRanges();selection.addRange(range);showToast('已选中命令，请按 Ctrl/Cmd + C 复制');}return;}
  if(event.target.closest('#close-detail')){$('#device-dialog').close();return;}
  if(event.target.closest('#clear-filters')){state.query='';$('#device-search').value='';setFilter('all');return;}
  if(event.target.closest('#empty-retry')){refresh();}
});
document.addEventListener('keydown',event=>{
  const card=event.target.closest('.device-card');
  if(card&&(event.key==='Enter'||event.key===' ')){event.preventDefault();openDevice(card.dataset.deviceId);}
  if(event.key==='/'&&!['INPUT','TEXTAREA'].includes(event.target.tagName)&&!$('#device-dialog').open&&!$('#login-dialog').open){event.preventDefault();setView('overview');$('#device-search').focus();}
});
$('#device-search').addEventListener('input',event=>{state.query=event.target.value;renderDevices();});
$('#grid-button').addEventListener('click',()=>setLayout(false));
$('#list-button').addEventListener('click',()=>setLayout(true));
$('#refresh-button').addEventListener('click',()=>refresh());
$('#retry-button').addEventListener('click',()=>refresh());
$('#device-dialog').addEventListener('click',event=>{if(event.target===$('#device-dialog')&&event.clientX<$('#device-dialog').getBoundingClientRect().left)$('#device-dialog').close();});
$('#device-dialog').addEventListener('close',()=>{state.selected=null;});
$('#login-dialog').addEventListener('cancel',event=>event.preventDefault());
$('#login-form').addEventListener('submit',async event=>{
  event.preventDefault();
  $('#login-submit').disabled=true;$('#login-error').hidden=true;
  try {
    const response=await fetchWithTimeout('/api/login',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({token:$('#viewer-token').value.trim()})});
    if(!response.ok)throw new Error(response.status===401?'令牌不正确，请检查 Hub 的只读访问令牌。':`登录失败（${response.status}），请稍后重试。`);
    $('#viewer-token').value='';$('#login-dialog').close();await refresh();
  }catch(error){$('#login-error').textContent=error.name==='AbortError'?'连接超时，请检查 Hub 地址和网络。':error.message;$('#login-error').hidden=false;}
  finally{$('#login-submit').disabled=false;}
});
$('#logout-button').addEventListener('click',async()=>{
  try {
    const response=await fetchWithTimeout('/api/session',{method:'DELETE'});
    if(!response.ok)throw new Error();
    showLogin();
  }catch{showToast('退出失败，请检查网络后重试。');}
});
const ticketPrefix = '#console-ticket=';
async function startConsole() {
  let loginMessage = '';
  if (location.hash.startsWith(ticketPrefix)) {
    const ticket = location.hash.slice(ticketPrefix.length);
    history.replaceState(null, '', location.pathname + location.search);
    state.busy = true;
    try {
      if (!/^[A-Za-z0-9_-]{43,128}$/.test(ticket)) throw new Error('菜单栏登录链接无效。');
      const response = await fetchWithTimeout('/api/console/session', {
        method: 'POST',
        headers: {'Content-Type': 'application/json'},
        body: JSON.stringify({ticket})
      });
      if (!response.ok) {
        throw new Error(response.status === 401 ? '菜单栏登录链接已失效。' : 'Hub 暂时无法完成菜单栏登录。');
      }
    } catch (error) {
      const reason = error instanceof TypeError || error.name === 'AbortError' ? '无法连接 Hub。' : error.message;
      loginMessage = reason + '请从菜单栏重新打开完整控制台，或输入查看令牌。';
    } finally {
      state.busy = false;
    }
  }
  // An existing browser session can still work when an old link has expired.
  await refresh(loginMessage);
}
window.addEventListener('hashchange',()=>{
  // Browsers may reuse this tab and navigate only the fragment. Start with
  // fresh state so a pending poll or open login dialog cannot race the exchange.
  if (location.hash.startsWith(ticketPrefix)) location.reload();
  else setView(location.hash.slice(1),false);
});
document.addEventListener('visibilitychange',()=>{if(!document.hidden)refresh();});
tailscaleView.init();mountIcons();setView(location.hash.slice(1)||'overview',false);setFilter('all');renderStats();startConsole();
