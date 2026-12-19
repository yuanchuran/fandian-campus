# 饭点 · 校园食堂指南

网站：https://luminous-pasca-641fe4.netlify.app/

运营后台：https://luminous-pasca-641fe4.netlify.app/admin/

现用后端为项目所有者账户下的 Supabase（PostgreSQL、Auth、Edge Functions）；前端继续由原 Netlify 项目发布。日常访问和后台管理不依赖 ChatGPT 登录或订阅。

## 运营

管理员使用 Supabase Auth 中单独创建的邮箱密码账号登录网站后台。Supabase 控制台账号与网站管理员账号不是同一个登录系统。服务端使用 `admin_accounts` 中的已确认邮箱及绑定用户 ID 逐次授权，不使用可由用户修改的 metadata 判断管理权限。

- **菜品投稿**：待审核、已发布、未通过；核对菜名、价格、窗口后通过发布，拒绝必须填写原因。
- **点评管理**：按状态、举报或内容筛选；隐藏必须填写原因，支持恢复公开；公开评分随状态更新。
- **数据备份**：手动备份、下载、校验；有成功内容写入的日期自动生成一次备份，隐藏/恢复点评前另存一份。不是固定时间每日任务。

备份保存在同一 Supabase 数据库内的私有 `backups` 表，保留最近 100 份。它不是独立灾难恢复服务，请定期下载到自己控制的其他存储。JSON 备份包含点评、投稿、举报、审计记录及完整性校验；不包含管理员密码、Auth 账号、密钥或限流计数。旧 R2 备份和 D1 数据库仍保留在原 Site 中。

## 当前代码

- `web/index.html`：现有前端，图片内嵌；仅将业务 API 改为同源 `/api/*`，保留原 localStorage 键、访客标识、收藏和页面行为。
- `web/admin/`：独立管理员登录和运营后台，服务端验证权限；用户内容通过 `textContent` 渲染。
- `web/_redirects`、`web/_headers`：原 Netlify 站点的 Supabase API 转发与静态安全标头。
- `supabase/functions/fandian-api/`：服务端接口和请求校验；公开访客接口允许匿名，管理接口逐次验证 Supabase Auth token 和管理员表。
- `db/supabase-schema.sql`：新建空 PostgreSQL 项目的完整业务结构及事务函数。已经存在的项目应使用新增迁移，不能重复执行建表 SQL。
- `scripts/import-d1-supabase.mjs`：完整 D1 导出的字段校验、幂等导入 SQL 生成及逐行一致性检查。
- `scripts/restore-supabase-backup.mjs`：校验新备份并生成只能在空数据库中运行的恢复 SQL，不会自动连接或覆盖生产库。
- `worker/migration-proxy.js`：已部署在旧 Site 上的兼容转发，旧数据库和备份绑定保留。
- `app/`、`lib/`、`drizzle/`、`worker/index.ts`：保留的旧 Sites/D1 实现，作为迁移前源码档案；不是现用后端。

Supabase 项目：`oqajwwktmpgxajzwgqas`。数据库表启用 RLS，并撤销 `anon`/`authenticated` 的表及内部函数权限；只有服务端 `service_role` 通过接口访问。前端 publishable key 是公开标识，不能授予管理权限。`service_role` 仅从 Supabase 托管函数的内置环境变量读取，绝不能提交到源码或前端。

## 防刷

服务端执行：点评每 15 秒一次、每小时 20 次；投稿每分钟一次、每天 10 次；举报每分钟 3 次、每天 20 次。另有来源地址摘要限流，不保存原始 IP。设备标识不是账号认证，这些是基础防刷，不能防止全部代理、多设备或恶意来源行为。编号重试、重复点评和重复举报会去重。

## 检查与发布

现用静态前端和无外部依赖的 Edge Function 不需要构建 Next.js。

```sh
node scripts/check-netlify.mjs
node tests/frontend.cjs
node tests/supabase-validation.mjs
```

数据库回归：通过受权的 SQL 工具执行 `tests/supabase-operations.sql`。它使用事务并回滚所有测试行，不删除真实业务数据。

Netlify 原项目 ID：`526e7b9b-c2d8-4617-b33e-cf575fd25f69`。发布 `web` 目录，保留该项目，不能新建站点替换域名。`netlify.toml` 声明静态检查命令，`scripts/package-netlify.mjs <绝对输出目录>` 可生成不含旧框架依赖的独立发布包。

Supabase Edge Function 名称为 `fandian-api`，发布目录内的 `index.ts`、`validation.mjs`、`deno.json` 一起上传。`verify_jwt=false` 是为匿名访客接口设置；后台请求依然必须通过函数内部的真实用户校验。不得删除该权限校验。

## 数据恢复与迁移记录

迁移保留原记录编号、毫秒时间戳、评分、内容、投稿审核状态及访客摘要。`migration_receipts` 保存导入批次摘要与记录数量，生产数据文件不进入 GitHub。

切换前打开的旧页面通过原 Sites 站点上的兼容转发 Worker 继续访问新后端；旧 D1 库不再承担业务写入。旧 Site 如需停用，应先确认不再有旧页面使用，不能把它的源码重新部署为旧写入服务。

从 Supabase 备份恢复到**新空项目**：先部署业务结构，再运行：

```sh
node scripts/restore-supabase-backup.mjs backup.json new-database.sql
```

复核生成的 SQL，并在隔离数据库导入、校验；另行配置管理员、Auth 和 Edge Function 后再安排切换。当前项目不会自动覆盖生产数据库。

## 费用

本次按用户要求使用 Supabase 免费组织，未升级付费套餐。免费方案仍有存储、流量、活跃项目和运行限制；以 Supabase 和 Netlify 账户中的当前套餐说明为准。GitHub 只备份代码，不能替代业务数据备份。
