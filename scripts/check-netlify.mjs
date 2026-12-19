import {readFileSync,existsSync} from 'node:fs';
import assert from 'node:assert/strict';
const html=readFileSync('web/index.html','utf8');
assert(html.includes("const REVIEWS_API='/api/reviews';"),'Frontend must use the same-origin backend');
assert(!html.includes('chatgpt.site'),'Frontend must not depend on the old backend');
for(const file of ['web/admin/index.html','web/admin/admin.js','web/admin/session.js','web/admin/admin.css','web/_redirects','web/_headers'])assert(existsSync(file),'Missing '+file);
assert(readFileSync('web/_redirects','utf8').includes('/functions/v1/fandian-api/:splat 200!'));
console.log('Netlify static package checked. No framework build needed.');
