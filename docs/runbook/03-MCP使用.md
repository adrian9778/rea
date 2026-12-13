# 03 · MCP 使用详解

> 适用版本：rea-agents 7.0.0（提交 `ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be`）。本篇命令串、选项、报错文案与配置键名均逐字核对当前工作区源码或仓库文档；行号是**绝对行号**。
> 走读篇：[09-Server层-MCP适配器](../adrian/sourceReader/09-Server层-MCP适配器.md)、[11-Composition层-生产装配根](../adrian/sourceReader/11-Composition层-生产装配根.md)、[08-契约层-工具契约与Schema](../adrian/sourceReader/08-契约层-工具契约与Schema.md)。官方口径：`docs/getting-started/cli.md` §Start the MCP server(:1590)、`docs/getting-started/installation.md` §MCP Registry(:2374)、`docs/getting-started/client-configuration.md`、`docs/reference/mcp-contracts.md`（2791 行）。
> 注意：本篇不写工具数量（`docs:check` 禁止 living prose 里出现 ≥10 的字面工具计数，`scripts/lib/docs-facts.mjs:109-160`）；清单权威出处见 §10。

---

## 0 速览（先记住这八条）

1. **启动 MCP server 只有 `rea mcp`（或 `rea --mcp`）。** 旧的 `rea <command> --mcp` 形式返回 `MCP_MODE_REMOVED` 并指向 `rea mcp`（`docs/getting-started/cli.md:1590-1594`）。
2. **stdio 与 streamable HTTP 是同一入口的两个 transport**：`rea mcp` → stdio；`rea mcp --http [--host --port --allowed-hosts]` → HTTP。setup 与 MCP Registry 写下的注册**保持 stdio**（`cli.md:1632-1633`）。
3. **HTTP 默认只监听 loopback 且端口是临时端口**：`DEFAULT_MCP_HTTP_HOST = "127.0.0.1"`、`DEFAULT_MCP_HTTP_PORT = 0`（`src/config/mcpHttpEndpoint.ts:14,16`；0 = 让系统分配，由监听日志行报出）。绑到非 loopback 必须给 allowlist（§4）。
4. **注册用 `rea mcp add` 或 `rea setup`**；`mcp add` 只接受选项、在读配置与备份之前拒绝未知选项；不带 `--command` 时 REA 用「自己当前 runtime + 入口脚本」，注册过程不下载包、不启动 server（`cli.md:1816-1884`）。
5. **会话面是 CLI 没有的**：`open_binary` 打开的目标跨轮持续；结束时导出 Evidence 再 `close_binary`。这段指导只在 `session` 在作用域内才被服务器写入 instructions（`src/server/serverInstructions.ts:8-12`）。
6. **工具目录可按家族裁剪、可热/冷分页**：`REA_MCP_TOOL_FAMILIES`、`REA_MCP_TOOL_CATALOG_PROFILE=hot-cold`；改完都要**重连客户端**。
7. **`rea doctor` 与 `rea mcp doctor` 是两条不同的探活**：后者真起一个 MCP server 并跑 `tools/list`（跑在分发器之外，`scripts/rea.mjs:75-96`）。
8. **过期注册由 `npx rea-agents@latest setup` 修复**，前提是那条注册的 launcher 能证明 REA 所有权；外来的或无法解析的 launcher 会在任何备份/写入之前挡住 setup（`installation.md:127-134`）。

---

## 1 入口与调用链（照代码顺序读）

```
rea mcp
  │ scripts/rea.mjs
  ├─ :25-32   runtime admission（不支持的 Node 直接 exit(1)）
  ├─ :53-68   kind=mcp-stdio → 需要 dist/mcp/main.js；缺则报错 exitCode 1
  └─ :69-71   import ../dist/mcp/main.js → await runEntrypoint()
                    │
src/main.ts（246 行）
  ├─ 32  runtimeDependencies()        → serve: createDrainingStdioServe(...)（src/main/DrainingStdioTransport.ts）
  ├─ 54  httpRuntimeDependencies()    → 懒加载 ./server/http/serveStreamableHttp.js
  ├─ 76  throw new TypeError("HTTP MCP servers must track tool completion")
  ├─ 102 runMcpRuntime(...)（默认 dependencies = runtimeDependencies()）
  ├─ 155 runEntrypoint（:167 start ?? runWithUserConfiguration(runtimeDependencies(exit))）
  ├─ 195 runMcpHttpEntrypoint（:231-234 → httpRuntimeDependencies(endpoint.value, latch, exit)）
  └─ 245 void runEntrypoint()
```

stdio 排空超时的可见症状（`src/main.ts`）：`exit.signal(1)` + stderr `MCP stdio drain timed out with ${remaining} unanswered request(s).`

工具目录与请求分发在 `src/server/`：`ProgressiveToolCatalog.ts`（热/冷目录）、`RequestTrackingMcpServer.ts`、`ToolResultDelivery.ts`（内联预算与保留）、`serviceToolBindings.ts`（872 行，把每个工具名绑到命名契约与服务实现，如 :486 `inspect_analysis_settings`、:500 `update_analysis_settings`）、`registerPrompts.ts`（:19 注释「Live prompt registry whose updates emit MCP MCP `prompts/list_changed`」）、`retainedEvidenceResource.ts`（:134 注释：保留证据不都出现在 `resources/list` 里，因为工具结果链接的是被替换的那些）。

---

## 2 stdio 传输

```sh
rea mcp            # 分类为 mcp-stdio（单参数）
rea --mcp          # 同上
npm start          # 等价于 node scripts/rea.mjs mcp（package.json scripts.start）
```

- stdout **只走 MCP 协议帧**；诊断写 stderr。
- 客户端断开 stdin 时由 draining transport 处理未回答的请求（`src/main/DrainingStdioTransport.ts`）。
- 手工注册 JSON 形状（`docs/getting-started/installation.md:2374-2383`，逐字）：

```json
{
  "mcpServers": {
    "rea": {
      "command": "/absolute/path/to/node",
      "args": ["/absolute/path/to/rea/scripts/rea.mjs", "mcp"]
    }
  }
}
```

注册内容口径（`installation.md:258-265`）：注册「直接启动执行 setup 的那个安装」——绝对 JS runtime 路径 + 入口脚本 + `mcp`。

---

## 3 streamable HTTP

```sh
rea mcp --http --port 8765
rea mcp --http --host 0.0.0.0 --allowed-hosts 127.0.0.1,rea.lan
```

选项解析在 `src/cliBuiltinArguments.ts:395`（`readMcpHttpCommand+0`）：`--help|-h` → 帮助；`--http` 置 transport flag；带值 flag 只有 `--host`、`--port`、`--allowed-hosts`（可重复累加）。报错逐字：`Missing value for <flag>`（:417）、`Unknown mcp --http argument: <argument>`（:426）、`<flag> requires --http`（:436）。

优先级与约束（`src/config/mcpHttpEndpoint.ts`）：

- 解析顺序：显式值 → `MCP_HOST`/`MCP_PORT` → loopback 默认（:71-72 一带，注释「explicit values, then MCP_HOST/MCP_PORT, then loopback defaults」）。
- 约束原文：`MCP_PORT must be a decimal integer between 0 and 65535.`（:32）、`MCP_HOST must be a non-empty host name or IP address.`（:34）、`MCP_ALLOWED_HOSTS must list at least one host name or IP address, separated by commas, without URL components or ports.`（:36）。

文档行为口径（`cli.md:1606-1633`）：

- 非 loopback 绑定需要 `MCP_ALLOWED_HOSTS` 或 `--allowed-hosts`；loopback 绑定时声明的名字**在 loopback 名字之外**被放行。
- 重复 `--allowed-hosts` 是追加；所有出现一起校验、主机名归一后去重；**显式列表替换** `MCP_ALLOWED_HOSTS`。
- 监听信息只写 stderr 一条 JSON 日志行，`"msg":"MCP transport listening"`（与 `REA_LOG_LEVEL` 无关）；stdout 不输出任何东西。
- 只服务一个客户端：客户端 `DELETE` 结束会话，新客户端接管。
- 运行到 SIGINT/SIGTERM；**stdin 关闭不停止**（与 stdio 的关键差别，另见 `src/main.ts:54` 注释「Replace stdio with the streamable HTTP listener; signals alone end it, never stdin.」）。
- `Host`/`Origin` 校验失败 → `403`；缺失 `Origin` 被接受。
- 退出：130/143，清理失败 1（`cli.md:1995-1997`）。
- 「Client registrations written by setup and the MCP registry entry keep stdio.」（:1632-1633）

---

## 4 注册：`rea mcp add` 与 `rea setup`

选项契约真源 `src/contracts/mcpRegistration.ts:5-50`：

| 选项 | 含义（契约原文） |
|---|---|
| `--agent <id>` | Select client IDs or documented aliases；repeat 选多个（数组） |
| `--command <launcher>` | stdio launcher 文本；HTTP(S) URL 出现在可执行位置会被拒 |
| `--no-global` | 只写项目作用域 |
| `-c` | `--command` 的别名（`src/cli/mcpBuiltinCommands.ts:20`，`alias: { command: "c" }`） |

内置子命令：`add`（"Register as MCP server"）、`doctor`（"Validate MCP server startup and tool listing"）（`mcpBuiltinCommands.ts:17-24`）。

输出标签（`mcpRegistration.ts:38-50`）：`client`、`config_path`、`scope: global|project`、`permissions`；每客户端结果 `configured`（带 `backup_path`）或 `unchanged`。`ok` 只有在所有被选客户端都 `configured`/`unchanged` 时才为 true。

```sh
rea mcp add --agent cursor --command '"/path with spaces/server" "" --mcp' --json   # cli.md:1833
rea mcp add --agent claude_code --agent codex            # 不带 --command → 用 REA 自己的 runtime+脚本
rea mcp add --schema --json                              # 返回具名 JSON Schema
```

文档别名清单（`cli.md:1850-1855`）：`droid`/`factory`、`gemini`、`grok`、`kilo`/`kilocode`、`kimi`、`kiro`、`mastra`、`pi-agent`、`hermes-agent`、`cline-vscode`、`codeium`/`cascade`。

`rea setup` 是主路径（README.md:51-65；AGENTS.md 规定 `npx rea-agents setup` / `npx rea-agents@latest setup` 必须一直可用，且过期注册由它修复、不需手改配置）。setup 写的内容：各客户端 MCP 注册文件 + skill 目录 + `rea.json` 里检测到的 provider 默认值 +（单独批准后）Hopper 安装。

---

## 5 各客户端被 setup 写的配置文件（真源 `src/application/SupportedClients.ts`）

| 客户端 id（行号） | 配置位置 |
|---|---|
| claude_code :686 | `~/.claude/.claude.json`（:693；`CLAUDE_CONFIG_DIR` 可改，:379）；managed 文件优先（:370-371） |
| claude_desktop :698 | macOS `~/Library/Application Support/Claude/claude_desktop_config.json`；Linux `$XDG_CONFIG_HOME/Claude`；Windows 分「非 MSIX → `%APPDATA%\Claude\claude_desktop_config.json`」与「legacy MSIX 包存储（package family `Claude_pzs8sxrjxfjjc`）虚拟化 AppData」两种，见 `client-configuration.md:357-435` |
| codex :711 | `$CODEX_HOME/config.toml`（默认 `~/.codex`，:382）；项目 `.codex/config.toml`（:734） |
| cursor :747 | `.cursor/mcp.json`（:748-752） |
| codebuddy :756 | `.codebuddy/mcp.json`（:763） |
| cline :770 / cline_vscode :1266 | `cline_mcp_settings.json`（:676, :1275） |
| gemini_cli :792 | `.gemini/settings.json`（别名 `gemini`，:803） |
| opencode :873 | `.opencode/opencode.jsonc` 再 `.opencode/opencode.json`（:879-880）；V1/V2 规则 `client-configuration.md:1489-1534` |
| copilot_cli :927 | `.mcp.json`、`.github/mcp.json`（:930） |
| commandcode :956 | `mcp.json`（:963） |
| qwen_code :969 | `settings.json`（:981） |
| kimi :986 | `.kimi-code/mcp.json`（:1001）+ kimi home `mcp.json`（:1013） |
| vscode :1019 | `.vscode/mcp.json`（别名 `vscode_local`，:1020） |
| trae :1042 | traeUserDirectory 下 `mcp.json`（:1051） |
| workbuddy :1056 | `.workbuddy/mcp.json`（:1060） |
| grok_build :1076 | `.grok/config.toml`（别名 `grok`，:1085；`GROK_HOME` 覆盖） |
| pi :1115 | `.pi/mcp.json`（别名 `pi-agent`，:1116） |
| qoder :1173 | `settings.json`（:1188） |
| droid :1193 | `.factory/mcp.json`（:1196） |
| zcode :1208 / freebuff :1248 | `~/.agents/mcp.json`（:1211 / :1255） |
| kiro :1289 | `.kiro/settings/mcp.json` |
| zed :1314 | `.zed/settings.json` |
| vibe :1461 | `~/.vibe/config.toml` 的 `[[mcp_servers]]` |
| antigravity :896 | 客户端配置，超时字段 `timeoutSeconds` |
| lm_studio :1065 | 经 pointer file 解析的 `mcp.json`（:403, :413） |
| grok_bot :1475 | **不写文件**：:519 要求在 Grok Bot 聊天里添加名为 `rea` 的 custom MCP server，命令 `npx -y rea-agents@<version> mcp`；`rea doctor --client grok_bot` 只报这条手工步骤（`client-configuration.md:1545-1560`） |
| windsurf :848 / devin :865 / omp :1098 / dsh :1222 / hermes :1144 / amp :1337 / mcporter :1349 / fx :1364 / junie :1386（`.junie/mcp/mcp.json`）/ goose :1416 / kilo :1440（`KILO_CONFIG`/`KILO_CONFIG_DIR`/`KILO_CONFIG_CONTENT` 优先，`cli.md:1857-1862`）/ mastracode :1298 | 客户端自身配置 |

---

## 6 会话与生命周期（MCP 独有）

`src/server/serverInstructions.ts` 逐字（这是服务器真正发给客户端的 instructions）：

- `TARGET_FREE_INSTRUCTIONS`（:4）：REA 提供面向本地制品、原生二进制、托管代码、浏览器页面与运行时的工具；「Use the tool that directly answers the question; discover targets or inspect inventory only when needed.」
- `SESSION_LIFECYCLE_INSTRUCTIONS`（:10，注释 :8-9：只在 `session` 在作用域内才写，否则 `open_binary`/`close_binary` 被禁用、指导会把初始化指向一个必然失败的调用）：「An opened target persists across turns. When finished, export needed Evidence and call close_binary; its `snapshot_path` can retain analysis.」
- `EVIDENCE_INTERPRETATION_INSTRUCTIONS`（:18）：「Preserve caller-selected paths and returned IDs; do not rebase REA host paths onto the client workspace. An unresolved lookup or exhausted page with partial source coverage does not establish target absence.」
- 组装函数 `serverInstructions(hasSession, advertisesTool)`（:21）：`hasSession=false` 用 `ACTIVE_TARGET_INSTRUCTIONS`（:13）；工具相关的建议只有在该工具被 advertise 时才拼上（`guidance` :27）。

文档侧口径：

- `close_binary` 的 `cleanup_incomplete` 错误才带 `recovery.kind=retry_cleanup`，表示会话会重试保留资源（`docs/reference/mcp-contracts.md:291-292`，另见 §Retained cleanup retry :1558）。
- `binary_session` 报 provider 失败原因与可用性诊断（:787-788）。
- 拿不到任何保留记录时用 `export_evidence_bundle` 导出整会话（:372）。
- 「A one-shot invocation identifies session-only retention」（:615）——CLI 的一次性调用与 MCP 会话保留的语义差别。
- 会话发现/身份：`mcp-contracts.md` §Identity and discovery（:1224）；目录身份算法见 `docs/reference/directory-identity.md`。

---

## 7 Evidence 语义（MCP 侧）

- 大结果不会整帧推给客户端：超出 `delivery.agent_result_budget_bytes` 时由服务端保留并回 summary（`mcp-contracts.md:388-389`）；「A server that retains no Evidence, or a session that does not…」的差别同段。
- `inspect_analysis_view` 是取回通道：`source.kind` 三型 `retained-evidence` / `inline` / `evidence-file`；`view.kind` 含 `summary`、`inventory`、`page`、`capture`、`managed-members`、native `facet:"pseudocode"`（契约 `src/contracts/analysisViewToolContracts.ts:30-37`）。
- 未解析的 retained 引用会被拒而不是猜（:55）。File-local 记录优先于会话查找（:60-61）。
- 分页/偏移不改动会话状态（:540-541、:578）。
- §Caller-selected paths（:686）、§Request scope and local effects（:1831，含「creates a fresh output directory on every call.」）、§Evidence publication and source recovery（:1791）。
- CLI 与 MCP 的 Evidence 一致：「Failures retained inside Evidence keep the continuing form, so CLI and MCP Evidence stay identical.」（`docs/reference/limits-and-recovery.md:414-415`）。

---

## 8 运行期可调：settings、目录规模与 schema 体积

### 8.1 两个设置工具

- `inspect_analysis_settings`（`src/contracts/analysisSettingsContracts.ts:135`）：查看可编辑的运行期准入尺寸、deadline、worker heap、bounds、launch 值与应用点；不需要活动目标；filter 是交集。
- `update_analysis_settings`（:150）：原子地 set/reset 新工作的默认值；只有 `nullableSettingIds` 列出的设置接受 null；改动跨 target close/open 存活但**重启即消失**；reset 恢复 launch 配置；不改变进行中的工作、不编辑文件、不重启 provider、不提高客户端上限、不覆盖显式的 per-call 参数。
- 版本冲突的补救（`src/application/AnalysisSettings.ts:125` 逐字）：`Call inspect_analysis_settings to review the current settings, then retry with expected_revision <n>.`
- 错误里已给出设置名与 bounds 时可以直接 `update_analysis_settings`（`src/server/recoveryInstructions.ts:6`）。
- 边界：doctor 只看启动配置，观察不到另一个进程的 runtime 覆盖（`client-configuration.md:140-148`）。文档章节 `mcp-contracts.md` §Editable analysis settings(:1938)。

### 8.2 工具目录规模

```sh
rea setup --client <id> --tool-families electron,javascript-runtime     # 设 REA_MCP_TOOL_FAMILIES
rea setup --client codex --tool-catalog-profile hot-cold
rea setup --client codex --tool-catalog-profile full                    # 恢复
```

- `--tool-families` 契约文案（`src/cli/setupCommands.ts:107`）：逗号分隔；省略=保留已存选择；没存过则广告全部工具；要恢复全部工具要从该客户端注册里移除 `REA_MCP_TOOL_FAMILIES` 再重启客户端。
- `--tool-catalog-profile`（:112）：`full` 广告作用域内全部工具；`hot-cold` 按需加载且**要求客户端 catalog refresh**；改完重启客户端。
- 家族 id 真源：`src/contracts/toolFamilyIds.ts` 的 `TOOL_FAMILY_IDS`。
- Codex CLI 0.165.0 需要 `mcp_tool_list_changed = true`（TOML 例 `client-configuration.md:243-249`）。未确认客户端能刷新目录变化就保持 `full`（:198-256）。
- 章节口径：`mcp-contracts.md` §Hot/cold catalog discovery(:2503)、§Tool family advertising scope(:2555)、§Choosing families for common workflows(:2597)。

### 8.3 schema 与帧体积

- `REA_MCP_OUTPUT_SCHEMA_PROFILE=compact`（`client-configuration.md:258-296`）：客户端报 `Server-sent event exceeded the 1048576 byte limit` 时，在 **REA server 进程** env 里加 `REA_MCP_OUTPUT_SCHEMA_PROFILE=compact` 与 `REA_MCP_TOOL_CATALOG_PROFILE=full` 后重连。实测记录（同段）：`tools/list` 4,108,975 字节 → 611,305 字节；hot-cold 时初始工具载荷 33,903 字节。
- 章节口径：`mcp-contracts.md` §Schema advertisement(:2328)、§Compact input schema profile(:2397)、§Output schemas(:2627)。
- PowerShell 写法（`client-configuration.md:84-107`，逐字）：`$env:REA_MCP_OUTPUT_SCHEMA_PROFILE = "compact"` 然后 `rea mcp doctor --json`；还原 `Remove-Item Env:REA_MCP_OUTPUT_SCHEMA_PROFILE`。

### 8.4 被预算拒绝时读什么

`details.limit`：`setting / effective_value / unit / bounds / update_mode / pending_restart / source`；`update_mode: runtime|restart|parameter`；`control_kind: "environment"` 时 `applies_at: next_startup|next_invocation`；三类拒绝的恢复文案（`fixed_ceiling` / `adjustable_budget` / `ambiguous_selector`）见 `docs/reference/limits-and-recovery.md:325-423`、:677-752。

⚠️ 启动期配置非法会让 REA 起不来，而「an MCP setter cannot repair a server that is not running」（`limits-and-recovery.md:424-440`）——这类要改 env/注册后用 `rea doctor` 复查再启动。

---

## 9 探活：`rea doctor` 与 `rea mcp doctor`

| | `rea doctor` | `rea mcp doctor` |
|---|---|---|
| 走哪条路 | 普通 CLI 命令（分发器内） | 分发器**之外**，直接 `dist/cli-runtime/mcpDoctor.js`（`scripts/rea.mjs:75-96`；分类 `src/cliBuiltinArguments.ts:287`：argv 恰为 `mcp doctor` 且无 `--mcp`） |
| 查什么 | 配置、provider、客户端注册、skill 对齐 | 真起 MCP server、跑 `tools/list`、验证启动与目录 |
| 选项 | positional `target`、`--client`、`--provider`、`--skill`（`src/cli/setupCommands.ts:158-199`） | `--json`；`--timings` 时 launcher 往 stderr 写 `{"rea_timings":…}`（`scripts/rea.mjs:92-95`） |

doctor 的判定口径（`docs/getting-started/installation.md:409-500`；实现 `src/application/Doctor.ts`，`DoctorReport` :212、`scope_checks` :220、`informational_checks` :221、`checks` :227、`DoctorScope` :232-236）：

- 全域报告里每个检查只在 `checks` 出现一次；不健康 → `ok: false` 且 exit 1（`installation.md:423` 字面 `rea doctor --filter-output healthy --json` 打印 `false`）。
- 显式作用域时 `scope.mode: "explicit"`，只有作用域内检查决定 healthy/exit，其余进 `informational_checks`。
- 无作用域时「没配过的客户端/引擎」也算进 healthy ⇒ 正常环境也可能 false；此时报告含 `configured_scope`、`failing_checks`（detail + remediation）、`argv`（以 `npx -y rea-agents@<version> …` 或 `bunx rea-agents@<version> …` 开头）与 `command`。
- 作用域写法：`--provider ghidra`（或 `hopper`/`ida`/`jadx`/`kuna`）、`--client codex`、`--skill`、`--provider desktop_build --client claude_code`。
- 客户端作用域会用该注册里记录的 env 覆盖终端环境来跑 Hopper/ilspycmd/Ghidra/IDA/JADX/Kuna 检查；读不到注册 → `unknown`，provider `available: null`；`registration_environment:<client>` 是非阻塞 unknown（:474-486）。
- 注册身份与就绪分开：`command_identity` = `owned` / `foreign` / `unknown`（`client-configuration.md:24-32`）。
- `rea mcp doctor` 用的是**当前终端**的 runtime 与 env，不会启动客户端那条命令（`client-configuration.md:74-78`）。
- 日志保留：stderr 至多保留首 64 KiB 文本，`stderr_bytes` 计全部字节、`stderr_truncated` 标超限；合计超 32 MiB 会停子进程并让检查失败（`cli.md:1870-1884`）。

---

## 10 工具清单从哪里看（不要在文档里数工具）

- 单次调用：`rea <command> --schema --json`（输入/输出具名 Schema）。
- 全局清单：客户端的 `tools/list`；或 golden help fixture `tests/fixtures/cli-parity/help-root.txt`；或生成物 `docs/public/product-catalog.json`（`npm run docs:generate` 生成，被 git-ignore）。
- 文档章节：`mcp-contracts.md` §Generated catalog(:2770)。
- 纪律：不要在 living prose 里写工具数量（`scripts/lib/docs-facts.mjs:109-160`；报错逐字 `${path}:${line}: literal tool count "<match>"; link the generated catalog instead`）。

---

## 11 MCP 侧环境变量（真实键名）

主 schema：`src/config/environment.ts:42-123`（zod object）。另有几个在别的文件里定义，别去 environment.ts 找。

传输与目录：`MCP_HOST`、`MCP_PORT`、`MCP_ALLOWED_HOSTS`；`REA_MCP_TOOL_CATALOG_PROFILE`、`REA_MCP_TOOL_FAMILIES`（`environment.ts:53`）、`REA_MCP_OUTPUT_SCHEMA_PROFILE`（:54）、`REA_MCP_INPUT_SCHEMA_PROFILE`（:52）、`REA_MCP_MAX_RESPONSE_BYTES`（:45）、`REA_MCP_MAX_INPUT_ELEMENTS`、`REA_MCP_INITIALIZE_BUDGET_MS`、`REA_MCP_TOOLS_LIST_BUDGET_MS`、`REA_MCP_TOOLS_LIST_PAGE_BYTES`、`REA_MCP_FIRST_CATALOG_BUDGET_MS`、`REA_MCP_DOCTOR_DEADLINE_MS`。

三个 profile 的**取值口径**（逐字）：

- `REA_MCP_OUTPUT_SCHEMA_PROFILE must be "off" (default) or "compact". The off profile omits output schemas; compact advertises every output schema within a 4,096-byte budget. The "full" output profile was removed…`（`src/config/mcpOutputSchemaProfile.ts:7`）
- `REA_MCP_INPUT_SCHEMA_PROFILE accepts only "compact", the default. The "full" input profile was removed: remove the setting from the client registration, or set it to "compact". Canonical server-side validation still checks every call.`（`src/config/mcpInputSchemaProfile.ts:6`）
- `REA_MCP_TOOL_CATALOG_PROFILE must be "full" (default) or "hot-cold". Hot/cold requires a client that refreshes tools after notifications/tools/list_changed.`（`src/config/mcpToolCatalogProfile.ts:11`）

Provider 与引擎：`REA_ANALYSIS_PROVIDER`（默认 `auto`，`environment.ts:44`）、`GHIDRA_INSTALL_DIR`、`JAVA_HOME`、`REA_IDA_MCP_CONFIG`（须绝对路径）、`REA_JEB_MCP_URL`、`REA_JEB_MCP_TIMEOUT_MS`（解析函数 `parseJebMcpTimeoutMs`，`environment.ts:151-169`，不在 schema 里）、`REA_GHIDRA_NATIVEAOT_JAR`、`REA_GHIDRA_PROJECT_PATH`、`REA_GHIDRA_CHECKPOINT_DIR`（约束逐字 `"must be an absolute POSIX directory path"`，`environment.ts:94-99`；与 `PROJECT_PATH/SEED_FILE/NATIVEAOT_JAR/LANGUAGE_ID/DISABLED_ANALYZERS/ANALYZER_OPTIONS` 互斥，:255-271）、`REA_GHIDRA_PROGRAM_NAME`、`REA_GHIDRA_LANGUAGE_ID`、`REA_GHIDRA_COMPILER_SPEC_ID`、`REA_GHIDRA_DISABLED_ANALYZERS`、`REA_GHIDRA_ANALYZER_OPTIONS`、`REA_GHIDRA_SEED_FILE`、`REA_ILSPY_CMD_PATH`、`HOPPER_LAUNCHER_PATH`、`HOPPER_TARGET_PATH`、`HOPPER_TARGET_KIND`、`HOPPER_LOADER_ARGS_JSON`。

在 `src/config/analysisSettings.ts:57-62` 定义的超时与预算：`REA_GHIDRA_STARTUP_TIMEOUT_MS`（:57）、`REA_HOPPER_STARTUP_TIMEOUT_MS`（:58）、`REA_GHIDRA_DECOMPILE_TIMEOUT_SECONDS`（:59）、`REA_JADX_OPERATION_TIMEOUT_MS`（:60）、`REA_REGEX_MATCHING_DEADLINE_MS`（:61）。其它：`REA_SWIFTC_COMPILE_TIMEOUT_MS`、`REA_KUNA_CACHE_DIR`（消费者如 `src/kuna/KunaDoctor.ts:37`、`src/application/SetupRegistrationEnvironment.ts:62`）、`REA_WABT_BIN_DIRECTORY`（持久化设置 `src/config/userConfig.ts:26`；补救文案 `src/wasm/WabtFailures.ts:124` 逐字要点：设**绝对路径**、目录内须同时有 `wasm-validate`/`wasm-objdump`/`wasm2wat` 且同一次 WABT 安装、每个 `--version` 报告接受的版本区间；「Set this in the shell for the next CLI call, or in the MCP server launch environment and restart that server; a shell export does not update a running MCP server.」）、`REA_NATIVE_MATCHING_REPRESENTATION_BYTES`（`src/config/nativeMatchingAllowance.ts:11`）。

调试器（`src/config/debuggerSessionLimits.ts:27-32`，是四个 setting 名常量）：`REA_DEBUGGER_COMMAND_DEADLINE_MS`、`REA_DEBUGGER_MAX_SESSIONS`、`REA_DEBUGGER_MAX_PENDING_COMMANDS`、`REA_DEBUGGER_MAX_COMMAND_OUTPUT_BYTES`。

日志与其它：`REA_LOG_LEVEL`、`REA_REFERENCE_SECRET_PATTERNS_JSON`、`ENVIRONMENT_NAME`（约束逐字 `ENVIRONMENT_NAME must be a non-empty name when set.`，`src/config/environmentName.ts:5-6`）、`NO_COLOR`、`XDG_CONFIG_HOME/DATA_HOME/CACHE_HOME/STATE_HOME`。

用户配置文件（`src/config/userConfig.ts:7-27`）：`${XDG_CONFIG_HOME:-~/.config}/rea/rea.json`；优先级 **env > config file > auto-detect**；可持久化的键 `GHIDRA_INSTALL_DIR、JAVA_HOME、REA_IDA_MCP_CONFIG、REA_JADX_MCP_JAR、REA_GHIDRA_NATIVEAOT_JAR、REA_ILSPY_CMD_PATH、HOPPER_LAUNCHER_PATH、REA_WABT_BIN_DIRECTORY`；未知键与非字符串值被拒（:44-60）。改已有文件时原内容保留在 `rea.json.rea.backup`（`client-configuration.md:1612-1615`）。

setup 会保留既有注册条目里的合法 env 覆盖（`REA_MCP_OUTPUT_SCHEMA_PROFILE`、`REA_MCP_MAX_RESPONSE_BYTES`、`REA_MCP_TOOL_FAMILIES`）（`installation.md:135-143`）。

---

## 12 排障表（MCP 侧，逐条给出处）

| 症状 | 判据 | 处置与出处 |
|---|---|---|
| 客户端能连，但终端里好用的命令在客户端起不来 | 客户端继承的 `PATH` 与终端不同；绝对路径的 npm launcher 仍靠 `#!/usr/bin/env node` 找 node。「终端跑成功」不证明客户端能启动 | 重跑 setup 让注册写绝对 runtime + 脚本（`client-configuration.md:11-24`） |
| 注册过期（npm 清掉了 `npx` 缓存目录） | doctor 报 *owned but stale* | `npx rea-agents@latest setup` 带备份替换（`installation.md:2385-2400`）；别的安装被删留下 ownership unknown |
| launcher 属于别人或无法解析 | `command_identity: foreign/unknown` | setup 在任何备份/写入前被挡住（`installation.md:127-134`）；先恢复该安装或手工确认并删除 |
| 可执行文件被 manager 删除 | doctor 报 identity unknown，setup **保留**该注册（不靠脚本参数猜那是 node） | 自己备份配置、核对绝对路径与支持版本后只改 runtime 命令，保留 REA 脚本参数，再重跑 setup（`client-configuration.md:54-60`） |
| 终端 doctor 通过但客户端仍断开 | `rea mcp doctor` 用的是终端 runtime/env，不启动客户端那条命令 | 看客户端自身启动错误与注册 launcher（`client-configuration.md:74-78`） |
| 工具调用超时（客户端先放弃） | REA 需要 provider 允许时间 + 120 s 操作余量，默认 450 s（覆盖冷启动 330 s 的 Ghidra） | 各客户端设置名表 `client-configuration.md:109-138`（Codex `tool_timeout_sec`/`startup_timeout_sec=30`、Kimi `toolTimeoutMs`、Grok Build `startup_timeout_sec=30`、DeepSeek Harness `toolCallTimeoutMs`、Cline/Zed/Gemini CLI/Hermes/Goose `timeout`、Antigravity `timeoutSeconds`）；跑 setup 后重启客户端 |
| 工具太多、回答变差 | 目录规模 | `--tool-families` 或 hot-cold（§8.2）；客户端硬上限事实：VS Code/Copilot 128、Windsurf 100（`client-configuration.md:169-194`） |
| 客户端不能在同一任务里调用新列出的工具 | 目录刷新能力 | `REA_MCP_TOOL_CATALOG_PROFILE=hot-cold` + 重连；不确定就保持 `full`（§8.2） |
| `Server-sent event exceeded the 1048576 byte limit` | `tools/list` 帧体积 | server 进程 env `REA_MCP_OUTPUT_SCHEMA_PROFILE=compact` + `REA_MCP_TOOL_CATALOG_PROFILE=full` 后重连（§8.3） |
| Claude Desktop 写了注册但看不到 | 必须**完全退出**（关窗口不够）；MSIX 包读写私有副本 `%LOCALAPPDATA%\Packages\Claude_pzs8sxrjxfjjc\LocalCache\Roaming\Claude\claude_desktop_config.json`；从 Claude Desktop 启动的终端里跑 setup/uninstall 会被拒 | `client-configuration.md:355-435`（:390-395、:397-420） |
| Claude Code 加载不到 REA | `managed-mcp.json` 覆盖用户注册（空 map 也覆盖）：macOS `/Library/Application Support/ClaudeCode`、Linux/WSL `/etc/claude-code`、Windows `C:\Program Files\ClaudeCode` | `client-configuration.md:437-448` |
| OpenCode 注册被覆盖或被策略拒绝 | 系统级 `opencode.json(c)`（`/etc/opencode`、`/Library/Application Support/opencode`、`%ProgramData%\opencode`）优先，REA 只读不改；`mcp.use` 拒绝 `rea` 会让 doctor 报 stale 并阻止 setup/`rea mcp add` | `client-configuration.md:1512-1534` |
| Grok Bot 加不上 | 它不导入 data dir 的 `mcp.json`、不接本机 stdio | 在聊天里加 hosted connector `npx -y rea-agents@<version> mcp`（`SupportedClients.ts:519`；`client-configuration.md:1545-1560`） |
| `ERR_MODULE_NOT_FOUND` 出现在 doctor 之前 | 路径含 `_npx/<key>/node_modules` ⇒ package-runner 安装；`npm cache verify` 修不了已解包的 npx 安装 | `npm.cmd cache npx rm REA_CACHE_KEY` 后重跑；**不要**把 `index.cjs` 改名成 `index.mjs`（`installation.md:577-622`） |
| npm `EOVERRIDE` 在启动阶段 | 属 package-runner 失败，REA 未启动、无法返回 MCP 错误 | 改用全局安装流程，`rea setup --client <id> --dry-run` 并保持客户端工作目录（`installation.md:2471-2487`） |
| 清理没做完 | `cleanup_incomplete` → 非零退出；`close_binary` 带 `recovery.kind=retry_cleanup` | `cli.md:1130-1135`；`mcp-contracts.md:291-292`、:1558 |
| 启动期非法配置导致 server 起不来 | `source: "invalid"`；MCP setter 修不了没运行的 server | 先修启动 env/注册 → `rea doctor` → 再启动（`limits-and-recovery.md:424-440`） |
| Linux 上 `ps` 缺失导致受管子进程被拒 | REA 依次尝试 `/bin/ps`、`/usr/bin/ps`、`/run/current-system/sw/bin/ps`（NixOS），都不存在才搜自身 PATH；macOS 恒用 `/bin/ps`；诊断字段 `ps_command`、`ps_source` | 装 procps 兼容 `ps`（`installation.md:502-525`） |

---

## 13 安全与边界（写文档时要照着的口径）

- 引擎 bring-your-own：Ghidra 与 IDA 不由 REA 安装（`AGENTS.md`；`docs/providers/ida-provider.md:99`；`docs/providers/jeb-analysis.md:3`「JEB is a bring-your-own engine: REA never installs it, launches it, or opens its project databases itself.」）。`rea setup` 必须先展示计划改动并获批准才写文件或安装 Hopper。
- 安装器不得安装或升级无关软件（Homebrew、Node.js、npm、Java、Ghidra）。
- Ghidra 用临时数据库，不改可执行字节、不控制 GUI；IDA 分析只读，绝不保存或关闭已连的 GUI 数据库（`AGENTS.md`）。
- 不可信目标内容：`mcp-contracts.md` §Untrusted target content(:762) 与 `serverInstructions` 里的 `UNTRUSTED_CONTENT_INSTRUCTIONS`。
- 面向人话的文本要求（`AGENTS.md`）：README quick starts、setup/update/doctor 输出与更新提示必须让非开发者看得懂——「Name the one command to run next, and say when people can ask their agent to do it instead.」工具结果里的错误补救是给 agent 的、保持精确；技术细节留在参考文档与 JSON 字段。

---

## 14 源码索引

| 想查什么 | 文件（绝对行） |
|---|---|
| MCP 入口与 transport | `src/main.ts:32,54,76,102,155,167,195,231,245`；`src/main/DrainingStdioTransport.ts`、`src/main/OwnedMcpServers.ts`、`src/main/mcpHttpArguments.ts`、`src/main/startup.ts`、`src/main/shutdown.ts` |
| 分类（stdio/http/doctor） | `src/cliBuiltinArguments.ts:287,395,455` |
| HTTP 端点常量与约束 | `src/config/mcpHttpEndpoint.ts:14,16,32,34,36,71-72` |
| 工具目录与分发 | `src/server/ProgressiveToolCatalog.ts`、`src/server/serviceToolBindings.ts:486,500`、`src/server/admittedToolOperation.ts`、`src/server/McpToolRequest.ts` |
| 结果交付与保留 | `src/server/ToolResultDelivery.ts`、`src/server/DeferredEvidenceMcpServer.ts`、`src/server/EvidenceMcpServerCore.ts`、`src/server/retainedEvidenceResource.ts:134` |
| 服务器 instructions | `src/server/serverInstructions.ts:4,8-12,13,18,21,27`；`src/server/recoveryInstructions.ts:6` |
| prompts / 请求跟踪 | `src/server/registerPrompts.ts:19`、`src/server/RequestTrackingMcpServer.ts` |
| 设置工具契约 | `src/contracts/analysisSettingsContracts.ts:135,150,156`；`src/application/AnalysisSettings.ts:63,109,120,125,140` |
| 注册选项契约 | `src/contracts/mcpRegistration.ts:5-50`；`src/cli/mcpBuiltinCommands.ts:17-24,36-41` |
| 客户端与配置文件 | `src/application/SupportedClients.ts`（见 §5 行号表） |
| 官方文档章节 | `docs/getting-started/cli.md:1590,1596,1816`；`docs/getting-started/installation.md:101-143,2374-2400`；`docs/getting-started/client-configuration.md`（全篇 1615 行）；`docs/reference/mcp-contracts.md`（§Tool results :17、§Identity and discovery :1224、§Transports :1588、§Progress and cancellation :1693、§Request scope and local effects :1831、§Editable analysis settings :1938、§Schema advertisement :2328、§Generated catalog :2770） |
