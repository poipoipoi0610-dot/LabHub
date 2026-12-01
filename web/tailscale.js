'use strict';

const tailscaleView = (() => {
  let catalog = null;
  let edits = new Map();
  let lastRead = 0;
  let session = 0;
  let busy = false;

  function message(selector, text) {
    const element = $(selector);
    element.textContent = text;
    element.hidden = !text;
  }

  function setChecked(id, checked) {
    const peer = catalog.devices.find(device => device.id === id);
    if (!peer || !catalog.can_manage) return;
    if (checked === peer.selected) edits.delete(id);
    else edits.set(id, checked);
    if (!checked && !peer.visible && !peer.selected) {
      catalog.devices = catalog.devices.filter(device => device.id !== id);
      message('#ts-error', '');
      renderList();
    } else {
      updateControls();
    }
  }

  function checked(peer) {
    return edits.get(peer.id) ?? peer.selected;
  }

  function updateControls() {
    const peers = catalog?.devices || [];
    $('#ts-refresh').disabled = busy || !state.authenticated;
    $('#ts-save').hidden = catalog && !catalog.can_manage;
    $('#ts-save').disabled = busy || !catalog?.can_manage || !edits.size ||
      peers.some(peer => !peer.visible && !peer.selected && checked(peer));
    $('#ts-selection').textContent = catalog ?
      `已勾选 ${peers.filter(checked).length} 台${edits.size ? ' · 有未保存的更改' : ''}` : '';
  }

  function updateMonitoring() {
    if (!catalog) return;
    const devices = new Map(state.devices.map(device => [device.id, device]));
    for (const element of $('#ts-list').querySelectorAll('[data-ts-monitor]')) {
      const device = devices.get('ts:' + element.dataset.tsMonitor);
      element.textContent = device ? deviceStatus(device).label : '等待采集';
    }
  }

  function renderList() {
    const focused = document.activeElement?.dataset.tsPeer;
    if (!catalog) {
      $('#ts-count').textContent = '';
      $('#ts-list').innerHTML = '<p class="ts-empty">等待读取设备列表。</p>';
      message('#ts-permission', '');
      message('#ts-discovery', '');
      updateControls();
      return;
    }

    const { devices, can_manage, discovery_error } = catalog;
    $('#ts-count').textContent = `${devices.length} 台`;
    message('#ts-permission', can_manage ? '' : state.demo ? '演示模式仅供查看。' :
      '当前为只读视图。请在运行 Hub 的电脑上，通过它监听的本机 IP 地址打开控制台并登录，以修改监控选择。');
    message('#ts-discovery', discovery_error && !state.demo ?
      `无法确认 Tailscale 网络状态。请检查 Hub 上的 Tailscale 客户端是否已登录并连接。\n${discovery_error}` : '');
    $('#ts-list').innerHTML = devices.length ? devices.map(peer => {
      const id = escapeHTML(peer.id);
      const network = discovery_error ? '网络状态未知' : !peer.visible ? '当前不可见' : peer.online ? '网络在线' : '网络离线';
      const statusClass = !discovery_error && peer.visible && peer.online ? 'online' : 'offline';
      const os = ({macos:'macOS', darwin:'macOS', windows:'Windows', linux:'Linux'})[peer.os?.toLowerCase()] || peer.os;
      const sourceName = peer.custom_name && peer.source_name !== peer.name ? peer.source_name : '';
      const metadata = [!peer.visible || discovery_error ? '上次发现' : '', sourceName, os, ...(peer.ips || [])].filter(Boolean).join(' · ');
      return `<div class="ts-peer"><label class="ts-identity">
        <input type="checkbox" data-ts-peer="${id}" ${checked(peer) ? 'checked' : ''} ${!can_manage || busy || (!peer.visible && !checked(peer) && !peer.selected) ? 'disabled' : ''}>
        <span><strong>${escapeHTML(peer.name || peer.id)}${peer.self ? ' <small>本机</small>' : ''}</strong>
          <span class="ts-address">${escapeHTML(metadata || '系统和地址未知')}</span></span></label>
        <div class="ts-states"><span class="device-status ${statusClass}"><span class="status-dot"></span>${network}</span>
          <span class="ts-monitor" ${peer.selected ? `data-ts-monitor="${id}"` : ''}>${peer.selected ? '等待采集' : '未监控'}</span></div></div>`;
    }).join('') : `<p class="ts-empty">${state.demo ? '演示模式不读取本机设备列表。' : discovery_error ? '暂时没有可显示的设备。' : 'Hub 当前没有发现设备。请确认设备已加入同一个 Tailscale 网络。'}</p>`;
    updateMonitoring();
    updateControls();
    if (focused) $('#ts-list').querySelector(`[data-ts-peer="${CSS.escape(focused)}"]`)?.focus({preventScroll:true});
  }

  function acceptCatalog(data, keepEdits) {
    if (!Array.isArray(data?.devices) || typeof data.can_manage !== 'boolean' ||
        data.devices.some(peer => typeof peer?.id !== 'string' || typeof peer.selected !== 'boolean') ||
        new Set(data.devices.map(peer => peer.id)).size !== data.devices.length) {
      throw new Error('Hub 返回了无法识别的设备列表。');
    }
    if (!keepEdits || !data.can_manage) edits.clear();
    if (edits.size) {
      const incoming = new Map(data.devices.map(peer => [peer.id, peer]));
      for (const [id, desired] of edits) {
        const peer = incoming.get(id);
        if (peer?.selected === desired || (!peer && !desired)) edits.delete(id);
        else if (!peer) {
          // Keep a vanished, newly checked peer on screen until the user removes it.
          const previous = catalog.devices.find(device => device.id === id);
          data.devices.push({...previous, selected:false, visible:false});
          message('#ts-error', '刚勾选的设备已不可见。请取消该设备的勾选后保存，或等它重新出现。');
        }
      }
    }
    catalog = data;
  }

  async function request(path, options) {
    const response = await fetchWithTimeout(path, options);
    if (response.status === 401) {
      showLogin();
      throw new Error('登录已过期。');
    }
    if (!response.ok) {
      const error = new Error(`Hub 返回 ${response.status}`);
      error.status = response.status;
      throw error;
    }
    return response.json();
  }

  async function load() {
    if (busy || !state.authenticated) return;
    const currentSession = session;
    busy = true;
    lastRead = Date.now();
    updateControls();
    try {
      const data = await request('/api/tailscale/devices');
      if (currentSession !== session) return;
      message('#ts-error', '');
      acceptCatalog(data, true);
    } catch (error) {
      if (currentSession === session) message('#ts-error',
        `读取设备列表失败。请检查 Hub 连接后刷新。${catalog ? ' 当前显示上次读取的列表。' : ''}`);
    } finally {
      if (currentSession === session) {
        busy = false;
        renderList();
      }
    }
  }

  async function save() {
    if (busy || !catalog?.can_manage || !edits.size || $('#ts-save').disabled) return;
    const currentSession = session;
    const ids = catalog.devices.filter(checked).map(peer => peer.id);
    const previous_ids = catalog.devices.filter(peer => peer.selected).map(peer => peer.id);
    busy = true;
    renderList();
    message('#ts-error', '');
    let conflict = false;
    try {
      const data = await request('/api/tailscale/selection', {
        method:'PUT', headers:{'Content-Type':'application/json'}, body:JSON.stringify({ids, previous_ids})
      });
      if (currentSession !== session) return;
      const saved = new Set(data.devices?.filter(peer => peer.selected).map(peer => peer.id));
      if (saved.size !== ids.length || !ids.every(id => saved.has(id))) throw new Error('保存结果未确认。');
      acceptCatalog(data, false);
      showToast('监控选择已保存');
      refresh();
    } catch (error) {
      if (currentSession === session) {
        conflict = error.status === 409 || error.status === 400;
        message('#ts-error', '未能确认保存结果。请刷新后核对勾选，再次保存。');
      }
    } finally {
      if (currentSession === session) {
        busy = false;
        renderList();
      }
    }
    if (conflict && currentSession === session) {
      await load();
      if (currentSession === session && catalog && $('#ts-error').hidden) {
        message('#ts-error', '设备或已保存的选择发生了变化。已重新读取列表，请核对勾选后保存。');
      }
    }
  }

  function reset() {
    session++;
    catalog = null;
    edits.clear();
    lastRead = 0;
    busy = false;
    message('#ts-error', '');
    renderList();
  }

  function sync() {
    if (state.view !== 'tailscale') return;
    updateMonitoring();
    if (!document.hidden && !edits.size && Date.now() - lastRead >= 15000) load();
  }

  function init() {
    $('#ts-refresh').addEventListener('click', load);
    $('#ts-form').addEventListener('submit', event => {event.preventDefault(); save();});
    $('#ts-list').addEventListener('change', event => {
      if (event.target.matches('[data-ts-peer]')) setChecked(event.target.dataset.tsPeer, event.target.checked);
    });
  }

  return {init, load, reset, sync};
})();
