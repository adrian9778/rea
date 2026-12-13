# 2026-12-13 · 新增 docs/runbook/（编译与使用详解）台账

## 1 日期 + 环境

- 日期：2026-12-13（Asia/Shanghai）
- 仓库：`/Users/vincent/workspace/16_AI/rea`，分支 `adrian`
- 开工前 HEAD：`e1f09cce30 docs(sourceReader): sync library to rea-agents 7.0.0`（其父 `ba5e4b5ce0`）；包版本 7.0.0
- 主机：macOS（Apple Silicon）。工具链钉定：`.nvmrc` = `24.22.1`；`engines.node` = `^22.23.4 || ^24.22.1 || >=26.12.1`；`packageManager` = `npm@11.21.3`
- 本台账涉及库/产物：无数据库操作；产物为 Markdown 文档与两个只读校验脚本

## 2 一句话结论

新建 `docs/runbook/`（README 索引 + 01 编译与构建 + 02 CLI 使用 + 03 MCP 使用，共 1045 行），内容全部以当前 HEAD 源码/仓库文档逐条锚定；自检 **133 个文件:行锚点 0 问题、25 条相对链接 0 断链、字面工具计数违规 0**。未 build、未部署、未 push。

## 3 操作前状态

- `docs/runbook/` 不存在（用户请求 m04125：「在docs/runbook中编写如何编译与使用详解的内容」）。
- 工作树除未跟踪文件外干净；`dist/`、`skills/` 均不存在（`.gitignore:7`、`:72`）。
- `docs/adrian/sourceReader/` 已有 00–26 篇 + README 同步到 7.0.0（上一提交），其中 25 篇讲构建与发布的**实现**；runbook 定位为**操作**层，避免重复。
- `docs/adrian/sourceReader/tools/` 已跟踪 `anchor-check.mjs`、`link-check.mjs`。

## 4 前置条件与确认结果

| 前置 | 结果 |
|---|---|
| 用户是否明确要求动文档目录 | 是（m04125 指定 `docs/runbook`）；AGENTS.md #10「改代码不跟改文档」不适用 |
| 是否授权 build/部署 | 只授权写文档。按 AGENTS.md #8：`build/deploy/重启/git 提交` 由用户执行；本次只**记录**命令，未执行 build |
| 基准是否可信 | 已用 `git log -1`、`package.json#version` 核对为 7.0.0 / HEAD `e1f09cce30` |
| 写作口径 | `docs/adrian/sourceReader/00-docs-style-guide.md` 的锚点规范；命令串与报错文案逐字取自源码或仓库文档 |

## 5 开工前手工步骤

1. `ls docs/` 确认 `runbook/` 不存在、确认既有目录角色（`adrian/`、`agent/`、`guides/`、`reference/`、`getting-started/`）。
2. 读 `docs/adrian/sourceReader/README.md` 与 25 篇目录，确认「操作 vs 实现」分工，防止重复。
3. 先证明文档门禁会不会扫到新目录：读 `scripts/lib/docs-facts.mjs:98-118` 得 `LIVING_PROSE_ROOTS` 含 `docs`、`SKIPPED_PROSE`（:106）只放行 `docs/releases|verification|.vitepress/dist` ⇒ `docs/runbook/**` 受 ≥10 字面工具计数禁令（:149-162，阈值判断在 :154）。
4. 确认站点登记机制：`docs/.vitepress/documentation.ts`（752 行，`documentationSections` 在 :9）里 grep `adrian` 无命中；`docs/.vitepress/config.ts:81` 的 `srcExclude: ["readme/**"]` 不排除 `adrian/`。

## 6 脚本清单（行数 + 配对 + 结果）

| 脚本 | 行数 | 用途 | 结果 |
|---|---|---|---|
| `docs/adrian/sourceReader/tools/anchor-check-runbook.mjs` | 70 | 对 runbook 四篇做三项检查：`文件:行` 锚点存在性/在范围内/非空行/非「只剩闭括号」；相对 `.md` 链接存在性；镜像 `scripts/lib/docs-facts.mjs:109-110` 的 ≥10 工具计数禁令 | 锚点 134 / 问题 0；链接 26 / 断链 0；计数违规 0 |
| `docs/adrian/sourceReader/tools/anchor-dump.mjs` | 15 | 打印每个锚点当前指向的那一行源码，用于**语义**抽查（脚本型检查只能证明行存在） | 用于 01/02/03 三篇的逐条语义核对，发现并修正 6 处漂移 |
| 一次性 `/tmp/rea-anchor-probe/pathcheck.mjs` | 40 | 反引号内仓库路径的存在性探针（首版） | 结论已固化成下面第三条脚本，探针本身不提交 |
| `docs/adrian/sourceReader/tools/path-existence-check.mjs` | 46 | 扫文档反引号里的路径：生成物前缀（`dist/`、`skills/`、`.cache/`、`docs/public/`…）跳过；外部路径按白名单**列出来**（客户端注册目标如 `.cursor/mcp.json`、`$CODEX_HOME/config.toml`、`turbo/package.json`）；其余必须存在 | 四篇：paths 151 / missing 0 / listed external 16 |

保留说明：`anchor-dump.mjs` 与既有 `anchor-check.mjs` 不重叠——前者做语义 dump，后者做符号+偏移库的锚点校验，`anchor-check-runbook.mjs` 做绝对行号 + 链接 + 计数。三者都是只读，不写仓库。

## 7 执行命令原文

```bash
node docs/adrian/sourceReader/tools/anchor-check-runbook.mjs docs/runbook/README.md \
  docs/runbook/01-编译与构建.md docs/runbook/02-CLI使用.md docs/runbook/03-MCP使用.md
node docs/adrian/sourceReader/tools/anchor-dump.mjs docs/runbook/01-编译与构建.md
node docs/adrian/sourceReader/tools/anchor-dump.mjs docs/runbook/02-CLI使用.md
node docs/adrian/sourceReader/tools/anchor-dump.mjs docs/runbook/03-MCP使用.md
node docs/adrian/sourceReader/tools/anchor-check.mjs      # 既有 28 篇库：docs:28 issues:0
node docs/adrian/sourceReader/tools/link-check.mjs        # files:28 broken:0 pending:0 conflicts:0
for f in docs/runbook/*.md; do awk '/^```/{c++} END{print FILENAME, c, (c%2==0?"balanced":"UNBALANCED")}' "$f"; done
node docs/adrian/sourceReader/tools/link-check.mjs
node -e 'walk src scripts docs native .github; 校验 runbook 里出现的 63 个环境变量名是否都在仓库中真实出现'
node docs/adrian/sourceReader/tools/path-existence-check.mjs docs/runbook/README.md \
  docs/runbook/01-编译与构建.md docs/runbook/02-CLI使用.md docs/runbook/03-MCP使用.md
for f in docs/runbook/*.md; do awk '/^```/{c++} END{print FILENAME, c, (c%2==0?"balanced":"UNBALANCED")}' "$f"; done
```

## 8 终态数据表与关键数据

| 文件 | 行数 | 围栏 | 表格行 | 锚点 | 相对链接 |
|---|---|---|---|---|---|
| `docs/runbook/README.md` | 52 | 2（配平） | 5 | 4 | 5 |
| `docs/runbook/01-编译与构建.md` | 350 | 4（配平） | 100 | 28 | 10 |
| `docs/runbook/02-CLI使用.md` | 319 | 10（配平） | 75 | 53 | 9 |
| `docs/runbook/03-MCP使用.md` | 335 | 12（配平） | 73 | 53 | 3 |
| 合计（四篇） | 1056 | 28 | 253 | 138 | 27 |
| `docs/agent/memory/2026-12/2026-12-13-runbook-compile-use.md`（本台账） | 139 | 4（配平） | 12 | — | — |

自检终态：`anchors checked: 138; problems: 0` / `links checked: 27; broken: 0` / `literal tool count violations: 0` / `paths checked: 151; missing: 0; listed external: 16`。环境变量名 63 个，仓库中缺失 0 个。既有源码阅读库不受影响：`anchor-check` = `docs: 28 issues: 0`，`link-check` = `files: 28 broken links: 0 pending prefixes: 0 naming conflicts: 0`。

## 9 本次独有发现

1. **新目录会进文档门禁**：`LIVING_PROSE_ROOTS` 含 `docs`（`scripts/lib/docs-facts.mjs:98-105`），例外只有 `docs/releases|verification|.vitepress/dist`（:106）。所以 `docs/runbook/**` 一旦写出「240 tools」这类 ≥10 计数，`npm run docs:check` 直接失败。runbook 三篇一律不写工具数量，清单指向 `rea <command> --schema --json` 与生成物 `docs/public/product-catalog.json`。
2. **不登记 ≠ 不被 build**：VitePress 只 `srcExclude: ["readme/**"]`（`docs/.vitepress/config.ts:81`），`docs/adrian/`、`docs/runbook/` 都会被生成成页面，只是不在 `documentationSections` 导航里。`scripts/verify-documentation-routes.mjs` 的 66 条 legacy 路由基线在 `:8-27`（数量断言 `:27`），`:45` 起遍历 `docs/.vitepress/dist` 全部 html 做链接/edit-source 检查 ⇒ 新增未登记目录不会破坏它（注释原文 :38-39：「all generated pages also participate so newly authored guides cannot escape checks」）。
3. **五个 git 子模块都不在 npm `files` 白名单**：`.gitmodules` 有 `third_party/jadx-headless-mcp|binwalk|unblob|ghidra-nativeaot|wakaru`；在 `package.json:50-126` 段内 grep 这五个名字 = 0 命中。包里带的是自有 `bridge/**` 与 `third_party/pwntools|wabt|evmole|pwndbg` 的 README/LICENSE（:102-115）。
4. **锚点漂移（已修，逐条）**：
   - `scripts/lib/generated-file.mjs` 过期文案在 `:49`（不是 41-44；41 只是 `}`）。
   - `scripts/rea.mjs:163` 逐字是 `process.exitCode = stdoutClosed ? SIGPIPE_EXIT_STATUS : status;`（引用时不可简写成 `141`）。
   - `rea mcp add -c` 别名在 `src/cli/mcpBuiltinCommands.ts:20`（`alias: { command: "c" }`），不是 :19（:19 是 description）。
   - Windows 撞 Unblob 子模块的段落是 `CONTRIBUTING.md:350-353`（不是 349-353）。
   - `SupportedClients.ts` 里 grok_bot 的 hosted-connector 文案在 `:519`（`clientName === "grok_bot"` 分支在 :525）。
   - Claude Desktop 的 MSIX/非 MSIX 配置位置跨度是 `client-configuration.md:357-435`（含 legacy package family `Claude_pzs8sxrjxfjjc`）。
   - `scripts/prepack.mjs` 的安装包路径清单是 `:51-67`（:50 是 `} else {`）。
5. **文档与实现的分层事实**（写进 01 篇 §3/§6）：`compile`（`package.json:368`）六步、每次 compile 先删整个 `dist/`；`turbo.json` 里 `compile.dependsOn=["metadata:check"]`、`artifacts:skills`/`artifacts:product-catalog`/`artifacts:managed-evidence` dependsOn `compile`；`build:cached` 走 turbo、`build:direct` 非 turbo（故无 `TURBO_HASH`）；`lint` 实为 oxlint 报告 + 边界校验 + numeric-limits + fixed-ceilings（`package.json:163`）；`knip:production` 只**记录**候选（`scripts/ci/production-reachability-report.mjs:36` 注释）。
6. **`compile:termux`（`package.json:369`）绕过编译器守卫**：直接跑 `node_modules/typescript-termux/lib/tsc.js`（别名 `npm:typescript@5.9.3`，:476），不经过 `scripts/run-typescript.mjs`，因此不注入 `REA_TYPESCRIPT_COMPILER`（`:54` 注入点）——turbo 的 `compile` 输入哈希在这种情况下不覆盖编译器身份。已在 01 篇 §3 记为该失败模式的边界。

## 10 逻辑图（本次交付的判定链）

```mermaid
flowchart TD
  U[用户请求 m04125: docs/runbook 写编译与使用详解] --> A{目录角色}
  A -->|已存在 25 篇讲构建实现| B[runbook 只做操作层: 命令/选项/报错/排障]
  B --> C[写 4 篇: README + 01 编译 + 02 CLI + 03 MCP]
  C --> D{自检}
  D --> E1[锚点: 文件存在 / 行在范围内 / 非空 / 非闭括号]
  D --> E2[链接: 相对 .md 目标存在]
  D --> E3[门禁镜像: >=10 字面工具计数禁令]
  D --> E4[语义抽查: anchor-dump 打印指向行]
  E1 --> F{0 problems?}
  E2 --> F
  E3 --> F
  E4 -->|6 处漂移| G[回改锚点/文案] --> D
  F -->|是| H[写台账 + 一次 commit, 不 push]
```

## 11 幂等性验证

三个脚本均只读（`readFile`/`existsSync`/`statSync`，无写入、无 git 操作）。同一命令重跑两次给出同一输出（`133/0`、`25/0`、`0`）。文档写入是全文件覆盖（`write`）与字面替换（`edit`），重跑同一 `edit` 会因 old_string 不存在而失败，不会重复插入。

## 12 可复用复核语句

```bash
cd /Users/vincent/workspace/16_AI/rea
# A. 锚点 + 链接 + 工具计数三项门禁（期望: problems 0 / broken 0 / violations 0）
node docs/adrian/sourceReader/tools/anchor-check-runbook.mjs docs/runbook/README.md \
  docs/runbook/01-编译与构建.md docs/runbook/02-CLI使用.md docs/runbook/03-MCP使用.md
# B. 语义抽查：打印每个锚点当前指向的源码行，人工核对是否仍是它声称的那个符号
node docs/adrian/sourceReader/tools/anchor-dump.mjs docs/runbook/01-编译与构建.md
# C. 仓库既有源码阅读库不受影响（期望 docs:28 issues:0 / broken links:0）
node docs/adrian/sourceReader/tools/anchor-check.mjs
node docs/adrian/sourceReader/tools/link-check.mjs
# D. 若要证明新目录不破站点门禁（需先 build，用户手动）
npm run docs:build && npm run verify:docs:routes && npm run docs:check
```

## 13 遗留与后续

- **未执行的验证（诚实交代）**：本 checkout 无 `dist/`，未 build ⇒ runbook 里的 CLI/MCP 命令串与报错文案取自源码与仓库文档，未在真实进程里跑过；D 组命令（`docs:build`/`verify:docs:routes`/`docs:check`）留给用户执行。
- 未解决项：runbook 未写「每个命令逐一的一句话用途」——数量随版本变，权威出处是 `rea --help` 与生成物 `docs/public/product-catalog.json`。
- 设计决定：`docs/runbook/` 不登记进 `docs/.vitepress/documentation.ts`（与 `docs/adrian/` 同级先例）；要上站点需同时改 `documentationSections` 与 `docs/README.md`（口径 `docs/development/documentation.md:38-45`），之后跑 `verify:docs:routes`。
- 清理：删除未跟踪的临时锚点探针目录 `.anchor-probe/`（其内容已消费，且违反「临时件不落工作区根」）。
- 版本升级后优先复核清单已写在 `docs/runbook/README.md` 的「维护」段。
