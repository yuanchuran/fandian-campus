/* A schematic campus, not GPS or real navigation. No map vendor, network or location permission. */
(()=>{
 const halls=[{id:'first',name:'一食堂',x:27,y:40,tag:'西侧食堂',color:'#176b4f'},{id:'second',name:'二食堂',x:73,y:34,tag:'教学区旁',color:'#176b4f'},{id:'third',name:'三食堂',x:63,y:76,tag:'生活区旁',color:'#176b4f'}];
 const places={library:{name:'图书馆',x:48,y:30},dorm:{name:'学生宿舍',x:81,y:71},teaching:{name:'教学楼',x:76,y:15},gym:{name:'体育馆',x:22,y:76}};
 const storageKey='fandian-campus-checkins-v1';let visits={};
 try{const value=JSON.parse(localStorage.getItem(storageKey)||'{}');for(const h of halls)if(Number.isSafeInteger(value[h.id])&&value[h.id]>0)visits[h.id]=value[h.id]}catch{}
 let selected='first',mode='all',origin='library',opener;
 const dialog=document.createElement('dialog');dialog.id='campus-map';dialog.setAttribute('aria-labelledby','campus-map-title');
 dialog.innerHTML=`<div class="campus-heading"><div><span class="campus-kicker">MY CAMPUS, MY FOODPRINTS</span><h2 id="campus-map-title">把喜欢的，点亮在校园里。</h2><p>收藏下一顿想吃的，记下已经去过的。</p></div><button class="map-close" aria-label="关闭校园地图">×</button></div>
 <div class="campus-tools"><div class="map-tabs" role="group" aria-label="地图筛选"><button data-map-mode="all" aria-pressed="true">全部食堂</button><button data-map-mode="saved" aria-pressed="false">我的收藏</button><button data-map-mode="visited" aria-pressed="false">已点亮</button></div><span id="map-progress"></span></div>
 <div class="campus-layout"><div class="campus-canvas"><div class="map-caption"><strong>饭点校园</strong><span>模拟示意 · 非真实地理位置</span></div><svg viewBox="0 0 900 560" preserveAspectRatio="none" aria-hidden="true">
 <defs><pattern id="map-dots" width="22" height="22" patternUnits="userSpaceOnUse"><circle cx="2" cy="2" r="1" fill="#cbdcd0" opacity=".5"/></pattern></defs><rect width="900" height="560" fill="#eff5e9"/><rect width="900" height="560" fill="url(#map-dots)"/>
 <path d="M-20 420Q150 310 200 470T480 470Q550 400 640 450T940 440" fill="none" stroke="#c6e3de" stroke-width="58"/><path d="M-20 420Q150 310 200 470T480 470Q550 400 640 450T940 440" fill="none" stroke="#b5d8d0" stroke-width="2"/>
 <g fill="none" stroke-linecap="round" stroke-linejoin="round"><path d="M90 90L240 90L240 210L430 210L670 210L670 90L810 90M430 85L430 440L730 440L730 530M100 350L430 350L780 350M240 210L240 350L200 440M670 210L670 350L570 350L570 430" stroke="#d7e0ce" stroke-width="28"/><path d="M90 90L240 90L240 210L430 210L670 210L670 90L810 90M430 85L430 440L730 440L730 530M100 350L430 350L780 350M240 210L240 350L200 440M670 210L670 350L570 350L570 430" stroke="#fffdf2" stroke-width="22"/></g>
 <g fill="#dce5cf" stroke="#c7d6b7" stroke-width="2"><rect x="374" y="102" width="114" height="78" rx="12"/><rect x="621" y="39" width="140" height="55" rx="8"/><rect x="708" y="370" width="105" height="82" rx="8"/><rect x="110" y="385" width="146" height="90" rx="40" fill="#d6e5c9"/><rect x="127" y="401" width="112" height="58" rx="27" fill="none" stroke="#f8fbf2" stroke-width="4"/></g>
 <g fill="#9dbb86" opacity=".6"><circle cx="125" cy="240" r="25"/><circle cx="155" cy="265" r="19"/><circle cx="520" cy="265" r="20"/><circle cx="550" cy="280" r="25"/><circle cx="780" cy="260" r="22"/><circle cx="325" cy="112" r="20"/><circle cx="335" cy="480" r="21"/></g>
 <g fill="#75876c" text-anchor="middle" font-size="17" font-family="sans-serif"><text x="430" y="150">图书馆</text><text x="691" y="74">教学楼</text><text x="761" y="420">学生宿舍</text><text x="183" y="440">体育馆</text><text x="530" y="505" fill="#729c94" font-size="14">校园溪</text><text x="330" y="335" font-size="13">银杏大道</text></g>
 </svg><div class="map-markers"></div><div id="map-origin-dot" class="map-origin-dot"><i></i><span></span></div><span class="map-north">N ↑</span><div class="map-legend"><span><i class="legend-saved">♡</i> 有收藏</span><span><i class="legend-visited">✓</i> 已打卡</span></div></div>
 <aside class="campus-sidebar"><div class="map-origin"><label for="map-origin">我的出发点</label><select id="map-origin"><option value="library">图书馆</option><option value="dorm">学生宿舍</option><option value="teaching">教学楼</option><option value="gym">体育馆</option></select></div><div id="map-hall-panel" aria-live="polite"></div></aside></div>
 <p class="campus-footnote">地图位置为模拟；打卡为自主记录，不验证定位。<span id="map-storage-note">未登录时，收藏和打卡保存在当前浏览器。</span></p>`;
 document.body.append(dialog);
 const q=s=>dialog.querySelector(s);
 const hallMeals=h=>meals.filter(m=>m.hall===h.name);
 const savedMeals=h=>hallMeals(h).filter(m=>data.saved.includes(m.id));
 const relevant=h=>mode==='all'||(mode==='saved'?savedMeals(h).length>0:!!visits[h.id]);
 function chooseDefault(){if(!relevant(halls.find(h=>h.id===selected)))selected=(halls.find(relevant)||halls[0]).id}
 function renderMap(){
  if(!dialog.open)return;
  q('#map-storage-note').textContent=window.fandianAccount?.active?window.fandianAccount.status:'未登录时，收藏和打卡保存在当前浏览器。';const h=halls.find(h=>h.id===selected),chosen=hallMeals(h),saved=savedMeals(h),visited=!!visits[h.id],date=visited?new Date(visits[h.id]).toLocaleDateString('zh-CN'):'';
  q('#map-progress').textContent='已点亮 '+halls.filter(x=>visits[x.id]).length+' / 3 座食堂';
  q('.map-markers').innerHTML=halls.map(x=>{const count=savedMeals(x).length,v=!!visits[x.id];return `<button class="hall-marker ${x.id===selected?'is-selected':''} ${v?'is-visited':''} ${!relevant(x)?'is-muted':''}" style="left:${x.x}%;top:${x.y}%" data-map-hall="${x.id}" aria-label="${x.name}${v?'，已点亮':''}，收藏 ${count} 道" aria-pressed="${x.id===selected}"><span class="hall-pin">${v?'✓':'饭'}${count?'<b>'+count+'</b>':''}</span><strong>${x.name}</strong></button>`}).join('');
  for(const b of dialog.querySelectorAll('[data-map-mode]'))b.setAttribute('aria-pressed',String(b.dataset.mapMode===mode));
  const point=places[origin],dot=q('#map-origin-dot');dot.style.left=point.x+'%';dot.style.top=point.y+'%';dot.querySelector('span').textContent='从'+point.name+'出发';
  const list=mode==='saved'?saved:chosen;
  const visible=relevant(h);
  q('#map-hall-panel').innerHTML=`<div class="map-hall-heading"><span>${h.tag}</span><h3>${h.name}<small>${visited?'已点亮':'待探索'}</small></h3><p>${chosen.length} 道在售 · 收藏 ${saved.length} 道</p></div><button id="map-checkin" class="${visited?'checkin-done':'checkin-button'}" aria-pressed="${visited}">${visited?'✓ 已打卡 · '+date:'✦ 我来过，点亮这里'}</button>${visited?'<button id="map-undo" class="map-undo">撤销这次打卡</button>':''}<div class="map-meals-title">${mode==='saved'?'在这里想吃的':'这里有什么好吃的'}<small>${list.length} 道</small></div>${!visible?'<p class="map-empty">'+(mode==='saved'?'这个食堂还没有收藏。先切到全部食堂，挑一道想吃的吧。':'这个食堂还没点亮。来过后可以在这里打卡。')+'</p>':!list.length?'<p class="map-empty">暂时没有在售菜品，可稍后再来看看。</p>':list.map(m=>`<article class="map-meal"><button data-map-dish="${m.id}" class="map-meal-open">${dishPhoto(m)}<span><strong>${m.name}</strong><small>${m.floor}</small><b>¥${m.price}</b></span></button><button data-map-save="${m.id}" class="map-save ${data.saved.includes(m.id)?'is-saved':''}" aria-label="${data.saved.includes(m.id)?'取消收藏':'收藏'}${m.name}" aria-pressed="${data.saved.includes(m.id)}">${data.saved.includes(m.id)?'♥':'♡'}</button></article>`).join('')}`;
  q('#map-checkin').onclick=()=>{if(visits[h.id])return;if(window.fandianAccount?.active){window.fandianAccount.checkin(h.id,true);return}visits[h.id]=Date.now();try{localStorage.setItem(storageKey,JSON.stringify(visits))}catch{delete visits[h.id];toast('当前浏览器无法保存打卡，请检查存储设置');return}renderMap();q('#map-checkin').focus();toast('已点亮'+h.name+'，留下一枚校园足迹')};
  if(q('#map-undo'))q('#map-undo').onclick=()=>{if(window.fandianAccount?.active){window.fandianAccount.checkin(h.id,false);return}const previous=visits[h.id];delete visits[h.id];try{localStorage.setItem(storageKey,JSON.stringify(visits))}catch{visits[h.id]=previous;toast('未能保存，请重试');return}renderMap();q('#map-checkin').focus()};
 }
 window.campusMapState={get:()=>({...visits}),set:value=>{visits={...value};renderMap()}};
 window.renderCampusMap=renderMap;
 $('#open-campus-map').onclick=()=>{opener=document.activeElement;origin=$('#location').value in places?$('#location').value:'library';q('#map-origin').value=origin;mode=page==='saved'?'saved':'all';chooseDefault();dialog.showModal();renderMap();window.fandianAccount?.sync()};
 q('.map-close').onclick=()=>dialog.close();dialog.addEventListener('close',()=>opener?.focus());
 q('#map-origin').onchange=e=>{origin=e.target.value;renderMap()};
 dialog.addEventListener('click',e=>{const tab=e.target.closest('[data-map-mode]');if(tab){mode=tab.dataset.mapMode;chooseDefault();renderMap();return}const marker=e.target.closest('[data-map-hall]');if(marker){selected=marker.dataset.mapHall;renderMap();q('[data-map-hall="'+selected+'"]').focus();return}const favorite=e.target.closest('[data-map-save]');if(favorite){const id=favorite.dataset.mapSave;save(+id);renderMap();(q('[data-map-save="'+id+'"]')||q('[data-map-mode="'+mode+'"]')).focus();return}const dish=e.target.closest('[data-map-dish]');if(dish){dialog.close();openDetail(+dish.dataset.mapDish)}});
})();
