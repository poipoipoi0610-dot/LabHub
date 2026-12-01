const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const {chromium} = require('playwright');

async function run() {
  const assets = path.resolve(__dirname, '../web');
  const files = {'/':'index.html', '/app.js':'app.js', '/styles.css':'styles.css', '/tailscale.js':'tailscale.js'};
  let selected = new Set(['old']);
  let updates = [];
  let failure = false;
  let canManage = true;
  let discoveryError = '';
  let listed = true;
  const errors = [];
  const snapshot = {os:'darwin', timestamp:new Date().toISOString(), memory:{used:2,total:4,percent:50}};
  function inventory() {
    const peers = [{id:'old', name:'旧设备', os:'linux', ips:[], online:false, visible:false}];
    if (listed) peers.push({id:'mac', name:'<Mac> 工作站', os:'macOS', ips:['100.64.0.7'], online:true, visible:true, self:true});
    peers.push({id:'extra', name:'另一台设备', os:'windows', ips:[], online:false, visible:true});
    return {devices:peers.map(peer => ({...peer,selected:selected.has(peer.id)})), can_manage:canManage, discovery_error:discoveryError};
  }
  const server = http.createServer(async (req, res) => {
    if (files[req.url]) {
      const file = files[req.url];
      const type = file.endsWith('.html') ? 'text/html' : file.endsWith('.css') ? 'text/css' : 'text/javascript';
      res.setHeader('Content-Type',type + '; charset=utf-8');
      res.end(fs.readFileSync(path.join(assets,file)));
      return;
    }
    res.setHeader('Content-Type','application/json');
    if (req.url === '/api/devices') {
      res.end(JSON.stringify({devices:[
        {id:'paired',name:'旧配对机器',status:'pending'},
        {id:'ts:old',name:'旧设备',status:'offline'},
        {id:'ts:mac',name:'<Mac> 工作站',status:'collector_unavailable',snapshot},
        {id:'ts:extra',name:'另一台设备',status:'metrics_unavailable',snapshot},
        {id:'ts:unknown',name:'不可见设备',status:'discovery_unavailable',os:'macOS',ips:['100.64.0.28']}
      ]}));
    } else if (req.url === '/api/tailscale/devices') {
      res.end(JSON.stringify(inventory()));
    } else if (req.url === '/api/tailscale/selection' && req.method === 'PUT') {
      let raw = '';
      for await (const part of req) raw += part;
      const body = JSON.parse(raw);
      updates.push(body);
      if (failure) res.statusCode = 500;
      else if (JSON.stringify([...selected].sort()) !== JSON.stringify(body.previous_ids.sort())) res.statusCode = 409;
      else selected = new Set(body.ids);
      res.end(JSON.stringify(inventory()));
    } else {
      res.writeHead(404).end('{}');
    }
  });

  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  let browser;
  try {
    browser = await chromium.launch({executablePath:process.env.CHROMIUM_PATH || undefined, headless:true});
    const page = await browser.newPage();
    page.on('pageerror', e => errors.push(e.message));
    const origin = 'http://127.0.0.1:' + server.address().port;
    await page.goto(origin + '/#tailscale');
    const peer = id => page.locator(`[data-ts-peer="${id}"]`);
    const save = page.locator('#ts-save');
    await peer('old').waitFor();
    assert.equal(await peer('old').isChecked(), true);
    assert.match(await page.locator('#ts-list').innerText(), /当前不可见/);
    assert.equal(await save.isEnabled(), false);
    await peer('mac').check();
    assert.match(await page.locator('#ts-selection').innerText(), /有未保存/);
    await page.locator('.nav-item[data-view="overview"]').click();
    const card = id => page.locator(`[data-device-id="${id}"].device-card`);
    assert.match(await card('paired').innerText(), /已配对，等待首次上报/);
    assert.match(await card('ts:old').innerText(), /设备离线/);
    assert.match(await card('ts:mac').innerText(), /采集器未连接/);
    assert.match(await card('ts:extra').innerText(), /指标不可用/);
    assert.match(await card('ts:unknown').innerText(), /网络状态未知/);
    assert.match(await card('ts:unknown').innerText(), /上次发现的 Tailscale IP/);
    assert.match(await card('ts:unknown').innerText(), /macOS/);
    await page.locator('[data-filter="darwin"]').click();
    await page.locator('#device-search').fill('100.64.0.28');
    assert.equal(await page.locator('.device-card').count(), 1);
    await card('ts:unknown').click();
    assert.match(await page.locator('#device-detail').innerText(), /上次发现的 Tailscale IP/);
    await page.keyboard.press('Escape');
    await page.locator('#device-search').fill('');
    await page.locator('[data-filter="all"]').click();
    assert.match(await card('ts:mac').innerText(), /上次成功采集/);
    await card('ts:mac').click();
    assert.match(await page.locator('#device-detail').innerText(), /历史负载/);
    await page.keyboard.press('Escape');
    await page.locator('.nav-item[data-view="tailscale"]').click();
    await page.waitForFunction(() => !document.querySelector('#ts-refresh').disabled);
    assert.equal(await peer('mac').isChecked(), true);
    selected.add('extra'); // Another window saved while this tab was editing.
    await save.click();
    await page.waitForFunction(() => document.querySelector('#ts-error').textContent.includes('重新读取'));
    assert.equal(await peer('extra').isChecked(), true);
    assert.equal(await peer('mac').isChecked(), true);
    failure = true;
    await save.click();
    await page.waitForFunction(() => document.querySelector('#ts-error').textContent.includes('未能确认'));
    assert.equal(await peer('mac').isChecked(), true);
    assert.equal(await page.locator('#toast').isVisible(), false);
    failure = false;
    await save.click();
    await page.locator('#toast').waitFor({state:'visible'});
    assert.deepEqual([...selected].sort(), ['extra','mac','old']);
    assert.equal(updates.length,3);
    await page.reload();
    await peer('old').waitFor();
    assert.equal(await peer('mac').isChecked(), true);

    await peer('mac').uncheck();
    await save.click();
    await page.waitForFunction(() => document.querySelector('#ts-save').disabled && !document.querySelector('#ts-selection').textContent.includes('有未保存'));
    await peer('mac').check();
    listed = false;
    await page.locator('#ts-refresh').click();
    await page.waitForFunction(() => document.querySelector('#ts-error').textContent.includes('刚勾选'));
    assert.equal(await peer('mac').isChecked(), true);
    assert.equal(await save.isEnabled(), false);
    await peer('mac').click();
    await peer('mac').waitFor({state:'detached'});

    canManage = false;
    discoveryError = '本机 Tailscale 尚未连接';
    await page.locator('#ts-refresh').click();
    await page.locator('#ts-permission').waitFor({state:'visible'});
    assert.match(await page.locator('#ts-discovery').innerText(), /尚未连接/);
    assert.equal(await peer('old').isEnabled(), false);
    assert.equal(await save.isVisible(), false);
    await page.setViewportSize({width:390,height:844});
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth > innerWidth), false);
    assert.deepEqual(errors,[]);
    console.log('Tailscale browser smoke passed.');
  } finally {
    if (browser) await browser.close();
    await new Promise(resolve => server.close(resolve));
  }
}
run().catch(error => {console.error(error);process.exitCode=1;});
