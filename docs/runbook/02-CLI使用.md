# 02 · CLI 使用详解

> 适用版本：rea-agents 7.0.0（提交 `ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be`）。本篇所有命令串、flag、报错文案与退出码均逐字核对当前工作区源码或仓库内 golden fixture；行号是**绝对行号**。
> 更深走读看 [docs/adrian/sourceReader/10-CLI层-一次性命令适配器.md](../adrian/sourceReader/10-CLI层-一次性命令适配器.md)。官方用户文档在 `docs/getting-started/cli.md`（2153 行）与 `docs/getting-started/installation.md`。

---

## 0 速览（先记住这七条）

1. **只有一个分发器。** `rea` 与 `rea-agents` 都指 `scripts/rea.mjs`（`package.json:42-45`）。它不认识命令名，只把 argv 分成四类：`mcp-stdio` / `mcp-http` / `mcp-doctor` / `cli`（`src/cliBuiltinArguments.ts:455`）。
2. **命令名是 kebab-case。** `rea inspect-artifact`、`rea evidence-import`、`rea environment-serve`。写 `rea inspect_target` 不存在。旧的 snake_case（`--max_entries`）在 **flag** 侧仍可用（`docs/getting-started/cli.md:9-12`），命令名侧不行。
3. **没有 `dist/` 就跑不了。** `scripts/rea.mjs` 从不加载 TS 源码。缺产物时报 `REA's compiled runtime is missing. Run \`npm ci && npm run build:cached\` …`（`scripts/lib/cli-compiled-runtime.mjs:27-28`）。见 [01 篇](01-编译与构建.md)。
4. **没有 `rea session` 命令命名空间**（7.0.0 里会话面是 MCP 侧的事）。CLI 的一次性命令自动建会话、自动收尾。
5. **全局 flag 只有 `--help --version --json --format --filter-output --columns --full-output --token-count --token-limit --token-offset --no-retain --timings --llms --llms-full --schema --update --mcp`**（golden fixture `tests/fixtures/cli-parity/help-root.txt:25-43`）。`--view`、`--max-tokens`、`--provider=xxx` 之类**不是全局 flag**：`--provider` 是具体命令的选项，`--view` 是 JSON 载荷里的对象。
6. **退出码只有 0 / 1 / 3 / 128+N / 141 这几类**（§8）。看到「结构化结果但 exit 1」通常是格式化被拒或清理未完成，不是分析失败。
7. **`rea mcp doctor` 与 `rea doctor` 是两条不同的路**：前者绕过命令分发器直接跑 `dist/cli-runtime/mcpDoctor.js`（真起一个 MCP server 探活），后者是普通 CLI 命令（查配置与 provider）。

---

## 1 入口分发（照代码顺序读）

```
rea <argv>
  │  scripts/rea.mjs（247 行）
  ├─ :25-32  runtime admission（先于任何 import；不支持的 Node 直接 process.exit(1)）
  ├─ :33-37  prepareCliProcessEnvironment
  ├─ :39-45  加载 dist/cli-runtime/cliBuiltinArguments.js → classifyCliEntrypoint(args, env)
  ├─ :53-68  按 kind 决定要哪些 dist 文件，缺则 missingCompiledRuntimeMessage + exitCode 1
  ├─ kind=mcp-stdio  → import dist/mcp/main.js → runEntrypoint()            （src/main.ts）
  ├─ kind=mcp-http   → runMcpHttpEntrypoint(entry.command)                  （src/main.ts）
  ├─ kind=mcp-doctor → import dist/cli-runtime/mcpDoctor.js                  （分发器之外）
  └─ 其他            → import dist/cli-runtime/cliOneShot.js → runOneShotCli(args, host)
```

分类规则本体（`src/cliBuiltinArguments.ts:455`，函数 `classifyCliEntrypoint+0`）：argv[0] 是 `mcp` 或 `--mcp` → 单参数即 stdio；否则试 `readMcpHttpCommand`（`cliBuiltinArguments.ts:395`）识别 `--http/--host/--port/--allowed-hosts`；再试 `productionMcpDoctorArguments`（`cliBuiltinArguments.ts:287`，只有 argv 恰为 `mcp doctor` 且无 `--mcp` 才成立）；都不是 → `kind: "cli"`。

`mcp --http` 的报错文案（`cliBuiltinArguments.ts:417`、`:426`、`:436`）：`Missing value for <flag>` / `Unknown mcp --http argument: <argument>` / `<flag> requires --http`。

一次性命令的下半程：

```
runOneShotCli            src/cliOneShot.ts:62（函数 runOneShotCli+0，全文件 220 行）
  ├─ :66-70   补全模式跳过全局解析（注释「Completion words are transport data」）
  ├─ :79-103  --version / 输出参数校验 / 配置错误 → 早退（不加载命令目录）
  ├─ :104-129 Amp 项目作用域拒绝（AMP_PROJECT_SCOPE_UNSUPPORTED）
  ├─ :131-165 需要时才读用户配置 rea.json（config/uninstall/--help/--version 不读）
  ├─ :168-172 这时才 import ./cliLoader.js → loadCliRuntime(...)
  └─ :182-197 runtime.createCli(resultOutput).serve(cliArguments, {stdout, exit})
                  │
                  └─ src/cli/cliShell.ts createCliShell:70（152 行）
                       注册（:48 registerCommands，:90 调用）→ 一条 serve 序列：
                       completions.complete → parseCliGlobalArguments → writeScript
                       → isMcpRegistrationCommand → 动态 import ./mcpRegistration.js
                       → reportUnknownMcpSubcommand
                       → serveDiscovery(...) ?? runCliCommand(...)
```

懒加载是有意的：`src/cliLoader.ts:11-27` 的 `COMMAND_OUTPUT_FLAGS`（`--json --full-output --token-count --timings --no-timings --no-retain`）与 `COMMAND_DISCOVERY_FLAGS`（`--help -h --schema --llms --llms-full`）决定「只加载这一个命令的模块图」（`selectCliRegistrations` :41）。**含义**：`rea <cmd> --help` 比真跑该命令轻得多，也说明「未知 flag」在懒加载阶段就能被拒。

命令注册与查找：`src/cli/commandRegistry.ts`（284 行）——`registerCliCommand`(:102)、`cliCommands`(:133)、`cliCommand`(:137)、`cliCommandForOperation`(:264)；契约与命令的对应、以及「一个命令拥有哪些 operation」由 `contractDescriptionOperations`(:147)/`distinctOperations`(:182)/`commandOwnOperations`(:193) 决定。

---

## 2 命令从哪来（两个来源，别找错文件）

| 来源 | 文件 | 内容 |
|---|---|---|
| 手写命令名 | `src/contracts/cliCommandNames.ts`（60 行）`CLI_COMMANDS`（:17-51） | `analyze inspect decompile setup config doctor uninstall update trace capabilities providers guidance function instructions search import-reference-source list-objdump-architectures debug-with-gdb debug-with-rizin inspect-evidence-bundle evidence-import evidence-export environment-serve environment-export environment-compare environment-build compare capture-process capture-desktop-application inspect-desktop-application-state export-desktop-application describe-desktop-application-task validate-browser-scenario` |
| registrar 装载顺序 | `src/cli/cliCommandRegistrations.ts`（412 行）`CLI_COMMAND_REGISTRATIONS`(:13，68 个 registrar id)、`CLI_FAMILY_REGISTRATIONS`(:328)、`CLI_REGISTRATION_ORDER`(:409-412：`["setup", ...TOOL_FAMILY_IDS].flatMap(...)`) | 决定「跑某命令时加载哪些模块」，不是命令名清单 |
| 契约派生命令 | `src/contracts/*ToolContract*.ts` 里的 `cli: true` | `inspect-artifact`、`extract-artifact`、`inspect-analysis-view`、`inspect-managed-artifact`、`audit-release-exposure`、`analyze-javascript-application` 等绝大多数 |
| 编译期记录 | `dist/recordedCliCommandRegistrations.js`（由 `scripts/record-cli-commands.mjs` 写；源码侧 `src/recordedCliCommandRegistrations.ts` 是占位） | 运行时做完整性核对用（`runCliCommand.ts:36,173`） |

家族 id 真源：`src/contracts/toolFamilyIds.ts` 的 `TOOL_FAMILY_IDS`（用于 `rea setup --tool-families`）。

要**全量命令清单 + 一句话用途**，权威出处是 golden help fixture `tests/fixtures/cli-parity/help-root.txt`（跑测试时生成）与生成物 `docs/public/product-catalog.json`（需 `npm run docs:generate`，被 git-ignore）。本篇不复制清单——清单会随版本变，AGENTS.md 与 `docs:check` 都禁止在文档里手写工具数（`scripts/lib/docs-facts.mjs:109-160`，拒绝 ≥10 的字面工具计数）。

命令用法与选项的**唯一权威**是：

```bash
rea <command> --help
rea <command> --schema --json     # 具名输入/输出 JSON Schema
```

---

## 3 安装与调用形态

| 形态 | 命令 | 备注 |
|---|---|---|
| 引导（首选） | `npx rea-agents setup` → 之后 `npx rea-agents@latest setup` 更新 | README.md:51-65；AGENTS.md 规定这条路径必须一直可用，过期注册由它修复 |
| 一次性、无需安装 | `npx -y rea-agents@latest analyze-javascript-application /absolute/path/to/app --json` | `docs/getting-started/cli.md:19` |
| 全局安装 | `npm install --global rea-agents` 然后 `rea setup` | `installation.md:2459-2460` |
| 本地安装（不上 PATH） | `npm install rea-agents` → `node_modules/.bin/rea` | `installation.md:2450-2458` |
| Bun | `bunx rea-agents setup` | `installation.md:2430`；Bun 下 `rea doctor` 的 `node` 检查报 Bun 声明的 Node 兼容版本，Evidence 里 Node 专属的 V8 heap flag 记为 unavailable（`:2437-2441`） |
| 源码 checkout | `npm ci && npm run build:cached` 后 `npm link`，或 `node /absolute/path/to/rea/scripts/rea.mjs <args>` | `installation.md:691-731`；⚠️ 在 checkout 内跑 `npx rea-agents` 会让 npm 选中 checkout 本身（`:717-723`）；`git pull` 后要重跑两条命令（`:724-726`） |

运行时要求（`installation.md:2435` 口径）：Node.js 22.x（>=22.23.4）、24.x（>=24.22.1）、26.12.1+；23、25、更早 26.x、预发布版不支持。散文真源 `src/domain/runtimeVersion.ts:7-8`。

---

## 4 真实调用例子（逐字取自仓库文档，带行号）

```bash
# 制品：看 / 抽（cli.md:359-360 与全篇示例）
rea inspect-artifact game.pck --detail summary --evidence_output evidence.json --json
rea extract-artifact ./firmware.bin --json
rea extract-artifact /absolute/path/App.exe --output-root /absolute/path/assembly --json

# 托管程序集（cli.md:234-236）
rea inspect-managed-artifact /absolute/path/Assembly.dll --json
rea inspect-managed-members /absolute/path/Assembly.dll --type Example.Parser --json

# 深度分析选 provider（cli.md 通用形态）
rea analyze /absolute/path/to/app.exe --provider ghidra --json
rea analyze /absolute/path/to/program --provider hopper

# JavaScript 应用 → 保存 Evidence → 投影（cli.md:34-36）
rea analyze-javascript-application /absolute/path/to/app --json > app-evidence.json
jq -c '{source: {kind: "inline", evidence: .}, view: {kind: "summary"}}' app-evidence.json > app-view.json
rea inspect-analysis-view app-view.json

# Evidence 导入/导出/比较（cli.md §Import, export and compare Evidence）
rea evidence-import /absolute/path/to/evidence/bundle.json
rea evidence-export /absolute/path/to/evidence/bundle.json /absolute/path/to/evidence/canonical.json
rea compare left.json right.json --record-pairs pairs.json --json

# 环境与 AgentEnv（cli.md §Serve an environment manifest / Build / Export）
rea environment-build grafana.har ./grafana --json
rea environment-serve manifest.json --evidence capture.json --host 0.0.0.0 --port 8765
rea environment-export manifest.json --evidence capture.json ./grafana-example --json

# 运行时捕获 / 调试器
rea capture-process ./scenario.json --json > capture.json
rea debug-with-gdb --inferior-tty /dev/pts/7 --executable ./program 'info files'
rea debug-with-rizin --inferior-tty /dev/pts/7 ./program dr

# 配置与自检
rea config --set REA_WABT_BIN_DIRECTORY=/absolute/wabt/bin
rea config --get REA_WABT_BIN_DIRECTORY --json
rea config --unset NAME                       # --get 不能与 --set/--unset 并用（userConfigCommands.ts:56）
rea doctor --filter-output healthy --json
rea doctor --provider ghidra --json
rea doctor --client codex --json

# 注册与 MCP
rea mcp add --agent cursor --command '"/path with spaces/server" "" --mcp' --json
rea mcp doctor --json
rea mcp --http --port 8765

# setup（installation.md:174,195；client-configuration.md:190,206-207）
rea setup --client codex --client cursor --skill=false --dry-run
rea setup --yes --all-detected --install-hopper --json
rea setup --client <id> --tool-families electron,javascript-runtime
rea setup --client codex --tool-catalog-profile hot-cold
```

`setup` 的选项真源（`src/cli/setupCommands.ts:69-133`）：`--yes|-y`、`--install-hopper`、`--desktop-build`、`--install-agentenv`（隐含依赖 `--desktop-build`）、`--client <id>`（可重复）、`--skill-client <id>`（可重复）、`--tool-families <逗号列表>`、`--tool-catalog-profile <full|hot-cold>`、`--all-detected`、`--skill`（写成 `--skill=false` 覆盖）、`--dry-run`。
`uninstall`：`--project`、`--purge-data`，不可并用——报错逐字 `--project cannot be combined with --purge-data.`（`setupCommands.ts:227`）。`update` 无选项（`:246-271`）。

---

## 5 全局 flag 详解（golden fixture 逐字）

`tests/fixtures/cli-parity/help-root.txt:28-43` 的 `Global Options`：

| Flag | 含义（fixture 原文） | 实现 |
|---|---|---|
| `--format <toon\|json\|yaml\|md\|jsonl\|csv\|tsv>` | Output format | 文档格式集 `src/cli/cliOutput.ts:28-33`；`CLI_OUTPUT_FORMATS` 追加 `csv/tsv`（:36-40，注释原文 `Delimited formats require an explicitly selected row collection.`），运行期落实在 `src/cli/cliResultOutput.ts:508`；默认 `toon`（`cliOutput.ts:156`） |
| `--json` | Shorthand for `--format json` | 记录位置 `src/cliBuiltinArguments.ts:18`（输出 flag 集合内） |
| `--filter-output <keys>` | Filter output by key paths (e.g. foo,bar.baz,a[0,3]) | 文法见 `src/cli/outputFilter.ts:1-8`；投影实现 `src/cli/cliResultOutput.ts:934`（`applyCliOutputFilter+0`），调用点 :479、:566、:953 |
| `--columns <fields>` | 给 `--format csv/tsv` 定行字段与顺序 | 校验失败文案见 §9 |
| `--full-output` | Show full output envelope | 信封 `{ok, error, meta}` |
| `--token-count` / `--token-limit <n>` / `--token-offset <n>` | 打印 token 数 / 截断 / 跳过 | 与结构化输出互斥，见下 |
| `--no-retain` | 超预算结果不写 retained-Evidence 缓存 | 常量 `NO_RETAIN_FLAG = "--no-retain"`（`src/cli/cliEvidenceRetention.ts:30`）；`src/cli/runCliCommand.ts:73-93` 的 `invocationRetention`（注释 :68-72 逐字：`the private cache, unless --no-retain or a 0 setting turns that off, or the environment names no home to put it under.`） |
| `--timings`（Custom Global Options，:26） | Write measured command timing to stderr | 三种写法都接受：`--timings`、`--no-timings`、`--timings=<text>`（`cliBuiltinArguments.ts:46-48`）；输出在 `src/cli/runCliCommand.ts:209-212` 写 `{"rea_timings":{"version":1,"command_ms":<n>}}` |
| `--help` / `--version` | Show help / Show version | 裸 `--version` 只输出版本串；带 format 才输出文档（`cliOneShot.ts:77-83`）。`--version` 在解析器里是特例：只有后面没有值或下一个 token 以 `-` 开头才算全局 flag（`cliBuiltinArguments.ts:141`） |
| `--llms, --llms-full` | Print LLM-readable manifest | 定义位置见下条 |
| `--schema` | Show JSON Schema for command | 定义位置见下条 |
| `--update` | Update to latest version | 定义位置见下条 |
| `--mcp` | Start as MCP stdio server | 分类见 §1 |

这些「无值全局 flag」由一个集合统一从任意位置摘出来（`src/cliBuiltinArguments.ts:27` 的 `CLI_BUILTIN_FLAGS+0`，逐字注释 `Valueless global flags taken out of every position before command parsing.`）：`--full-output` :28、`--llms` :29、`--llms-full` :30、`--mcp` :31、`--help` :32、`-h` :33、`--update` :34、`--incur-update-check` :36（离线/受限环境里更新检查的自有开关，见 [01 篇 §9](01-编译与构建.md)）、`--schema` :37、`--json` :38、`--token-count` :39、`--timings` :40、`--no-retain` :41。带值的那组是另一个集合 `VALUED_OUTPUT_FLAGS`（`:4-10`：`--format`、`--filter-output`、`--columns`、`--token-limit`、`--token-offset`）；开关型输出 flag 是 `OUTPUT_SWITCHES`（`:17-24`）。解析入口 `parseCliGlobalArguments`（`:127`）。

`--` 结束全局解析（`cliBuiltinArguments.ts:162`）——给 `debug-with-gdb` 这类要传命令文本的命令很有用。

**令牌窗口与结构化输出不能并存**（`src/cli/cliOutput.ts:23` 逐字）：

> `Token windows cannot preserve structured output. Remove --token-limit/--token-offset and use --filter-output or command pagination.`

`--filter-output` 命中零个键是**有效答案**，输出 `{}`（`cliOutput.ts:356 renderEmptyFilteredCliOutput`），不是错误。

---

## 6 argv 与选项语义（自研解析器）

`src/cli/argvParser.ts`（348 行）`parseCliArgv`：`--kebab-case`、`--no-<flag>`、`--flag=value` 与 `--flag value`、短别名堆叠、计数选项、变元位置参数。未知 flag 或多余位置参数 → 结构化失败 `CliArgvFailure`（渲染在 `src/cli/argumentErrors.ts`）。

已文档化的行为：

- 写错大小写会建议：`Unknown flag: --maxRows. Did you mean --max-rows?`（`docs/getting-started/cli.md:36-40`，code `PARSE_ERROR`）。
- 旧脚本可用 snake_case flag（`--max_entries`）；Evidence 导出用 `--evidence_output`（`cli.md:9-12`）。
- `<array>` 选项要重复 flag：`--client a --client b`（`cli.md:58-64`）。
- 数值选项前导零按十进制（`--row-limit=0001` = 1；`--row-limit=0` 无效）（`cli.md:66-76`）。
- 多余位置参数在执行前被拒，**包括不接受位置参数的命令**（`cli.md:1816-1819`）。
- 空格选项缺值不会被「紧跟的另一个 flag」满足（`cli.md:1827-1829`）。

---

## 7 Evidence 语义与「结果太大怎么办」

分层取回是 REA 的核心用法（`cli.md:26-56`）：

1. 把大结果写文件：`rea analyze-javascript-application /abs/app --json > app-evidence.json`
2. 用 `inspect-analysis-view` 投影：`source.kind` 三型 `retained-evidence` / `inline` / `evidence-file`；`view.kind` 有 `summary`、`inventory`（`path_globs`、`artifact_kinds`、`order_by`）、`page`（`{"kind":"page","collection":"modules","offset":0,"limit":32}`）、`capture`、`managed-members`、native 的 `facet:"pseudocode"` 等（契约 `src/contracts/analysisViewToolContracts.ts:30-37`）。
3. 接受内联 JSON 或文件路径的选项也接受 `-`（stdin），生成请求不需要临时文件（`cli.md:46-56`）。`-` 读取是单次 UTF-8 JSON、上限 8 MiB；空路径/NUL 被拒（空串绝不选工作目录，要显式 `.`）。
4. CLI 把相对路径按工作目录解析，MCP 客户端要传绝对路径（`cli.md:41-44`）。
5. 实测口径：334 MB Evidence → 约 10 KB summary（`cli.md` §Save and reuse analysis snapshots）。

超预算结果的**保留**位置：私有缓存目录，除非 `--no-retain` 或设置值为 0（`runCliCommand.ts:68-93`，注释原文）。

被预算拒绝时读 `details.limit`：`setting / effective_value / unit / bounds / update_mode / pending_restart / source`；`update_mode: runtime|restart|parameter`；`control_kind: parameter` 时 CLI 额外给 `cli_flag`，`--full-output` 信封里是 `meta.cli_controls`；CLI 是一次性调用者 ⇒ `scope: "rea-invocation"`（`docs/reference/limits-and-recovery.md:325-423`）。三类拒绝的恢复文案（`fixed_ceiling` / `adjustable_budget` / `ambiguous_selector`）在 `limits-and-recovery.md:677-752`。

---

## 8 退出码（文档表 + 实现，逐字）

`docs/getting-started/cli.md:1988-1993`：

| 状态 | 含义 |
|---|---|
| `0` | 操作完成；结果仍可含 partial evidence、warnings、未解决问题 |
| `1` | 无法完成；结构化输出给出 invalid input / permissions / cancellation / timeouts 等原因 |
| `3` | 仅 `audit-release-exposure` 且 `--fail-on` 命中该严重度（unknown/unassessed 不改状态）（`cli.md:2144-2146`） |
| `128 + N` | 信号；`130` SIGINT、`143` SIGTERM；已处理路径可能先 settle 再赋同值，并打印结构化 `cancelled` |
| `141` | 读者关闭管道（SIGPIPE = 128+13）：`scripts/rea.mjs:49` 常量 `SIGPIPE_EXIT_STATUS`，判定含 EPIPE 与 ENOTCONN（macOS socket-pair stdout，`:174`、`:224`） |

补充口径：

- 格式化被拒即使内容有效也是非零退出（`cli.md:1901` 一带）。
- `cancelled` 结果本身不决定退出状态（`cli.md:2017`）。
- `cleanup_incomplete` → 非零（`cli.md:1130-1135`）。
- 退出实现：`runCliCommand.ts:63-66`（宿主给了 `exit` 就用宿主的，否则 `process.exitCode = code`）；宿主侧 `rea.mjs:163` `process.exitCode = stdoutClosed ? SIGPIPE_EXIT_STATUS : status`，并靠 `EXIT_DRAIN_GRACE_MS = 1_000`（`:47`）让事件循环排空而非直接 `process.exit()`；`:174`、`:224` 是另外两条 SIGPIPE 赋值路径。
- setup 契约：取消 → 0；`--dry-run` → planned + 0；`needs_confirmation` / `needs_human` → 1；doctor 在选定 readiness 范围内必需检查失败 → 1（`cli.md:2058-2067`）。
- `rea mcp --http` 长跑：130/143，清理失败 1（`cli.md:1995-1997`）。

---

## 9 报错文案对照（真实串，遇到就能认）

| 你看到 | 真因 | 出处 |
|---|---|---|
| `REA's compiled runtime is missing. Run \`npm ci && npm run build:cached\` in <包根> …` | 没 build 或 build 不完整 | `scripts/lib/cli-compiled-runtime.mjs:27-28` |
| `REA requires Node.js 22.x (>=22.23.4), 24.x (>=24.22.1), or 26.12.1+; this process runs Node.js <ver>. Install a supported release, then retry.` | 运行时准入 | `scripts/lib/runtime-admission.mjs:14-21`；散文 `src/domain/runtimeVersion.ts:7-8` |
| `Invalid format: "x". Expected one of: …` | `--format` 值不在集合内 | `src/cli/cliOutput.ts:70`（校验函数 `cliOutputValueRejection+0`，:63） |
| `Invalid value for --columns: "x". Expected unique, nonempty comma-separated column names.` | 列名重复或为空 | `cliOutput.ts:77` |
| `Invalid value for --token-limit: "x". Expected a nonnegative safe integer.` | 非法整数（`--token-limit` 与 `--token-offset` 共用） | `cliOutput.ts:83` |
| `--format requires a value, as in --format <value> or --format=<value>.` | 选项缺值 | `missingCliOutputValueMessage`（`cliOutput.ts:246`） |
| `Token windows cannot preserve structured output. …` | `--token-limit/offset` 与结构化输出冲突 | `cliOutput.ts:23` |
| `Unknown flag: --maxRows. Did you mean --max-rows?` | flag 拼写 | `docs/getting-started/cli.md:36-40`（`PARSE_ERROR`） |
| `MCP_MODE_REMOVED` | 用了旧 `rea <command> --mcp` 形式 | `cli.md:1590-1594` → 改 `rea mcp` |
| `Unknown mcp --http argument: <argument>` / `Missing value for <flag>` / `<flag> requires --http` | `mcp --http` 选项 | `cliBuiltinArguments.ts:426/417/436` |
| `--project cannot be combined with --purge-data.` | uninstall 选项冲突 | `src/cli/setupCommands.ts:227` |
| 提示 `Start REA's MCP server with 'rea mcp' through the public executable.` | 命令名不认识（查不到 entry） | `src/cli/runCliCommand.ts:120-127` |
| `Use --format json to stream the complete result, or narrow it with --filter-output. Token limits are applied after formatting and cannot avoid this constraint.` | 格式化失败恢复建议 | `src/cli/cliResultOutput.ts:317`（在 `renderHumanAnalysisError`（:122）的恢复分支里） |
| `Free space in the system temporary directory, use --format json, or narrow the result with --filter-output.` | TOON 暂存落盘失败 | `cliResultOutput.ts:318`（`recoverFormattingFailure`，:266） |

`rea mcp doctor` 的日志保留细节：stderr 至多保留首 64 KiB 文本，`stderr_bytes` 计全部字节、`stderr_truncated` 标超限；合计超 32 MiB 会停子进程并让检查失败（`cli.md:1870-1884`）。

---

## 10 Shell 补全

```bash
eval "$(rea completions bash)"
# zsh：先 autoload -Uz compinit; compinit，再 eval "$(rea completions zsh)"
```

口径出处：`docs/getting-started/cli.md:191-225`；zsh 提示文案在 `src/cli/completions.ts:59`；Bash hook 兼容 macOS 系统 Bash 3.2。补全词被当作传输数据，不做全局解析（`cliOneShot.ts:66-70`）。`rea mcp ` 只补全 `add` 与 `doctor`（fixture `help-root.txt:23`）。移除：`complete -r rea`。

---

## 11 与 MCP 面的边界（CLI 里做不到的事）

- 会话面（列会话、检查会话、回收、按需更新 `update_analysis_settings`、`inspect_analysis_settings`、资源模板/资源读取、prompts）属于 **MCP 客户端**。CLI 只有一条 `rea <command>` 一次性面。参见 [03-MCP使用.md](03-MCP使用.md)（待写）与 [09 篇](../adrian/sourceReader/09-Server层-MCP适配器.md)。
- CLI 与 MCP 的 Evidence 完全一致：「Failures retained inside Evidence keep the continuing form, so CLI and MCP Evidence stay identical.」（`docs/reference/limits-and-recovery.md:414-415`）。所以「CLI 里被截断」不等于「证据丢了」——同一份 Evidence 可经 `inspect-analysis-view` / Evidence 文件再取。
- CLI 是 one-shot caller：每次调用自己建会话、自己收尾；没有 `rea session` 命令空间。

---

## 12 排障速查（CLI 侧）

| 症状 | 判据 | 处置 |
|---|---|---|
| 装了但跑不起来 | 缺 `dist/` | `npm ci && npm run build:cached`（[01 篇](01-编译与构建.md)） |
| 客户端能连、终端命令在客户端起不来 | 客户端继承的 PATH 与终端不同；绝对路径 launcher 仍靠 `#!/usr/bin/env node` 找 node。「终端跑成功」不能证明客户端能启动 | 见 `docs/getting-started/client-configuration.md:11-24`；重跑 setup 让注册写绝对 runtime + 脚本 |
| 工具调用超时 | REA 需要 provider 允许时间 + 120 s 操作余量，默认 450 s | `client-configuration.md:109-138`（含各客户端设置名表） |
| 工具太多导致回答变差 | 目录规模 | `rea setup --client <id> --tool-families <...>` 或 `--tool-catalog-profile hot-cold`（`client-configuration.md:169-256`） |
| `Server-sent event exceeded the 1048576 byte limit` | `tools/list` 载荷 | 在 **server 进程** env 设 `REA_MCP_OUTPUT_SCHEMA_PROFILE=compact`（`client-configuration.md:258-296`） |
| 输出太大/终端卡 | TOON 需完整字符串 + 系统临时目录 | 用 `--json`（无 TOON 暂存）或 `--filter-output`（`cli.md:1885-1901`） |
| 管道下游提前关闭 | 141 | 正常静默（`cli.md:2051-2054`），不是 bug |
| 结果被限 | `details.limit` | 按 `update_mode` 处理（§7） |

---

## 13 源码索引

| 想改/想查什么 | 文件（绝对行） |
|---|---|
| 分发与入口 | `scripts/rea.mjs:25-98`；`src/cliBuiltinArguments.ts:127,271,324,350,395,455` |
| 一次性命令主函数 | `src/cliOneShot.ts:62-220`（`OneShotCliHost` :26-52） |
| 命令注册与查找 | `src/cli/commandRegistry.ts:102,133,137,147,182,193,264`；`src/cli/cliCommandRegistrations.ts:13,328,409-412` |
| 命令执行/输出/退出 | `src/cli/runCliCommand.ts:107-214` |
| 输出参数与格式 | `src/cli/cliOutput.ts:23,28,63,70,77,83,100,149,156,246,356,371,381`；`src/cli/cliResultOutput.ts:122,196,210,266,317,318,508,821,934` |
| argv 解析与失败 | `src/cli/argvParser.ts`；`src/cli/argumentErrors.ts`；`src/cli/outputFilter.ts:1-8` |
| 懒加载 | `src/cliLoader.ts:11-27,41,76` |
| setup / config / uninstall | `src/cli/setupCommands.ts:65-133,158-199,207-245,246-271`；`src/cli/userConfigCommands.ts:24-125` |
| MCP 注册与 doctor | `src/cli/mcpBuiltinCommands.ts:17-24,36-41`；`src/contracts/mcpRegistration.ts:5-50` |
| 官方用户文档 | `docs/getting-started/cli.md`（§Run a command :9、§JSON Lines :98、§Shell completion :191、§Start the MCP server :1590、§Output and exit status :1816） |
| 走读篇 | [10 篇 CLI层](../adrian/sourceReader/10-CLI层-一次性命令适配器.md)、[09 篇 Server层](../adrian/sourceReader/09-Server层-MCP适配器.md)、[08 篇 契约层](../adrian/sourceReader/08-契约层-工具契约与Schema.md) |
