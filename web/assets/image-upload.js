/* Bounded uploads with cancellation and real byte progress, shared by both forms. */
window.uploadFandianImage=({endpoint,file,headers={},signal,onProgress,timeout=30000})=>new Promise((resolve,reject)=>{
 const xhr=new XMLHttpRequest();let done=false;
 const finish=(error,value)=>{if(done)return;done=true;signal?.removeEventListener('abort',abort);error?reject(error):resolve(value)};
 const abort=()=>{xhr.abort();finish(new DOMException('已取消上传，图片仍保留，可重试或移除','AbortError'))};
 if(signal?.aborted){abort();return}
 xhr.open('POST',endpoint);xhr.timeout=timeout;for(const [key,value]of Object.entries(headers))xhr.setRequestHeader(key,value);xhr.setRequestHeader('Content-Type',file.type);
 xhr.upload.onprogress=e=>{if(e.lengthComputable)onProgress?.(Math.min(99,Math.round(e.loaded/e.total*100)))};
 xhr.onload=()=>{let value;try{value=JSON.parse(xhr.responseText)}catch{finish(Error('上传响应异常，图片已保留，请重试'));return}if(xhr.status<200||xhr.status>=300){finish(Object.assign(Error(value.error||'图片上传失败，请重试'),{status:xhr.status}));return}onProgress?.(100);finish(null,value)};
 xhr.onerror=()=>finish(Error('网络连接失败，图片已保留，请重试'));
 xhr.ontimeout=()=>finish(Object.assign(Error('上传超时，图片已保留，可重试或移除'),{name:'TimeoutError'}));
 xhr.onabort=()=>finish(new DOMException('已取消上传，图片仍保留，可重试或移除','AbortError'));
 signal?.addEventListener('abort',abort,{once:true});xhr.send(file);
});
(()=>{const cache=new Map();window.fandianPhotoUsage={remember(scope,value){cache.set(scope,{until:Date.now()+30000,value:Promise.resolve(value)})},async read(scope,headers){const old=cache.get(scope);if(old&&old.until>Date.now())return old.value;const value=fetch('/api/photo-usage',{headers,cache:'no-store',signal:AbortSignal.timeout(10000)}).then(async r=>{if(!r.ok)throw Error('用量暂不可用');return r.json()});cache.set(scope,{until:Date.now()+30000,value});try{return await value}catch(e){if(cache.get(scope)?.value===value)cache.delete(scope);throw e}}}})();
