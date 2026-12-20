/* Account reviews: server-owned identity, per-record edits and explicit legacy import. */
(()=>{
 const TAGS=['味道好','分量足','性价比高','偏油','偏咸','出餐慢'];
 const LABELS=['','不推荐','不太满意','一般','推荐','很推荐'];
 let editor=null,view=null,serial=0,carryGuest=false;
 const signed=()=>!!window.fandianAccount?.signedIn;
 const identity=()=>window.fandianAccount?.userId||'guest';
 const draftKey=id=>'fandian-review-draft-v2:'+identity()+':'+id;
 const strip=document.createElement('div');strip.id='review-account-strip';strip.hidden=true;$('#my-reviews').before(strip);
 function login(){if(editor)saveDraft();carryGuest=identity()==='guest';$('#open-account').click()}
 function loadDraft(id){try{const cached=JSON.parse(localStorage.getItem(draftKey(id))||'null');if(cached)return cached;if(identity()==='guest'&&data.reviewDrafts[id])return {...data.reviewDrafts[id],tags:data.reviewDrafts[id].tags||[],dirty:true}}catch{}return null}
 function saveDraft(){if(!editor||editor.saving)return;const value={reviewId:editor.reviewId,version:editor.version,rating:editor.rating,tags:editor.tags,text:$('#review-text')?.value||'',dirty:editor.dirty,photoIds:editor.photos?.ids()||editor.photoIds||[]};try{const key=draftKey(editor.mealId),previous=JSON.parse(localStorage.getItem(key)||'{}');if(!editor.reviewId&&previous.submissionId)value.submissionId=previous.submissionId;localStorage.setItem(key,JSON.stringify(value))}catch{}}
 function mineFor(id){return shared.mine.filter(r=>r.mealId===id&&r.accountBound).sort((a,b)=>b.createdAt-a.createdAt||b.id.localeCompare(a.id))}
 function banner(){
  strip.hidden=page!=='reviews';if(strip.hidden)return;
  const legacy=shared.mine.filter(r=>!r.accountBound&&!r.localOnly).length;
  strip.innerHTML=signed()?`<span>账号点评已同步${legacy?' · 本机还有 '+legacy+' 条旧点评可合并':''}</span><div><button class="secondary" data-review-refresh>刷新我的点评</button>${legacy?'<button class="secondary" data-review-claim>合并本机旧点评</button>':''}</div>`:'<span>登录后可跨设备查看、发布和修改点评。本机旧记录仍保留。</span><button class="secondary" data-review-login>登录 / 同步</button>';
 }
 window.paintReviewAccountBanner=banner;
 function syncStars(){
  if(!editor)return;for(const b of $('#review-form').querySelectorAll('[data-star]')){const n=+b.dataset.star;b.classList.toggle('is-filled',n<=editor.rating);b.setAttribute('aria-checked',String(n===editor.rating));b.tabIndex=n===(editor.rating||1)?0:-1}
  $('#review-rating').value=String(editor.rating||'');$('#review-rating-label').textContent=LABELS[editor.rating]||'请选择评分';
  for(const b of $('#review-form').querySelectorAll('[data-review-tag]'))b.setAttribute('aria-pressed',String(editor.tags.includes(b.dataset.reviewTag)));
  $('#review-char-count').textContent=$('#review-text').value.length+' / 2000';
 }
 function mountEditor(reviewId=null){
  if(!$('#detail').open||!$('#review-form'))return;
  const id=activeMeal,owned=reviewId?shared.mine.find(r=>r.id===reviewId&&r.accountBound):mineFor(id)[0];
  const draft=loadDraft(id);const chosen=draft?.dirty&&(!reviewId||draft.reviewId===reviewId)?draft:null;
  editor?.photos?.dispose();
  editor={photoIds:chosen?.photoIds??owned?.photos?.map(p=>p.id)??[],mealId:id,reviewId:chosen?.reviewId||owned?.id||null,version:chosen?.version||owned?.version||null,rating:chosen?.rating??owned?.rating??0,tags:[...(chosen?.tags||owned?.tags||[])],dirty:!!chosen?.dirty,saving:false};
  const form=$('#review-form');
  if(!$('#review-stars')){if(form.previousElementSibling?.tagName==='H3')form.previousElementSibling.hidden=true;
   const rating=$('#review-rating'),field=document.createElement('fieldset');field.id='review-stars';field.className='review-star-field';field.innerHTML='<legend>这顿吃得怎么样？</legend><div class="review-stars" role="radiogroup" aria-label="我的评分">'+[1,2,3,4,5].map(n=>`<button type="button" role="radio" data-star="${n}" aria-label="${n} 星 · ${LABELS[n]}" aria-checked="false">★</button>`).join('')+'</div><span id="review-rating-label"></span>';rating.closest('.form-row').replaceWith(field);rating.hidden=true;field.append(rating);
   const tags=document.createElement('fieldset');tags.className='review-tag-field';tags.innerHTML='<legend>选几个口味标签 <small>选填，最多 5 个</small></legend><div>'+TAGS.map(t=>`<button type="button" data-review-tag="${t}" aria-pressed="false">${t}</button>`).join('')+'</div>';$('#review-text').before(tags);
   const meta=document.createElement('div');meta.className='review-editor-meta';meta.innerHTML='<span id="review-editor-mode"></span><span id="review-char-count"></span>';$('#review-text').after(meta);
   const notice=document.createElement('div');notice.className='review-login-note';notice.id='review-login-note';form.before(notice);
  }
  $('#review-text').oninput=null;$('#review-rating').onchange=null;$('#review-text').value=chosen?.text??owned?.text??'';$('#review-text').maxLength=2000;$('#review-text').placeholder='口味、分量、性价比怎么样？也可以只打分。';
  $('#review-editor-mode').textContent=editor.reviewId?'修改已有点评 · 保留原发布时间':'每个账号对同一道菜保留一份当前评分';
  $('#review-login-note').innerHTML=!signed()?'<span>登录后发布，换设备也能查看和修改。</span><button type="button" data-review-login>登录后点评</button>':shared.mine.some(r=>r.mealId===id&&!r.accountBound)?'<span>这台浏览器还有旧点评，可先合并到账号再修改。</span><button type="button" data-review-claim>合并本机旧点评</button>':'';
  for(const b of form.querySelectorAll('button'))b.disabled=false;const submit=form.querySelector('button[type="submit"]');submit.textContent=editor.reviewId?'保存修改':signed()?'发布点评':'登录后发布';submit.disabled=false;$('#review-text').disabled=false;$('#review-rating').disabled=false;
  form.oninput=e=>{if(e.target.id==='review-text'){editor.dirty=true;syncStars();saveDraft()}};
  form.onchange=null;
  form.onclick=e=>{const star=e.target.closest('[data-star]'),tag=e.target.closest('[data-review-tag]');if(star){editor.rating=+star.dataset.star;editor.dirty=true;syncStars();saveDraft()}if(tag){const value=tag.dataset.reviewTag;if(editor.tags.includes(value))editor.tags=editor.tags.filter(t=>t!==value);else if(editor.tags.length<5)editor.tags.push(value);else{updateReviewState('最多选择 5 个口味标签',true);return}editor.dirty=true;syncStars();saveDraft()}};
  const target=editor;editor.photos=window.mountReviewPhotoEditor?.({form,ids:editor.photoIds,account:signed()?identity():null,onChange:ids=>{if(editor!==target)return;target.photoIds=ids;target.dirty=true;saveDraft()}});
  fieldKeys();form.onsubmit=submitReview;syncStars();if(pendingReviews.has(id)){for(const b of form.querySelectorAll('button'))b.disabled=true;$('#review-text').disabled=true}
 }
 function fieldKeys(){$('#review-stars').onkeydown=e=>{if(!['ArrowRight','ArrowUp','ArrowLeft','ArrowDown','Home','End'].includes(e.key))return;e.preventDefault();const n=e.key==='Home'?1:e.key==='End'?5:Math.max(1,Math.min(5,(editor.rating||1)+(['ArrowRight','ArrowUp'].includes(e.key)?1:-1)));editor.rating=n;editor.dirty=true;syncStars();saveDraft();$('#review-form [data-star="'+n+'"]').focus()}}
 async function submitReview(e){
  e.preventDefault();if(!editor||editor.saving||pendingReviews.has(editor.mealId))return;if(!signed()){saveDraft();login();return}if(!editor.rating){updateReviewState('先点亮星星，选择你的评分',true);$('#review-form [data-star="1"]').focus();return}
  if(editor.photos?.busy){updateReviewState('请等待图片上传完成，失败的图片可重试或移除。',true);return}
  const account=identity(),current=editor,text=$('#review-text').value.trim();if(text.length>2000){updateReviewState('点评文字最多 2000 字，原内容已保留，请调整后提交',true);return}
  current.dirty=true;saveDraft();current.saving=true;current.photos?.setBusy(true);pendingReviews.add(current.mealId);for(const b of $('#review-form').querySelectorAll('button'))b.disabled=true;$('#review-text').disabled=true;
  const key=draftKey(current.mealId);let id=current.reviewId;
  if(!id){let d;try{d=JSON.parse(localStorage.getItem(key)||'{}')}catch{d={}}id=d.submissionId||crypto.randomUUID();try{localStorage.setItem(key,JSON.stringify({...d,submissionId:id}))}catch{}}
  try{const body={id,rating:current.rating,text,tags:current.tags,photoIds:current.photos?.ids()||current.photoIds||[],...(current.reviewId?{version:current.version}:{mealId:current.mealId})};const response=await reviewsRequest(current.reviewId?'PATCH':'POST',body);if(identity()!==account||!signed())return;acceptServerReview(response.review);try{localStorage.removeItem(key)}catch{}current.dirty=false;
   if($('#detail').open&&activeMeal===current.mealId){mountEditor(response.review.id);await loadReviews(true);updateReviewState(response.review.status==='hidden'?'修改已保存，点评仍保持隐藏，需管理员审核恢复。':response.review.status==='pending'?'点评已保存，审核通过后公开。':current.reviewId?'✓ 修改已保存，历史版本已保留。':'✓ 点评发布成功，感谢分享！')}
   syncOwnReviews(true).catch(()=>{});syncSharedReviews(true).catch(()=>{});
  }catch(error){if(identity()===account&&$('#detail').open&&activeMeal===current.mealId)updateReviewState(error.name==='AbortError'?'网络较慢，草稿已保留，可重试。':error.message,true)}finally{current.saving=false;current.photos?.setBusy(false);pendingReviews.delete(current.mealId);if(identity()===account&&$('#detail').open&&activeMeal===current.mealId&&$('#review-form')){if(editor)editor.saving=false;for(const b of $('#review-form').querySelectorAll('button'))b.disabled=false;$('#review-text').disabled=false}}
 }
 function renderList(){
  if(!view||view.mealId!==activeMeal||!$('#detail').open)return;
  const tabs=$('#review-filters');if(!tabs)return;tabs.innerHTML=[['all','全部'],['good','好评'],['neutral','中评'],['bad','差评'],['photos','有图']].map(([v,t])=>`<button type="button" data-review-filter="${v}" aria-pressed="${view.filter===v}">${t}<small>${view.counts?.[v]??0}</small></button>`).join('');
  $('#review-tag-filters').innerHTML=(view.tagCounts||[]).map(x=>`<button type="button" data-filter-tag="${escapeHTML(x.tag)}" aria-pressed="${view.tag===x.tag}">${escapeHTML(x.tag)} <small>${x.count}</small></button>`).join('')+(view.tag?'<button type="button" data-clear-review-tag>清除标签筛选</button>':'');
  $('#review-list-state').textContent=view.error|| (view.busy?'正在更新点评…':'按发布时间从新到旧 · '+view.total+' 条点评'+(view.tag?' · '+view.tag:''));
  $('#review-list-state').classList.toggle('is-error',!!view.error);
  const privateRows=view.filter==='all'&&!view.tag?shared.mine.filter(r=>r.mealId===activeMeal&&r.status!=='visible'):[];
  const markup=privateRows.map(r=>'<div class="review-private-note">仅自己可见'+reviewMarkup(r)+'</div>').join('')+view.entries.map(reviewMarkup).join('')+(!view.entries.length&&!view.busy&&!view.error?'<p class="review-empty">'+(view.filter==='all'&&!view.tag?'还没有点评，欢迎分享第一份感受。':'暂时没有符合筛选条件的点评。')+'</p>':'');
  if($('#reviews')._reviewMarkup!==markup){$('#reviews').innerHTML=markup;$('#reviews')._reviewMarkup=markup}
  $('#review-more').hidden=view.entries.length>=view.total||view.busy||!!view.error;$('#review-load-retry').hidden=!view.error;
  if($('#shared-rating'))$('#shared-rating').textContent=ratingSummary(meals.find(m=>m.id===activeMeal));banner();
 }
 async function loadReviews(reset=false){
  if(!view)return;if(view.busy&&!reset)return;const current=view,revision=++serial;current.busy=true;current.error='';if(reset){current.entries=[];current.offset=0}renderList();
  try{const query=new URLSearchParams({mealId:String(current.mealId),rating:current.filter,offset:String(current.offset),...(current.tag?{tag:current.tag}:{})});const response=await reviewsRequest('GET',null,REVIEWS_API+'?'+query);
   if(revision!==serial||view!==current)return;current.entries=[...current.entries,...response.reviews.map(formatServerReview)].filter((r,i,a)=>a.findIndex(x=>x.id===r.id)===i);current.offset+=response.reviews.length;current.total=response.total;current.counts=response.counts;current.tagCounts=response.tagCounts;
   shared.mine=[...shared.mine.filter(r=>r.mealId!==current.mealId),...response.mine.map(formatServerReview)];shared.stats=Object.fromEntries(response.stats.map(s=>[s.meal_id,s]));renderMyReviews();if(editor&&!editor.dirty&&!editor.saving)mountEditor();else if(editor?.dirty&&!editor.reviewId&&!editor.saving){const existing=mineFor(editor.mealId)[0];if(existing){editor.reviewId=existing.id;editor.version=existing.version;$('#review-editor-mode').textContent='继续修改已有点评 · 当前草稿已保留';$('#review-form button[type="submit"]').textContent='保存修改';saveDraft()}}
  }catch(e){if(revision===serial)current.error=e.name==='AbortError'?'网络较慢，请点击重试。':e.message}finally{if(revision===serial){current.busy=false;renderList()}}
 }
 window.renderReviewExperience=renderList;
 window.mountReviewExperience=()=>{
  if(!$('#detail').open)return;const list=$('#reviews');const tools=document.createElement('div');tools.id='review-reader-tools';tools.innerHTML='<div class="review-reader-title"><span>看看同学怎么说</span><button type="button" data-refresh-reviews>刷新</button></div><div id="review-filters" role="group" aria-label="点评筛选"></div><div id="review-tag-filters" aria-label="口味标签筛选"></div><p id="review-list-state" role="status"></p>';list.before(tools);
  const actions=document.createElement('div');actions.className='review-load-actions';actions.innerHTML='<button type="button" class="secondary" id="review-more" hidden>加载更多点评</button><button type="button" class="secondary" id="review-load-retry" hidden>重新加载点评</button>';list.after(actions);
  const heading=list.previousElementSibling?.previousElementSibling;if(heading?.tagName==='H3')heading.hidden=true;
  view={mealId:activeMeal,filter:'all',tag:'',entries:[],offset:0,total:0,busy:false,error:''};mountEditor();loadReviews(true);
 };
 window.editOwnReview=async id=>{const row=shared.mine.find(r=>r.id===id);if(!row)return;if(activeMeal!==row.mealId||!$('#detail').open){if(openDetail(row.mealId)===false){toast('菜品暂未供应，历史点评仍保留');return}}mountEditor(id);$('#review-form').scrollIntoView({behavior:'smooth',block:'start'})};
 async function claim(button){if(!signed()){login();return}button.disabled=true;try{const r=await reviewsRequest('POST',{},REVIEWS_API+'/claim');await syncOwnReviews(true);if($('#detail').open){await loadReviews(true);mountEditor()}banner();toast('已将 '+r.claimed+' 条本机旧点评合并到账号')}catch(e){toast(e.message);if($('#detail').open)updateReviewState(e.message,true)}finally{if(button.isConnected)button.disabled=false}}
 document.addEventListener('click',e=>{const loginButton=e.target.closest('[data-review-login]');if(loginButton){login();return}const c=e.target.closest('[data-review-claim]');if(c){claim(c);return}if(e.target.closest('[data-review-refresh]')){syncOwnReviews(true).then(banner).catch(e=>toast(e.message));return}const edit=e.target.closest('[data-edit-review]');if(edit){window.editOwnReview(edit.dataset.editReview);return}if(!view)return;const f=e.target.closest('[data-review-filter]'),t=e.target.closest('[data-filter-tag]');if(f){view.filter=f.dataset.reviewFilter;loadReviews(true)}else if(t){view.tag=view.tag===t.dataset.filterTag?'':t.dataset.filterTag;loadReviews(true)}else if(e.target.closest('[data-clear-review-tag]')){view.tag='';loadReviews(true)}else if(e.target.closest('#review-more'))loadReviews();else if(e.target.closest('#review-load-retry,[data-refresh-reviews]'))loadReviews(true)});
 window.onReviewIdentityChange=()=>{editor?.photos?.dispose();window.clearReviewPhotoCache?.();serial++;shared.revision++;shared.mine=[];shared.reviews=shared.reviews.map(r=>({...r,mine:false,version:undefined,moderationNote:undefined}));lastMineSync=lastStatsSync=0;detailSync.clear();
  if(editor&&carryGuest&&signed()){const oldKey='fandian-review-draft-v2:guest:'+editor.mealId;try{const guest=JSON.parse(localStorage.getItem(oldKey)||'null');if(guest&&!localStorage.getItem(draftKey(editor.mealId)))localStorage.setItem(draftKey(editor.mealId),JSON.stringify(guest))}catch{}}carryGuest=false;
  renderMyReviews();banner();if($('#detail').open){mountEditor();loadReviews(true)}syncOwnReviews(true).then(()=>{if($('#detail').open){if(!editor?.dirty&&!editor?.saving)mountEditor();loadReviews(true)}banner()}).catch(()=>{});
 };
 banner();
})();
