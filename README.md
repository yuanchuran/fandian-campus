# 饭点 · 校园食堂指南

正式网址：https://luminous-pasca-641fe4.netlify.app/ ，后台为 `/admin/`。前端由原 Netlify 项目托管，业务数据由所有者账户下的 Supabase 保存，日常运营不依赖 ChatGPT 订阅。

**本分支为待确认的预览候选版本，尚未发布。不要直接推送到会自动部署的生产分支。** 正式网址、原页面风格、访客收藏键及已有业务记录保留。

## 独立预览

需要 Node.js 22.13 以上（推荐 24）。

```sh
npm ci
npm run dev
```

打开 `http://localhost:3000/`，后台为 `/admin/`。预览使用本地 PostgreSQL（PGlite）、模拟 Auth 和本地图片存储；所有后端外部请求均被阻止，不读取生产服务密钥。后台点击“进入预览后台”，不要输入真实密码。双重验证演示码为 `202020`。

可把经过授权的旧版数据导出放入 `preview/data/source.json`（Git 忽略）后首次启动；不提供时使用原 12 道菜和空点评。`preview/data/postgres` 是预览自己的持久数据库。调整候选结构后需要停止服务并归档这个本地数据库再初始化，不能对生产库执行清空。设置 `FANDIAN_PREVIEW_REQUIRE_MFA=1` 可演示首次登录强制绑定验证器。

## 候选版本行为

- 菜品由数据库维护，后台支持新增、改价、编辑、图片上传、上下架和投稿审核。下架保留历史；并发编辑检查版本。
- 评分只统计真实公开点评，同一访客同一菜品以最新评分计一次；保留全部点评历史。精确匹配的旧测试点评仅隐藏，不删除。
- 列表优先读取评分摘要，详情按需读取点评；取消定时全量轮询。图片独立缓存。
- 校园地图为模拟示意，三座食堂支持收藏分布、菜品详情、手动打卡点亮及撤销；打卡和收藏保存在当前浏览器，不依赖地图服务或 GPS，不跨设备同步。未识别的食堂名称暂不映射，真实校区可后续配置坐标。
- 排队反馈跨浏览器共享，十分钟过期；未核实的路程、营业时间标明待确认，后台可核实。
- 管理员身份由真实 Auth 用户、已确认邮箱和绑定 ID 校验，生产候选版本要求 MFA。支持找回密码、绑定和移除验证器。
- 业务写入仅排队备份，私有 Storage 保存压缩快照和图片副本；保留最近 30 份对象快照，旧数据库备份继续保留。失败记录重试，不因全库备份阻塞投稿或点评。

`db/supabase-schema.sql` 是旧版基础结构；`db/changes/release-candidate.sql` 是尚未应用的候选更新。`npm run db:prepare` 从可读源生成候选 SQL。生产应用前必须按 [发布检查单](docs/release-preview.md) 复核。`schema-only.sql` 用于新空项目恢复，不含种子菜单。

## 验证

```sh
npm test
npm run build
npm run test:browser
# 开发预览运行时，另外验证地图交互
npm run test:map
```

浏览器测试使用 `/usr/bin/chromium` 或 `CHROMIUM_PATH` 指定的 Chromium；测试启动独立端口 4173 和临时数据库。覆盖移动布局、真实评分、投稿/点评业务 SQL、共享排队、菜单上下架、图片、MFA、备份和实际空库恢复。`work/` 下测试数据不提交。

## 备份和恢复

同一 Supabase 项目的私有备份不是独立灾难恢复。后台可下载 JSON；独立导出工具还会保存上传图片和校验清单：

```sh
node scripts/offsite-backup.mjs /path/to/independent-storage
node scripts/restore-supabase-backup.mjs backup.json new-database.sql
```

独立导出从进程环境读取 `FANDIAN_ADMIN_TOKEN`（通过 MFA 的有效会话）和可选 `FANDIAN_SITE_ORIGIN`；不要把 token 写入命令、仓库或公开服务器。定时执行需处理会话过期和失败告警，本次没有创建外部存储或定时任务。

恢复 SQL 只允许空业务库，保留记录编号、历史状态和审核记录。先在新项目安装基础结构及 `schema-only.sql`，再复核、导入 SQL。`scripts/restore-offsite-media.mjs` 单独验证并向明确指定的新项目恢复图片，拒绝当前生产项目。Auth 用户、密码和密钥不在业务备份中，需另外配置。静态原菜单图片随代码保存。

## 安全和费用

数据库 RLS 开启，浏览器角色没有业务表及内部 RPC 权限；仅 Edge Function 的服务端角色访问。管理员接口逐次验证授权和 MFA，服务密钥不进入前端。匿名访客标识用于点评归属与基础限流，不等同于实名账号，也不能防住所有多设备恶意请求。

按用户要求维持 Supabase 免费套餐；没有升级或开启付费服务。Supabase“泄露密码保护”仅 Pro 及以上支持，免费方案无法启用；候选版采用至少 12 位字母加数字密码和强制 MFA。流量、存储、休眠和运行额度仍以账号套餐为准。

生产项目 `oqajwwktmpgxajzwgqas`；原 Netlify 项目 `526e7b9b-c2d8-4617-b33e-cf575fd25f69`，发布目录 `web`。`app/`、`lib/`、`drizzle/`、旧 Worker 和 `legacy/` 留作历史档案，不是预览入口。旧 Site 的兼容转发和旧数据库保留。
