// Compatibility bridge for browser tabs opened before the Supabase cutover.
// The old database and bucket stay attached for independent recovery only.
const target='https://oqajwwktmpgxajzwgqas.supabase.co/functions/v1/fandian-api';
const website='https://luminous-pasca-641fe4.netlify.app';
export default {
 async fetch(request){
  const url=new URL(request.url);
  if(/^\/api\/(reviews|dishes|reports)(\/|$)/.test(url.pathname)){
   const upstream=target+url.pathname.slice(4)+url.search;
   const headers=new Headers(request.headers);headers.delete('host');headers.delete('cookie');headers.delete('authorization');
   // Supabase's gateway will append its observed proxy address. No raw IP is stored.
   const response=await fetch(new Request(upstream,{method:request.method,headers,body:['GET','HEAD'].includes(request.method)?undefined:request.body,redirect:'manual'}));
   return response;
  }
  return Response.redirect(website+(url.pathname.startsWith('/admin')?'/admin/':'/'),302);
 }
};
