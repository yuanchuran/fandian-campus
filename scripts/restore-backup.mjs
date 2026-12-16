import {readFileSync,existsSync,openSync,closeSync} from 'node:fs';
import {createHash} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
const [source,target]=process.argv.slice(2);
if(!source||!target)throw Error('Usage: node scripts/restore-backup.mjs backup.json restored.sqlite');
if(existsSync(target))throw Error('Target exists. Choose a new filename; existing databases are never overwritten.');
const snapshot=JSON.parse(readFileSync(source,'utf8'));const{checksum,...body}=snapshot;
if(snapshot.format!=='fandian-backup-v1'||createHash('sha256').update(JSON.stringify(body)).digest('hex')!==checksum)throw Error('Backup integrity check failed.');
for(const item of snapshot.schema){const sql=item.sql.trim().replace(/;\s*$/,'');if(!/^CREATE\s+(TABLE|(?:UNIQUE\s+)?INDEX)\b/i.test(sql)||sql.includes(';'))throw Error('Unsupported schema statement');}
const quote=s=>'"'+s.replaceAll('"','""')+'"';
closeSync(openSync(target,'wx',0o600));const db=new DatabaseSync(target);
try{db.exec('BEGIN');for(const item of snapshot.schema.filter(s=>s.type==='table'))db.exec(item.sql);for(const [table,rows] of Object.entries(snapshot.tables)){for(const row of rows){const keys=Object.keys(row);db.prepare('INSERT INTO '+quote(table)+' ('+keys.map(quote).join(',')+') VALUES ('+keys.map(()=>'?').join(',')+')').run(...keys.map(k=>row[k]));}}for(const item of snapshot.schema.filter(s=>s.type==='index'))db.exec(item.sql);db.exec('COMMIT');const integrity=db.prepare('PRAGMA integrity_check').get();if(integrity.integrity_check!=='ok')throw Error('Restored database integrity check failed');console.log('Restored and verified:',target,'reviews:',db.prepare('SELECT COUNT(*) AS n FROM reviews').get().n,'dishes:',db.prepare('SELECT COUNT(*) AS n FROM dishes').get().n)}catch(error){try{db.exec('ROLLBACK')}catch{}throw error}finally{db.close()}
