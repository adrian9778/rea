# 16 · 深度 Provider：IDA、Kuna、JEB、Cutter

> 第四层「深度分析引擎」第二篇：另外四种 provider 接入形态。这四者与 15 篇的 Hopper/Ghidra 一起，把「REA 到底怎么和一个外部逆向引擎打交道」这条谱系拉满——从**完全不管进程**（JEB/Cutter 连用户已经跑着的引擎）到**每次自己起一个只活一会儿的子进程**（Kuna）到**用 stdio 拉起上游 MCP 桥**（IDA headless）。本篇的主轴是四个问题：**谁 fork/exec、谁持有会话、谁负责关闭、失败时留下什么**。边界澄清：本篇只到「接入形态 + 谁拥有生命周期 + 只读/变更承诺的执行点」，provider 的分析语义细节与路由在 03/04 与各自能力表里；Hopper/Ghidra 见 15 篇。

安全红线：不启动/调用 IDA/Kuna/JEB/Cutter，不执行 `rea setup/update`，不打开任何数据库；「引擎真机行为」一律标「未实测，待补」。版本基线同 [00 §9](00-docs-style-guide.md)（提交 `ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be`，`rea-agents` `7.0.0`）；本篇锚点已于 2026-12-12 按当前工作区源码复核。

## 0 速览

1. **四形态的「谁起进程」根本不同**：IDA headless 由 `src/ida/IdaMcpConnection.ts 函数：createIdaMcpConnection 偏移：+0` 用**自研拥有型传输** `Type：OwnedMcpStdioTransport`（`src/process/OwnedMcpStdioTransport.ts`，把 MCP SDK 的 `Transport` 接到 REA 自己监管的子进程上，进程监督见 14 篇）起**用户配置的上游桥命令**、或 `StreamableHTTPClientTransport` 连**已在跑的 HTTP 端点**（host 必须 loopback 白名单，见 §2.1）；Kuna 由 `src/kuna/KunaCommand.ts 函数：runKunaCommand 偏移：+38` 每次 `runOwnedCommand` 起一个 `kuna` 子进程；JEB 与 Cutter **都不起引擎**（`src/config/jebMcpEndpoint.ts Const：DEFAULT_JEB_MCP_ENDPOINT` 连 `http://127.0.0.1:8425/mcp`；`bridge/cutter/rea_bridge.py 函数：publish 偏移：+0` 由装在 Cutter 里的插件自己 listen）。
2. **IDA 是「适配器」不是引擎本身**：`src/ida/IdaProviderMetadata.ts Const：IDA_PROVIDER_IDENTITY`（:4）的 `name:"IDA MCP adapter", version:"1"` 直白写明它包装的是**上游 IDA MCP 契约**（7.0.0：attached 走 IDA 内置 ida-free-mcp 插件目录，headless 走 ida-pro-mcp 2.x database supervisor 或官方 Hex-Rays profile；6.8.0 的 ida-pro-mcp 1.4 旧协议已删除，旧注册被拒绝并给迁移指引）；`src/ida/IdaProvider.ts 函数：IdaProvider 偏移：+0` 的类注释「Bring-your-own IDA MCP candidate; discovery performs no provider startup.」——发现阶段绝不拉起 IDA。
3. **只读承诺各有硬执行点**：IDA 在 `src/ida/IdaSessionClient.ts 函数：#closeDatabase 偏移：+16~+19` 只发 `idb_close{save:false}`（hexrays 租约先走 `close_database` 释放），且 `偏移：+26~+31` 要求回包 `session_id===database && saved!==true && owned===true && backend==="worker"` 才认，否则抛错——**只关 REA 自己的 headless worker 库，绝不保存、绝不关 attached GUI**（AGENTS.md）。Kuna 能力表恒 `mutatesArtifact:false`（`src/kuna/KunaProviderCapabilities.ts 函数：kunaCapabilities 偏移：+0`）；JEB 把「引擎在自己的宿主上解析目标，REA 没亲自打开」写进 limitation（`src/jeb/JebProvider.ts 函数：JebProvider` 各 `#openProject` 等）。
4. **Cutter 是「实时桥」且命令可变更**：`src/cutter/CutterBridgeService.ts 函数：CutterBridgeService 偏移：+0` 把 `cutter_command` 跑进一个**正在运行的 Cutter 会话**，命令「may edit and persist analysis state」（`src/contracts/cutterToolContracts.ts Const：CUTTER_TOOL_CONTRACTS`）；完成不确定（`execution_state:"unknown"`）时**不自动重试**，而是留 `AnalysisOutputError` + partial Evidence（`src/cutter/CutterBridgeService.ts 函数：execute 偏移：+0`）。
5. **Kuna 每次运行前重算可执行文件摘要**：`src/kuna/KunaCommand.ts 函数：runKunaCommand 偏移：+5~+9` 调 `函数：verifyKunaExecutableDigest`（缓存按 `dev:ino:size:mtimeNs:ctimeNs` 身份键），若与 profile 承诺的 sha256 不符 → 拒绝运行并要求重开目标，防止「结果说的是 A 构建、实际跑的是 B 构建」；7.0.0 起跑前还验 spec 树身份 `函数：verifyKunaSpecTrees 偏移：+33`（漂移报 `spec_identity_diverged`）。
6. **鉴权与传输各异**：IDA/JEB 走 MCP（stdio 或 loopback HTTP）；Cutter 走**双向 HMAC 挑战应答**（`bridge/cutter/rea_bridge.py 函数：_serve_connection 偏移：+7`：`rea-auth-v2` hello 校验 + `server_proof`/`client_proof`，令牌 `secrets.token_urlsafe(32)`），descriptor 文件 `fchmod 0o600`、目录 `0o700`，Windows 还要 `requireWindowsNativeAuthority` 验 `privateDacl`。

## 1 四维模型：一张矩阵定住四种形态

| 维度 | IDA | Kuna | JEB | Cutter |
|---|---|---|---|---|
| 谁 fork/exec | stdio 模式下 REA 起上游桥命令；attached/http 模式不起 | **每次操作起一个 `kuna` 子进程** | 不起（连已运行的 JEB MCP） | 不起（插件在已运行的 Cutter 内 listen） |
| 会话持有者 | headless：REA `IdaSessionClient` 串行持有 worker 库会话；attached：用户 GUI | 无常驻会话：进程跑完即退（REA 侧缓存项目导出/单函数结果） | **JEB 客户端进程**持有分析 | **Cutter 进程 + 当前文档/tab** |
| 谁关闭 | `#closeDatabase` 仅关 `backend:"worker"` 且 `save:false`（hexrays 租约先走 `close_database`） | `runOwnedCommand` 超时/取消即回收进程树 | `JebProvider.close`→连接 close，**不杀 JEB** | `CutterBridgeService.close`→descriptor 资源 close，**不杀 Cutter** |
| 传输 | stdio（拥有型传输）或 Streamable HTTP（loopback 白名单） | 子进程 stdout（NDJSON 解析） | Streamable HTTP（loopback） | loopback TCP + HMAC 认证帧 |
| 目标进引擎的方式 | 上游 MCP 打开数据库（headless 用私有副本库；attached 用 GUI 已开库） | 私有工作区内跑 `kuna` 命令 | `open_project(file_path)` 交给引擎 | 复用 Cutter 里**已打开**的文档（`session_id`） |
| 副作用面 | `mutatesArtifact:false`，`mayWriteFilesystem: stdio\|\|headless`，`mayShowUi` 仅 attached 且仅 procedure_pseudo_code/analyze_function | `mutatesArtifact:false`, `mayWriteFilesystem:true` | 引擎侧解析，REA 不写目标 | 命令可改分析态，完成态可 unknown |

`[推导]` 这四种正好构成一条「REA 对引擎的控制力」谱：IDA(headless)≈Kuna 最强（REA 拥有私有工作区/进程，用完丢弃）→ IDA(attached) 中等（REA 只连、只读、不关 GUI）→ JEB/Cutter 最弱（引擎完全在 REA 之外，REA 只是个经认证的客户端）。

## 2 IDA：上游 MCP 的只读适配器

### 2.1 模式与传输

`src/ida/IdaConfiguration.ts` 的 registration `Const：common`（:45）里 `mode: z.enum(["attached","headless"]).default("attached")`（:52）；7.0.0 的 `protocol` 是 `z.enum(["legacy","native","hexrays"]).optional()`（:61）——`legacy`（已删除的 ida-pro-mcp 1.4 GUI 代理）留在枚举里只为拒绝旧注册并给迁移指引（`Const：LEGACY_PROTOCOL_REMOVED`：改用 native ida-free-mcp 插件或 ida-pro-mcp 2.x database supervisor）；attached 必须配 `native`，headless 省略 `protocol`（走 database supervisor）或配 `hexrays`（官方 Hex-Rays IDA MCP）。两种传输在 `src/ida/IdaMcpConnection.ts 函数：createIdaMcpConnection 偏移：+0` 分叉：`"command" in config` → `Type：OwnedMcpStdioTransport`（`src/process/OwnedMcpStdioTransport.ts`，REA 自己监管的拥有型子进程传输），否则 `StreamableHTTPClientTransport`（同文件 `偏移：+213`）。HTTP 分支的 `url` refine（`src/ida/IdaConfiguration.ts`:90-98）要求 http/https + host 在 loopback/Docker 网关白名单（同文件 `LOCAL_IDA_HTTP_HOSTS`:37：localhost/127.0.0.1/[::1]/host.docker.internal/host.containers.internal）+ URL 不带凭据。`Const：DEFAULT_IDA_REQUEST_TIMEOUT_MS = 300_000`（:33）是每请求默认预算。

`src/ida/IdaProvider.ts 函数：inspectReadinessSnapshot 偏移：+0` 在 headless 模式调用 `src/ida/IdaAdmission.ts 函数：admitIdaConfiguration 偏移：+0`（doctor 与 readiness 共用这同一次判定）：`privateRuntimeRootCapability()`（`偏移：+5`，见 14 篇）不可用或 workspaceRoot 父目录不可写（同文件 `偏移：+23` 起）都拒——headless 要在私有根里放 REA 的 worker 数据库；attach 模式无需本地条件（`偏移：+3`）。

### 2.2 attached GUI 只读的实现点

`src/ida/IdaSessionClient.ts 函数：IdaSessionClient 偏移：+0` 的类注释是关键：**"Serial read-only session whose lifecycle authority excludes an attached GUI."**（同文件）。上游会话类型 `Type：UpstreamSession`（:121）带 `backend: "worker" | "gui"` 与 `owned/input_path/is_active`（7.0.0 注释改为「Upstream ownership; null when no inventory has reported it.」）；「A gui session belongs to an IDA instance REA does not control.」这句话现在活在清理诊断文案里（同文件 `Type：IdaCleanupError` 的 `super("ida","close")` 诊断串，:198）。关闭逻辑：

```
#closeDatabase(database):                                              ← 偏移：+0
  hexrays profile → connection.call("close_database",{instance_id})    ← 偏移：+1~+15
                     （IdaToolRejection → 交给 inventory 复核，返回 false）
  response = connection.call("idb_close", { database, save:false })    ← 偏移：+16~+19
  safeParse 失败但匹配「absent database」→ 视为已关，返回              ← 偏移：+20~+25
  除非 session_id===database 且 saved!==true 且 owned===true
                    且 backend==="worker":                             ← 偏移：+26~+31
        throw AnalysisProtocolError(...)                               ← 偏移：+32~+34
```

`[推导]` 这四重回包校验是 AGENTS.md「never save or close an attached GUI database」的**唯一执行点**：`save:false` 保证不写盘，`backend==="worker"` 保证只动 REA 自己的 headless 库，`owned===true` 保证只动自己打开的库——GUI 库若被误发 close，回包 `backend:"gui"` 或 `owned:false` 直接触发协议错误而非静默关掉用户正在看的 IDA；hexrays 租约的释放走 `close_database`，被拒（已回收/占用中）同样交给 inventory 复核而非重试。

能力面：`Const：IDA_OPERATIONS`（14 个 op，`src/ida/IdaProviderMetadata.ts`:11）、`Const：HEADLESS_ONLY_OPERATIONS`（`src/ida/IdaProviderCapabilities.ts`:12，仅 `resolve_containing_procedure`，只有 modern headless profile 支持）、`函数：idaCapabilities`（:52）依 mode/stdio/native 生成 `effects`（`mutatesArtifact:false`，`launchesProcess: stdio||headless`，`mayShowUi` 仅 attached 且仅 `procedure_pseudo_code`/`analyze_function` 两个 op，`mayAccessNetwork` 恒 true）。工具挂载与 profile 兼容的「missing tools」诊断在 `函数：IdaSessionClient` 连接阶段核对（同文件 `modernTools` 清单 :95-107；legacy 已删除，按 modern/native/hexrays 三套核对）。

## 3 Kuna：BYO 命令行、每操作一个子进程

`src/kuna/KunaProvider.ts 函数：KunaProvider 偏移：+0` 的类注释：「Bring-your-own Kuna candidate. Discovery reads configuration and the executable's metadata only; the version probe runs when a target is opened.」——**发现只读配置与文件元数据，版本探针推迟到开目标**。

- 可用性 `函数：inspectAvailability 偏移：+0`：`函数：admitKunaCommand`（`src/kuna/KunaAdmission.ts`:29，读 `REA_KUNA_COMMAND`）→ `accessSync(command, X_OK)` + `statSync().isFile()`，失败即 `executable_missing`，`diagnostics.version_probed:false`——doctor 与 provider 投影同一次判定。
- 目标支持 `函数：inspectTargetSupport 偏移：+0`：只接 `kind:"executable"`、`format:"elf"|"mach-o"|"pe"`（**PE 仅 x86_64**、**拒 `mach-o-universal`**、拒 database/archive），架构白名单是 `src/kuna/KunaProvider.ts Const：KUNA_ARCHITECTURE_LABELS`（:57，非 null 仅 x86_64/arm64/arm）。
- profile `resolveAnalysisProfile` → `src/kuna/KunaInstallation.ts 函数：inspectKunaInstallation 偏移：+0`：`admitKunaCommand` → realpath → sha256 指纹 → `kuna --version` 探针（`Const：KUNA_VERIFIED_VERSION` 校验，:413/:675），探后重验指纹。

每次执行走 `src/kuna/KunaCommand.ts 函数：runKunaCommand 偏移：+0`：先 `函数：verifyKunaExecutableDigest 偏移：+0`（:235）重算摘要（见 §0.5），再验 spec 树 `函数：verifyKunaSpecTrees 偏移：+0`（:319），再 `runOwnedCommand`（`偏移：+38`，`cwd: workspace, env:{TMPDIR: workspace}`）——**私有工作区即 cwd 即 TMPDIR**，进程归 `ProviderProcessSupervisor`（14 篇 `spawnOwnedProviderProcess`）。`Const：KUNA_INVENTORY_OUTPUT_BYTES = 128 MiB`（:69）是 `kuna functions --json` 的输出缓冲上限，超限报 `AnalysisResourceConstraintError`（建议换 provider，非重试）。`KunaCommandOutcome` 的 `retained` 分支（`kunaRetainedResourceCleanupError`）：进程树无法证明停止时，**工作区留在 caller 的 cleanup owner 上**（可能仍在写），交 `ProviderCleanupError` 投影为 `cleanup_incomplete`。

能力 `Const：KUNA_OPERATIONS`（13 个 op，含 list/search procedures、strings、pseudo_code、assembly、callers/callees、xrefs），`函数：kunaCapabilities 偏移：+0` 恒 `mutatesArtifact:false, launchesProcess:true, mayWriteFilesystem:true, mayShowUi:false, mayAccessNetwork:false, cachePolicy:"live"`；7.0.0 的 op 级差异：`analyze_function` 的 `nativeValueFlow` 标 `unavailable`，`procedure_pseudo_code` 带 `independentDecompile:true`。`[推导]` `mayWriteFilesystem:true` 是「写项目导出」而非「改目标」——与 mutatesArtifact:false 并存，正是 Kuna「导出到本地工程但不承诺不写盘」的取舍。

`src/kuna/KunaSessionClient.ts 函数：KunaSessionClient 偏移：+0` 是具体 op 的执行体，7.0.0 的「会话」是 REA 内对象：类注释「Reads come from the verified project export in REA's cache. Until that export exists, listings use the inventory the export takes first and pseudocode a single-function `kuna decompile`, while the export builds in the background; assembly waits for it. Kuna always runs on a private copy whose digest matches the selected target.」——后台构建项目导出 + 单函数 `kuna decompile` 缓存（`KunaSingleFunctionCache`）+ span 租约串行 + `KunaRunSlots` 并发槽，导出就绪前 assembly 等待。各 op 实现体未逐行读，见已知缺口。

## 4 JEB：连一个正在运行的引擎客户端（纯 MCP 客户端）

`src/jeb/JebProvider.ts 函数：JebProvider 偏移：+0` 的类注释：「Serve REA's JEB operations from a running engine client over MCP.」——REA **不 fork JEB**，只连。端点解析 `src/config/jebMcpEndpoint.ts 函数：parseJebMcpEndpoint 偏移：+0`：默认 `Const：DEFAULT_JEB_MCP_ENDPOINT = "http://127.0.0.1:8425/mcp"`，硬约束「scheme 只能 http/https、host 只能是字面 loopback（127.0.0.1 或 [::1]）、不许内嵌凭据/查询/片段，且 pathname 必须是 `/mcp` 或 `/mcp/`（7.0.0 新增）」。连接由 `src/jeb/JebMcpConnection.ts 函数：createStreamableHttpJebMcpConnection 偏移：+0` 提供（`Const：JEB_ENGINE_TOOLS` 把 4 个 REA 操作映射到引擎工具名；连接带单调 `sessionGeneration`，懒获取并共享启动尝试）。

四个操作 `函数：JebProvider` 分派（`#dispatch`，同文件）：`inspect_jeb_client`→`get_client_information`、`open_jeb_project`→`open_project({file_path})`、`list_jeb_units`→`list_units`、`decompile_jeb_item`→`decompile_code_item`（7.0.0 由 `decode_code_item` 改名，`src/jeb/JebMcpConnection.ts`:33 的映射表）。每次成功后调 `#engineForObservation` 补引擎元数据（version/gui_client）；若元数据取不到，**保留主回包为 partial** 而非丢弃（`函数：JebProvider` 内 `#engineForObservation` 的 `retainPartialObservation`）。

`函数：JebProvider` 内 `#requireSuccess`（:599）是协议守卫：回包非对象 / `success` 缺失 / `success:false` 分别抛 `AnalysisProtocolError` / `AnalysisUnsupportedTargetError`——「引擎说不行」与「引擎没按协议说」是两类失败。`函数：inspectAvailability 偏移：+0`（:256）用 `listTools` + `get_client_information` 判可用，`supportedOperations` 按 `Const：JEB_ENGINE_TOOLS` 交集算，等于「引擎装了哪些工具就路由哪些」。

`[推导]` JEB 的 ownership 关键：`函数：JebProvider` 的 `close` 只 `connection.close()`，**不关 JEB 也不关它打开的 project**——因为进程与项目都在用户手里。这与 IDA attached 的「lifecycle authority excludes GUI」是同一尊重原则，只是 JEB 连「库是不是只读」都不承诺（`open_jeb_project` 的 limitation 明写「REA did not open the target itself」）。

## 5 Cutter：装在引擎里的实时桥 + 双向认证

Cutter 是四者里协议最重的：REA 侧 TS（`src/cutter/`）+ 用户装进 Cutter 插件目录的 `bridge/cutter/rea_bridge.py`。

### 5.1 谁 listen、descriptor 是什么

**Cutter 进程里的插件 listen**：`bridge/cutter/rea_bridge.py 函数：_BridgeServer 偏移：+0`（`threading.Thread`）在 `publish`（同文件 `偏移：+0`）把 `{host:"127.0.0.1", port, token, max_request_bytes, bridge_source_sha256, ...}` 写进 descriptor 文件；`token = secrets.token_urlsafe(32)`（`函数：_BridgeServer 偏移：+11`）。POSIX descriptor `fchmod 0o600`（`函数：publish 偏移：+25`）、目录 `0o700`（`函数：_ensure_posix_bridge_directory 偏移：+1`）；Windows 走 `_verify_windows_private_path` + `requireWindowsNativeAuthority` 验 `privateDacl:true`（见 14 篇 `filesystem.cc` 的 `cutter_bridge_verify_directory`/`cutter_bridge_read_descriptor`）。

REA 侧 `src/cutter/CutterBridgeClient.ts 函数：CutterBridgeClient 偏移：+0` 的 `#directory` 由 `函数：resolveBridgeDirectory 偏移：+0` 定（`REA_CUTTER_BRIDGE_DIR` 或平台默认）。发现 `函数：listSessions 偏移：+0`：读 descriptor（发现预算 16 MiB，`Const：DISCOVERY_CANDIDATE_BUDGET_BYTES`），对每个 descriptor 先 `函数：#liveAuthenticatedBridge 偏移：+0`（hello 证明是活的已认证桥，探针**不发** status 请求），把 `max_request_bytes` 与 REA 上限不符的**活桥**计入 mismatch 并抛 `bridgeRequestLimitMismatchError`（"No status request was sent to the mismatched session."）——崩溃残留的旧上限 descriptor 不会误伤。

### 5.2 双向 HMAC 挑战应答（rea-auth-v2）

Cutter 帧比 Hopper/Ghidra 的「token 即能力」更进一步——**双向证明彼此持有同一 token**，token 从不上线：

```
客户端 → {"kind":"rea-auth-v2","session_id":..,"nonce":"<64hex client>"}\n
服务端 → {"session_id":..,"nonce":"<server>","proof":HMAC("rea-cutter-server-v2:"+sid+":"+cnonce+":"+snonce)}\n
客户端 → {"response":"<escaped JSON>","proof":HMAC("rea-cutter-client-v2:"+sid+":"+cnonce+":"+snonce+":"+request)}\n
服务端 → {"response":"<escaped JSON>","proof":HMAC(...)}\n            （响应同样签名）
```

服务端校验在 `函数：_serve_connection 偏移：+7`（hello kind/nonce 长 64 校验）、`偏移：+11~+12`（`server_nonce` 生成与 `server_proof = HMAC(token, "rea-cutter-server-v2:{sid}:{cnonce}:{snonce}")`）、`偏移：+24~+29`（客户端预像分**前缀段+请求段**两次 `update`——注释写明合并预像会多持一份最大尺寸命令——再 `hmac.compare_digest(presented_proof, expected_proof)`）。TS 侧对偶是 `src/cutter/cutterAuthenticatedResponse.ts 函数：CutterBridgeResponseFrames 偏移：+0`：状态机先收 challenge 行、再解一个认证响应帧（`{"response":"…","proof":"…"}`，PREFIX/PROOF_MARK/CLOSE 常量、64-hex proof 手写字节解码器），且**超过两帧即报错**（`偏移：+14` 的 `#frames>=2` 检查）。请求侧的 proof 与预算在 `src/cutter/CutterBridgeClient.ts 函数：serializeRequest 偏移：+0`（先在预算内量 JSON 字节，防 `\u00XX` 转义膨胀）。

### 5.3 执行语义：完成态可「unknown」

`src/cutter/CutterBridgeService.ts 函数：execute 偏移：+0` 用 `Const：cutterCommandInputSchema`（`src/contracts/cutterToolContracts.ts`）：`session_id:uuid`、`expected_generation:nonneg int`、`command`（`min 1` 且**禁 `\r\n`**，即单条 Rizin 命令行）、`json:bool`。执行后按 `execution_state` 分流：`complete/failed` → 正常 Evidence；`unknown` → 造一条 `AnalysisOutputError`（`cleanup reason` 说明「UI dispatcher 完成回执未到，命令可能仍在跑」）+ 挂 partial Evidence 到 `#pendingCleanup`，并**明确要求不要自动重试**（"do not retry automatically because the command may have produced partial or persistent effects"，命令可能已产生持久副作用）。7.0.0 的 `unknown` 还有**毒化语义**：UI 线程超时后服务端把该会话置 `poisoned`，此后只再收 `status`/`ack`，其余命令拒 `session-poisoned-after-ui-timeout`（`execution_state:"not_started"`）（`bridge/cutter/rea_bridge.py 函数：_serve_connection 偏移：+39~+45`）；待发完成回执超容量则拒 `completion-receipt-capacity-exceeded`。`retryCleanup`（同文件 `函数：CutterBridgeService 偏移：+0`）只有拿到 `confirmCommandCompletion` 终端回执后才清 `#pendingCleanup`。

Evidence 的 limitations（`函数：CutterBridgeService.execute` 内）把身份不完整性写死：文档身份是 partial（插件实例 UUID + observed generation，同路径切 tab/reload 不可区分）、命令效果取决于 Rizin 命令与插件、该 IPC 协议「由 REA 实现、不是上游 Cutter API」。

## 6 四形态并置（Mermaid flowchart）

```mermaid
flowchart TB
  subgraph IDA["IDA  适配器"]
    direction LR
    IRE[REA IdaMcpConnection] -->|stdio 拥有型传输起上游桥命令| IB[上游 IDA MCP 桥]
    IRE -.->|Streamable HTTP 连已跑端点| IE[(IDA worker/GUI)]
    IB --> IE
    IRE -->|只关 backend=worker save:false| IE
  end
  subgraph KUNA["Kuna  命令行"]
    direction LR
    KRE[REA runOwnedCommand] -->|每次 fork/exec kuna| KP[kuna 子进程]
    KP -->|stdout NDJSON| KRE
    KRE -->|超时/取消 回收进程树| KP
  end
  subgraph JEB["JEB  纯客户端"]
    direction LR
    JRE[REA JebProvider] -->|Streamable HTTP loopback 127.0.0.1:8425| JE[(已运行的 JEB 客户端)]
    JRE -->|close 只断连接, 不杀 JEB| JE
  end
  subgraph CUT["Cutter  实时桥"]
    direction LR
    CRE[REA CutterBridgeClient] -->|连 127.0.0.1:0 + HMAC 挑战应答| CP[Cutter 进程内 rea_bridge.py 插件]
    CP -->|listen/serve 由插件, REA 不 fork| CE[(Cutter 当前文档)]
    CRE -->|execution_state=unknown 不自动重试| CP
  end
```

四张子图刻意并置，节点/边标签可回源码：IDA `函数：createIdaMcpConnection`、`函数：#closeDatabase 偏移：+16~+19`；Kuna `函数：runKunaCommand 偏移：+0`；JEB `函数：JebProvider 偏移：+0`、`函数：parseJebMcpEndpoint`；Cutter `函数：_serve_connection 偏移：+0`、`函数：CutterBridgeService.execute 偏移：+0`、`函数：CutterBridgeResponseFrames 偏移：+0`。

Cutter 的**字节级认证帧**与 Hopper/Ghidra 的**明文 NDJSON 帧**对照：

```
Hopper/Ghidra 请求： {"id":7,"token":"<hex>","method":"…","params":{…}}\n      （token 直接在帧内）
Cutter 请求：        {"response":"{\"command\":\"ij\",…}","proof":"<64hex>"}\n  （token 永不上线，proof=HMAC(nonce 绑定)）
```

`[推导]` 差异源于威胁模型：Hopper/Ghidra 是 REA **自己拉起的进程 + REA 建的私有 socket/目录**（信任域内，token 够用）；Cutter 连的是**用户机器上任意已运行 Cutter**，descriptor 文件可能被同机其它进程读到，故用挑战应答把「读过 descriptor」≠「能发命令」——nonce 使重放与窃听都失效。

## 能力表：路由真相源（四 provider 并置）

| provider | 真相源位置 | 操作数 | mutatesArtifact | launchesProcess | mayWriteFilesystem | 传输 |
|---|---|---|---|---|---|---|
| IDA | `src/ida/IdaProviderMetadata.ts Const：IDA_OPERATIONS`（:11）+ `src/ida/IdaProviderCapabilities.ts 函数：idaCapabilities`（:52） | 14 | false | `stdio\|\|headless` | `stdio\|\|headless` | stdio（拥有型传输）/ HTTP（loopback 白名单） |
| Kuna | `src/kuna/KunaProviderMetadata.ts Const：KUNA_OPERATIONS`（:12）+ `src/kuna/KunaProviderCapabilities.ts 函数：kunaCapabilities`（:102） | 13 | false | true | true | 子进程 stdout |
| JEB | `src/jeb/JebMcpConnection.ts Const：JEB_ENGINE_TOOLS`（∩ 引擎 listTools） | 4 | 引擎侧决定（REA 不承诺） | false | false（REA 侧） | HTTP MCP |
| Cutter | `src/contracts/cutterToolContracts.ts Const：CUTTER_TOOL_CONTRACTS`（`list_cutter_sessions`/`cutter_command`） | 2 | 命令可改分析态 | false（不 fork Cutter） | 命令效果决定 | loopback+HMAC |

`[推导]` 注意「谁在能力表里写 available」也分两层：IDA/Kuna 由 **REA 源码静态声明**；JEB 由**运行时 `listTools` 交集**决定（引擎装了什么就有什么）；Cutter 只有两条固定工具、命令语义完全交给 Rizin 字符串——所以 Cutter 的能力表能承诺的只有「能连上一个活桥」，不能承诺「某条命令安全」。

## 边界与失败模式

- **IDA：误关 GUI = 响亮失败**。`函数：#closeDatabase` 的四重回包校验把「关错库」变成 `AnalysisProtocolError` 而非静默丢数据；回包**缺字段**（`absentDatabaseCloseSchema`）与**类型错**是分开的两类：缺字段按 7.0.0 的 `偏移：+20~+25` 宽容分支静默通过（注释写明老版本工具目录如此），类型错才 `AnalysisProtocolError`——`[未知]` 该宽容分支对老版本 profile 的真机行为未实测。
- **Kuna：进程树留不干净**。`KunaCommandOutcome:"retained"` 意味着「无法证明子进程树已停」，此时**工作区不删**、资源进 `ProviderCleanupError`；失败模式是磁盘上残留一个私有工作区直到 cleanup 被重试。
- **JEB：引擎元数据缺失时的 partial**。`函数：JebProvider` 的 `#engineForObservation` 若取 version 失败会把已完成的主回包降级为 partial 而非整条丢弃——保证「引擎确实答了」这一事实不因元数据失败而消失。
- **Cutter：unknown 是设计上的终点，不是重试信号**。`函数：CutterBridgeService.execute` 对 `execution_state:"unknown"` 明确「do not retry automatically」，因为命令可能已持久改写分析库；`retryCleanup` 只在拿到终端回执后才清 `#pendingCleanup`。失败模式：Cutter 崩溃/被杀时，REA 端连接断、descriptor 残留，直到下一次 `listSessions` 的 `#liveAuthenticatedBridge` 探活把它剔除。
- **descriptor 泄露面**：Cutter 用双向 HMAC 而非明文 token，正是为了「同机可读 descriptor」不等于「可发命令」；若降级为明文会退化成 Hopper 的信任模型（见 §6 末 `[推导]`）。

## 问题清单

- **P1（已核实）** IDA HTTP 端点 host 是否限 loopback？——**是**：`src/ida/IdaConfiguration.ts 函数：common 偏移：+0` 的 `url` refine（`偏移：+45~+53`，:90-98）与 `Const：LOCAL_IDA_HTTP_HOSTS`（:37-43，白名单 `localhost`/`127.0.0.1`/`[::1]`/`host.docker.internal`/`host.containers.internal`）限定本地地址，与 JEB 的 `/mcp` pathname 约束是同一思路的两种实现。
- **P1** Cutter 的 `cutter_command`「会关闭共享 MCP server 里当前活跃的二进制分析会话」（见 `Const：CUTTER_TOOL_CONTRACTS` description）——这条跨 provider 副作用由谁在路由层强制执行（先关 Ghidra？）。决策点属 03/04 篇；本篇只标「契约文本已声明」。
- **P2** Kuna `Const：KUNA_ARCHITECTURE_LABELS` 与拒 `mach-o-universal` 是「REA 验证过」的白名单；`[未知]` 上游 Kuna 本身是否支持更多架构/通用二进制，源码未答，属产品验证边界。
- **P2** JEB `list_jeb_units` 的 `coverage` 判定：`index===0 && units.length<count` → `complete`，否则 `partial`（`函数：#listUnits 偏移：+0` 内，:539）——`[推导]` 引擎分页上限 100（:545 注释 "The engine caps unit pages at 100; a full page means more units may exist."），满页即可能有更多；上限是引擎行为，未实测。
- **P3** IDA 三套 profile（`protocol: legacy|native|hexrays` × `stdio||headless`）的「missing tools」诊断串很长（`函数：IdaSessionClient` 连接阶段 :731-752），其兼容矩阵细目属 IDA 专篇主题。

## 已知缺口

- **未实测，待补**：四类引擎的真实行为全未验证——IDA GUI 是否真不被关、Kuna 子进程超时回收是否干净、JEB 引擎工具交集是否稳定、Cutter 崩溃后 descriptor 是否被正确判死——遵守红线未运行任何引擎或 addon。
- **未逐行读取，不臆测**（2026-12-12 复核后范围）：`src/kuna/` 仅读 `KunaProvider.ts` 全文、`KunaProviderMetadata.ts`/`KunaProviderCapabilities.ts` 能力段、`KunaCommand.ts`（669 行）执行/校验段与 `KunaInstallation.ts`（737 行）、`KunaSessionClient.ts`（2153 行）类注释与能力声明；`src/cutter/` 读 `CutterBridgeService.ts`（313 行）全文、`CutterBridgeClient.ts`（1348 行）关键方法、`cutterAuthenticatedResponse.ts` 状态机与 `bridge/cutter/rea_bridge.py`（1363 行）认证/serve/状态机框架；`src/jeb/` 读 `JebProvider.ts`（690 行）全文、`src/config/jebMcpEndpoint.ts` 全文与 `JebMcpConnection.ts`（376 行）导出签名；`src/ida/` 读 `IdaProvider.ts`/`IdaAdmission.ts`（85 行）/`IdaProviderCapabilities.ts` 全文、`IdaConfiguration.ts` 关键段与 `IdaSessionClient.ts`（1265 行）关闭逻辑。各 provider 的**具体 op 实现体**（反编译/引用算法）未逐行读。
- **风险 vs 特性**：JEB/Cutter「不拥有引擎进程」是 BYO 语义的**特性**（尊重用户在跑的实例），其风险是「引擎状态由外部改变而 REA 无从感知」（Cutter 用 generation/partial identity 记录，JEB 每次重新 listTools）；Kuna「每操作一进程」是**特性**（无常驻、无跨请求脏态），其风险是重复启动开销。

## 源码索引

```
src/ida/IdaProvider.ts:IdaProvider:80
src/ida/IdaConfiguration.ts:DEFAULT_IDA_REQUEST_TIMEOUT_MS:33
src/ida/IdaConfiguration.ts:LOCAL_IDA_HTTP_HOSTS:37
src/ida/IdaConfiguration.ts:common:45
src/ida/IdaAdmission.ts:admitIdaConfiguration:50
src/ida/IdaMcpConnection.ts:createIdaMcpConnection:512
src/ida/IdaSessionClient.ts:IdaSessionClient:310
src/ida/IdaSessionClient.ts:#closeDatabase:1119
src/ida/IdaProviderMetadata.ts:IDA_PROVIDER_IDENTITY:4
src/ida/IdaProviderMetadata.ts:IDA_OPERATIONS:11
src/ida/IdaProviderCapabilities.ts:HEADLESS_ONLY_OPERATIONS:12
src/ida/IdaProviderCapabilities.ts:idaCapabilities:52
src/kuna/KunaProvider.ts:KunaProvider:81
src/kuna/KunaProviderMetadata.ts:KUNA_OPERATIONS:12
src/kuna/KunaProviderCapabilities.ts:kunaCapabilities:102
src/kuna/KunaAdmission.ts:admitKunaCommand:29
src/kuna/KunaCommand.ts:runKunaCommand:364
src/kuna/KunaCommand.ts:verifyKunaExecutableDigest:235
src/kuna/KunaCommand.ts:verifyKunaSpecTrees:319
src/kuna/KunaCommand.ts:KUNA_INVENTORY_OUTPUT_BYTES:69
src/kuna/KunaInstallation.ts:inspectKunaInstallation:460
src/kuna/KunaSessionClient.ts:KunaSessionClient:157
src/jeb/JebProvider.ts:JebProvider:215
src/config/jebMcpEndpoint.ts:DEFAULT_JEB_MCP_ENDPOINT:7
src/config/jebMcpEndpoint.ts:parseJebMcpEndpoint:16
src/jeb/JebMcpConnection.ts:JEB_ENGINE_TOOLS:29
src/jeb/JebMcpConnection.ts:createStreamableHttpJebMcpConnection:106
src/cutter/CutterBridgeService.ts:CutterBridgeService:47
src/cutter/CutterBridgeService.ts:execute:150
src/cutter/CutterBridgeClient.ts:CutterBridgeClient:299
src/cutter/CutterBridgeClient.ts:listSessions:391
src/cutter/CutterBridgeClient.ts:execute:509
src/cutter/CutterBridgeClient.ts:serializeRequest:144
src/cutter/CutterBridgeClient.ts:resolveBridgeDirectory:1275
src/cutter/cutterAuthenticatedResponse.ts:CutterBridgeResponseFrames:274
src/contracts/cutterToolContracts.ts:cutterCommandInputSchema:12
src/contracts/cutterToolContracts.ts:CUTTER_TOOL_CONTRACTS:42
bridge/cutter/rea_bridge.py:_BridgeServer:638
bridge/cutter/rea_bridge.py:publish:666
bridge/cutter/rea_bridge.py:_serve_connection:769
bridge/cutter/rea_bridge.py:_handle:505
```

## 相关篇

- 上游：14 Filesystem 与 Windows 边界（`spawnOwnedProviderProcess`/`PrivateRuntimeRoot`/`WindowsPrivateRuntime` 是 Kuna 工作区、Cutter descriptor 私有读、IDA headless 私有根的共同底座）；15 Hopper 与 Ghidra（同族另两形态，尤其 IDA 的 GUI 只读与 Ghidra 的 `-readOnly`+摘要门是同类承诺的不同实现）。
- 平行：06 域层（`ProviderCleanupError`/`AnalysisOutputError`/partial Evidence 的 retained/unknown 语义）。
- 下游：03 注册与路由（能力表→dispatcher）、22 配置（`REA_KUNA_COMMAND`/`REA_JEB_MCP_URL`/`REA_CUTTER_BRIDGE_DIR`/`REA_BRIDGE_MAX_REQUEST_BYTES`）。
