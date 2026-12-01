const {chromium}=require('playwright');
const fs=require('node:fs'),os=require('node:os'),path=require('node:path'),assert=require('node:assert/strict');
const {spawn,execFileSync}=require('node:child_process');

async function checkMenuBarLogin(browser, origin, viewerToken) {
  async function issueTicket() {
    const response = await fetch(origin + '/api/console/tickets', {
      method: 'POST',
      headers: {Authorization: 'Bearer ' + viewerToken, 'Content-Type': 'application/json'},
      body: '{}'
    });
    assert.equal(response.status, 200);
    return (await response.json()).ticket;
  }
  const link = ticket => origin + '/#console-ticket=' + ticket;
  const signedIn = await browser.newContext();
  const fresh = await browser.newContext();
  try {
    const page = await signedIn.newPage();
    const ticket = await issueTicket();
    let exchanges = 0;
    let pollStarted = false;
    const firstExchange = page.waitForRequest(req => new URL(req.url()).pathname === '/api/console/session');
    let allowExchange;
    const release = new Promise(resolve => { allowExchange = resolve; });
    page.on('request', req => {
      if (new URL(req.url()).pathname === '/api/devices') pollStarted = true;
    });
    await page.route('**/api/console/session', async route => {
      exchanges++;
      assert.equal(route.request().method(), 'POST');
      assert.deepEqual(Object.keys(route.request().postDataJSON()), ['ticket']);
      await release;
      await route.continue();
    });
    await page.goto(link(ticket), {waitUntil: 'domcontentloaded'});
    await firstExchange;
    assert.equal(page.url(), origin + '/');
    await page.locator('#refresh-button').click();
    assert.equal(pollStarted, false);
    allowExchange();
    await page.locator('.device-card').waitFor();
    assert.equal(await page.locator('#login-dialog').isVisible(), false);
    assert.equal(await page.evaluate(() => localStorage.length + sessionStorage.length), 0);
    const cookie = (await signedIn.cookies()).find(c => c.name === 'labhub_session');
    assert.ok(cookie?.httpOnly);
    assert.equal(cookie.sameSite, 'Strict');
    await page.reload();
    await page.locator('.device-card').waitFor();
    assert.equal(exchanges, 1);

    const retry = await fresh.newPage();
    await retry.goto(link(ticket));
    await retry.locator('#login-dialog[open] #login-error').waitFor();
    assert.ok((await retry.locator('#login-error').textContent()).includes('重新打开'));
    assert.equal(retry.url(), origin + '/');
    await retry.goto(link(await issueTicket()));
    await retry.locator('.device-card').waitFor();
    assert.equal(retry.url(), origin + '/');
    // A used link must not discard a valid browser session.
    await retry.goto(link(ticket));
    await retry.waitForURL(origin + '/');
    await retry.waitForFunction(() => document.querySelector('#connection-state').textContent.includes('已连接'));
    assert.equal(await retry.locator('#login-dialog').isVisible(), false);
    console.log('Menu bar handoff passed: clean URL before exchange, single use, HttpOnly session, refresh and same-tab recovery.');
  } finally {
    await Promise.all([signedIn.close(), fresh.close()]);
  }
}

(async()=>{
  const temp=fs.mkdtempSync(path.join(os.tmpdir(),'labhub-browser-'));
  const binary=path.resolve(process.env.LABHUB_BINARY || 'dist/labhub');
  const run=(...args)=>execFileSync(binary,args,{cwd:temp,stdio:'pipe'});
  const reservation=require('node:net').createServer();
  await new Promise(resolve=>reservation.listen(0,'127.0.0.1',resolve));
  const port=reservation.address().port;
  await new Promise(resolve=>reservation.close(resolve));
  const origin=`http://127.0.0.1:${port}`;
  run('init','--config','hub.json');
  run('pair','--config','hub.json','--id','browser-test','--name','<img src=x onerror=alert(1)>','--url',origin,'--out','test.agent.json');
  const config=JSON.parse(fs.readFileSync(path.join(temp,'hub.json')));
  const hub=spawn(binary,['hub','--config',path.join(temp,'hub.json'),'--listen',`127.0.0.1:${port}`],{stdio:'ignore'});
  let browser;
  try{
    for(let i=0;i<50;i++){try{await fetch(origin+'/api/health');break}catch{await new Promise(r=>setTimeout(r,100))}}
    browser=await chromium.launch({executablePath:process.env.CHROMIUM_PATH || '/usr/bin/chromium',headless:true,args:['--no-sandbox']});
    await checkMenuBarLogin(browser,origin,config.viewer_token);
    const page=await browser.newPage();
    const errors=[];page.on('pageerror',e=>errors.push(e.message));
    let injectedDialog=false;page.on('dialog',d=>{injectedDialog=true;d.dismiss()});
    await page.goto(origin);
    await page.locator('#login-dialog').waitFor({state:'visible'});
    await page.locator('#viewer-token').fill('wrong');await page.locator('#login-submit').click();
    await page.locator('#login-error').waitFor({state:'visible'});
    await page.locator('#viewer-token').fill(config.viewer_token);await page.locator('#login-submit').click();
    await page.locator('#login-dialog').waitFor({state:'hidden'});
    assert.equal(await page.locator('.device-card').count(),1);
    assert.equal(await page.locator('#demo-badge').isVisible(),false);
    assert.equal(await page.locator('#viewer-token').inputValue(),'');
    assert.equal(await page.evaluate(()=>localStorage.length),0);
    run('agent','--config','test.agent.json','--once');
    await page.locator('#refresh-button').click();
    await page.waitForFunction(()=>document.querySelector('.device-card .device-status')?.textContent.includes('在线'));
    assert.equal(injectedDialog,false);
    assert.ok((await page.locator('.device-card').innerText()).includes('<img src=x onerror=alert(1)>'));
    await page.route('**/api/devices',route=>route.abort());
    await page.locator('#refresh-button').click();
    await page.locator('#error-banner').waitFor({state:'visible'});
    await page.unroute('**/api/devices');
    await page.locator('#retry-button').click();
    await page.locator('#error-banner').waitFor({state:'hidden'});
    await page.locator('#logout-button').click();
    await page.locator('#login-dialog').waitFor({state:'visible'});
    assert.deepEqual(errors,[]);
    console.log('Authenticated browser passed: invalid/valid login, pending/live device, no token storage, escaped device name, disconnect/retry, logout.');
  } finally {
    if(browser) await browser.close();
    hub.kill('SIGTERM');await new Promise(resolve=>hub.once('exit',resolve));fs.rmSync(temp,{recursive:true,force:true});
  }
})().catch(e=>{console.error(e);process.exit(1)});
