const {chromium}=require('playwright-core'),assert=require('node:assert/strict');
(async()=>{const b=await chromium.launch({headless:true,executablePath:process.env.CHROMIUM_PATH||'/usr/bin/chromium'});try{
 for(const [width,height]of [[1440,900],[1280,560],[720,450],[390,844],[320,568]]){
  const p=await b.newPage({viewport:{width,height},reducedMotion:'reduce'}),errors=[];p.on('pageerror',e=>errors.push(e.message));await p.addInitScript(()=>localStorage.setItem('fandian-guide-seen','yes'));await p.goto('http://127.0.0.1:3000/',{waitUntil:'networkidle'});
  assert.equal(await p.locator('header nav #open-campus-map').count(),1,'Map has its own primary navigation entry');
  assert.equal(await p.locator('.catalog-actions #open-campus-map').count(),0,'Search controls do not contain map entry');
  // Represent the hosting badge without changing or hiding the actual host widget.
  await p.evaluate(()=>{const badge=document.createElement('div');badge.id='test-host-badge';Object.assign(badge.style,{position:'fixed',right:'12px',bottom:'12px',width:'170px',height:'48px',background:'#17313b',color:'white',borderRadius:'24px',zIndex:'9999',fontSize:'12px',display:'grid',placeItems:'center'});badge.textContent='Powered by Netlify';document.body.append(badge);window.scrollTo(0,document.body.scrollHeight)});
  await p.locator('#back-to-top').waitFor({state:'visible'});const top=await p.locator('#back-to-top').boundingBox(),badge=await p.locator('#test-host-badge').boundingBox();assert(top.y+top.height<badge.y,'Back to top clears host badge');await p.locator('#back-to-top').click();await p.waitForFunction(()=>window.scrollY===0);
  await p.locator('#open-campus-map').click();const map=p.locator('#campus-map');assert.equal(await map.locator('.campus-footnote').count(),0);assert.equal(await map.evaluate(e=>e.scrollHeight>e.clientHeight+1),false,'Outer dialog must not scroll');assert.equal(await map.evaluate(e=>e.scrollWidth>e.clientWidth),false);
  const layout=map.locator('.campus-layout'),sidebar=map.locator('.campus-sidebar');const scrollable=width<=760?layout:sidebar;
  await scrollable.evaluate(e=>e.scrollTop=e.scrollHeight);await p.waitForTimeout(30);const header=await map.locator('.map-close').boundingBox(),button=await map.locator('#map-to-top').boundingBox();assert(header.y>=0&&header.y+header.height<=height);assert(button.y>=0&&button.y+button.height<=height);assert(await scrollable.evaluate(e=>e.scrollTop>0),'Content should exercise actual scrolling');
  assert(await map.locator('.map-close').evaluate(e=>{const r=e.getBoundingClientRect();return document.elementFromPoint(r.x+r.width/2,r.y+r.height/2).closest('button')===e}),'Close remains clickable');
  await map.locator('#map-to-top').click();await p.waitForFunction(()=>document.querySelector('.campus-layout').scrollTop===0&&document.querySelector('.campus-sidebar').scrollTop===0);
  const style=await map.locator('.map-close').evaluate(e=>({width:getComputedStyle(e).width,fontSize:getComputedStyle(e).fontSize,bg:getComputedStyle(e).backgroundColor}));assert.equal(style.fontSize,'0px');
  // Correct map aspect ratio prevents landmarks and roads from stretching.
  const ratio=await map.locator('.campus-map-board').evaluate(e=>e.clientWidth/e.clientHeight);assert(Math.abs(ratio-900/560)<.02);
  await p.screenshot({path:'work/map-polished-'+width+'x'+height+'.png'});await map.locator('.map-exit').click();assert(await map.isHidden());
  await p.locator('#open-account').click();const accountStyle=await p.locator('.account-close').evaluate(e=>({width:getComputedStyle(e).width,fontSize:getComputedStyle(e).fontSize,bg:getComputedStyle(e).backgroundColor}));assert.deepEqual(accountStyle,style,'Same close control appearance');await p.keyboard.press('Escape');assert.deepEqual(errors,[]);
  await p.close();console.log('PASS layout '+width+'x'+height);
 }
}finally{await b.close()}})().catch(e=>{console.error(e);process.exit(1)});
