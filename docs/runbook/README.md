# REA 操作手册（Runbook）

面向「要把 REA 编译出来、用起来、接进 agent」的人。与 [docs/adrian/sourceReader/](../adrian/sourceReader/README.md) 的分工：那边讲**代码怎么实现**（源码走读、函数级细节），这边讲**怎么操作**（命令、选项、报错、排障、验证）。

基准：rea-agents **7.0.0**，提交 `ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be`。每篇的锚点都是**绝对行号**，逐条核对当前工作区源码或仓库内 golden fixture。

## 目录

| 篇 | 内容 | 什么时候看 |
|---|---|---|
| [01-编译与构建.md](01-编译与构建.md) | 工具链钉定（`.nvmrc` / `engines.node` / `packageManager`）、`npm ci` → `build:cached` / `build:direct` 两条路径、`compile` 的六个阶段、Turbo 任务图与缓存键、生成物归属（哪些被 git-ignore）、非 TypeScript 组件（Windows native addon / bridge Python·Java·Swift / 子模块）、`docs:check` 与文档登记、常见构建故障 | 第一次从源码跑起来；构建报错；改了契约/锁文件后不知道该跑哪条命令 |
| [02-CLI使用.md](02-CLI使用.md) | 入口分发（`scripts/rea.mjs` → 四类 entry）、命令从哪来、安装与调用形态、逐字可复制的真实调用、全局 flag 逐个讲清、argv 语义、Evidence 分层取回、退出码表、报错文案对照、shell 补全、排障速查 | 在终端里用 REA；写脚本；看不懂退出码或报错 |
| [03-MCP使用.md](03-MCP使用.md) | stdio 与 streamable HTTP、`rea mcp add` / `rea setup` 注册、各客户端被写的配置文件、会话与生命周期（`open_binary`/`close_binary`）、Evidence 语义、运行期可调（设置工具 / 工具家族 / hot-cold 目录 / schema 体积）、`rea doctor` 与 `rea mcp doctor`、环境变量全表、按客户端的排障表 | 把 REA 接进某个 agent/IDE；客户端连不上；工具太多或目录帧太大 |

## 上手最短路径

```bash
# 用（首选，不需要源码）
npx rea-agents setup            # 之后更新：npx rea-agents@latest setup

# 一次性用，不安装
npx -y rea-agents@latest inspect-artifact /absolute/path/to/archive.zip --json

# 从源码构建后跑 CLI
npm ci && npm run build:cached
node scripts/rea.mjs inspect-artifact /absolute/path/to/archive.zip --json

# 起 MCP server
node scripts/rea.mjs mcp                    # stdio
node scripts/rea.mjs mcp --http --port 8765 # streamable HTTP

# 自检
node scripts/rea.mjs doctor --json
node scripts/rea.mjs mcp doctor --json
```

⚠️ 仓库根目录内不要跑 `npx rea-agents …`：包名相同会让 npm 选中这个 checkout 本身（`docs/getting-started/installation.md:717-723`）。

## 本篇系列遵循的约定

1. **命令串与报错文案逐字取自源码或仓库文档**，不重述、不美化；给结论时同时给 `文件:行号`。
2. **不写工具数量**。`docs:check` 会拒绝 living prose 里出现 ≥10 的字面工具计数（`scripts/lib/docs-facts.mjs:109-160`），清单权威出处是 `rea <command> --schema --json`、`tests/fixtures/cli-parity/help-root.txt` 与生成物 `docs/public/product-catalog.json`（后两者被 Git 跟踪；product-catalog 与 `skills/` 都是 git-ignore 的生成物——`.gitignore:72-75`——全新检出里要先 `npm run docs:generate` 才会出现）。
3. **不写 flag 白名单以外的 flag**。全局 flag 只有一组（见 02 篇 §5）；`--view` 之类是 JSON 载荷对象，不是 CLI flag。
4. **本目录不在 VitePress 导航里**，与既有的 `docs/adrian/` 同样处理：`docs/.vitepress/documentation.ts`（752 行，`documentationSections` 在 :9）只登记面向公众的 guide，`docs/.vitepress/config.ts:81` 的 `srcExclude` 只排除 `readme/**`——所以本目录仍会被 `docs:build` 生成成页面，只是不在 sidebar。`scripts/verify-documentation-routes.mjs` 校验 66 条公开路由基线（`:8-27`，数量断言在 `:27`）并遍历 `docs/.vitepress/dist` 全部 HTML（`:45` 起），不要求每篇 .md 都在导航里。要把某篇并入站点导航，需同时改 `documentationSections` 与人读目录 `docs/README.md`（口径：`docs/development/documentation.md:38-45`），之后跑 `npm run docs:build && npm run verify:docs:routes`。
5. **本目录受文档门禁约束**：`scripts/lib/docs-facts.mjs` 的 `LIVING_PROSE_ROOTS` 含 `docs`（`:98-105`），例外只有 `docs/releases|verification|.vitepress/dist`（`:106`）。因此这里禁止出现 ≥10 的字面工具计数（`:149-162`），也禁止写 flag 白名单以外的 flag。
6. **本目录是给人看的成品文档**，不是生成物：不由任何脚本生成，也不被 `docs:check` 的生成文件检查覆盖。改代码不会自动改这里。台账：[docs/agent/memory/2026-12/2026-12-13-runbook-compile-use.md](../agent/memory/2026-12/2026-12-13-runbook-compile-use.md)。

## 维护

- 版本升级后优先核对：`package.json` 的 scripts 与 `engines`、`turbo.json` 任务表、`src/cliBuiltinArguments.ts` 的分类函数、`src/config/mcpHttpEndpoint.ts` 常量、`src/application/SupportedClients.ts` 的客户端表、`docs/getting-started/cli.md` 与 `installation.md` 的章节行号。
- 三篇的行号都是「HEAD + 相关未提交改动」的快照；换分支前先 `git status` 确认基线（别用 `git show HEAD:<file>` 在有未提交改动时取假基线）。
- 未解决项：本手册没写「每个命令逐一的一句话用途」（数量会随版本变），要全量清单请跑 `rea --help` 或生成 `docs/public/product-catalog.json`。
