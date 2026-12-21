const {chromium}=require('playwright-core');
const assert=require('node:assert/strict');
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.CHROMIUM_PATH||'/usr/bin/chromium'});
 try{
  const context=await browser.newContext({viewport:{width:390,height:844}});
  await context.addInitScript(()=>localStorage.setItem('fandian-guide-seen','yes'));
  const page=await context.newPage(),errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.goto('http://127.0.0.1:3000/',{waitUntil:'networkidle'});
  assert.equal(await page.locator('.catalog-meta .shared-status').count(),1);
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
  await page.locator('#open-campus-map').click();const map=page.locator('#campus-map');await map.waitFor({state:'visible'});
  assert.equal(await map.locator('[data-map-hall]').count(),3);
  await map.locator('[data-map-hall="first"]').click();
  await map.locator('[data-map-save="1"]').click();
  assert.equal(await map.locator('[data-map-save="1"]').getAttribute('aria-pressed'),'true');
  await map.locator('[data-map-mode="saved"]').click();
  assert.equal(await map.locator('.map-meal').count(),1);
  await map.locator('#map-checkin').click();assert.match(await map.locator('#map-progress').innerText(),/1 \/ 3/);
  assert(await map.locator('[data-map-hall="first"]').evaluate(e=>e.classList.contains('is-visited')));
  await map.locator('[data-map-mode="visited"]').click();await map.locator('[data-map-origin="gym"]').click();
  assert.equal(await map.locator('[data-map-origin="gym"]').getAttribute('aria-checked'),'true');assert.equal(await page.locator('#location').inputValue(),'gym');assert.equal(await map.locator('#map-origin-dot').count(),0);assert.equal(await map.locator('[data-map-place="gym"].is-origin-place').count(),1);
  assert.equal(await map.evaluate(e=>e.scrollWidth>e.clientWidth),false);
  await page.screenshot({path:'work/campus-map-mobile.png'});
  await page.reload({waitUntil:'networkidle'});await page.locator('#open-campus-map').click();
  assert.match(await map.locator('#map-progress').innerText(),/1 \/ 3/);assert.equal(await map.locator('[data-map-save="1"]').getAttribute('aria-pressed'),'true');
  await map.locator('#map-undo').click();assert.match(await map.locator('#map-progress').innerText(),/0 \/ 3/);
  await map.locator('[data-map-dish="1"]').click();await page.locator('#detail').waitFor({state:'visible'});assert(await map.isHidden());await page.keyboard.press('Escape');
  await page.getByRole('button',{name:/我的收藏/}).click();await page.locator('#open-campus-map').click();
  assert.equal(await map.locator('[data-map-mode="saved"]').getAttribute('aria-pressed'),'true');
  await map.locator('[data-map-save="1"]').click();assert.match(await map.locator('.map-empty').innerText(),/还没有收藏/);
  await page.keyboard.press('Escape');assert(await page.locator('#open-campus-map').evaluate(e=>e===document.activeElement));
  await page.setViewportSize({width:1440,height:1000});await page.getByRole('button',{name:'发现好饭',exact:true}).click();await page.locator('#open-campus-map').click();await page.screenshot({path:'work/campus-map-desktop.png'});
  assert.equal(await map.evaluate(e=>e.scrollWidth>e.clientWidth),false);assert.deepEqual(errors,[]);
  const peer=await browser.newPage();await peer.addInitScript(()=>localStorage.setItem('fandian-guide-seen','yes'));await peer.goto('http://127.0.0.1:3000/',{waitUntil:'networkidle'});await peer.locator('#open-campus-map').click();assert.match(await peer.locator('#map-progress').innerText(),/0 \/ 3/);
  console.log('PASS: compact status, mobile/desktop map, 3 halls, saved filtering and sync, persistent check-in and undo, origin selection, dish detail handoff, keyboard focus and browser storage isolation.');
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exit(1)});
