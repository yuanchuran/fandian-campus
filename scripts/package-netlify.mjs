import {cp,mkdir,writeFile} from 'node:fs/promises';
import path from 'node:path';
const output=process.argv[2];if(!output||!path.isAbsolute(output))throw Error('Pass an absolute empty release directory');
await mkdir(output,{recursive:true});await cp('web',output,{recursive:true});
await writeFile(path.join(output,'netlify.toml'),'"$schema" = "https://open-api.netlify.com/netlify.schema.json"\n[build]\n  publish = "."\n  command = ""\n');
console.log('Prepared standalone static release:',output);
