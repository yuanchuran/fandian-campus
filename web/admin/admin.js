import {api,signIn,signOut,restore,clearSession} from './session.js';
const $=s=>document.querySelector(s),message=t=>{$('#message').textContent=t};
const when=t=>new Date(t).toLocaleString('zh-CN',{timeZone:'Asia/Shanghai'});
const labels={pending:'待审核',approved:'已发布',rejected:'未通过',visible:'已公开',hidden:'已隐藏'};
let tab='dishes',dishes=[],offset=0,total=0,busy=false,requestVersion=0;
const mealNames={"1": "招牌鸡肉饭", "2": "豚骨拉面", "3": "田园轻食碗", "4": "川味香辣拌面", "5": "时蔬蛋炒饭", "6": "香辣鸡丁盖饭", "7": "菌菇素汤面", "8": "南瓜谷物沙拉", "9": "麻辣牛肉面", "10": "番茄鸡蛋盖饭", "11": "咖喱牛肉饭", "12": "酸汤水饺"};

function element(tag,text,className){const el=document.createElement(tag);if(text!==undefined)el.textContent=String(text);if(className)el.className=className;return el}
function button(text,action,primary=false){const el=element('button',text,primary?'primary':'');el.type='button';el.onclick=()=>perform(action);return el}
function card(title,status){const el=element('article');el.append(element('h3',title),element('span',labels[status]||status,'status'));return el}
function noteField(el,placeholder){const label=element('label','处理说明');const input=element('textarea');input.placeholder=placeholder;label.append(input);el.append(label);return input}
async function perform(action){if(busy)return;busy=true;document.querySelectorAll('button').forEach(b=>b.disabled=true);try{await action()}catch(e){message(e.message);if(e.status===401||e.status===403){clearSession();showLogin()}}finally{busy=false;document.querySelectorAll('button').forEach(b=>b.disabled=false);$('#prev').disabled=offset===0;$('#next').disabled=offset+50>=total}}
function showLogin(){$('#workspace').hidden=true;$('#login').hidden=false;$('#logout').hidden=true}
async function loggedIn(){await api('/admin/session');$('#login').hidden=true;$('#workspace').hidden=false;$('#logout').hidden=false;await load()}
async function load(){const version=++requestVersion;if(tab==='dishes'){
 const data=await api('/admin/dishes');if(version!==requestVersion)return;dishes=data.dishes;renderDishes();
 }else if(tab==='reviews'){
 const data=await api('/admin/reviews?'+new URLSearchParams({status:$('#review-status').value,q:$('#query').value,offset:String(offset)}));if(version!==requestVersion)return;total=data.total;
 const list=$('#review-list');list.replaceChildren();for(const r of data.reviews){const el=card(mealNames[r.meal_id]||'投稿菜品 #'+r.meal_id,r.status);el.append(element('p','★'.repeat(r.rating)+' · '+when(r.created_at),'muted'),element('p',r.content||'已为这道菜打分','content'));
 if(r.report_count)el.append(element('p','收到 '+r.report_count+' 次举报：'+(r.report_reasons||'').split(',').map(s=>({spam:'广告刷屏',abuse:'攻击辱骂',irrelevant:'与菜品无关',other:'其他问题'}[s]||s)).join('、'),'reported'));
 if(r.moderation_note)el.append(element('p','审核说明：'+r.moderation_note,'muted'));
 const note=noteField(el,'隐藏时请填写原因');const actions=element('div',undefined,'actions');
 async function change(status){if(status==='hidden'&&!note.value.trim())throw Error('请先填写隐藏原因');await api('/admin/reviews','PATCH',{id:r.id,status,note:note.value});message(status==='hidden'?'点评已隐藏，评分统计已更新':'点评已公开，评分统计已更新');await load()}
 if(r.status!=='hidden')actions.append(button('隐藏点评',()=>change('hidden')));if(r.status!=='visible')actions.append(button(r.status==='pending'?'审核通过并公开':'恢复公开',()=>change('visible'),true));el.append(actions);list.append(el)}
 if(!data.reviews.length)list.append(element('p','暂无符合条件的点评'));$('#page-info').textContent='共 '+total+' 条 · 第 '+(offset/50+1)+' 页';$('#prev').disabled=offset===0;$('#next').disabled=offset+50>=total;
 }else{
 const data=await api('/admin/backups');if(version!==requestVersion)return;$('#backup-policy').textContent=data.policy;const list=$('#backup-list');list.replaceChildren();for(const b of data.backups){const el=element('article');el.append(element('h3',when(b.createdAt)),element('p',({manual:'手动备份',daily:'自动备份','before-moderation':'点评处理前备份',migration:'迁移备份'})[b.kind]||'数据备份','muted'),element('p',b.reviews+' 条点评 · '+b.dishes+' 道投稿菜品 · '+Math.max(1,Math.round(b.size/1024))+' KB'));
 const actions=element('div',undefined,'actions');actions.append(button('下载备份',async()=>{const snapshot=await api('/admin/backups?'+new URLSearchParams({key:b.key}));const url=URL.createObjectURL(new Blob([JSON.stringify(snapshot,null,2)],{type:'application/json'}));const a=element('a');a.href=url;a.download='fandian-backup-'+b.createdAt.slice(0,10)+'.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000)}),button('校验完整性',async()=>{const data=await api('/admin/backups','POST',{action:'verify',key:b.key});message('校验通过：'+data.reviews+' 条点评、'+data.dishes+' 道投稿菜品。')}));el.append(actions);list.append(el)}if(!data.backups.length)list.append(element('p','还没有备份，点击“立即备份”保存第一份。'));
 }}
function renderDishes(){const list=$('#dish-list');list.replaceChildren();const rows=dishes.filter(d=>d.status===$('#dish-status').value);for(const d of rows){const el=card(d.name+' · ¥'+(d.price_cents/100).toFixed(2),d.status);el.append(element('p',d.hall+' · '+d.location),element('p',d.category+' · '+d.taste+' · '+(d.role==='staff'?'窗口人员投稿':'同学投稿')+' · '+when(d.created_at),'muted'),element('p','上架日期：'+(d.launched_on||'未填写'),'muted'),element('p',d.notes||'未填写补充说明','content'));
 if(d.status==='pending'){const note=noteField(el,'未通过时，请说明需要补充或修改的信息');const actions=element('div',undefined,'actions');async function change(status){if(status==='rejected'&&!note.value.trim())throw Error('请先填写未通过原因');await api('/admin/dishes','PATCH',{id:d.id,status,note:note.value});message(status==='approved'?'审核通过，菜品已公开发布':'已退回，投稿人可查看原因');await load()}actions.append(button('通过并发布',()=>change('approved'),true),button('不通过',()=>change('rejected')));el.append(actions)}else el.append(element('p','审核说明：'+(d.review_note||'无'),'muted'));list.append(el)}if(!rows.length)list.append(element('p','暂无'+labels[$('#dish-status').value]+'的投稿'))}
$('#login-form').onsubmit=e=>{e.preventDefault();perform(async()=>{await signIn($('#email').value.trim(),$('#password').value);$('#password').value='';message('登录成功');await loggedIn()})};
$('#logout').onclick=()=>perform(async()=>{await signOut();showLogin();message('已退出登录')});
document.querySelectorAll('[data-tab]').forEach(b=>b.onclick=()=>perform(async()=>{tab=b.dataset.tab;for(const name of ['dishes','reviews','backups'])$('#'+name).hidden=name!==tab;document.querySelectorAll('[data-tab]').forEach(x=>x.classList.toggle('selected',x===b));message('');await load()}));
$('#dish-status').onchange=renderDishes;$('#refresh-dishes').onclick=()=>perform(load);$('#review-status').onchange=()=>{offset=0;perform(load)};$('#review-search').onsubmit=e=>{e.preventDefault();offset=0;perform(load)};$('#prev').onclick=()=>{offset=Math.max(0,offset-50);perform(load)};$('#next').onclick=()=>{offset+=50;perform(load)};$('#refresh-backups').onclick=()=>perform(load);$('#create-backup').onclick=()=>perform(async()=>{await api('/admin/backups','POST',{action:'create'});message('备份已保存，可下载到自己的电脑。');await load()});
await perform(async()=>{if(await restore())await loggedIn();else showLogin()});
