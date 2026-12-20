import {readFileSync,existsSync} from 'node:fs';
import assert from 'node:assert/strict';
const html=readFileSync('web/index.html','utf8'),app=readFileSync('web/assets/app.js','utf8');
assert(app.includes("const REVIEWS_API='/api/reviews';"),'Frontend must use the same-origin backend');
assert(!html.includes('chatgpt.site')&&!app.includes('chatgpt.site'),'Frontend must not depend on the old backend');
for(const file of ['web/assets/image-upload.js','web/assets/review-gallery.js','web/assets/review-photo-editor.js','web/assets/review-photos.css','web/assets/submission-photos.js','web/assets/submission-photos.css','web/admin/submission-photos.js','web/assets/review-experience.js','web/assets/review-experience.css','web/assets/user-account.js','web/assets/user-account.css','web/assets/campus-map.js','web/assets/campus-map.css','web/assets/app.js','web/assets/operations.css','web/admin/menu.js','web/admin/security.js','web/admin/index.html','web/admin/admin.js','web/admin/session.js','web/admin/admin.css','web/_redirects','web/_headers'])assert(existsSync(file),'Missing '+file);
assert(readFileSync('web/_redirects','utf8').includes('/functions/v1/fandian-api/:splat 200!'));
console.log('Netlify static package checked. No framework build needed.');
