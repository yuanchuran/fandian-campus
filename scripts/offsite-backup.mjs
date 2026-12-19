// Run from an independent trusted computer/storage location, not a public server.
// Tokens come from the process environment; never pass credentials as CLI arguments.
import {writeFile,rename,mkdir,open,unlink} from 'node:fs/promises';import {createHash} from 'node:crypto';import path from 'node:path';
const directory=process.argv[2],token=process.env.FANDIAN_ADMIN_TOKEN,origin=process.env.FANDIAN_SITE_ORIGIN||'https://luminous-pasca-641fe4.netlify.app';
if(!directory||!token)throw Error('Set FANDIAN_ADMIN_TOKEN privately and pass an independent backup directory.');
const url=new URL(origin);if(url.protocol!=='https:'&&url.hostname!=='127.0.0.1')throw Error('Backup source must use HTTPS');
const response=await fetch(new URL('/api/admin/backup-snapshot',url),{headers:{Authorization:'Bearer '+token},signal:AbortSignal.timeout(60000)});if(!response.ok)throw Error('Backup download failed: '+response.status+' (expired sessions must be renewed; failures are not treated as success)');
const snapshot=await response.json(),{checksum,...body}=snapshot;if(createHash('sha256').update(JSON.stringify(body)).digest('hex')!==checksum)throw Error('Backup checksum mismatch');
await mkdir(directory,{recursive:true,mode:0o700});
// Archive uploaded photos independently as well as JSON records. Source paths are
// restricted to this site's public media routes; no arbitrary URL is fetched.
const media=[];const photos=[...new Set((body.tables.menu_items||[]).map(m=>m.photo_path).filter(p=>typeof p==='string'&&p.startsWith('/media/menu-photos/')))];
for(const photo of photos){if(!/^\/media\/menu-photos\/[a-zA-Z0-9.-]+\.(png|jpg|jpeg|webp)$/.test(photo))throw Error('Invalid photo reference');const r=await fetch(new URL(photo,url),{signal:AbortSignal.timeout(30000)});if(!r.ok)throw Error('Photo archive failed: '+r.status);const bytes=Buffer.from(await r.arrayBuffer());const hash=createHash('sha256').update(bytes).digest('hex');const name=photo.split('/').at(-1);const subdir=path.join(directory,'media');await mkdir(subdir,{recursive:true,mode:0o700});await writeFile(path.join(subdir,name),bytes,{mode:0o600});media.push({source:photo,file:'media/'+name,sha256:hash,bytes:bytes.length})}
const filename=path.resolve(directory,'fandian-'+body.createdAt.replace(/[^a-zA-Z0-9-]/g,'-')+'-'+checksum.slice(0,12)+'.json');const temporary=filename+'.partial';
const f=await open(temporary,'wx',0o600);try{await f.writeFile(JSON.stringify(snapshot,null,2));await f.sync()}finally{await f.close()}
try{await rename(temporary,filename)}catch(e){await unlink(temporary).catch(()=>{});throw e}
const manifest={snapshot:path.basename(filename),snapshotChecksum:checksum,media};await writeFile(filename+'.manifest.json',JSON.stringify(manifest,null,2),{flag:'wx',mode:0o600});console.log('Verified independent backup and photo manifest saved:',filename,'photos:',media.length);
