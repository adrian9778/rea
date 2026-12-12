# 10 · CLI 层：一次性命令适配器

> 版本基线同 [00 §9](00-docs-style-guide.md#9-版本基线)（提交 `ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be`，`rea-agents@7.0.0`）；本篇锚点已于 2026-12-12 按当前工作区源码复核（anchor-check issues: 0）。
>
> **一句话定位**：CLI 层把「一次进程只跑一个命令」这件事做成三层——`scripts/rea.mjs` 只做入口判定与流/退出治理，`src/cliOneShot.ts` 做一次性命令的准入与装配，`src/cli/` 做命令注册表、argv 解析、结果输出与取消。7.0.0 起它不再依赖任何外部命令框架，全部自己实现。

**边界澄清**

1. 本篇讲 CLI 侧的入口、准入、注册、解析、输出、取消；不讲 MCP 侧工具注册（见 [09 · Server 层](09-Server层-MCP适配器.md)）、不讲 provider 分析实现（见 11+ 各篇）。
2. `rea` 命令的生产入口是 `scripts/rea.mjs`，它只加载 `dist/` 产物；`dist/cli-runtime/cli.js` 是命令注册表而不是入口（见 §1.1 与 §1.6）。
3. MCP 注册类命令（`rea mcp add` / `rea mcp doctor`）与 `rea mcp --http` 在 CLI 入口里被分流，本篇只写分流点与分流后的责任边界。

**基准**：当前工作区 HEAD `ba5e4b5ce`（提交日期 2026-12-10）· `rea-agents@7.0.0`（`.release-please-manifest.json` `"."` 与 `package.json#version` 一致）· 本篇校准日期 2026-12-12 · 校准范围 = 当前工作区源码（含未提交改动），CLI 侧非测试代码 147 个文件 / 28,225 行（`src/cli/*.ts` 141 个 + 根 `src/cli*.ts` 6 个）。

---

## 0 速览（读完这六条就能改 CLI 层）

1. **入口只判形状，不碰业务。** `scripts/rea.mjs` 用 `builtinArguments 函数：classifyCliEntrypoint`（`src/cliBuiltinArguments.ts 函数：classifyCliEntrypoint 偏移：+0`）把 argv 分成 `mcp-stdio` / `mcp-http` / `mcp-doctor` / 一次性 CLI 四种 kind，然后按 kind 决定要加载哪些 `dist/` 产物（`scripts/rea.mjs 函数：runtimeFiles 偏移：+0`）。它不认识任何命令名。
2. **一次性命令的主函数是 `runOneShotCli`，不是 `createCli`。** 6.8.0 的「`createCli(...).serve(argv, {stdout, exit})` + 四层 serve 包装」已经不存在；现在是 `src/cliOneShot.ts 函数：runOneShotCli 偏移：+0`，宿主能力（stdout / stderr / exit / 资源收尾）通过 `src/cliOneShot.ts 接口：OneShotCliHost 偏移：+0` 从 `scripts/rea.mjs` 注入进来。
3. **「先答文档、再加载命令运行时」是硬顺序。** 版本报告、输出参数错误、Amp 项目级注册拒绝、配置加载失败这四件事都在加载命令运行时之前完成（`src/cliOneShot.ts 函数：runOneShotCli 偏移：+17~+68`）；命令运行时通过 `src/cliLoader.ts 函数：loadCliRuntime 偏移：+0` 按需加载，`--help` / `--schema` / `--llms` 这类单命令发现只加载那一条命令的 registrar（`src/cliLoader.ts 函数：selectCliRegistrations 偏移：+0`）。
4. **argv 解析器是自研的。** `src/cli/argvParser.ts 函数：parseCliArgv 偏移：+0` 一家负责 `--kebab-case`、`--no-<flag>`、`--flag=value` 与 `--flag value`、短别名堆叠、计数选项、变元位置参数；多余位置参数与未知 flag 都在这一层产出结构化失败（`src/cli/argvParser.ts 函数：CliArgvFailure 偏移：+0`）。旧篇讲的 strict 位置参数层与 `AsyncLocalStorage` 传递已经删掉了。
5. **敏感值不再是「包装链里的一层」，而是一条跨层剔除链。** 声明入口 `src/cliBuiltinArguments.ts 函数：declaredSensitiveValues 偏移：+0`，命令侧启用条件 `src/cli/runCliCommand.ts 函数：runCliCommand 偏移：+36~+39`，渲染前剔除 `src/cli/argumentErrors.ts 函数：redactCliCommandFailure 偏移：+0`，投递前剔除 `src/cli/analysisEvidenceDelivery.ts`，底层替换 `src/domain/explicitSensitiveValues.ts 函数：redactExplicitText`（注释原文 "Replace declared literal text values without guessing sensitivity from names."）。
6. **SIGPIPE → 141 的完整链路仍在，但落点变了。** 现在由 `scripts/rea.mjs` 的 `函数：guardClosedStdout`、`函数：isClosedReaderFailure`、`函数：writeStdout` 与 `函数：exit` 回调共同承担，判定条件除 `EPIPE` 外新增 `ENOTCONN`（macOS 的 socket-pair stdout）；退出方式从「直接 `process.exit`」改成「置 `process.exitCode` + `setTimeout(...).unref()` 让事件循环先排空」（§1.5）。

**7.0.0 相对 6.8.0 的三处结构性变化**（读者可能记得旧形态，先给结论）：

| 旧形态（6.8.0，已不存在） | 现形态（7.0.0） |
|---|---|
| `incur` 依赖 + `createCli(...).serve()` 四层包装（completions → strict 位置参数 → 内置参数归一 → 敏感值剔除），旁挂参数错误呈现层 | 无 `incur` 依赖；入口分流 → `src/cliOneShot.ts 函数：runOneShotCli` 准入 → `src/cli/cliShell.ts 函数：createCliShell 偏移：+0` 里一条 `serve` 顺序分发（§2.1） |
| `rejectSurplusCliArguments` / `excludeDeclaredSensitiveArguments` / `presentCliArgumentErrors` / `visitRegisteredCommands` / `streamCliCommandResults` / `wrapCommand` / `captureSdkOutput` / `finishSdkOutput` / `splitIncurBuiltinArguments` | 全仓 grep 零命中（实测，见 §5.4 的证伪清单）；职责被 `argvParser` + `argumentErrors` + `cliResultOutput` + `OneShotCliHost` 接管 |
| `scripts/rea.mjs` 用 `isMcpHttpMode` / `isMissing` 等布尔判定串起分支 | `src/cliBuiltinArguments.ts 函数：classifyCliEntrypoint` 返回带 `kind` 的判别对象，入口只按 `kind` 选产物与分支 |

---

## 1 入口层：`scripts/rea.mjs`（247 行，无导出的 ESM 顶层脚本）

### 1.1 分支拓扑：先判形状，再挑产物，最后才 import 编译产物

```mermaid
flowchart TD
  A["argv 进入 scripts/rea.mjs"] --> B["运行时准入：版本不符就 exit(1)"]
  B --> C["prepareCliProcessEnvironment"]
  C --> D["条件 import dist/cli-runtime/cliBuiltinArguments.js"]
  D --> E["classifyCliEntrypoint → entry.kind"]
  E --> F["runtimeFiles：按 kind 决定需要哪些 dist 产物"]
  F --> G{"产物存在？"}
  G -- "否" --> H["missingCompiledRuntimeMessage + exitCode 1"]
  G -- "是" --> I{"entry.kind"}
  I -- "mcp-stdio" --> J["import dist/mcp/main.js → runEntrypoint"]
  I -- "mcp-http" --> K["runMcpHttpEntrypoint(entry.command)"]
  I -- "mcp-doctor" --> L["runProductionMcpDoctorCli + 入口自己计 timings"]
  I -- "其余（一次性 CLI）" --> M["import cliOneShot.js → runOneShotCli(argv, host)"]
  M --> N["host 回调：writeStdout / exit / ownCliResources …"]
  N --> O["finally：closeCliResources 与 dispatch 失败归并"]
```

锚点与前置条件（全部为当前工作区实读）：

| 步骤 | 锚点（文件 函数：符号 偏移） | 前置条件 / 失败口径 |
|---|---|---|
| argv 取出 | `scripts/rea.mjs 函数：args 偏移：+0`（:16） | — |
| 运行时准入 | `scripts/rea.mjs 函数：unsupportedRuntime 偏移：+0`（:25） | 先于任何编译产物 import；注释原文「Admit the runtime before the first compiled import. Compiled modules import Node APIs that absent releases only reject while linking…」，且「`process.exit` is required here: setting exitCode would still reach the imports below.」→ 版本不符写 stderr 并 `process.exit(1)` |
| 环境预处理 | `scripts/lib/cli-process-environment.mjs 函数：prepareCliProcessEnvironment 偏移：+0`；在 `scripts/rea.mjs`:33-:37 被调用 | 只改宿主环境变量，不改 argv（见 [25 · 构建与发布](25-构建与发布.md)） |
| 内置参数运行时 | `scripts/rea.mjs 函数：builtinArgumentRuntime 偏移：+0`（:39）、`scripts/rea.mjs 函数：builtinArguments 偏移：+0`（:40） | 产物不存在时 `builtinArguments` 为 `undefined`，判别走兜底 |
| 入口判别 | `scripts/rea.mjs 函数：entry 偏移：+0`（:45） | `builtinArguments?.classifyCliEntrypoint(args, process.env)` |
| 产物清单 | `scripts/rea.mjs 函数：runtimeFiles 偏移：+0`（:53） | `mcp-stdio`/`mcp-http` → `dist/mcp/main.js`；`mcp-doctor` → `dist/mcp/main.js` + `dist/cli-runtime/mcpDoctor.js`；其余 → `dist/cli-runtime/cli.js` + `dist/cli-runtime/cliOneShot.js` + `dist/cli-runtime/cliResultOutput.js` |
| 产物守卫 | `scripts/lib/cli-compiled-runtime.mjs 函数：compiledRuntimeExists 偏移：+0`；在 `scripts/rea.mjs`:66-:68 被调用 | 缺失 → `missingCompiledRuntimeMessage(packageRoot)` 写 stderr + `process.exitCode = 1` |

**观察**：`mcp-stdio` 分支加载的 `dist/mcp/main.js` 由 `函数：runEntrypoint` 承接（详见 [09 · Server 层](09-Server层-MCP适配器.md)）；`mcp-doctor` 分支（`scripts/rea.mjs` :75-:96）自己计 `--timings` 并把 `{"rea_timings":{"version":1,"command_ms":…}}` 写到 stderr，注释原文「Doctor runs outside the command dispatcher, so the launcher measures its timing global, which the global argument reader has taken out.」——即 `--timings` 已被内置参数读取消费掉，doctor 只能自己计。该宽限期常量本身见 `scripts/rea.mjs 函数：EXIT_DRAIN_GRACE_MS 偏移：+0`。

### 1.2 一次性 CLI 分支：入口只注入宿主能力

`scripts/rea.mjs` 的 else 分支从 `dist/cli-runtime/cliOneShot.js` 取 `runOneShotCli`（声明在 `src/cliOneShot.ts 函数：runOneShotCli 偏移：+0`，入口 import 处 :98），并在 :106-:170 注入宿主对象——注入起点紧接 `scripts/rea.mjs 函数：entry 偏移：+0` 之后的分支。注入的每一项都对应 `src/cliOneShot.ts 接口：OneShotCliHost 偏移：+0` 的一个成员：

| 宿主成员 | 入口注入的实现 | 责任 |
|---|---|---|
| `environment` / `persistentUserConfig` | `process.env` / `true`（:107-:108） | 一次性进程读持久用户配置 |
| `runtime` | `{packageName, packageVersion, versions, platform, architecture}`（:109-:115） | 版本报告的事实来源 |
| `stdoutIsTerminal` / `resultDestination` | `process.stdout.isTTY === true` / `process.stdout`（:116-:117） | 人类终端判定与结果文档落点 |
| `closedStdoutStatus` | `SIGPIPE_EXIT_STATUS`（:118） | 读端已关时的退出码 |
| `writeStdout` / `finishStdout` | `scripts/rea.mjs 函数：writeStdout 偏移：+0` / `() => pendingStdoutWrite`（:119-:120） | 串行化 stdout 写 |
| `writeStderr` / `stdoutClosed` | :121-:124 | 诊断输出与「读端已关」标志 |
| `exitCode` / `setExitCode` | :125-:129 | 入口持有进程退出码 |
| `ownCliResources` | `closeCliResources = close`（:130-:132） | 命令运行时把清理责任交给入口 |
| `exitRequested` | `() => exiting`（:133） | 入口是否已经接管退出 |
| `exit` | `scripts/rea.mjs 函数：exit` 回调（:137-:169） | 唯一的退出路径（§1.4） |

`serve` 拿到的 stdout 回调是「结果所有者接管 stdout」的枢纽（`src/cliOneShot.ts 函数：runOneShotCli 偏移：+121~+135`，:183-:197），三种走向：

| 条件 | 行为 |
|---|---|
| `resultOutput?.handled`（结果所有者已接管本次调用的输出） | serve 侧多余的 stdout 直接丢弃；仅当 `resultOutput.failed` 且读端未关时改写 stderr——不让诊断混进一份已经写出或已失败的结果文档之后 |
| 否则、`output.length > 0` | 记 `wroteOutput = true` 后交给 `host.writeStdout` |
| `exit(code)` 回调 | `typeof code === "number" ? code : 0` 后走 §1.4 的宿主退出，并把 `async () => resultOutput?.finish()` 作为排空续延传进去 |

catch 尾部（:198-:217）的次序：取消状态（`src/cli/toonOutput.ts 函数：toonOutputCancellationStatus 偏移：+0`，:66，经 `src/cli/cliResultOutput.ts` :58 再导出为 `cliOutputCancellationStatus`）非空 → 按取消码走 §1.4 退出；`wroteOutput` 已为真 → 原样抛回（入口按 §1.6 归并）；否则尝试 `src/cli/cliResultOutput.ts 函数：recoverFormattingFailure 偏移：+0`（§4.3）一次，恢复成功时退出码 = 读端已关 → 141、否则 1。函数末尾两步（:218-:219）：`!wroteOutput && !resultOutput?.handled` 时补写空投影（§4.4），未被请求退出则 `await resultOutput?.finish()`（注释原文「A requested exit is finished by the host, which owns its pending write.」）。

### 1.3 「命令运行时只在需要时加载」在入口侧的体现

入口不做准入判断，准入在 `src/cliOneShot.ts`；但入口决定「加载哪三个产物」（§1.1 表）。这条分工的效果：`rea --version`、`rea <cmd> --help`、`rea completions bash` 都不会把 provider 模块图拉起来。实测依据：`src/cliOneShot.ts 函数：runOneShotCli` 在 :168 才 `await import("./cliLoader.js")`，其上一行注释原文「Loaded only now: the documents above answer without the command catalog.」。

### 1.4 `exit` 回调的清理顺序（不可换）

`scripts/rea.mjs` 的 `exit` 回调（:137-:169）内部顺序：

1. `if (exiting) return`（:140）——注释原文「Registration and command presentation can request exit again after a failed document write. The first request owns shutdown.」
2. `exiting = true`（:141），随后进入一个 void 的 async 闭包，`let status = code`（:143）。
3. `closeCliResources()`（:144-:151）：失败写 stderr `Failed to close CLI resources: ${cleanupFailureText(cleanup)}`，且 `if (status === 0) status = 1`。
4. `finishOutput()`（:152-:158）：失败且 `!stdoutClosed` 时写 stderr，并同样把 0 抬到 1。
5. `process.exitCode = stdoutClosed ? SIGPIPE_EXIT_STATUS : status`（:163）。
6. `setTimeout(() => process.exit(process.exitCode), EXIT_DRAIN_GRACE_MS).unref()`（:164-:167）。

第 6 步是 7.0.0 的新形态，注释原文：「`process.exit()` shuts the platform down without tearing the isolate down, so a V8 compile thread waiting for a collection can deadlock that shutdown. Let the event loop drain instead, and force the exit only when a handle outlives a short grace.」`EXIT_DRAIN_GRACE_MS` 的取值是 `1_000`（`scripts/rea.mjs 函数：EXIT_DRAIN_GRACE_MS 偏移：+0`）。[推导] 旧篇里「直接 `process.exit`」的写法会让管道读端还没排空就被截断，新写法把「排空」与「强制」分开，宽限期 1 秒。

### 1.5 SIGPIPE → 141 的完整链路（现行版本）

```mermaid
sequenceDiagram
  participant R as "读端（例：head）"
  participant S as "process.stdout"
  participant L as "scripts/rea.mjs"
  participant O as "cliResultOutput / runOneShotCli"
  R-->>S: 提前关闭管道
  S-->>L: "error（EPIPE 或 ENOTCONN）"
  L->>L: guardClosedStdout：stdoutClosed = true，exitCode = 141
  O->>L: writeStdout(output)
  L->>L: stdoutClosed 为真 → 直接 return（不报错、不再写）
  O->>L: exit(code, finishOutput)
  L->>L: status 与清理完成后 exitCode = stdoutClosed ? 141 : status
  L->>L: setTimeout(process.exit, EXIT_DRAIN_GRACE_MS).unref()
```

四个落点（实读）：

- `scripts/rea.mjs 函数：guardClosedStdout 偏移：+0`（:220）：`process.stdout.on("error")`；判定为读端已关 → `stdoutClosed = true` + `process.exitCode = SIGPIPE_EXIT_STATUS` + return；否则注释原文「Other failures stay unhandled unless a pending JSON write reports them.」并以 `if (process.stdout.listenerCount("error") === 1) throw cause;` 保持「只有一个监听器时才升级」。
- `scripts/rea.mjs 函数：isClosedReaderFailure 偏移：+0`（:236）：`cause?.code === "EPIPE" || cause?.code === "ENOTCONN"`；JSDoc 原文「A write failure that means the stdout reader has gone. A pipe reports EPIPE; macOS can report ENOTCONN when the reader closes a socket-pair stdout.」——`ENOTCONN` 是相对旧版的新增判定。
- `scripts/rea.mjs 函数：writeStdout 偏移：+0`（:240）：`if (stdoutClosed || output.length === 0) return;`；注释原文「Writable callbacks run in order. The last real write covers earlier ones. guardClosedStdout owns stream errors and their process status.」并把写操作挂进 `pendingStdoutWrite`。
- `src/cliOneShot.ts 函数：runOneShotCli 偏移：+152~+153`：catch 尾部 `host.setExitCode(host.stdoutClosed() ? host.closedStdoutStatus : 1)`——一次性命令自己发现读端已关时也回 141。

组 JSDoc（`scripts/rea.mjs` :209-:214）原文：「A reader that closes the pipe early, as `rea ... | head` does, has declined the rest of the output. Stop writing without reporting a failure, and exit with the status a SIGPIPE-terminated writer reports. MCP stdio keeps its own client lifecycle.」

### 1.6 分发失败与清理失败归并成 AggregateError

`scripts/rea.mjs` 的 `try/catch/finally`（一次性 CLI 分支）：

- catch（:171-:176）：若 `isClosedReaderFailure(cause)` 成立 → `stdoutClosed = true` + `process.exitCode = SIGPIPE_EXIT_STATUS`；否则 `dispatchFailure = cause`。
- finally（:177-:200）：先 `await closeCliResources?.()`（:181，注释「Serve and output rendering can throw after a worker is parked. Stop it on that path too, and keep the dispatch failure when both fail.」）；清理失败时若 `!exiting`：
  - 没有 `dispatchFailure` → 写 stderr 并把 `process.exitCode` 从 0/undefined 抬到 1（注释原文「A handled command result already owns stdout and its exit status.」）；
  - 已有 `dispatchFailure` → `new AggregateError([dispatchFailure, cleanup], "CLI dispatch failed and the JavaScript analysis worker remained owned")`（:193-:197）。
- 末尾守卫（:201-:206）：`if (!exiting && dispatchFailure !== undefined && !(stdoutClosed && isClosedReaderFailure(dispatchFailure))) throw dispatchFailure;`——读端已关且失败就是「读端已关」这一件事时，不再向外抛。

`src/cli.ts` 末尾有「直接执行注册表就报错」的守卫：`src/process/CurrentEntrypointPath.ts 函数：isDirectEntrypoint 偏移：+0` 在 `src/cli.ts`:187 被调用 → 写 stderr `dist/cli.js is the command registry, not the CLI entry point. Run \`rea\` (scripts/rea.mjs) instead.`（:188-:190）+ `process.exitCode = 1`（:191）；注释原文「Direct execution needs a visible failure pointing to the dispatcher. Imports only expose the registry. A normal exit lets piped stderr drain completely.」

---

## 2 一次性命令的准入与分发：`src/cliOneShot.ts`（220 行）+ `src/cli/cliShell.ts`（152 行）

### 2.1 分层图（7.0.0 形态）

旧的「四层 serve 包装链」已不存在。现在 CLI 分层是**三段顺序 + 一条分发序列**：

```
scripts/rea.mjs（入口分流 / 流治理 / 退出治理）
  │  只注入 OneShotCliHost，不调 createCli
  ▼
runOneShotCli（准入：补全词判定 → 输出参数 → 版本报告 → 配置错误 → Amp 作用域拒绝 → 用户配置 → 懒加载运行时）
  │  runtime.createCli(resultOutput).serve(cliArguments, { stdout, exit })
  ▼
createCliShell（注册 + 一条 serve 分发序列）
  ├─ completions.complete            （补全协议：词是传输数据）
  ├─ parseCliGlobalArguments         （内置参数一次读取，后续消费者不再扫 argv）
  ├─ completions.writeScript         （completions <shell>）
  ├─ isMcpRegistrationCommand        → 动态 import ./mcpRegistration.js
  ├─ reportUnknownMcpSubcommand
  ├─ serveDiscovery(...) ?? runCliCommand(...)   （文档类答案 vs 真正跑命令）
  └─ completionHelpNote(global)      （最后追加 Zsh 提示）
  ▼
runCliCommand（命令查找 → parseCliArgv → 证据投递/保留 → 结果输出 → 计时）
```

要点：**包装链消失了，取而代之的是「准入 → 一条分发序列」。** [推导] 旧形态把策略挂在中间件次序上，出错点分散；7.0.0 把「必须先知道的事」集中在 `runOneShotCli` 的线性前段，把「按命令名分流」集中在 `serve` 的线性序列，两者都是可读可测的顺序代码，没有隐式洋葱层。

### 2.2 补全词为什么要在解析之前被截走

`src/cli/completions.ts 函数：createCliCompletions 偏移：+0`（:118）返回 `complete` / `writeScript` 两个方法；JSDoc 原文「One tree owns command scope; completionProtocol owns candidates and shell encoding. `complete` answers the shell's completion protocol, whose words are transport data; `writeScript` answers `completions <shell>`」（:113-:117）。

两条独立的证据说明「补全词是传输数据，不是命令」：

1. 分发侧先问补全：`src/cli/cliShell.ts 函数：serve 偏移：+4~+8`（:112-:116）——`completions.complete` 命中就 `return Promise.resolve()`，连 `parseCliGlobalArguments` 都不跑；随后才解析全局参数，再试 `writeScript`。
2. 准入侧对应地跳过全局解析：`src/cliOneShot.ts 函数：runOneShotCli 偏移：+5~+9`（:67-:71），注释原文「Completion words are transport data, including partial output flags.」——`cliCompletionShell(host.environment)` 有值时 `global` 保持 `undefined`，`cliArguments` 直接用原始 argv，`outputOptions` 走 `parseCliOutputArguments([])`。

[推导] 若先做全局解析，补全请求里残缺的 `--format` / `--token-limit` 会被当成「缺值」而报错，补全协议就废了。补全候选本身由 `src/cli/completionProtocol.ts`（376 行）编码；`src/cli/completions.ts 函数：complete 偏移：+0`（:129）只负责从环境（`COMPLETE` / `_COMPLETE_INDEX` / `_COMPLETE_BASH_LINE` / `_COMPLETE_BASH_FRAGMENT`）还原 shell 的问题。

**顺序细节**：`writeScript` 只在「恰好 `completions <shell>`」时命中（`src/cli/completions.ts 函数：writeScript 偏移：+0`，:189；判定 :198-:203），并且注释「Help, manifests and server controls precede a completion script.」（:204）——带 `--help` / `--llms` 之类的 flag 会让 `writeScript` 返回 false，把答案让给发现层（`src/cli/discovery.ts`）。

### 2.3 内置参数：一次读取，所有消费者读事实

`src/cliBuiltinArguments.ts 函数：parseCliGlobalArguments 偏移：+0`（:127）把 argv 拆成 `CliGlobalArguments`（`src/cliBuiltinArguments.ts 接口：CliGlobalArguments 偏移：+0`，:58；JSDoc 原文「One invocation's global arguments, read once from the caller's argv. Consumers read these facts instead of scanning argv again.」）。

| 抽取动作 | 落点（偏移相对 :127） | 说明 |
|---|---|---|
| 无值内置 flag 从任意位置摘出 | `+11~+18`（:138-:144） | `CLI_BUILTIN_FLAGS`（:27）；`--timings` 被排除在这一支，交给下面的计时扫描 |
| `--version` 后紧跟值时不当内置 | `+13~+14`（:140-:141） | 注释原文「A following value belongs to a command-local `--version` option.」 |
| 带值输出 flag 连同其值登记 | `+19~+22`（:146-:149） | `spacedOutputValue`（:12）/ `VALUED_OUTPUT_FLAGS`（:4）；登记的是索引，后续 `readCliOutputArguments` 按索引跳过 |
| 计时 flag 在命令词里继续识别 | `+33~+45`（:160-:172） | `cliTimingFlagValue`（:45）：`--timings` / `--no-timings` / `--timings=<text>`；`--` 之后停止识别（`globalsEnded`） |
| 归一化前置 | `函数：normalizeCliArguments 偏移：+0`（:85） | 例如把根级 `--update` 视作 `update` 别名（:115-:117 一带） |

**与旧篇的差异**：旧形态里「内置参数归一」是 serve 包装链的一层（在 `--` 两侧都能识别 flag）。现在这件事发生在入口判别（`classifyCliEntrypoint`）与 `parseCliGlobalArguments`，命令解析器 `parseCliArgv` 只看到「命令自己的词」。[推导] 因此「命令里有一个叫 `--json` 的自有选项」这类冲突不再需要中间件仲裁。

### 2.4 位置参数与未知 flag：解析器一家负责

旧篇的 strict 位置参数层（`src/cli/strictPositionals.ts` + `AsyncLocalStorage` 传未绑定位置参数 + 重跑 SDK parser）在 7.0.0 **整层删除**。现在多余位置参数由解析器直接产出判别失败：

- `src/cli/argvParser.ts 类型：CliArgvFailure 偏移：+0`（:44）的 `kind` 变体：`parse` / `flag_spelling` / `surplus`（:55）/ `dry_run` / `validation`。
- surplus 的产出点：`src/cli/argvParser.ts 函数：parseCliArgv 偏移：+105~+112`（:314-:321），文案 `Unexpected positional arguments: <JSON 引号逐个包裹，空格连接>。`
- 未知 flag 与建议：`src/cli/argvParser.ts 函数：unknownFlagFailure 偏移：+0`（:190）——`Unknown flag: --x`（:198）；有近似声明时 `Unknown flag: --x. Did you mean --y?`（:200-:205）。
- 缺值：`parseCliArgv 偏移：+72`（:281）`Missing value for flag: --token-limit`。
- 短别名堆叠限制：`parseCliArgv 偏移：+79`（:288）与 `偏移：+83`（:292）`Non-boolean flag -x must be last in a stacked alias`。
- 变元位置参数必须是最后一个：`parseCliArgv 偏移：+118~+120`（:327-:329）`Variadic arg "…" must be the last key in the args schema`。
- 文件级 JSDoc 口径（:12-:26）原文摘录：「documented spelling is `--kebab-case` except for `--evidence_output`… A boolean option is set by its bare flag and cleared by `--no-<flag>`; `--flag=value` and `--flag value` both bind a value… a short alias may be stacked (`-ab`) when all but the last are booleans or counts; a count option adds one per occurrence (`-vvv`). `--` is not a separator here: after the command it is an unknown flag.」

失败再投影成人能看的形态：`src/cli/argumentErrors.ts 函数：cliArgumentFailure 偏移：+0`（:51）——注释原文「Unknown flags, missing values and surplus positionals are argv parse failures like a misspelled flag; UNKNOWN stays reserved for unexpected errors.」（:56-:57）→ 非 `validation` 一律 `code: "PARSE_ERROR"` + `retryable: false`，surplus 额外追加 ` Use '<cli> <command> --help' for the declared argument shape.`（surplus 支 :63）；`validation` 走 `code: "VALIDATION_ERROR"` + `ARGUMENT_GUIDANCE`（`src/cli/argumentErrors.ts 常量：ARGUMENT_GUIDANCE 偏移：+0`，:20，原文 "REA could not read the command arguments. Check the named argument and its expected type, then try again."）+ 逐字段 `fieldErrors`。

渲染分叉：`src/cli/argumentErrors.ts 函数：renderCliCommandFailure 偏移：+0`（:139）——`human = stdoutIsTerminal && !controls.formatExplicit`（:151，注释「Usage text is terminal presentation; a requested document or count wins.」），人类终端 + 有 fieldErrors → 走 `validationUsage`（:111）打印逐字段 `Error: …` + "See below for usage." + 完整 usage；否则走结构化信封 `renderFailure`；`--token-count` 且格式不是 `jsonl` → 只回估算 token 数（:163-:164）。

### 2.5 敏感值：一条跨层剔除链（不再是包装层）

旧篇的 `excludeDeclaredSensitiveArguments` / `explicitSensitiveArguments.ts` / `explicitSensitiveValueOptions` / `reportDeclaredOutputRejection` 全部不存在。现行链路六站：

| 站 | 锚点 | 责任 |
|---|---|---|
| 1 声明 | `src/cliBuiltinArguments.ts 函数：declaredSensitiveValues 偏移：+0`（:324）；声明词常量 `src/cliBuiltinArguments.ts 常量：FLAGS 偏移：+0`（:315，`["--sensitive-value", "--sensitiveValue"]`） | JSDoc 原文「Read declarations from the tokens left for command parsing. The command parser rejects a malformed token before it reaches later declarations, so this scan is independent of parse success. A token following a declaration flag counts as declared even where the command parser would bind it to another option.」（:317-:323）；接受 `--flag=value` 与 `--flag value` 两种写法，`values.delete("")` 在 :340 |
| 2 命令侧启用 | `src/cli/runCliCommand.ts 函数：runCliCommand 偏移：+36~+39`（:143-:146） | 只有该命令 schema 里有 `sensitiveValue` 才取值：`entry.definition.options?.shape.sensitiveValue === undefined ? [] : declaredSensitiveValues(global.command)` |
| 3 失败渲染前剔除 | `src/cli/argumentErrors.ts 函数：redactCliCommandFailure 偏移：+0`（:94） | JSDoc 原文「Paths and expectations remain schema facts; caller text is redacted before rendering.」——只 redact `failure.message` 与每条 `fieldError.received` / `fieldError.message`，schema 事实（路径、期望）保留 |
| 4 输出参数文案剔除 | `src/cli/cliOutput.ts 函数：validateCliOutputControls 偏移：+0`（:264）内部把 `invalidValue` 用 `redactExplicitText(..., declaredSensitiveValues(global.command))` 包裹（调用点 :215-:221 一带） | 无效值本身可能是敏感值，不能回显 |
| 5 证据投递前剔除 | `src/cli/analysisEvidenceDelivery.ts`（1225 行，投递入参成员 `sensitiveValues` 在 :72；`redactExplicitFailure(error, input.sensitiveValues ?? [])` 在 :103、:191、:1099） | 领域函数 `src/domain/explicitSensitiveFailure.ts 函数：redactExplicitFailure 偏移：+0`（:69） |
| 6 底层替换 | `src/domain/explicitSensitiveValues.ts 函数：redactExplicitText`（:198） | 注释原文 "Replace declared literal text values without guessing sensitivity from names."；同文件 :16-:24 另有传输凭证头清单（`TRANSPORT_CREDENTIAL_HEADERS` / `isTransportCredentialHeader`），与「显式声明的敏感值」是两套并行的剔除口径 |

[推导] 这条链的形状变了但不变量没变：**剔除发生在「写出去」之前，而不是「解析之前」**。旧包装链把敏感值从 argv 里拿掉，会让命令自己也看不见它；现在的做法是命令可以正常用它（例如作为要搜索的字符串），只有在进入文本输出、错误信封、证据回执前一刻才做替换。这与 AGENTS.md 的「Redact transport authentication credentials and explicitly marked sensitive values; do not infer secrecy from names」一致。

### 2.6 旁挂的三件事：默认值呈现、更新检查、日志级别

- 命令默认值呈现：`src/cli/omittableDefaults.ts 函数：presentOmittableDefaults 偏移：+0`（:19）在 `src/cli/cliShell.ts 函数：createCliShell 偏移：+32`（:102）被调用，紧跟注册之后。
- 更新提示只在人类终端出现：`src/cli/updateNotice.ts 常量：UPDATE_CHECK_FLAG 偏移：+0`（:44，值 `"--incur-update-check"`）——flag 名里的 `incur` 是 7.0.0 保留的历史拼写，不代表依赖（§4.4 的[观察]、问题清单 P1-2）；读取方 `函数：availableUpdate`（:278）与 `函数：updateNoticeCta`（:305）在 `src/cli/runCliCommand.ts 函数：runCliCommand 偏移：+29~+35`（:136-:142）使用，前置条件是 `human = process.stdout.isTTY === true && !controls.formatExplicit`（:135）。这个隐藏 flag 的另一条路径是「分离刷新」：`src/cli/discovery.ts 函数：serveDiscovery 偏移：+0`（:505）在回答一切请求之前先检查它，命中就 `await refreshUpdateCache(...)`（`src/cli/updateNotice.ts 函数：refreshUpdateCache 偏移：+0`，:331）直接返回——注释原文「The refresh writes nothing and answers before every other flag.」。刷新与提示解耦：刷新在发现层最前，提示在命令层末尾（§3.4 的 CTA 注入）。
- 日志级别在注册之前定死：`src/cli/cliShell.ts 函数：createCliShell 偏移：+7~+14`（:77-:84）解析 `REA_LOG_LEVEL`，注释原文「The executable reports an invalid level before every command except doctor. Doctor keeps going so its readiness report can name REA_LOG_LEVEL.」→ 不合法时 `createLogger("cli", "silent")`。

### 2.7 顺序不可换（按新代码重新论证）

| 顺序 | 若换掉的后果（依据） |
|---|---|
| 运行时准入先于任何编译产物 import（`scripts/rea.mjs`） | 注释直说：编译产物在 link 阶段才报错，`exitCode` 拦不住 import（§1.1） |
| `completions.complete` 先于 `parseCliGlobalArguments` | 残缺的输出 flag 会被当缺值报错，补全协议失效（§2.2） |
| 准入四件事（版本报告 / 输出参数错误 / 配置错误 / Amp 作用域拒绝）先于加载命令运行时 | 注释原文「Loaded only now: the documents above answer without the command catalog.」（`src/cliOneShot.ts`:167）；否则 `--version` 也要付整棵 provider 模块图的成本 |
| `isMcpRegistrationCommand` 先于 `reportUnknownMcpSubcommand` 先于发现/运行 | 注册类命令有自己的审批与文件写入流程（§6 第 3 点）；若先跑发现，`rea mcp add --help` 之类会被根帮助吞掉 |
| `serveDiscovery(...) ?? runCliCommand(...)` 用 `??` 串起来 | `函数：serveDiscovery` 返回 `undefined` 是显式「这不是文档类请求」的信号（`src/cli/discovery.ts` JSDoc「Returns undefined when the invocation asks for something else.」）；换成先跑命令，`--help` 会被真正执行 |
| `completionHelpNote(global)` 追加在最后 | 它是对 `completions … --help` 答案的补充，写在前头会把答案本身拆开（`src/cli/completions.ts 函数：completionHelpNote 偏移：+0`，:30） |
| `closeCliResources` 先于 `finishOutput` 先于置 `exitCode` | 旧篇结论在 7.0.0 依然成立且更明确：`src/cli/commandCancellation.ts 函数：close 偏移：+0`（:46）的注释「Release signal ownership only after the resource owner confirms cleanup」；`src/cliOneShot.ts 函数：exit` 语义（`OneShotCliHost.exit` 的注释，:49 处「The command asked to end the process with `code`. The host owns that exit and must drain `finishOutput` after closing the owned resources.」）把顺序写进接口 |

---

## 3 命令注册家族：家族 → 注册表 → 懒加载

### 3.1 家族分组（`src/contracts/toolFamilyIds.ts` + `src/cli/cliCommandRegistrations.ts`）

CLI 命令不是一张手工排的大表，而是「工具家族 → 家族内 registrar id 列表 → 展平成注册顺序」三步。家族 id 的真源是 `src/contracts/toolFamilyIds.ts 常量：TOOL_FAMILY_IDS 偏移：+0`（:8，19 个 id）；JSDoc 原文「Selectable tool-family ids in catalog order… Kept separate from the contract definitions so startup configuration can validate `REA_MCP_TOOL_FAMILIES` without loading the canonical schema graph that the deferred MCP runtime deliberately avoids.」——同一份家族清单同时约束 CLI 与 MCP（`函数：registerToolFamilies`（:49）注释原文「Invoke one registrar per published family, in TOOL_FAMILY_IDS order. Both CLI and MCP pass a complete map; a new id fails those call sites.」）。

家族内映射在 `src/cli/cliCommandRegistrations.ts 常量：CLI_FAMILY_REGISTRATIONS 偏移：+0`（:328），JSDoc 原文「Registrars of setup and of each published tool family. Every family id must appear, so a new family decides its CLI commands; enhanced workflows are MCP tools whose CLI entry points live with core analysis.」（:323-:327）。实测家族行（20 组、合计 68 个 id，测量命令：解析 `:333-:405` 的 id 字符串）：

| 家族 | id 数 | registrar ids |
|---|---|---|
| setup | 2 | setup, userConfig |
| direct | 1 | coreAnalysis |
| enhanced | 0 | ——（enhanced 工作流是 MCP 工具，CLI 入口归 coreAnalysis） |
| native | 4 | reverseEngineering, cutter, utility, binaryDiagnostics |
| artifact | 27 | wasm, apkSignature, capture, signal, evm, desktopApplication, releaseExposure, go, il2cpp, labview, model, gpu, rust, pythonPyc, baml, protobufDescriptors, managedFeatureInventory, debPackage, nugetNupkg, vsixPackage, ociImageLayout, yara, erlang, v8CodeCache, mavenGradleMetadata, sqlite, artifact |
| managed / firmware / uefi / android / pcap / flutter / frida / apktool / jeb / adb | 各 1 | 同名 id |
| browser | 5 | browser, webRuntime, webNetworkCapture, advancedBrowser, browserScenario |
| electron | 3 | electron, javaScriptApplication, javaScriptRuntimeReconciliation |
| javascript-runtime | 1 | javaScriptRuntimeObservation |
| application | 14 | guidance, guidedWorkflow, sourceToBundle, staticObservedEndpoints, analysisView, evidence, environment, process, desktopCapture, javaScriptRecovery, webScript, webModule, webSourceLocation, application |
| session | 1 | nativeFunctionMatching |

注册顺序的真源：`src/cli/cliCommandRegistrations.ts 常量：CLI_REGISTRATION_ORDER 偏移：+0`（:409-:412），注释「Registration order: setup, then each family in catalog order.」；实现是 `["setup" as const, ...TOOL_FAMILY_IDS].flatMap((family) => CLI_FAMILY_REGISTRATIONS[family])`。三份清单的一致性已实测（测量命令：awk 提取三方 id 集合做 `diff`）：`CLI_COMMAND_REGISTRATIONS`（:13）68 个 id = 家族映射里的 68 个 id = `src/cli.ts 常量：CLI_COMMAND_MODULES 偏移：+0`（:86-:155）里的 68 个条目，三方 `diff` 为空。

**[观察] 「68 个 id，但不是 68 个文件」**（测量命令：`grep -c '^import \* as' src/cli.ts`；`grep -o 'from "\./cli/[A-Za-z0-9]*Commands\.js"' src/cli.ts | sort -u`；`ls src/cli/*Commands.ts` 与前者做差集）：`src/cli.ts` 共 **67** 条 `import * as …Module`（:16-:82），其中 **64** 条指向 `./cli/*Commands.js`、**3** 条指向非 Commands 的宿主模块（`javascriptApplicationAnalysis.js` :66、`sourceToBundleCommand.js` :70、`staticObservedEndpointsCommand.js` :71）。68 个 id 里有两条复用同一模块——`javaScriptRuntimeReconciliation`（:138）与 `electron`（:137）都指向 `electronModule`。反过来，69 个 `*Commands.ts` 里有 **5 个不出现在** `src/cli.ts` 的 import 里，它们是家族内聚合文件、被上层消费：`browserContractCommands.ts`（被 `browserCommands.ts` / `webRuntimeCommands.ts` / `browserAdvancedCommands.ts` import）、`coreBinaryCommands.ts` 与 `coreNativeCommands.ts`（被 `coreAnalysisCommands.ts` import）、`nativeCallCommands.ts`（被 `utilityCommands.ts` import）、`mcpBuiltinCommands.ts`（被 `cliShell` / `completions` / `discovery` / `mcpRegistration` 直接消费，不经注册表）。`src/cli/*Commands.ts` 共 69 个文件 / 9,868 行；`*Command*.ts` 非测试共 87 个。

### 3.2 registrar 的四种形态（`src/cli/cliCommandRegistration.ts`，74 行）

| 形态 | 声明 | 传给 register 回调的 context | 典型用户 |
|---|---|---|---|
| `plain` | `src/cli/cliCommandRegistration.ts 函数：plain 偏移：+0`（:37） | `CliRegistrationContext` | setup（:14）、frida（:189）、javaScriptApplication（:234） |
| `cliRegistrar` | `src/cli/cliCommandRegistration.ts 函数：cliRegistrar 偏移：+0`（:48） | `context.cli, context.logger` | 29 个家族 id |
| `cliRegistrarWithEnvironment` | `src/cli/cliCommandRegistration.ts 函数：cliRegistrarWithEnvironment 偏移：+0`（:57） | `context.cli, context.logger, context.environment` | 32 个家族 id（如 apkSignature :65） |
| `withAnalysis` | `src/cli/cliCommandRegistration.ts 函数：withAnalysis 偏移：+0`（:71） | `CliAnalysisRegistrationContext`（带 `analysis: DirectAnalysis`） | coreAnalysis（:24）、utility（:47）、artifact（:153）、managed（:163） |

`src/cli/cliCommandRegistration.ts 接口：CliRegistrationContext 偏移：+0`（:9-:17）成员：`cli / logger / environment / savedDefaults / fridaInstrumentation / javascriptAnalysis`；`src/cli/cliCommandRegistration.ts 接口：CliAnalysisRegistrationContext 偏移：+0`（:20-:22）在其上追加 `analysis`。`src/cli/cliCommandRegistration.ts 类型：CliCommandRegistration 偏移：+0`（:25-:35）是判别联合：`analysis: false` 分支的 register 拿 `CliRegistrationContext`，`analysis: true` 分支拿 `CliAnalysisRegistrationContext`——**4 个 `withAnalysis` 用户就是运行时需要 `DirectAnalysis` 的全部家族**（[推导] 旧篇「三种注入形态 + 旁挂 createCli 偏移」的说法作废；偏移列随 `createCli` 缩到 21 行而失去意义）。

`analysis ??=` 的实现点：`src/cli/cliShell.ts 函数：registerCommands 偏移：+0`（:48）——JSDoc 原文「Run each registrar, creating analysis once for those that declare it.」；`!registration.analysis` 直接注册，`registration.analysis === true` 且 `options.createAnalysis === undefined` 时抛 `A CLI registrar needs analysis that was not provided`（:58-:59），否则 `analysis ??= options.createAnalysis(context.environment)`（:60）后传入——**四个分析家族共享同一个 `DirectAnalysis` 实例，第一个触达的家族创建它**。

### 3.3 命令主干道：`registerContractCommand`（`src/cli/contractCommand.ts`，502 行）

7.0.0 的命令实现主干道是「工具契约 → CLI 命令」的投影器，不再是逐命令手写包装：

- `src/cli/contractCommand.ts 函数：registerContractCommand 偏移：+0`（:259）：JSDoc 原文「Register one CLI command described from a tool contract. The handler receives the contract input, with caller paths made absolute.」；内部经 `describeContractCommand` → `commandPositionals`（:209）/ `commandOptions`（:220）拆位置参数与选项，最后调 `src/cli/commandRegistry.ts 函数：registerCliCommand 偏移：+0`（:102）入表。
- 入表唯一、重复即抛：`registerCliCommand` 的注释原文「Register one command: record it in REA's command table, in registration order. The dispatcher reads this table; every command is registered here.」；`registry.byName.has(name)` → `throw new Error(\`CLI command ${name} is registered twice\`)`（:119-:120）。
- 表的形状：`src/cli/commandRegistry.ts 接口：CliCommandEntry 偏移：+0`（:75-:89，`name / definition / operations / source`）；命令查找 `src/cli/commandRegistry.ts 函数：cliCommand 偏移：+0`（:137）；JSDoc「Resolve a command identity from the same records the dispatcher serves.」。`src/cli/types.ts 接口：CliInstance 偏移：+0` 注释原文「REA's flat command registry and its one-shot invocation boundary.」——[观察] `CliInstance` 已经是 REA 自己的扁平注册表接口（`name` + `serve` 两个成员），不再是外部框架的类。
- 使用广度（实测）：`grep -rl 'registerContractCommand(' src/cli --include='*.ts'`（排除定义文件与测试）= **61 个文件**；`from "./contractCommand.js"` 的非测试 importer = 66 个文件；调用点 150 处。

### 3.4 runner 家族（`src/cli/contractCommandRunners.ts`，412 行）

`registerContractCommand` 的最后一个参数是 runner——一个 `(input, context) => Promise<Value>`。runner 不是逐个手写，而是由一族构建器合成（全部为 `src/cli/contractCommandRunners.ts` 的导出，声明行实读）：

| runner 构建器 | 声明 | 用途（JSDoc 摘要） | 调用点（src/cli 非测试） |
|---|---|---|---|
| `函数：inspectWithService 偏移：+0`（:108） | 一次性服务 inspect：`owned.inspect(input, {signal})` 后 `finishCliEvidenceCommand` 关闭 owner，再 `projectCliAnalysisResult` | 31 |
| `函数：runOnSessionTarget 偏移：+0`（:136） | JSDoc「Open the session target as an MCP session would hold it, with the opening fields the caller selected, and run the contract operation on the remaining input. A projection with `evidenceDelivery` delivers complete Evidence or a summary beside its bundle.」 | 5 |
| `函数：runDirectOnTarget 偏移：+0`（:210） | 不经会话直接跑在目标上 | 4 |
| `函数：runOnEvidenceTargets 偏移：+0`（:270） | 在既有 Evidence 目标上跑 | 1 |
| `函数：analyzeWithService 偏移：+0`（:355） | 分析型命令 | 10 |
| `函数：deliverWithService 偏移：+0`（:375） | 交付型命令 | 26 |
| `函数：deliverCompleteWithService 偏移：+0`（:406） | 交付 + 完整 Evidence | 4 |
| `函数：bindProviderInspection 偏移：+0`（:46） | 把 provider 的 operation 绑定成可关闭的一次性服务 | 6 |
| `函数：createArtifactInspectionService 偏移：+0`（:63） | JSDoc「Own a fresh artifact scope for one CLI inspection.」 | 4 |
| `接口：EvidenceInspectionService 偏移：+0`（:37） | `inspect(input, {signal}) + close()` | —— |

**与旧篇的对照**：旧形态按「注册器各自手写包装 + createCli 偏移注入依赖」组织；7.0.0 是「家族 registrar 选形态 → `registerContractCommand` 投影契约 → runner 构建器合成执行与 Evidence 投递」。[推导] 这让「CLI 命令与 MCP 工具共享同一条契约路径」成为结构保证而不是约定：同一个 `contract` + 同一个 runner 家族，同时服务两侧（Evidence 语义见 [06 · 域层](06-域层-Evidence与错误代数.md)）。

### 3.5 逐行走读：`src/cli/apkSignatureCommands.ts`（41 行，最小编户）

JSDoc 原文：「CLI shares selected delivery and complete-Evidence publication with other artifact tools.」（:10）。全函数（:11-:40）一次 `registerContractCommand` 调用：

| 片段 | 锚点 | 说明 |
|---|---|---|
| 契约 | `src/composition/apkSignature.js 常量：apkSignatureModule` 的 `.contract`（import 于 `src/cli/apkSignatureCommands.ts`:4） | 契约是唯一真源，CLI/MCP 共用 |
| 投影 | `src/cli/apkSignatureCommands.ts 函数：registerApkSignatureCommands 偏移：+0`（:11）体内 :16-:35 | `description` + `pathWithEvidence`（来自 `src/cli/contractCliDescription.ts`，复用「路径 + Evidence 输出」两字段投影）+ `viewDelivery` + `fields` |
| runner | `src/cli/contractCommandRunners.ts 函数：deliverCompleteWithService 偏移：+0`（:406）体内调用 | 服务工厂 `() => apkSignatureModule.create(environment)`（:37）——每次调用新建一次性服务；`APK_SIGNATURE_PROVIDER_IDENTITY.id` 作 provider 标识 |
| registrar 形态 | `src/cli/cliCommandRegistrations.ts` :65 `apkSignature: cliRegistrarWithEnvironment(...)` | 因此 `registerApkSignatureCommands(cli, logger, environment)` 恰好三参 |

### 3.6 逐行走读：`src/cli/setupCommands.ts`（463 行，注册器大户）

`src/cli/setupCommands.ts 函数：registerSetupCommands 偏移：+0`（:44-:57）按三条子注册器拆分，JSDoc 原文「Register setup, doctor, uninstall, and update CLI commands.」（:43）：

| 子注册器 | 锚点 | 命令 | 要点 |
|---|---|---|---|
| `函数：registerSetupCommand 偏移：+0`（:59） | `CLI_COMMANDS.setup` | `yes`（免提示审批）、`installHopper`（--install-hopper）、`installAgentenv`（"With --desktop-build, also install the agentenv-framework release bundles target with uv"）等选项；注释「Existing client skill destination to update; repeatable」（:96） | setup 的计划变更需审批（`--yes` 才免提示） |
| `函数：registerDoctorCommand 偏移：+0`（:152） | `CLI_COMMANDS.doctor` | 选项 `target / client / provider / skill`；run 里 `withCommandCancellation` + `logCliCommand`，动态 import `../application/Doctor.js` 与 `../doctorRuntime.js`，`createSystemDoctorHost(environment, signal, HOST_PLATFORM, savedDefaults)`（:182-:195） | doctor 是「只读就绪检查」，接取消信号 |
| `函数：registerMaintenanceCommands 偏移：+0`（:202） | `CLI_COMMANDS.uninstall` / `CLI_COMMANDS.update`（:246） | uninstall 有 `project` / `purgeData` 选项 | uninstall/update 与 setup 同属维护族 |

**[观察] 6.8.0 的「安装审批闸门」变体**：旧篇记录的 `install: () => { throw … }`（把 Incur 的 `--update` 安装器改抛错）已不存在；`--update` 现在是根级发现层拒绝：`src/cli/discovery.ts 常量：CLI_UPDATE_REFUSAL 偏移：+0`（:64-:68），注释原文「REA's verified update command is the only CLI installation workflow.」，文案 `Use 'rea update' to update the identified installation. The '--update' alias accepts only global output flags.`——先拒绝、后给正解。

supported client 的真源是 `src/cli/clientNameInput.ts`（非 setup 文件）：`src/cli/clientNameInput.ts 常量：supportedClientIds 偏移：+0`（:10，私有，来自 `SUPPORTED_CLIENT_DEFINITIONS`）、`src/cli/clientNameInput.ts 常量：supportedClientSchema 偏移：+0`（:56）、`src/cli/clientNameInput.ts 常量：skillClientSchema 偏移：+0`（:66，`["shared", …supportedClientIds]`，常量在 :63）。setup 与 doctor 的 `client` 选项都消费这两个 schema（`src/cli/setupCommands.ts` :90/:94/:165）。

### 3.7 懒加载：一次性命令只加载自己的 registrar

`src/cliLoader.ts 函数：loadCliRuntime 偏移：+0`（:76）按调用一次 `src/cliLoader.ts 函数：selectCliRegistrations 偏移：+0`（:41）决定加载范围，JSDoc 原文（:32-:40）：

> The registrars the command these arguments run needs, or undefined when the complete CLI must answer, as it does for shell completion, which has no global arguments. A standalone version or retired per-command MCP query needs no registrar. A recorded top-level command's `--help`, `-h`, `--schema`, `--llms`, or `--llms-full` only needs that command's registrar. Root help/manifests, unknown names ("did you mean"), other CLI builtins, and a missing or unusable recording all describe or search every command.

判定分支（:45-:61）：`global === undefined` → `undefined`（补全要全量）；`--mcp` + 非空命令 → `[]`；裸 `--version` → `[]`；录制表缺失 → `undefined`；flag 不在 `COMMAND_OUTPUT_FLAGS`（:11，`--json/--full-output/--token-count/--timings/--no-timings/--no-retain`）与 `COMMAND_DISCOVERY_FLAGS`（:21，`--help/-h/--schema/--llms/--llms-full`）内 → `undefined`；命令名在录制表里 → 只返回该命令的 registrar id。

录制表的来源：`src/recordedCliCommandRegistrations.ts`（8 行）——源码运行时恒为 `undefined`，注释原文「recorded from the compiled registration table by `scripts/record-cli-commands.mjs` after compilation. Source runs leave this undefined, so every command loads the complete CLI.」；[推导] 生产安装里该表由构建产物替换，`rea <cmd> --help` 才真正只加载一条命令的模块图。

JavaScript worker owner 的按需加载：`loadCliRuntime` 仅当 `finalizeJavaScriptAnalysis === true` 且 `ids === undefined || ids.includes("coreAnalysis") || ids.includes("javaScriptApplication")` 才创建（:88-:96，注释「Load the JavaScript worker owner only for invocations that can run its registrars; other commands keep their recorded module graph.」）。

---

## 4 输出格式化：读一次控制、写一次结果、失败可恢复

### 4.1 输出控制只从「全局参数」读一次

`src/cli/cliOutput.ts 函数：readCliOutputArguments 偏移：+0`（:149）是唯一解释输出 flag 的地方，JSDoc 原文「Read effective output controls from one invocation's global arguments. The global split decides which tokens are flag values; this reader interprets them, and a valued flag left among the command tokens is missing its value.」`src/cli/cliOutput.ts 函数：parseCliOutputArguments 偏移：+0`（:127）只是 `readCliOutputArguments(parseCliGlobalArguments(arguments_))` 的薄封装（供 `src/cliOneShot.ts` 在无补全词时自己解析 argv 用）。

控制的形状（`src/cli/cliOutput.ts 接口：CliOutputControls 偏移：+0`，:100）：

| 成员 | 来源 flag | 语义（源码注释/文案实读） |
|---|---|---|
| `filterOutput` / `filterPaths` | `--filter-output` | `filterPaths: Result<readonly OutputFilterPath[], OutputFilterError>`；注释「`--filter-output` parsed once; a parse failure fails validation.」 |
| `columns` | `--columns` | 只对「已显式选出的行集合」生效（见 4.3） |
| `format` / `formatExplicit` | `--format` / `--json` | `formatExplicit` 注释「Whether `--json` or `--format` selected the format, rather than the default」；默认 `toon`（:156） |
| `fullOutput` | `--full-output` | 关掉「最小充分答案」的裁剪 |
| `missingValue` / `invalidValue` | 缺值 / 非法值 | 由 `missingCliOutputValueMessage`（:246）与 `函数：cliOutputValueRejection`（:63）产出文案；两者在 :187-:195 用 `??=` 只保留第一条 |
| `tokenCount` / `tokenLimit` / `tokenOffset` / `tokenWindow` | `--token-count` / `--token-limit` / `--token-offset` | 令牌窗口；与结构化输出的互斥见 4.5 |

`src/cli/cliOutput.ts 类型：CliOutputArgumentValidation 偏移：+0`（:87）的失败码只有四种：`UNSUPPORTED_OUTPUT_COMBINATION`、`INVALID_OUTPUT_FILTER`、`INVALID_OUTPUT_VALUE`、`MISSING_OUTPUT_VALUE`。它们的文案示例（实读）：`Invalid format: "x". Expected one of: …`；`Invalid value for --columns: "x". Expected unique, nonempty comma-separated column names.`；`Invalid value for --token-limit: "x". Expected a nonnegative safe integer.`；缺值文案 `--format requires a value, as in --format <value> or --format=<value>.`（`src/cli/cliOutput.ts 函数：missingCliOutputValueMessage 偏移：+0`，:246）。

版本请求与输出 flag 的组合受门控：`readCliOutputArguments` 内 :172-:177 注释「Only these flags can accompany a formatted root version request.」，通过时 `ParsedCliOutputArguments`（:121）带 `versionReportFormat`，由 `src/cli/cliOutput.ts 函数：renderVersionReport 偏移：+0`（:397）渲染；没有格式时返回 `undefined`，交回一次性准入继续走命令路径。

### 4.2 `--filter-output` 的路径文法（`src/cli/outputFilter.ts`，103 行）

旧篇记的 `hasUnclosedFilterSlice` 在 7.0.0 全仓零命中（实测 `grep -rn 'hasUnclosedFilterSlice' src` 无结果）。文法与投影已拆成两个所有者：

- 文法：`src/cli/outputFilter.ts` 文件 JSDoc（:1-:8）原文「The `--filter-output` path grammar: comma-separated paths of dot-separated keys, each optionally followed by an `[index]` or `[start,end]` array slice, such as `foo,bar.baz,a[0,3].name`. Omitted slice bounds reach the respective end of the array. Commas inside brackets belong to the slice. Projection of a result through these paths is owned by the CLI result writer and the JSON Lines selector.」声明点：`src/cli/outputFilter.ts 类型：OutputFilterSegment 偏移：+0`（:12）、`src/cli/outputFilter.ts 类型：OutputFilterPath 偏移：+0`（:17）、`src/cli/outputFilter.ts 类型：OutputFilterError 偏移：+0`（:19，kind：`unclosed_slice` / `extra_slice_bounds` / `invalid_slice_bound` / `invalid_array_index`）、`src/cli/outputFilter.ts 函数：splitPaths 偏移：+0`（:28，「Split on commas outside `[...]`; an empty last path is dropped.」）、`src/cli/outputFilter.ts 函数：parseOutputFilter 偏移：+0`（:93）。
- 投影：`src/cli/cliResultOutput.ts 函数：applyCliOutputFilter 偏移：+0`（:934，JSDoc「Apply the parsed output path grammar while merging sibling array selections.」）→ `src/cli/cliResultOutput.ts 函数：projectObjectPaths 偏移：+0`（:1005，「Build a fresh object projection; a path ending at a key selects its subtree.」）、`src/cli/cliResultOutput.ts 函数：projectArraySlices 偏移：+0`（:1046）、`src/cli/cliResultOutput.ts 函数：normalizeSliceIndex 偏移：+0`（:1101，负数按 `length + integer` 再夹到 `0..length`，NaN→0）、`src/cli/cliResultOutput.ts 函数：normalizeJsonArrayValues 偏移：+0`（:1113，「The streaming JSON writer requires JSON values in arrays. Copy only array branches that need normalization so a parent selection never mutates its source value.」）。
- 语义边界（实读注释）：:946-:947「Root keys retain implicit per-record traversal, including numeric keys. Only nested array keys address array positions.」；:1095「Slices have historically retained selected scalar rows as empty objects.」——[观察] 后者是历史行为遗留，改切片语义时要连带这条注释与它的回归测试。

非法切片的失败不落到投影层，而是在 4.1 的校验里以 `INVALID_OUTPUT_FILTER` 报出：`src/cli/cliOutput.ts 函数：validateCliOutputControls 偏移：+0`（:264，JSDoc「Reject output controls that cannot safely produce a complete result.」）。

### 4.3 结果所有者：`createCliResultOutput`（1131 行）

`src/cli/cliResultOutput.ts 函数：createCliResultOutput 偏移：+0`（:210，JSDoc「Own result presentation, streaming writes and formatting recovery.」）在 `!options.validation.ok` 时返回 `undefined`（:216）——即「输出参数非法」永远不会造出一个半截的结果所有者。返回的接口 `src/cli/cliResultOutput.ts 接口：CliResultOutput 偏移：+0`（:196-:207）：

| 成员 | 契约（源码注释实读） |
|---|---|
| `handled` / `failed` | 「已接管 stdout/目的端」与「接管后写失败」两个独立事实 |
| `error` | `AnalysisErrorProjection \| undefined`，供命令层判退出码（`src/cli/runCliCommand.ts`:198） |
| `begin(options)` | 「Start another completed invocation on a reusable command registry.」 |
| `finish()` | 「Wait for all queued destination writes before its process owner exits.」 |
| `write(value, metadata)` | 返回 `Promise<boolean>`；接管后再失败只置 `failed`（:408） |
| `recoverFormattingFailure(cause)` | :206 「Recover only before any stdout has been written.」 |

`begin/finish` 就是旧篇 `captureSdkOutput` / `finishSdkOutput` 的替代者：[推导] 旧形态是「入口捕获 SDK 流、入口收尾」，新形态是「结果所有者自己排队写、进程所有者调 `finish`」——责任从入口搬进所有者，入口只在 `OneShotCliHost.finishStdout` 上等待（§1.2）。

失败恢复的实现：`src/cli/cliResultOutput.ts 函数：recoverFormattingFailure 偏移：+0`（:266）注释原文「A rejected command never reaches write(). Destination failures retain handled ownership. Only a completed, unwritten result can be replaced.」它的触发条件是「宿主容量」类失败（:279-:290 判 `host-capacity` 与 `"Invalid string length"`，以及 toon 暂存的 `ENOSPC` / `EDQUOT` / `EFBIG`），恢复动作是把 csv/tsv 降级成 json（:296-:297）后走 `函数：writeOwnedOutput`（:245）。给用户的话术（实读）：`Use --format json to stream the complete result, or narrow it with --filter-output. Token limits are applied after formatting and cannot avoid this constraint.` 以及 `Free space in the system temporary directory, use --format json, or narrow the result with --filter-output.`。调用点在 `write` 的 catch（:407），对外暴露的包装在 :437（`track(...)`）。`src/cliOneShot.ts` 的 catch 里也调它一次（§1.2 的 catch 尾部次序），并在失败未恢复时把退出码设成「读端已关 → 141，否则 1」。

人类终端的失败呈现：`src/cli/cliResultOutput.ts 函数：isHumanTerminalFailurePresentation 偏移：+0`（:106）与 `src/cli/cliResultOutput.ts 函数：renderHumanAnalysisError 偏移：+0`（:122）负责把 refusal 写成终端话术，并在必定「意外」的错误码后追加 `If this refusal is unexpected, please report it at https://github.com/morluto/rea/issues`（常量 `src/cli/cliResultOutput.ts 常量：CLI_ISSUE_REPORT_URL 偏移：+0`，:89；判定 `src/cli/cliResultOutput.ts 函数：shouldAppendIssueReportHint 偏移：+0`，:94）。结构化文档侧的失败包络由 `src/cli/cliResultOutput.ts 函数：presentationFailureDocument 偏移：+0`（:255）与 `src/cli/cliResultOutput.ts 函数：fullFailureEnvelope 偏移：+0`（:821）给出 `{ok:false, error, meta:{command, duration}}`，令牌窗口同样作用于失败文档（`src/cli/cliResultOutput.ts 函数：tokenWindowMeta 偏移：+0`，:816）。

分隔格式（csv/tsv）需要显式行集合：`CLI_OUTPUT_FORMATS`（:36）比 `src/cli/cliOutput.ts 常量：CLI_DOCUMENT_OUTPUT_FORMATS 偏移：+0`（:28，toon/json/yaml/md/jsonl）多出 csv/tsv，注释原文「Delimited formats require an explicitly selected row collection.」；行集合解析在 `src/cli/cliResultOutput.ts 函数：resolveDelimitedRows 偏移：+0`（:846）（类型 `src/cli/cliResultOutput.ts 类型：DelimitedRowsSelection 偏移：+0`，:840；元数据 `src/cli/cliResultOutput.ts 函数：delimitedMetadata 偏移：+0`，:885）。

### 4.4 空投影与「执行前」的结构化错误

- 过滤命中零：`src/cli/cliOutput.ts 函数：renderEmptyFilteredCliOutput 偏移：+0`（:356）返回 `"{}\n"`，JSDoc「Filtering that matches nothing is a valid empty projection.」——[观察] 它是有效答案，不是错误；调用点在 `src/cliOneShot.ts` 末尾（`!wroteOutput && !resultOutput?.handled` 时）。
- 执行前拒绝统一成一种文档：`src/cli/cliOutput.ts 类型：CliPreExecutionError 偏移：+0`（:371，JSDoc「A refusal reported as a structured document before any command runs.」）码集合 = 4.1 的四种 + `AMP_PROJECT_SCOPE_UNSUPPORTED` + `CONFIGURATION_INVALID`；渲染 `src/cli/cliOutput.ts 函数：renderCliOutputArgumentError 偏移：+0`（:381）按 yaml（:388-:389 手工拼）/ jsonl / json 三种形状输出。一次性准入的四处拒绝（版本报告之后、加载运行时之前）全部复用它，所以「同一个拒绝在终端与 JSON 下形状一致」。
- [观察] 陈旧注释（代码与文案不一致，属文档级瑕疵）：`src/cli/cliOutput.ts`:47-:50「Render a document REA writes outside Incur's command pipeline」、:59-:62「Validate a spaced output-flag value before Incur dispatch」、:395「…so Incur prints the bare version」，以及 `scripts/rea.mjs`:13-:15 / :102-:103、`src/cli.ts`:157-:162 的 JSDoc 仍提 Incur，而 7.0.0 已无 `incur` 依赖（实测 `grep -c incur package.json` = 0）。

### 4.5 令牌窗口与结构化输出互斥（不可绕）

`src/cli/cliOutput.ts 常量：UNSUPPORTED_OUTPUT_COMBINATION_MESSAGE 偏移：+0`（:23）原文：`Token windows cannot preserve structured output. Remove --token-limit/--token-offset and use --filter-output or command pagination.` [推导] 顺序原因：令牌窗口在渲染之后裁剪，若允许它和 `--format json` 共存，产出的就是非法 JSON——所以拒绝发生在参数校验（4.1），而不是写出阶段。`src/cli/cliOutput.ts 函数：structuredOutputRequested 偏移：+0`（:136）（`formatExplicit || fullOutput || tokenCount`）是命令侧「调用方要的是文档而不是终端呈现」的判定，`src/cli/runCliCommand.ts`:180 把它作为 `structuredOutput` 传进命令 run。

---

## 5 取消与生命周期：信号 → AbortSignal → 退出码

### 5.1 取消的落点：`withCommandCancellation`

`src/cli/commandCancellation.ts 函数：withCommandCancellation 偏移：+0`（:56-:66）全文只有 11 行有效逻辑：`try { return await operation(scope.signal) } finally { scope.close() }`。所有者是 `src/cli/commandCancellation.ts 类：CommandCancellationScope 偏移：+0`（:11）：

| 事实 | 实现（实读行） |
|---|---|
| 两个信号 | `#interrupt` → `#abort("SIGINT", 130)`（:30）；`#terminate` → `#abort("SIGTERM", 143)`（:31） |
| 退出码归一 | `#exitStatus: 130 \| 143 \| undefined`（:13）；`#abort` 里 `#exitStatus ??= status`（:34）——先到的信号拥有退出码 |
| 中止载荷 | `#controller.abort(CallerAbort.forProcessSignal(signal))`（:35），因此下游拿到的是「来自进程信号」的取消身份，而不是 anonymous abort |
| 发布退出码 | `函数：finish 偏移：+0`（:40-:43）写 `host.exitCode = #exitStatus`；JSDoc :39「Publish the disposition while a failed resource close still owns signals」 |
| 释放信号所有权 | `函数：close 偏移：+0`（:46-:52）先摘监听再 `finish()`；JSDoc :45「Release signal ownership only after the resource owner confirms cleanup」 |

[观察] 消费者数量变了：`grep -rl 'withCommandCancellation(' src/cli src/cli*.ts`（排除测试与定义文件）= **12 个文件**；旧篇写「46 个文件消费」在 7.0.0 不成立（多数命令改走 `registerContractCommand` + runner，取消信号由 runner 统一透传 `context.signal`）。

### 5.2 资源收尾：`closeCliResources`

`src/cli/cliResources.ts 函数：closeCliResources 偏移：+0`（:62）是命令运行时交给入口的唯一清理入口（`src/cliOneShot.ts` 通过 `OneShotCliHost.ownCliResources` 交出它，§1.2）；同文件的 `函数：ownCliProcessResource 偏移：+0`（:10）、`函数：registerCliScopeCleanup 偏移：+0`（:23）、`函数：createCliResourceCloser 偏移：+0`（:66）构成「谁拥有子资源、失败由谁保留」的小注册表。JavaScript worker 的所有者是 `src/cli/javascriptApplicationAnalysis.ts 类：CliJavaScriptAnalysisHost 偏移：+0`（:71，JSDoc「JavaScript resources for one CLI host. Reusable hosts park healthy workers; invocation hosts finalize them before returning analysis. Hosts do not share scopes.」），它的 `close()` 在 :87（注释「Stop this host's worker. Overlapping callers share the attempt in flight. The scope stays owned when shutdown fails, so the next call retries.」）；`src/cliLoader.ts` 只在判定该调用会跑它的 registrar 时才 new 它（§3.7，:88-:96），并把 `() => javascriptAnalysis.close()` 挂进 `函数：createCliResourceCloser`（:99-:105）。[观察] 旧篇锚点 `closeCliJavaScriptResources` 已彻底不存在（实测 `grep -rn 'closeCliJavaScriptResources' src scripts` 零命中）；`src/cli.ts`:84 再导出的是 `src/cli/cliResources.ts 函数：closeCliResources 偏移：+0`。

### 5.3 一次性命令的退出链路（把 §1.4 与 §5.1 串起来）

```mermaid
flowchart LR
  SIG["SIGINT / SIGTERM"] --> CS["CommandCancellationScope #abort"]
  CS --> AB["AbortSignal（CallerAbort.forProcessSignal）"]
  AB --> CMD["命令 / runner 中止"]
  CMD --> HC["host.exit(code, finishOutput)"]
  HC --> R1["closeCliResources()"]
  R1 --> R2["finishOutput() → CliResultOutput.finish()"]
  R2 --> EX["process.exitCode = 141 或 status"]
  EX --> GR["setTimeout(process.exit, 1000).unref()"]
  CS -. "finish() 写 host.exitCode（130/143）" .-> EX
```

关键点（实读）：命令层从不自己调 `process.exit`——`src/cli/runCliCommand.ts 函数：exit 偏移：+0`（:63）在缺省宿主下只写 `process.exitCode = code`；只有 `src/cliOneShot.ts` 的 catch 通过 `OneShotCliHost.exit` 走 §1.4 那条「先关资源、再排空输出、最后置码」的路径。取消导致的退出码来自 `CommandCancellationScope.finish()`，因此 SIGINT 的 130 不会被命令的「1」覆盖。

### 5.4 旧结论订正（证伪清单）

| 旧篇结论（6.8.0） | 7.0.0 实测 |
|---|---|
| 「serve 是四层包装链，顺序由 middleware 数组决定」 | 不存在包装链；`src/cli/cliShell.ts` 的 `serve` 是一条 7 步顺序分发（§2.1） |
| 「strict 位置参数用 `AsyncLocalStorage` 跨层传递」 | `AsyncLocalStorage` 只剩两处：`src/cli/cliResultControls.ts`:21 与 `src/cli/cliEvidencePublication.ts`:14（控制与 Evidence 收据），位置参数改由 `src/cli/argvParser.ts` 本地持有 |
| 「`--update` 的安装器被注册器改抛错」 | 改为根级发现层拒绝（`src/cli/discovery.ts 常量：CLI_UPDATE_REFUSAL 偏移：+0`，:64） |
| 「参数错误由旁挂的 `presentCliArgumentErrors` 呈现」 | 改为三段：`src/cli/argumentErrors.ts 函数：cliArgumentFailure 偏移：+0`（:51）构造 → `函数：redactCliCommandFailure 偏移：+0`（:94）脱敏 → `函数：renderCliCommandFailure 偏移：+0`（:139）渲染 |
| 「`visitRegisteredCommands` 遍历 SDK 命令树、跳过 `_alias`/`_fetch`」 | 该机制已删除；命令表是 REA 自己的 `WeakMap<CliInstance, CliRegistry>`（`src/cli/commandRegistry.ts`:96） |
| 「46 个文件消费 `withCommandCancellation`」 | 12 个文件 |
| 「入口直接 `process.exit(exitCode)`」 | 置 `process.exitCode` + `setTimeout(process.exit, EXIT_DRAIN_GRACE_MS).unref()`（§1.4） |

---

## 6 CLI 与 MCP 的对称性

两侧共用同一份契约与同一份家族清单，差异只在适配器：

| 维度 | CLI（本篇） | MCP（见 09 篇） |
|---|---|---|
| 契约真源 | `src/contracts/**` 的 tool contract，经 `src/cli/contractCommand.ts 函数：registerContractCommand 偏移：+0`（:259）投影成命令 | 同一 contract 经 `src/server/contractToolBindings.ts 函数：registerContractTools 偏移：+0`（:559）投影成工具 |
| 家族清单 | `src/contracts/toolFamilyIds.ts 常量：TOOL_FAMILY_IDS 偏移：+0`（:8）+ `函数：CLI_REGISTRATION_ORDER`（`src/cli/cliCommandRegistrations.ts`:409） | `src/contracts/toolFamilyIds.ts 函数：registerToolFamilies 偏移：+0`（:49），在 `src/server/createServer.ts`:389 调用 |
| 名字 | 命令名（`src/cli/commandRegistry.ts 函数：cliCommand 偏移：+0`，:137） | 工具名 ↔ 命令的反查在 `src/cli/commandRegistry.ts 函数：cliCommandForOperation 偏移：+0`（:264，非 cli 目录的唯一消费者是 `src/cli/projectCliAnalysisResult.ts`:52） |
| 服务工厂 | 每次调用新建（如 `apkSignature` 的 `() => apkSignatureModule.create(environment)`，`src/cli/apkSignatureCommands.ts`:37） | `src/server/contractToolBindings.ts 函数：contractServiceBindings 偏移：+0`（:408）；离线路径另有 `src/server/offlineInspectionToolBindings.ts 常量：OFFLINE_INSPECTION_TOOL_BINDINGS 偏移：+0`（:81，apkSignature 条目在 :305） |
| Evidence 投递 | `src/cli/analysisEvidenceDelivery.ts` + `src/cli/cliEvidenceRetention.ts`（投递前敏感值剔除见 §2.5 第 5 站；[06 · Evidence](06-域层-Evidence与错误代数.md)） | 同一投递层，见 06 篇 |
| 取消 | `src/cli/commandCancellation.ts`（130/143） | MCP 会话侧取消，见 09 篇 |
| 输出 | `src/cli/cliOutput.ts` + `src/cli/cliResultOutput.ts` | 协议响应/分页（见 09 篇） |

四点边界澄清：

1. **家族清单是双向强制**：`函数：registerToolFamilies` 的注释「Both CLI and MCP pass a complete map; a new id fails those call sites.」——加一个 family id 会让两侧都编译失败，这是「对称」被锁死的地方。
2. **`enhanced` 家族在 CLI 里没有 registrar**（§3.1 表里 0 个 id）：它的 CLI 入口归 `coreAnalysis`，不是遗漏。
3. **`mcp` 子命令是 CLI 的内置组，不是 MCP 工具**：`src/cli/mcpBuiltinCommands.ts 常量：MCP_SUBCOMMANDS 偏移：+0`（:15，`add` / `doctor`）与 `src/cli/mcpRegistration.ts 函数：serveMcpRegistration 偏移：+0`（:96）都在 CLI 侧，写的是客户端配置文件。
4. **[推导] 「同一条契约路径」不等于「同一个执行体」**：CLI 走 runner 构建器（§3.4）并在进程内关闭 owner；MCP 走会话持有。因此「CLI 跑通了」不能替代 MCP 侧的生命周期回归（见 [24 · 测试体系](24-测试体系.md)）。

---

## 边界与失败模式

| # | 场景 | 现行行为（锚点） | 备注 |
|---|---|---|---|
| 1 | Node 版本不满足 `packageJson.engines.node` | 写 stderr 后 `process.exit(1)`（`scripts/rea.mjs 函数：unsupportedRuntime 偏移：+0`，:25） | 先于任何编译产物 import |
| 2 | `dist/` 产物缺失 | `missingCompiledRuntimeMessage` + `exitCode 1`（`scripts/lib/cli-compiled-runtime.mjs 函数：compiledRuntimeExists 偏移：+0`，:8） | 按 `entry.kind` 决定缺哪个 |
| 3 | 直接执行 `dist/cli.js` | stderr `dist/cli.js is the command registry, not the CLI entry point. Run \`rea\` (scripts/rea.mjs) instead.` + `exitCode 1`（`src/cli.ts`:185-:191） | 用普通退出，让 stderr 排空 |
| 4 | 补全词里有残缺 flag | 不报错，走补全协议（`src/cli/completions.ts 函数：createCliCompletions 偏移：+0`，:118；`src/cliOneShot.ts`:67-:71） | 补全词是传输数据 |
| 5 | 未知 flag | `Unknown flag: --x` 或 `Unknown flag: --x. Did you mean --y?`（`src/cli/argvParser.ts 函数：unknownFlagFailure 偏移：+0`，:190） | `flag_spelling` 变体 |
| 6 | 多余位置参数 | `Unexpected positional arguments: … Use 'rea <cmd> --help' for the declared argument shape.`（`src/cli/argvParser.ts`:314-:321 + `src/cli/argumentErrors.ts`:63） | `surplus` 变体 |
| 7 | `--flag` 缺值 | `Missing value for flag: --x`（`src/cli/argvParser.ts`:281）；输出 flag 则 `--x requires a value, as in --x <value> or --x=<value>.`（`src/cli/cliOutput.ts 函数：missingCliOutputValueMessage 偏移：+0`，:246） | 两套文案分别属于命令 argv 与全局输出 flag |
| 8 | 短别名堆叠里放了非布尔 | `Non-boolean flag -x must be last in a stacked alias`（`src/cli/argvParser.ts`:292） | 只有末位可带值 |
| 9 | 变元位置参数不在末位 | 抛 `Variadic arg "x" must be the last key in the args schema`（`src/cli/argvParser.ts`:327-:329） | 定义期错误，不是调用期 |
| 10 | 字段校验失败 | `VALIDATION_ERROR` + `ARGUMENT_GUIDANCE`（`src/cli/argumentErrors.ts 常量：ARGUMENT_GUIDANCE 偏移：+0`，:20）+ `fieldErrors`；终端下改渲染 usage（`函数：validationUsage 偏移：+0`，:111） | adb 系列的 selector 有专门投影（`src/cli/argumentErrors.ts 函数：isAdbSelector 偏移：+0`，:39） |
| 11 | 输出 flag 组合非法（令牌窗口 + 结构化输出） | `UNSUPPORTED_OUTPUT_COMBINATION`（§4.5） | 参数期拒绝 |
| 12 | `--filter-output` 文法错 | `INVALID_OUTPUT_FILTER` + `--filter-output x is not a valid output path.`（`src/cli/cliOutput.ts 函数：validateCliOutputControls 偏移：+0`，:264；文法错误 kind 见 `src/cli/outputFilter.ts 类型：OutputFilterError 偏移：+0`，:19） | 不进投影层 |
| 13 | 过滤命中零 | `"{}\n"`（`src/cli/cliOutput.ts 函数：renderEmptyFilteredCliOutput 偏移：+0`，:356） | 有效空投影 |
| 14 | 格式化撞到宿主容量 | 自动降级到 json 或提示清理临时目录（`src/cli/cliResultOutput.ts 函数：recoverFormattingFailure 偏移：+0`，:266） | 仅在任何 stdout 写出之前 |
| 15 | 读端提前关闭（`\| head`） | 静默停止写；退出码 141（§1.5） | `EPIPE` 或 `ENOTCONN` |
| 16 | 分发失败 + 资源没关掉 | `AggregateError([dispatchFailure, cleanup], "CLI dispatch failed and the JavaScript analysis worker remained owned")`（`scripts/rea.mjs`:193-:197） | 只在入口未接管退出时 |
| 17 | 命令名不在表里 | `Start REA's MCP server with 'rea mcp' through the public executable.` + exit 1（`src/cli/runCliCommand.ts`:120-:127） | 一次性 CLI 不启动服务 |
| 18 | 同一命令注册两次 | 抛 `CLI command x is registered twice`（`src/cli/commandRegistry.ts 函数：registerCliCommand 偏移：+0`，:102，抛在 :119-:120） | 装配期即失败 |
| 19 | 需要 analysis 的 registrar 没拿到 analysis | 抛 `A CLI registrar needs analysis that was not provided`（`src/cli/cliShell.ts 函数：registerCommands 偏移：+0`，:48，抛在 :58-:59） | 懒创建的第一道守卫 |
| 20 | 用户配置损坏 | `CONFIGURATION_INVALID` 结构化拒绝（`src/cliOneShot.ts`:145-:165）；`doctor` 例外继续跑（:87-:94） | 与 `REA_LOG_LEVEL` 的 doctor 例外同一思路 |
| 21 | `REA_LOG_LEVEL` 非法 | 除 doctor 外所有命令先报告再执行（`src/cli/cliShell.ts`:77-:84） | 日志级别不阻断就绪检查 |
| 22 | Amp 要求项目级注册 | `AMP_PROJECT_SCOPE_UNSUPPORTED`（`src/cliOneShot.ts 常量：AMP_PROJECT_SCOPE_REFUSAL 偏移：+0`，:54；:104-:129） | 结构化格式走同一渲染器 |
| 23 | 信号打断 | 130 / 143 由 `函数：CommandCancellationScope` 决定（§5.1） | 命令层的 1 不覆盖 |

---

## 问题清单

**P1**

1. **陈旧 Incur 注释**（`scripts/rea.mjs`:13-:15、:102-:103；`src/cli.ts`:157-:162；`src/cli/cliOutput.ts`:47-:50、:59-:62、:395）。7.0.0 已无 `incur` 依赖，注释里的「Incur dispatch / Incur pipeline / Incur prints」对新读者是误导，且与 AGENTS.md「代码不写注释、注释只留硬约束」的方向冲突。修法：改写为现行所有者（`runOneShotCli` / `cliResultOutput`）。风险：仅文案。
2. **`--incur-update-check` 仍是用户可见的隐藏 flag**（`src/cliBuiltinArguments.ts`:31 与 `src/cli/updateNotice.ts 常量：UPDATE_CHECK_FLAG 偏移：+0`，:44）。功能正常（§2.6 的分离刷新），但名字里保留了已退役框架，出现在 `--help` 之外的所有地方都会让人怀疑还有外部依赖。[未知] 改名是否破坏既有调用方脚本，需要维护者决定（见「待拍板」）。
3. **`src/cliLoader.ts` 的按需路径不注入 `fridaInstrumentation`**：全量路径（:106-:119）传 `fridaInstrumentation`，按需路径（:128-:142）不传。当前 4 个 `withAnalysis` 家族与 `frida` 家族（`plain` 形态，`src/cli/cliCommandRegistrations.ts`:189）在「只加载单条 registrar」的组合下是否会需要该字段，我没有逐个跑通验证（本地未 `npm ci`，见「已知缺口」）。这是结构性脆点，建议加一条编译期或测试期约束。

**P2**

4. **`*Commands.ts` 的两个「不在注册表里」家族**：`mcpBuiltinCommands.ts` 与 4 个聚合文件不经 `函数：CLI_COMMAND_MODULES`（§3.1）。新增命令时只改注册表不会报错，可能写下永不生效的死行。建议：给聚合文件加「仅聚合」命名约定或在 `函数：CliCommandModules` 的类型上收紧。
5. **切片历史行为仍以注释形式存在**（`src/cli/cliResultOutput.ts`:1095「Slices have historically retained selected scalar rows as empty objects.」）。这种「靠注释维持的语义」在下一次重构里容易被无声改掉。
6. **`renderEmptyFilteredCliOutput` 的 `"{}\n"` 对 csv/tsv 场景返回空**（该函数只在 json/jsonl/yaml 时给 `"{}\n"`）。[推导] 用户在 `--format csv --filter-output` 下拿到零字节输出，容易被当成命令失败；是否在 `函数：delimitedMetadata` 侧补一条「命中零行」元数据，我没有实测（未跑命令）。

**P3**

7. `src/cli/cliOutput.ts 函数：parseCliOutputArguments 偏移：+0`（:127）与 `函数：readCliOutputArguments` 的分工（薄封装 vs 真读者）在两个调用点（`src/cliOneShot.ts`:72-:75）看起来重复，但注释解释了它存在的理由（补全词不参与）。保留即可，别再加第三层。
8. `函数：CliServeOptions`（`src/cli/types.ts`:2）的 `env` 成员注释「Retained for in-process callers」——[未知] 是否仍有活跃调用方，本篇未逐一确认。

**待拍板**

- `--incur-update-check` 是否更名（向后兼容加法可行：新增 alias、保留旧 flag 一个发布周期）。需要维护者决定；本篇不改代码。

---

## 已知缺口（未核实项，诚实列出）

1. 本地未安装依赖（无 `node_modules`），因此本篇所有结论都来自**源码实读**，没有跑过 `rea` 真命令、`npm run check:fast` 或任何测试；生产实际形态（安装后的 `dist/` 行为）与录制表（`src/recordedCliCommandRegistrations.ts` 被构建替换后）只做到代码级推导，标 `[推导]`。
2. `src/recordedCliCommandRegistrations.ts` 的实际替换流程（`scripts/record-cli-commands.mjs` 的输出如何进入打包产物）本篇未追，只在 [12 · 启动与构建层](25-构建与发布.md) 的范围里。
3. `--timings` 在 doctor 分支与一次性命令分支的取值口径（两处各自 `Math.round(performance.now() - started)`，起点不同）未做端到端测量对比。
4. `frida` / `coreAnalysis` 家族在「按需加载单条 registrar」时是否缺 `fridaInstrumentation`（P1-3）未验证。
5. `cliResultOutput.ts` 的 1131 行里我只逐段读了 §4 涉及的部分（约 :61-:470 与 :816-:1131）；`toonOutput.ts` 的流式写入细节归 09/11 篇，本篇未覆盖。
6. `src/cli/completionProtocol.ts`（376 行）只确认了「候选与 shell 编码归它」这一分工，未逐函数展开。
7. MCP 侧（§6 右列）的调用点行号来自本次实读的 grep 命中，未逐文件通读；如需精确到 MCP 内部顺序，见 09 篇。

---

## 源码索引

| 锚点 | 声明行 |
|---|---|
| `scripts/rea.mjs:args:16` | 入口 argv |
| `scripts/rea.mjs:unsupportedRuntime:25` | 运行时准入 |
| `scripts/rea.mjs:builtinArguments:40` | 内置参数运行时 |
| `scripts/rea.mjs:entry:45` | 入口判别结果 |
| `scripts/rea.mjs:EXIT_DRAIN_GRACE_MS:47` | 排空宽限 1_000 |
| `scripts/rea.mjs:SIGPIPE_EXIT_STATUS:49` | 141 |
| `scripts/rea.mjs:runtimeFiles:53` | 按 kind 选产物 |
| `scripts/rea.mjs:cleanupFailureText:215` | 清理失败文本 |
| `scripts/rea.mjs:guardClosedStdout:220` | stdout error 归属 |
| `scripts/rea.mjs:isClosedReaderFailure:236` | EPIPE / ENOTCONN |
| `scripts/rea.mjs:writeStdout:240` | 串行 stdout 写 |
| `scripts/lib/cli-process-environment.mjs:prepareCliProcessEnvironment:4` | 环境预处理 |
| `scripts/lib/cli-compiled-runtime.mjs:compiledRuntimeExists:8` | 产物守卫 |
| `src/cliOneShot.ts:OneShotCliHost:26` | 宿主接口 |
| `src/cliOneShot.ts:AMP_PROJECT_SCOPE_REFUSAL:54` | Amp 拒绝文案 |
| `src/cliOneShot.ts:runOneShotCli:62` | 一次性命令主函数 |
| `src/cli.ts:CLI_COMMAND_MODULES:86` | id → 模块映射 |
| `src/cli.ts:createCli:163` | 装配根 |
| `src/cli/cliShell.ts:registerCommands:48` | analysis 懒创建 |
| `src/cli/cliShell.ts:createCliShell:70` | 注册表 + serve |
| `src/cliLoader.ts:COMMAND_OUTPUT_FLAGS:11` | 懒加载判定输入 |
| `src/cliLoader.ts:COMMAND_DISCOVERY_FLAGS:21` | 懒加载判定输入 |
| `src/cliLoader.ts:selectCliRegistrations:41` | 只加载需要的 registrar |
| `src/cliLoader.ts:CliRuntime:65` | 运行时契约 |
| `src/cliLoader.ts:loadCliRuntime:76` | 加载实现 |
| `src/cliBuiltinArguments.ts:CLI_BUILTIN_FLAGS:27` | 内置 flag 集合 |
| `src/cliBuiltinArguments.ts:parseCliGlobalArguments:127` | 全局参数一次读 |
| `src/cliBuiltinArguments.ts:declaredSensitiveValues:324` | 敏感值声明入口 |
| `src/cliBuiltinArguments.ts:CLI_COMPLETION_SHELLS:344` | 补全 shell 白名单 |
| `src/cliBuiltinArguments.ts:cliCompletionShell:350` | 补全传输判定 |
| `src/cliBuiltinArguments.ts:classifyCliEntrypoint:455` | 入口形状判别 |
| `src/cli/argvParser.ts:CliArgvFailure:44` | 解析失败 kind 集合 |
| `src/cli/argvParser.ts:validateCliInputs:162` | 字段校验归一 |
| `src/cli/argvParser.ts:unknownFlagFailure:190` | 未知 flag + 建议 |
| `src/cli/argvParser.ts:parseCliArgv:209` | 单命令 argv 解析 |
| `src/cli/argumentErrors.ts:ARGUMENT_GUIDANCE:20` | 引导语常量 |
| `src/cli/argumentErrors.ts:cliArgumentFailure:51` | 失败 → 契约对象 |
| `src/cli/argumentErrors.ts:redactCliCommandFailure:94` | 渲染前脱敏 |
| `src/cli/argumentErrors.ts:validationUsage:111` | 终端 usage |
| `src/cli/argumentErrors.ts:renderCliCommandFailure:139` | 失败渲染 |
| `src/cli/completions.ts:completionHelpNote:30` | zsh 提示 |
| `src/cli/completions.ts:createCliCompletions:118` | complete/writeScript |
| `src/cli/completions.ts:writeScript:189` | `completions <shell>` |
| `src/cli/discovery.ts:CLI_UPDATE_REFUSAL:64` | `--update` 拒绝 |
| `src/cli/discovery.ts:serveDiscovery:505` | 发现层入口 |
| `src/cli/mcpBuiltinCommands.ts:MCP_SUBCOMMANDS:15` | add / doctor |
| `src/cli/mcpBuiltinCommands.ts:isMcpRegistrationCommand:37` | 注册类命令判定 |
| `src/cli/mcpBuiltinCommands.ts:reportUnknownMcpSubcommand:52` | 未知子命令 |
| `src/cli/runCliCommand.ts:invocationRetention:73` | `--no-retain` 归属 |
| `src/cli/runCliCommand.ts:publicationInvocation:96` | 投递读取的输入 |
| `src/cli/runCliCommand.ts:runCliCommand:107` | 命令执行主干道 |
| `src/cli/commandRegistry.ts:CliCommandEntry:75` | 命令表条目 |
| `src/cli/commandRegistry.ts:registerCliCommand:102` | 唯一入表 |
| `src/cli/commandRegistry.ts:cliCommands:133` | 注册顺序列表 |
| `src/cli/commandRegistry.ts:cliCommand:137` | 命令解析 |
| `src/cli/commandRegistry.ts:cliCommandForOperation:264` | 操作 → 命令反查 |
| `src/cli/cliCommandRegistration.ts:CliRegistrationContext:9` | registrar 输入 |
| `src/cli/cliCommandRegistration.ts:CliAnalysisRegistrationContext:20` | 带 analysis 的输入 |
| `src/cli/cliCommandRegistration.ts:CliCommandRegistration:25` | 判别联合 |
| `src/cli/cliCommandRegistration.ts:plain:37` | 形态 1 |
| `src/cli/cliCommandRegistration.ts:cliRegistrar:48` | 形态 2 |
| `src/cli/cliCommandRegistration.ts:cliRegistrarWithEnvironment:57` | 形态 3 |
| `src/cli/cliCommandRegistration.ts:withAnalysis:71` | 形态 4 |
| `src/cli/cliCommandRegistrations.ts:CLI_COMMAND_REGISTRATIONS:13` | id → registrar |
| `src/cli/cliCommandRegistrations.ts:CliCommandRegistrationId:314` | id 联合 |
| `src/cli/cliCommandRegistrations.ts:CLI_FAMILY_REGISTRATIONS:328` | 家族映射 |
| `src/cli/cliCommandRegistrations.ts:CLI_REGISTRATION_ORDER:409` | 注册顺序 |
| `src/cli/contractCommand.ts:registerContractCommand:259` | 契约 → 命令 |
| `src/cli/contractCommandRunners.ts:EvidenceInspectionService:37` | 一次性服务契约 |
| `src/cli/contractCommandRunners.ts:bindProviderInspection:46` | runner 构建器 |
| `src/cli/contractCommandRunners.ts:createArtifactInspectionService:63` | runner 构建器 |
| `src/cli/contractCommandRunners.ts:inspectWithService:108` | runner 构建器 |
| `src/cli/contractCommandRunners.ts:runOnSessionTarget:136` | runner 构建器 |
| `src/cli/contractCommandRunners.ts:runDirectOnTarget:210` | runner 构建器 |
| `src/cli/contractCommandRunners.ts:runOnEvidenceTargets:270` | runner 构建器 |
| `src/cli/contractCommandRunners.ts:analyzeWithService:355` | runner 构建器 |
| `src/cli/contractCommandRunners.ts:deliverWithService:375` | runner 构建器 |
| `src/cli/contractCommandRunners.ts:deliverCompleteWithService:406` | runner 构建器 |
| `src/cli/apkSignatureCommands.ts:registerApkSignatureCommands:11` | 最小编户样本 |
| `src/cli/setupCommands.ts:registerSetupCommands:44` | 注册器大户样本 |
| `src/cli/setupCommands.ts:registerDoctorCommand:152` | doctor 注册 |
| `src/cli/setupCommands.ts:registerMaintenanceCommands:202` | uninstall / update |
| `src/cli/coreAnalysisCommands.ts:registerCoreAnalysisCommands:9` | 委托式注册器 |
| `src/cli/evidenceCommands.ts:registerEvidenceCommands:23` | Evidence 命令 |
| `src/cli/cliOutput.ts:UNSUPPORTED_OUTPUT_COMBINATION_MESSAGE:23` | 互斥文案 |
| `src/cli/cliOutput.ts:CLI_DOCUMENT_OUTPUT_FORMATS:28` | 文档格式集合 |
| `src/cli/cliOutput.ts:CLI_OUTPUT_FORMATS:36` | 含 csv/tsv |
| `src/cli/cliOutput.ts:renderCliDocument:51` | 文档渲染 |
| `src/cli/cliOutput.ts:cliOutputValueRejection:63` | 值非法文案 |
| `src/cli/cliOutput.ts:CliOutputArgumentValidation:87` | 四种失败码 |
| `src/cli/cliOutput.ts:CliOutputControls:100` | 控制形状 |
| `src/cli/cliOutput.ts:ParsedCliOutputArguments:121` | 含 versionReportFormat |
| `src/cli/cliOutput.ts:parseCliOutputArguments:127` | 薄封装 |
| `src/cli/cliOutput.ts:structuredOutputRequested:136` | 要文档还是要终端 |
| `src/cli/cliOutput.ts:readCliOutputArguments:149` | 控制唯一读者 |
| `src/cli/cliOutput.ts:missingCliOutputValueMessage:246` | 缺值文案 |
| `src/cli/cliOutput.ts:validateCliOutputControls:264` | 组合校验 |
| `src/cli/cliOutput.ts:renderEmptyFilteredCliOutput:356` | 空投影 |
| `src/cli/cliOutput.ts:CliPreExecutionError:371` | 执行前拒绝 |
| `src/cli/cliOutput.ts:renderCliOutputArgumentError:381` | 结构化拒绝渲染 |
| `src/cli/cliOutput.ts:renderVersionReport:397` | 版本报告 |
| `src/cli/outputFilter.ts:OutputFilterSegment:12` | 文法片段 |
| `src/cli/outputFilter.ts:OutputFilterPath:17` | 文法路径 |
| `src/cli/outputFilter.ts:OutputFilterError:19` | 文法错误 kind |
| `src/cli/outputFilter.ts:splitPaths:28` | 括号外逗号切分 |
| `src/cli/outputFilter.ts:parseOutputFilter:93` | 文法解析 |
| `src/cli/cliResultOutput.ts:CLI_ISSUE_REPORT_URL:89` | 上报 URL |
| `src/cli/cliResultOutput.ts:shouldAppendIssueReportHint:94` | 追加提示判定 |
| `src/cli/cliResultOutput.ts:renderHumanAnalysisError:122` | 终端失败话术 |
| `src/cli/cliResultOutput.ts:resolveHumanFailureProjection:176` | 失败投影 |
| `src/cli/cliResultOutput.ts:CliResultOutput:196` | 结果所有者接口 |
| `src/cli/cliResultOutput.ts:createCliResultOutput:210` | 所有者工厂 |
| `src/cli/cliResultOutput.ts:writeOwnedOutput:245` | 接管写 |
| `src/cli/cliResultOutput.ts:recoverFormattingFailure:266` | 格式化恢复 |
| `src/cli/cliResultOutput.ts:tokenWindowMeta:816` | 窗口元数据 |
| `src/cli/cliResultOutput.ts:fullFailureEnvelope:821` | 失败包络 |
| `src/cli/cliResultOutput.ts:applyCliOutputFilter:934` | 投影入口 |
| `src/cli/cliResultOutput.ts:projectObjectPaths:1005` | 对象投影 |
| `src/cli/cliResultOutput.ts:projectArraySlices:1046` | 切片投影 |
| `src/cli/cliResultOutput.ts:normalizeSliceIndex:1101` | 索引归一 |
| `src/cli/cliResultOutput.ts:normalizeJsonArrayValues:1113` | 数组值归一 |
| `src/cli/toonOutput.ts:toonOutputCancellationStatus:66` | 取消状态（再导出为 `cliOutputCancellationStatus`） |
| `src/cli/commandCancellation.ts:CommandCancellationScope:11` | 取消所有者 |
| `src/cli/commandCancellation.ts:withCommandCancellation:56` | 取消包装 |
| `src/cli/cliResources.ts:closeCliResources:62` | 资源收尾 |
| `src/cli/cliEvidenceRetention.ts:NO_RETAIN_FLAG:30` | `--no-retain` |
| `src/cli/cliEvidenceRetention.ts:cliRetainedEvidenceDirectory:33` | 保留目录 |
| `src/cli/cliEvidenceRetention.ts:retainCliEvidence:199` | 保留实现 |
| `src/cli/cliResultControls.ts:withCliResultControls:24` | 控制上下文 |
| `src/cli/cliResultControls.ts:cliResultControls:48` | 控制读取 |
| `src/cli/cliEvidencePublication.ts:withCliEvidencePublication:31` | 投递上下文 |
| `src/cli/cliDestination.ts:cliResultDestination:10` | 结果落点 |
| `src/cli/projectCliAnalysisResult.ts:projectCliCommandOutput:145` | 输出投影 |
| `src/cli/projectCliAnalysisResult.ts:cliRefusalSpelling:529` | 拒绝拼写 |
| `src/cli/analysisEvidenceDelivery.ts:deliverCliAnalysisEvidence:87` | Evidence 投递 |
| `src/domain/explicitSensitiveFailure.ts:redactExplicitFailure:69` | 领域脱敏 |
| `src/domain/explicitSensitiveValues.ts:redactExplicitText:198` | 字面脱敏 |
| `src/cli/updateNotice.ts:UPDATE_CHECK_FLAG:44` | 隐藏刷新 flag |
| `src/cli/updateNotice.ts:availableUpdate:278` | 可用更新 |
| `src/cli/updateNotice.ts:updateNoticeCta:305` | 更新 CTA |
| `src/cli/updateNotice.ts:refreshUpdateCache:331` | 缓存刷新 |
| `src/cli/omittableDefaults.ts:presentOmittableDefaults:19` | 可省略默认值 |
| `src/cli/clientNameInput.ts:supportedClientSchema:56` | client 白名单 |
| `src/cli/clientNameInput.ts:skillClientSchema:66` | skill client 白名单 |
| `src/cli/mcpRegistration.ts:serveMcpRegistration:96` | `mcp add` 服务 |
| `src/cli/types.ts:CliServeOptions:2` | serve 选项 |
| `src/cli/types.ts:CliInstance:10` | 注册表接口 |
| `src/contracts/toolFamilyIds.ts:TOOL_FAMILY_IDS:8` | 19 个家族 id |
| `src/contracts/toolFamilyIds.ts:registerToolFamilies:49` | 双侧强制 |
| `src/recordedCliCommandRegistrations.ts:RECORDED_CLI_COMMAND_REGISTRATIONS:6` | 录制表 |
| `src/cli/javascriptApplicationAnalysis.ts:CliJavaScriptAnalysisHost:71` | JS worker 所有者（`close()` 在 :87） |
| `src/process/CurrentEntrypointPath.ts:isDirectEntrypoint:28` | 直接执行守卫 |

---

## 相关篇

- [01 · 系统骨架](01-系统骨架.md)：分层与依赖方向（CLI 在最外层）。
- [11 · Composition 层](11-Composition层-生产装配根.md)：`createDirectAnalysis` 与 `src/composition/` 如何被 `createCli` 注入。
- [08 · 契约层](08-契约层-工具契约与Schema.md)：`registerContractCommand` 投影的契约真源。
- [06 · 域层](06-域层-Evidence与错误代数.md)：`Result` / 错误代数与 `redactExplicitText` 的归属。
- [04 · 主链路](04-主链路拆解-请求到Evidence.md)：§3.4 runner 与 `--no-retain` 在请求→Evidence 全路径里的位置。
- [22 · 配置系统](22-配置系统.md)：`src/cliOneShot.ts` 的用户配置准入与 `savedDefaults`。
- [09 · MCP 层](09-Server层-MCP适配器.md)：§6 的右列；`rea mcp` / `rea mcp doctor` 的服务侧。
- [12 · Application 层](12-Application层-共享工作流.md)：runner 背后的分析实现。
- [25 · 构建与发布](25-构建与发布.md)：`scripts/rea.mjs` 的产物、`dist/cli-runtime/*` 与录制表生成。
- [24 · 测试体系](24-测试体系.md)：CLI 边界回归（取消、清理重试、malformed argv）。
