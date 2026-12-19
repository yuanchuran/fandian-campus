export const ORIGIN='https://luminous-pasca-641fe4.netlify.app';
export const validId=s=>typeof s==='string'&&/^[a-zA-Z0-9_-]{20,100}$/.test(s);
export function allowedOrigin(s){return s===ORIGIN||s==='https://fandian-campus-2026.enthusiasticcrane256.chatgpt.site'||s==='http://127.0.0.1:4173'}
export function moderationReason(text){if((text.match(/https?:\/\//gi)||[]).length>=3)return '包含多个外部链接';if(/(.)\1{19,}/u.test(text))return '大量重复内容';if(/微信|加群|QQ/i.test(text)&&/返利|刷单|赚钱|代刷/.test(text))return '疑似推广广告';return ''}
export function dishIdentity(name,hall,location){return [name,hall,location].map(s=>s.normalize('NFKC').toLowerCase().replace(/号/g,'').replace(/[^\p{L}\p{N}]/gu,'').replace(/\d+/g,n=>String(Number(n)))).join('|')}
export function todayShanghai(){return new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Shanghai',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date())}
export function validDate(s,today=todayShanghai()){return !s||(typeof s==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(s)&&!Number.isNaN(Date.parse(s))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s&&s<=today)}
export function validate(method,path,b){
 if(!b||typeof b!=='object'||Array.isArray(b))return '提交格式不正确';
 if(method==='POST'&&path==='reviews'){
  if(!validId(b.id)||!Number.isSafeInteger(b.mealId)||b.mealId<1||(b.mealId>12&&b.mealId<1001)||b.mealId>2147483647||!Number.isInteger(b.rating)||b.rating<1||b.rating>5||typeof b.text!=='string')return '请检查菜品和评分';
 }else if(method==='POST'&&path==='dishes'){
  if(!validId(b.id)||typeof b.name!=='string'||!b.name.trim()||b.name.length>120||!Number.isFinite(b.price)||b.price<0||b.price>10000||!['一食堂','二食堂','三食堂'].includes(b.hall)||typeof b.location!=='string'||!b.location.trim()||b.location.length>120||!['米饭','面食','清淡','小吃'].includes(b.category)||!['清淡','香辣','酸甜','口味适中'].includes(b.taste)||!['student','staff'].includes(b.role)||typeof b.notes!=='string')return '请填写菜名、价格、食堂和窗口位置';
  if(!validDate(b.launchedOn))return '上架日期应为今天或之前；不确定可以留空';
 }else if(method==='POST'&&path==='reports'){
  if(!validId(b.reviewId)||!['spam','abuse','irrelevant','other'].includes(b.reason))return '请选择举报原因';
 }else if(method==='DELETE'&&path==='reviews'){
  if(!validId(b.id))return '请求不正确';
 }else if(method==='DELETE'&&path==='dishes'){
  if(!Number.isInteger(b.id)||b.id<1001||b.id>2147483647)return '请求不正确';
 }else if(method==='PATCH'&&path==='admin/reviews'){
  if(!validId(b.id)||!['visible','hidden'].includes(b.status)||typeof b.note!=='string')return '审核内容不正确';
  if(b.status==='hidden'&&!b.note.trim())return '请填写隐藏原因';
 }else if(method==='PATCH'&&path==='admin/dishes'){
  if(!Number.isInteger(b.id)||b.id<1||b.id>2147482647||!['approved','rejected'].includes(b.status)||typeof b.note!=='string')return '请检查审核内容';
  if(b.status==='rejected'&&!b.note.trim())return '请填写未通过原因';
 }else if(method==='POST'&&path==='admin/backups'){
  if(!['create','verify'].includes(b.action)||(b.action==='verify'&&(typeof b.key!=='string'||b.key.length>200)))return '请选择正确的备份操作';
 }
 return null;
}
export const routes=new Set(['GET reviews','POST reviews','DELETE reviews','GET dishes','POST dishes','DELETE dishes','POST reports','GET admin/session','GET admin/dishes','PATCH admin/dishes','GET admin/reviews','PATCH admin/reviews','GET admin/backups','POST admin/backups']);
