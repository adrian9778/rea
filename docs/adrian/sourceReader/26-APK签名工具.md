# 26 · APK 签名工具：CLI 与 MCP 怎么走到同一个读取器

> **基准**：rea-agents@7.0.0 · Git `ba5e4b5ce0` · 核实日期 2026-12-11（含相关未提交改动）。锚点用「符号 + 偏移」记法，规范见 [00 文档规范与定位约定](00-docs-style-guide.md)。
> **怎么读**：第 0 章是生产实际（先读这个）；第 1–3 章讲调用怎么串起来；第 4 章是流程图与时序图；第 5–6 章是能力边界与失败口径；第 7 章是问题清单；第 8 章列没核实的东西。
> 7.0.0 变化摘要（相对旧版基线）：MCP 注册从专属注册器改为全工具统一绑定表；`toolEffects.ts` 的 `TOOL_EFFECTS` 效果表删除、效果改由契约声明；`readStableArtifact` / `ZipArtifactReader` 从 `src/artifacts/` 移到 `src/resources/`；provider 签名链全程改 reader 流式解析；CLI 交付改为「服务层恒算 complete、交付层按预算投影」；`--view` 统一选项进入 CLI 与 MCP；`inspect_analysis_view` 成为跨 provider 的 Evidence 翻页面。

## 0. 生产实际

### 0.1 一句话结论

| 项 | 实际 | 锚点 |
|---|---|---|
| 入口 | 两个：`rea inspect-apk-signature <绝对路径> [--detail complete\|summary] [--evidence_output <目录>] [--view <json>]` 和 MCP 工具 `inspect_apk_signature` | `src/cli/apkSignatureCommands.ts:19` · `src/server/offlineInspectionToolBindings.ts:305` |
| 编排 | CLI 与 MCP 共用 `src/composition/apkSignature.ts` 的 `apkSignatureModule`；它只装配 service，不碰传输层 | `src/composition/apkSignature.ts:10` |
| 业务核心 | `ApkSignatureService.inspect` 把「完整 Evidence 计算」与「摘要视图投影」分开：provider 永远算 complete，只有需要 summary 时才投影 | `src/application/ApkSignatureService.ts:40` |
| 数据流 | provider 用 `readStableArtifact` 打开文件 → 定位 APK Signing Block → 解 v2/v3/v3.1 签名者 → 用中央目录重建 v1 覆盖与摘要 → 产出结构化结果 | `src/apkSignature/ApkSignatureProvider.ts:368` |
| 真实文件操作 | 只有只读打开一个已存在的本地普通文件（`O_RDONLY \| O_NOFOLLOW \| O_NONBLOCK`），由 `src/resources/` 的 `readStableArtifact` 完成 | `src/resources/readStableArtifact.ts:142`、`:375` |
| 副作用 | 默认无写盘、无 spawn、无网络、无设备、无 Android SDK。`--evidence_output` 时写 Evidence bundle | `src/cli/analysisEvidenceDeliveryOptions.ts:13` |
| 会话 | 不要求活动 target（契约 `availability: "standalone"`，无 `requiresActiveTarget`） | `src/contracts/apkSignature/apkSignatureToolContracts.ts:15` |
| 效果声明 | `toolContractMetadata("inspect_apk_signature", evidenceEffects)`——效果长在契约上，不在服务端效果表 | `src/contracts/apkSignature/apkSignatureToolContracts.ts:17`、`src/server/toolEffects.ts:50` |

### 0.2 唯一的真实文件入口

从契约到 provider 全链路里，真正打开外部文件的点只有一个：`readStableArtifact` 的 `openSync(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)`（`src/resources/readStableArtifact.ts:375`），由 `src/resources/readStableArtifact.ts:142` 导出。签名解析读的是这个稳定句柄，不读缓存、不读临时副本、不调用外部工具。7.0.0 把 `readStableArtifact` 与 `ZipArtifactReader` 从 `src/artifacts/` 移到 `src/resources/` 并导出到 `src/resources/index.ts`（ZIP 读取器 class 在同目录 `:210`），apkSignature 目录内实测 0 处 `node:fs` 直接引用（第 5 章）。

### 0.3 真实配置

默认没有「启用开关」：CLI 装配无条件 `apkSignatureModule.create(environment)`（`src/composition/capabilityServices.ts:306`），MCP 装配在 artifact 族服务清单里点名 `apkSignature`（`src/server/createServer.ts:265`、`:487`）。有配置价值的是三组常量：

| 配置 | 作用 | 默认值 | 锚点 |
|---|---|---|---|
| `APK_SIGNATURE_LIMITS.inputBytes` | 文件上限，超过则 admission 拒绝 | 512 MiB | `src/apkSignature/ApkSignatureRelease.ts:15` |
| `APK_SIGNATURE_LIMITS.v1BlockBytes` | 单个 v1 签名块上限 | 1 MiB | `src/apkSignature/ApkSignatureRelease.ts:20` |
| `APK_SIGNATURE_LIMITS.outputBytes` | Evidence 结果字节上限，超过报 `output_limit_exceeded` | 8 MiB | `src/apkSignature/ApkSignatureRelease.ts:22` |
| `APK_SIGNATURE_LIMITS.waitingScans` | 进程内等待队列上限（扫描串行化） | 8 | `src/apkSignature/ApkSignatureRelease.ts:10` |
| `--detail` | 交付口径：omit = 装进预算就 complete、装不下就 summary；`complete` 永远全量；`summary` 必须配 `--evidence_output` | 无（omit） | `src/cli/analysisEvidenceDeliveryOptions.ts:7` |
| `--evidence_output` | 把 complete Evidence 写成本地 bundle（永不覆盖已有目录） | 无 | `src/cli/analysisEvidenceDeliveryOptions.ts:13` |
| `--view`（CLI）/ `view`（MCP） | summary 交付下的视图：`signers` / `digests` / `lineage`，可按 ID/scheme/字段筛选并翻页 | 无 | `src/domain/apkSignature/apkSignatureQuery.ts:111`、`src/cli/contractCliDescription.ts:864` |

MCP 侧没有独立配置文件：工具是否出现在 `tools/list` 由「契约目录 + 绑定表」共同决定，见 0.4。

### 0.4 MCP 注册：绑定表，不是专属注册器

旧版（6.8.0 基线）里 apkSignature 有自己的 `src/server/registerApkSignatureTools.ts` 和一张 `TOOL_EFFECTS` 表。7.0.0 两者都删了（已验证该文件不存在），注册变成全工具统一机制：

```text
契约目录                  绑定表                       注册器
APK_SIGNATURE_TOOL_CONTRACTS          OFFLINE_INSPECTION_TOOL_BINDINGS.apkSignature
  (toolContracts.ts:95)                 (offlineInspectionToolBindings.ts:305, admission "sdk")
        │                                        │
        └──── TOOL_CONTRACT_GROUPS ────┐    SERVICE_TOOL_BINDINGS (:221 起 spread)
                  (toolFamilies.ts:64) │           │
                                       ▼           ▼
                        registerServices → registerServiceTools (:860)
                                       → registerContractTools (:559)
                         （按目录索引排序、逐名 server.registerTool，
                           unbound 非空即抛不变式）
```

- 契约侧：`INSPECT_APK_SIGNATURE_CONTRACT`（`src/contracts/apkSignature/apkSignatureToolContracts.ts:13`）进 `TOOL_CONTRACT_GROUPS.APK_SIGNATURE_TOOL_CONTRACTS`（同文件 :38），由 `src/contracts/toolFamilies.ts:64` 汇入全局目录。契约新增 `outputSchema = evidenceResultOf(z.union([结果 | 摘要视图 | 页视图]))`（`:22`）与一段很长的 `description`（`:19`，把「默认 summary 但保留 complete Evidence」「matching digests 不等于验证签名」「lineage trust 与 v1 entry coverage 未验证」「无设备无网络无 SDK」都写进了工具自述）。
- 服务端侧：MCP 不 import apkSignature 的任何 provider 实现——`src/server/` 目录 0 匹配 `ApkSignatureProvider|apkSignatureModule`（第 5 章），服务通过 `ToolServices.apkSignature` 类型注入（`src/server/serviceToolBindings.ts:839`，类型来自 `composition/capabilityServices.ts`）。
- 分发侧：绑定条目 `admission: "sdk"` + `run` → `createContractBindingHandler`（`src/server/contractToolBindings.ts:448`）的 `run` 分支交给 `createEvidenceToolHandler`（`:534`）；`registerContractTools`（`:559`）按目录索引排序注册，并在结尾断言「绑定表里没有目录之外的名字」。
- 效果侧：`toolEffects.ts` 现在是工厂集合——`toolEffects:33`、`evidenceEffects:50`（`mutatesSession: true`）、`artifactInspectionEffects:57` 等；本工具的效果由契约上的 `toolContractMetadata(..., evidenceEffects)` 携带（`src/contracts/apkSignature/apkSignatureToolContracts.ts:17`）。服务端不再有按工具名索引的效果表。

含义：**新增/修改本工具不需要碰 server 层的专属代码**；改契约（描述、schema、examples）会自动进 MCP 与 `rea help` / capability catalog；改行为只改 composition + provider。

## 1. 为什么 CLI 和 MCP 都要走同一条路

CLI 与 MCP 是两个适配器，不是两条实现链。`apkSignatureModule` 的注释写得很直白（`src/composition/apkSignature.ts:5`）：composition 拥有装配，调用方不把传输语义混进来（推导自注释）。

| 层 | CLI | MCP | 同一处？ |
|---|---|---|---|
| 契约 | `apkSignatureModule.contract`（`:11`） | 同一个对象 | 是 |
| 服务 | `apkSignatureModule.create`（`:12`） | 同一 `ToolServices` | 是 |
| provider | `ApkSignatureService` 注入 | 同一 service 的绑定 | 是 |
| 输入校验 | `parseAnalysisInput`（`src/domain/analysis/analysisInput.ts:48`）+ 契约入参 schema | 同一函数 + 同一 schema | 是 |
| Evidence 结构 | 同一 schema | 同一 schema | 是 |
| 结果投影 | CLI 交付层（`deliverCliAnalysisEvidence`） | MCP 交付层（retained summary / page） | 否，但共用同一份 complete Evidence |
| 副作用 | 默认无；`--evidence_output` 才写 bundle | 默认无；会话 Evidence 由 MCP runtime 持久化 | 是（默认口径） |

因此看「APK 签名工具实际做什么」，看 provider；看「它怎么被看见、怎么被限制、怎么交付」，看契约 + 绑定表 + 交付层。三处任何一处漂移都会让两个适配器答案不同，这是本专题第 7 章的审计主线。

## 2. 谁在调用它

### 2.1 装配与注册

CLI 侧：

```text
bin/rea → src/index.ts (binRea :20) → runCli (:332)
  → createCli → createIncurCli
    → registerOfflineCapabilities(cli, logger, environment)
      （src/cli/commandCatalog.ts:327，注册全部离线能力命令）
      → incur registerCliCommand（src/cli/commandRegistry.ts:102）
        → registerContractCommand(cli, logger, apkSignatureModule.contract, {…})
          （src/cli/apkSignatureCommands.ts:19；runner deliverCompleteWithService :37）
```

`--json` 之类的输出格式不是本命令的专属选项，由全局输出层处理（`src/cli/cliOutput.ts:36`、`:149`）。

MCP 侧：

```text
src/server/createServer.ts (createModelContextTools :215)
  → registerToolFamilies({ … })（src/contracts/toolFamilyIds.ts:49：按 TOOL_FAMILY_IDS 逐个调用）
    → artifact 族 registrar（createServer.ts:456 起）
      → registerServices({ …, apkSignature, … })（:265 的服务清单；artifact 族 :487）
        → registerServiceTools（src/server/serviceToolBindings.ts:860）
          → SERVICE_TOOL_BINDINGS 查 `apkSignature` 条目
            （:221 起 spread OFFLINE_INSPECTION_TOOL_BINDINGS → :305）
          → registerContractTools（src/server/contractToolBindings.ts:559）
```

会话注入路径：`createServer.ts:389` 的 `registerToolFamilies` 给 provider 族挂 `admitRecovery` 等会话依赖；`composition/capabilityServices.ts` 把 `options.apkSignature?: ApkSignatureService`（字段声明 :166）接成服务条目 `apkSignature: service(({ environment, options }) => apkSignatureModule.create(environment, options.apkSignature))`（`:306`），`createCapabilityServices`（`:798`）统一构造。`options.apkSignature` 是注入点（测试与宿主可替换 service），不是运行时开关。

测试侧锚点（说明公开入口确实被覆盖，细节见 [24 测试体系](24-测试体系.md)）：

| 入口 | 锚点 | 说明 |
|---|---|---|
| CLI argv → 命令 | `tests/acceptance/apkSignatureV1Cli.test.ts:134`、`:203` | `inspect-apk-signature` + 路径 + `--json` |
| MCP 调用面 | `tests/acceptance/apkSignatureViewsCliMcp.test.ts:112`、`:145` | `inspect_apk_signature` + `view`（CLI/MCP 同视图回归） |
| 契约目录 | `tests/architecture/toolContracts.test.ts:39`、`:63` | 目录排序与 MCP 契约子集测试 |
| 契约文件 | `src/contracts/apkSignature/apkSignatureToolContracts.test.ts:7` | 目录包含 `inspect_apk_signature`、`cli: true` |

## 3. 逐跳调用链

### 3.1 装配

```text
apkSignatureModule.create(environment, injected?)   （src/composition/apkSignature.ts:12）
  → injected ?? createApkSignatureService()          （src/composition/apkSignature.ts:6）
    → new ApkSignatureService(new ApkSignatureProvider())
```

`create` 返回 `Pick<ApkSignatureService, "inspect" | "close">`（`:12`），CLI 与 MCP 都只拿这两个方法；service 的构造签名是 `constructor(provider: ApkSignaturePort, admission: CapacityAdmission = apkSignatureAdmission)`（`src/application/ApkSignatureService.ts:22`）——准入器可注入（默认进程单例），这是测试隔离的既有做法。

### 3.2 CLI 输入校验与交付

```text
inspect-apk-signature <path> [--detail] [--evidence_output] [--view] [--json|--yaml]
  → registerContractCommand（src/cli/contractCommand.ts:259）
      describeContractCommand(contract, projection)（src/cli/contractCliDescription.ts:99）
        → pathWithEvidence（:75）+ deliveryFields（detail/view，:112）
        → viewDelivery 声明但没有 evidenceDelivery 时装配即抛（:110）
      commandOptions（:220）→ cliOnlyOptions 去重（src/cli/contractCliDescription.ts:524：
        shape 里已有 detail 键 ⇒ 只补 --evidence_output，避免重复选项）
  → run handler（contractCommand.ts:308 起）
      admitDeliveryOptions（:332）→ readJsonInputs（:435）
      → admittedContractInput（:117）→ 字段绑定
      → deliverCompleteWithService(runner, providerId)（src/cli/contractCommandRunners.ts:406）
          注释 :405：CLI 拥有 summary/bundle 交付时请求 complete Evidence
          实现：deliver({ ...input, detail: "complete" }, context)（:406-410）
  → deliverWithService（contractCommandRunners.ts:375）
      callerSpellings（:149）拿调用者原样路径
      context.delivery 缺失 ⇒ 直接抛（:375-393）
      owned.inspect(input, { signal })（:385）
      → deliverCliAnalysisEvidence（src/cli/analysisEvidenceDelivery.ts:87）
          按 delivery.detail / 预算（32768 紧凑 JSON 字节）决定 inline complete 还是 summary+bundle
          publishCliAnalysisEvidence（:174）；bundle 永不覆盖（options 描述 :13-17）
```

要点（与旧版差异）：旧文档说「CLI 恒取 complete」，7.0.0 的准确说法是——**服务层恒算 complete Evidence（`deliverCompleteWithService`），交付层按 `--detail` 与结果预算投影**：omit 时能装进预算就 inline complete，否则 inline summary 并落 bundle（此时 summary 交付要求 `--evidence_output`）；`complete` 永远全量。`--view` 只有 `summary` 口径合法，`--view` + `--detail complete` 在校验层互斥（`src/cli/analysisEvidenceDeliveryOptions.ts:30`）。

### 3.3 MCP 输入校验与工具调用

```text
MCP client → tools/list → inspect_apk_signature
  （注册：registerContractTools，src/server/contractToolBindings.ts:559；
    registration = toolRegistrationOptions(contract)，admission "sdk"，:594）
MCP client → tools/call inspect_apk_signature { path, detail?, view? }
  → createContractBindingHandler（:448）→ run 分支 → createEvidenceToolHandler
    （src/server/contractToolHandler.ts:174）
  → binding.run(input, options)（src/server/offlineInspectionToolBindings.ts:307）
    = service.inspect(input, options, { evidenceById, recordEvidence })
```

MCP 默认 `detail` 为 omit（schema default `summary`，见 3.4），handler 走 retained summary + Evidence 翻页路径；`--view` 的等价物是入参 `view`，翻页/筛选语义与 CLI 完全同一份实现。`evidenceById` / `recordEvidence` 由 `registerServiceTools` 注入（`src/server/serviceToolBindings.ts:868`）。

### 3.4 Service 层：complete 计算 + 视图投影

`ApkSignatureService.inspect`（`src/application/ApkSignatureService.ts:40`）：

```text
parseAnalysisInput({ path: "absolute", … })（:40，src/domain/analysis/analysisInput.ts:48）
  → 契约入参 schema 已保证 path 绝对（absoluteLocalPathStringSchema，
     src/domain/apkSignature/apkSignatureQuery.ts:113）
inspectApkSignatureQueryModel.parse（:44-46）
  → detail 默认 "summary"（query schema :115）
  → detail complete + view 同时给 ⇒ superRefine 报 `view requires summary delivery`
     （query schema :119-127）
detail summary ⇒ requireAnalysisViewRetention（:48，src/application/analysisViewRetention.ts:17）
  → 摘要交付必须能保住 complete Evidence，否则显式失败
provider.inspect(input, { signal })（:52）→ complete provider result
safeParse（:55）+ 身份四连检查（:56-67）：
  artifact.path === input.path / subject.path === input.path /
  apkSignatureMatchesSubject / provider 身份一致
completeProviderEvidence（:68-76）→ 保住 complete Evidence 的交付句柄
summary 分支（:78-88）：
  → 动态 import AnalysisViewService（:79）
  → projectRetainedAnalysis(..., { kind: "summary", viewKind: "apk-signature", ... })（:82，
     src/application/AnalysisViewService.ts:102）
```

`apkSignatureEvidenceKind("apk-signature")`（`src/domain/apkSignature/apkSignatureReport.ts:128`）注册了本 provider 的摘要视图描述符：`signers` / `digests` / `lineage` 三视图、字段枚举、页行默认 200（行 schema `:22`、`:32`、`:41`）。`inspect_analysis_view` 用同一 kind 重取已保留的 Evidence，不重扫文件——契约 description 明说「removing the source 之后复用 kind apk-signature」（`src/contracts/apkSignature/apkSignatureToolContracts.ts:19`）。

### 3.5 Provider：打开、定位、解码

`ApkSignatureProvider`（class，`src/apkSignature/ApkSignatureProvider.ts:356`）：

| 阶段 | 实现 | 锚点 |
|---|---|---|
| 资源作用域 | `#resources = new ArtifactResourceScope()`（class +2） | `src/apkSignature/ApkSignatureProvider.ts:358` |
| `close()` | `closeArtifactResources`（+5） | `src/apkSignature/ApkSignatureProvider.ts:361` |
| 准入 | `apkSignatureAdmission.acquire(signal)`（`inspect` +9） | `src/apkSignature/ApkSignatureAdmission.ts:16` |
| 打开 | `readStableArtifact` + `inputBytes`（+23） | `src/resources/readStableArtifact.ts:142` |
| 定位 | `#analyze`（+54）：`tailRead`（+5）→ `parseZipTailFromReader`（+6，`src/domain/apkSignature/apkSigningBlock.ts:220`）→ `locateApkSigningBlockFromReader`（+10，`:448`）→ 中央目录重建（+14，`src/domain/apkSignature/apkV1Signature.ts:262`）→ v1 reader 解码（+21，`src/apkSignature/apkV1Signers.ts:155`） | 见各锚点 |
| 摘要匹配 | `buildDigestMatcher`（+114） | `src/domain/apkSignature/apkContentDigest.ts:89` |
| 预算前检 | outputBytes 预估（+111） | `src/apkSignature/ApkSignatureProvider.ts:467` |
| limitations | 基础 limitation（+181）+ 布局受限条目（+189） | `src/apkSignature/ApkSignatureProvider.ts:537`、`:545` |
| 预算后检 | 实际字节核对（+199） | `src/apkSignature/ApkSignatureProvider.ts:555` |
| v1 解码 | `readV1`（+220）：`detectV1Signature`（`src/domain/apkSignature/apkV1Signature.ts:364`）→ `parseLocalEntryHeader`（+63，`:427`）→ `decodeV1SignatureBlock`（`src/domain/apkSignature/apkV1SignatureBlock.ts:487`） | 见各锚点 |
| 方案解码 | `decodeScheme`（+286）：`decodeSigners`（`src/domain/apkSignature/apkSignatureSchemes.ts:263`）→ `decodeRotationLineage`（+38，`:301`）→ `decodeSourceStampCertificate`（+76，`:339`） | 见各锚点 |

7.0.0 的关键实现变化：签名链不再把整段 `Buffer` 切给解码器，而是把 `ArtifactContentReader` 句柄往下传——`parseZipTailFromReader` / `locateApkSigningBlockFromReader` / `decodeV1SignerFromReader` 都是 reader 版；v1 签名块解压改用流式 `createInflateRaw`（`src/apkSignature/apkV1Signers.ts:85`），解压上限由 inflater 自己把守而不是按声明尺寸预分配（文件头注释 `:4`），并新增投影上限 `projectedV1SignerBytes`（`:52`）。旧的 `readCentralDirectoryFromArchive` 独立文件已删除，中央目录重建并入 `apkV1Signature.ts`（`src/domain/apkSignature/apkV1Signature.ts:262`）。

错误映射集中在 `src/apkSignature/apkSignatureFailures.ts:52` 起的 `mapApkBlockError` / `mapApkSchemeError`（+53）/ `mapCentralDirectoryError`（+74）/ `v1SignerCapacityError`（+95）/ `apkOutputBudgetError`（+108）/ `apkSignatureFailure`（+129）。

### 3.6 结果与摘要

| 数据 | 来源 | 说明 |
|---|---|---|
| 文件身份 | `readStableArtifact` 快照 | 路径、大小、mtime、SHA-256、设备/ inode；`artifact.path` 必须等于 `input.path` |
| 方案与签名者 | `decodeSigners` | v1/v2/v3/v3.1 的 scheme ordinal、证书事实、SDK 范围 |
| 证书事实 | `src/apkSignature/apkCertificateFacts.ts:24`（X509 :30） | 指纹、序列、有效期、公钥算法、DER 摘要 |
| v1 覆盖与摘要 | `centralDirectoryV1SignatureEntries`（`src/domain/apkSignature/apkV1Signature.ts:262`）+ `computeApkContentDigest`（流式，`src/domain/apkSignature/apkContentDigest.ts:125`） | 中央目录 + local entry 头重建；加密声明见 `centralDeclaresEncryption`（+43，`:407`） |
| 轮转谱系 | `decodeRotationLineage`（`src/domain/apkSignature/apkSignatureSchemes.ts:301`） | v3.1 `PROOF_OF_ROTATION_ATTR_ID`（+48，`:59`）解码；**trust 未验证** |
| 姿态 | `deriveApkPosture`（`src/domain/apkSignature/apkSignatureReport.ts:375`）+ `v1PostureFingerprint`（`src/apkSignature/apkV1Signers.ts:269`） | posture 类型 `:258` 起；`matchesSubject`（+73，`:448`） |
| 未解释字节 | `uninterpretedBytes`（`src/domain/apkSignature/apkSignatureReport.ts:213`） | 块内未知属性显式列出，不静默吞 |
| limitation 文案 | `src/domain/apkSignature/apkSignatureReport.ts:239` 起 | 「静态结构检查，不执行 Android 代码、无设备无 adb、不读 odex/vdex/oat/cdex」「重复 v1 元数据名与 apksig 16-bit EOCD 计数有差异」等 |

`ZipArtifactReader`（`src/resources/ZipArtifactReader.ts:210`）是通用 ZIP 底座（artifacts/flutter/browser/android/model 等使用），apkSignature 的签名链自己走 reader 级解析——两条路径都读同一稳定文件视图，但解析目的不同，见第 7 章 P1。

## 4. 流程图

### 4.1 一次调用的完整流程（生产优先）

```mermaid
flowchart TD
  A["用户 / Agent<br/>rea inspect-apk-signature 或 MCP inspect_apk_signature"] --> B{"适配器"}
  B -->|"CLI"| C["registerContractCommand<br/>contractCommand.ts:259"]
  B -->|"MCP"| D["registerContractTools<br/>contractToolBindings.ts:559"]
  C --> E["deliverCompleteWithService :406<br/>（服务层强制 detail complete）"]
  D --> F["createEvidenceToolHandler<br/>（admission sdk；默认 detail 摘要）"]
  E --> G["ApkSignatureService.inspect :40"]
  F --> G
  G --> H["parseAnalysisInput + inspectApkSignatureQueryModel<br/>（path 绝对、detail/view 互斥校验）"]
  H --> I["provider.inspect :368<br/>admission.acquire → readStableArtifact"]
  I --> J["定位：tailRead → parseZipTailFromReader :220<br/>→ locateApkSigningBlockFromReader :448"]
  J --> K["v2/v3/v3.1：decodeScheme :642 → decodeSigners :263<br/>证书事实 / SDK 范围 / v3.1 轮转谱系"]
  J --> L["v1：中央目录重建 :262 → readV1 :576<br/>detectV1Signature :364 → decodeV1SignatureBlock :487"]
  K --> M["computeApkContentDigest :89 / :125<br/>摘要匹配 buildDigestMatcher"]
  L --> M
  M --> N["limitations :537 + 预算前检 :467 / 后检 :555<br/>→ complete Evidence（safeParse + 身份四连 :55-67）"]
  N --> O{"交付口径"}
  O -->|"inline complete（预算内或 --detail complete）"| P["结构化结果 + 完整 Evidence"]
  O -->|"summary（MCP 默认 / 预算外 / --detail summary）"| Q["complete Evidence 保留 + 视图投影 :78-88<br/>signers / digests / lineage（+ --view / inspect_analysis_view）"]
  Q --> R["CLI：--evidence_output 落 bundle（永不覆盖）<br/>MCP：会话 Evidence，翻页重取不重扫"]
  I -->|"EOCD 歧义 / 块缺失 / 坏结构 / 超限"| S["显式失败（apkSignatureFailures.ts:52 起）<br/>会话与部分结果按所有者保留"]
```

### 4.2 MCP 注册与分发（7.0.0 新形态）

```mermaid
sequenceDiagram
  participant CS as createServer.ts
  participant TF as toolFamilyIds.ts:49
  participant SB as serviceToolBindings.ts
  participant OB as offlineInspectionToolBindings.ts:305
  participant CT as contractToolBindings.ts
  participant SRV as MCP server
  CS->>TF: registerToolFamilies({ provider, enhanced, artifact, managed })
  TF->>CS: 按 TOOL_FAMILY_IDS 逐个调用 registrar（artifact 族 :456）
  CS->>SB: registerServices({ …, apkSignature :487 })
  SB->>OB: SERVICE_TOOL_BINDINGS（:221）取 apkSignature 条目
  OB-->>SB: { inspect_apk_signature: { admission:"sdk", run } }
  SB->>CT: registerContractTools(server, bindings, deps)（:559）
  CT->>CT: 契约目录 ∩ 绑定表，按目录索引排序（:570-584）
  CT->>SRV: server.registerTool(name, registration, handler)（:607）
  CT->>CT: 不变式：绑定表不得出现目录之外的名字（:617）
```

### 4.3 失败路径（含部分结果）

| 失败 | 触发 | 结果 |
|---|---|---|
| 路径不存在/不可读/非常规文件 | `readStableArtifact`（`src/resources/readStableArtifact.ts:142`） | 显式失败，带 `candidate_path` 等事实；符号链接被 `O_NOFOLLOW` 拒 |
| ZIP tail 歧义 | `parseZipTailFromReader`（`src/domain/apkSignature/apkSigningBlock.ts:243`） | 不猜，显式失败 |
| APK Signing Block 缺失/损坏 | `locateApkSigningBlockFromReader`（`:448`）+ `mapApkBlockError`（`src/apkSignature/apkSignatureFailures.ts:52`） | 显式失败，保留已发现结构 |
| 资源/权限拒绝 | `ArtifactInspectionAdmissionError`（`src/contracts/applicationInspection.ts`） | 保留调用者原样路径（`callerTargetPath` `src/cli/contractCommand.ts:149`；provider 事实 `candidate_path`） |
| 超限（输入/块/输出/等待队列） | `APK_SIGNATURE_LIMITS`（`src/apkSignature/ApkSignatureRelease.ts:8`）、admission 队列断言（`src/apkSignature/ApkSignatureAdmission.ts:22`）、`apkOutputBudgetError`（`src/apkSignature/apkSignatureFailures.ts:160`） | 显式失败，不静默截断 |
| 取消 | `AbortSignal` 贯穿 service → provider → reader → inflate | 中断扫描，已归属资源按所有者清理或保留 |

## 5. 没有什么（实测断言）

2026-12-11 在当前工作区实测（`grep -v` 测试文件）：

| 断言 | 实测 | 判读 |
|---|---|---|
| `src/apkSignature/` + `src/domain/apkSignature/` 中 `spawn` / `execFile` / `fork` / `node:child_process` | 0 匹配 | 无外部工具执行 |
| 同范围 `node:net` / `node:http` / `node:dgram` / `adb` / `device` | 2 命中，均为散文（`src/apkSignature/ApkSignatureRelease.ts:1` 注释「no external engine, no device」、`src/domain/apkSignature/apkSignatureReport.ts:240` limitation 文案） | 无网络、无设备路径 |
| 同范围 `node:fs` / `node:os` / `node:path` / `writeFile` | 0 匹配 | 文件操作全在 `src/resources/` 底座内 |
| `src/server/` 中 `ApkSignatureProvider` / `apkSignatureModule` | 0 匹配 | server 层不 import provider 实现（只认 `ToolServices` 类型） |
| `src/server/` 中 `registerApkSignatureTools` | 0 匹配（文件已删） | 专属注册器退役 |
| `src/server/toolEffects.ts` 中 `TOOL_EFFECTS` 常量 | 不存在（现为一族效果工厂 :33-:92） | 效果声明上移到契约 |
| 契约中 `requiresActiveTarget` | 不存在（`availability: "standalone"` `:15`） | 不要求活动 target |
| 旧文件 `src/domain/apkSignature/apkSignatureFormat.ts`、`apkV1ArchiveReader.ts`、`apkV1SignatureEntry.ts`、`apkSignatureViewPage.ts`、`src/provider/ApkSignatureProvider.ts` | 均不存在 | 能力并入 `apkSigningBlock.ts` / `apkV1Signature.ts` / `apkSignatureReport.ts` / `src/apkSignature/` provider |

## 6. 边界与口径

| 问题 | 回答 | 证据 |
|---|---|---|
| 会执行 APK 代码吗 | 不会。不加载 DEX、不跑 ART、不模拟 Android。v1/v2/v3 的「验证」= 解析声明与计算摘要 | `src/domain/apkSignature/apkSignatureReport.ts:239` |
| 会验证签名是否正确吗 | 不会做完整 RSA/ECDSA 校验；证书事实、指纹、摘要匹配、轮转谱系是声明层证据。契约 description 明写「matching content digests do not verify signatures or authenticity」 | `src/contracts/apkSignature/apkSignatureToolContracts.ts:19` |
| lineage 可信吗 | v3.1 proof-of-rotation 解码不等于信任判定；lineage trust 显式标记未验证 | `src/domain/apkSignature/apkSignatureSchemes.ts:301` + limitation 文案 |
| v1 覆盖是权威吗 | 按中央目录 + local entry 重建；重复名与 apksig 16-bit EOCD 计数差异有专门 limitation 条目；v1 entry coverage 未验证 | `src/domain/apkSignature/apkV1Signature.ts:262`、`src/domain/apkSignature/apkSignatureReport.ts:239` |
| 会读 odex/vdex/oat/cdex 吗 | 不会，文案明确不读 | `src/domain/apkSignature/apkSignatureReport.ts:240` |
| 会修改文件吗 | 不会。`O_NOFOLLOW` 拒符号链接；`--evidence_output` 永不覆盖已有目录 | `src/resources/readStableArtifact.ts:375`、`src/cli/analysisEvidenceDeliveryOptions.ts:13` |
| 相对路径行不行 | 不行：入参 schema `absoluteLocalPathStringSchema` 直接拒（与 `--evidence_output` 的相对可解析路径 `localPathStringSchema` 语义不同） | `src/domain/apkSignature/apkSignatureQuery.ts:113` |
| `--view` 能不能配 complete | 不能：schema superRefine（`view requires summary delivery; omit it for complete Evidence`）+ CLI 校验 `cliEvidenceDeliveryInputError` | `src/domain/apkSignature/apkSignatureQuery.ts:119`、`src/cli/analysisEvidenceDeliveryOptions.ts:30` |
| summary 会丢数据吗 | 不丢：服务层恒算 complete Evidence，summary 只是投影；MCP 与 `--evidence_output` 都能重取完整 Evidence（`inspect_analysis_view` kind `apk-signature`） | `src/application/ApkSignatureService.ts:78`、`src/domain/apkSignature/apkSignatureReport.ts:128` |
| provider 输出可信吗 | Service 不信任 provider：safeParse + `artifact.path`/`subject.path` 一致 + `apkSignatureMatchesSubject` + provider 身份一致，四道检查不过即失败 | `src/application/ApkSignatureService.ts:55` |
| 并行扫多个 APK 行不行 | 进程内扫描串行化，等待队列上限 8（`waitingScans`）；排队超限显式失败 | `src/apkSignature/ApkSignatureAdmission.ts:16`、`:22` |
| 大文件行不行 | 512 MiB 输入上限、1 MiB 单 v1 块上限、8 MiB 输出上限，前后两道预算检查 | `src/apkSignature/ApkSignatureRelease.ts:8`、`src/apkSignature/ApkSignatureProvider.ts:467`、`:555` |
| ASN.1 恶意结构 | 深度与元素数上限：`MAX_ASN1_DEPTH`（`src/domain/apkSignature/apkV1SignatureBlock.ts:44`）、`MAX_ASN1_ELEMENTS` 65_536（+2，`:46`）；signer 数上限 `MAX_SIGNERS`（`src/domain/apkSignature/apkSignatureSchemes.ts:67`）、v1 signer 上限（`src/domain/apkSignature/apkV1Signature.ts:67`） | 见锚点 |

## 7. 问题清单

**P1 同一份 ZIP 结构两套解析表示，签名链与通用读各自为政**（状态：仍在，形态已变化）
- 事实：签名链走 `readStableArtifact` 句柄 + reader 级解析（`src/domain/apkSignature/apkSigningBlock.ts:220`、`src/domain/apkSignature/apkV1Signature.ts:262`）；通用 ZIP 读走 `ZipArtifactReader`（`src/resources/ZipArtifactReader.ts:210`，被 flutter/browser/android/model 等使用）。EOCD/中央目录/entry 头的判定逻辑两套各自维护。
- 影响：改 ZIP 边界规则（如 16-bit EOCD、重复名）要同时想两处；apkSignature 的 limitation 文案（`:239` 起）正是这个差异的自述。
- 处理方向：在 [09 Server 层：MCP 适配器](09-Server层-MCP适配器.md) 里把「reader 级解析 vs ZipArtifactReader 底座」的选型口径写清；不在本工具内做二次统一（7.0.0 的 reader 流式化已收敛了一半）。

**P2 `toolEffects.ts` 与契约的效果声明双源**（状态：半解决）
- 事实：`TOOL_EFFECTS` 名字表已删（实测），效果由 `toolContractMetadata(name, evidenceEffects)` 声明（契约 :17）；但 `toolEffects.ts` 仍保留一族效果工厂（`:33` 起，含 `artifactInspectionEffects:57`）供 provider-operation 绑定路径使用。
- 影响：查「某工具声明了什么效果」要先看契约，再看它走的绑定路径是否覆盖/替换契约效果。
- 处理方向：把「效果真源=契约 metadata」写进 [12 Application 层：共享工作流](12-Application层-共享工作流.md)（该篇 :510 附近已提 `toolEffects`）。

**P3 CLI 与 MCP 的默认交付口径不同源**（状态：降级为观察项）
- 事实：schema 默认 `detail: "summary"`（`src/domain/apkSignature/apkSignatureQuery.ts:115`）；CLI 强制服务层 complete 后按 32768 紧凑字节预算决定 inline complete 还是 summary（`src/cli/analysisEvidenceDeliveryOptions.ts:7`、`src/cli/contractCommandRunners.ts:406`）；MCP omit 时按 schema 默认走 summary 投影。
- 影响：同一 APK 用 CLI 直接跑和用 MCP 调用，**inline 形态**可能不同（complete Evidence 本身两边都在）。
- 结论：这是交付策略差异，不是正确性问题；记录口径，不改代码。

**P3 绝对路径校验多处重复（收敛中）**（状态：已收敛到 schema 为主）
- 事实：6.8.0 基线里 Service `safeParse` + CLI admit + provider 再 `isAbsolute` 各查一遍；7.0.0 由入参 schema（`absoluteLocalPathStringSchema`）与 `parseAnalysisInput` 承担，apkSignature 目录内 `node:path` 0 引用（实测）。
- 结论：不再是问题清单项，保留为历史备注。

**P3 扫描串行化是吞吐瓶颈**（状态：未变）
- 事实：`waitingScans: 8` 串行扫描（`src/apkSignature/ApkSignatureRelease.ts:9` 注释「process-wide scans are serialized」）。
- 处理方向：若 agent 并行分析多 APK 成为主场景，再按性能门评估放宽；当前不动。

## 8. 未核实缺口

- 未实跑 `rea inspect-apk-signature` 与真实 APK 样本；输出样例为 schema 形状推导（[推导]）。
- 未跑 `npm run build:cached`（构建耗时，且本次为文档刷新，按正确性检查处理）。
- `createServer.ts:265` 所在的服务简写清单跨族共享，本文只断言 artifact 族 :487 的点名，未逐族核对每个 `apkSignature` 引用（对结论无影响）。
- 第 2 章测试行号来自当前工作区 grep，未逐个跑通。

## 9. 关键文件索引

| 文件 | 作用 | 关键锚点 |
|---|---|---|
| `src/contracts/apkSignature/apkSignatureToolContracts.ts` | 工具契约（MCP/CLI/help 共用） | `INSPECT_APK_SIGNATURE_CONTRACT` :13；`toolContractMetadata` :17；`outputSchema` union :22；目录 :38 |
| `src/domain/apkSignature/apkSignatureQuery.ts` | 入参与视图筛选 | 入参 schema :111（absolute :113、detail 默认 :115、view superRefine :119）；行 schema :22/:32/:41 |
| `src/domain/apkSignature/apkSignatureReport.ts` | 结果 schema、Evidence kind、摘要视图、姿态 | `resultSchema` :135；`apkSignatureEvidenceKind` :128；`uninterpretedBytes` :213；limitation 文案 :239-245；posture :258 起；`deriveApkPosture` :375；`matchesSubject` :448 |
| `src/domain/apkSignature/apkSigningBlock.ts` | ZIP tail 与 Signing Block 定位 | 布局注释 :21；`BLOCK_MAGIC` :34；`APK_BLOCK_ID` :50；`ZipTail` :75；`ApkSigningBlock` :94；`parseZipTailFromReader` :220（歧义 :243）；`locateApkSigningBlockFromReader` :448 |
| `src/domain/apkSignature/apkV1Signature.ts` | 中央目录重建 + v1 检测 | `MAX_V1_SIGNERS` :67；`centralDirectoryV1SignatureEntries` :262；`detectV1Signature` :364（大小写敏感注释 :370）；`centralDeclaresEncryption` :407；`parseLocalEntryHeader` :427 |
| `src/domain/apkSignature/apkV1SignatureBlock.ts` | v1 PKCS#7 块解码 | `MAX_ASN1_DEPTH` :44；`MAX_ASN1_ELEMENTS` :46；`decodeV1SignatureBlock` :487 |
| `src/domain/apkSignature/apkSignatureSchemes.ts` | v2/v3/v3.1 签名者与谱系 | `PROOF_OF_ROTATION_ATTR_ID` :59；`MAX_SIGNERS` :67；`decodeSigners` :263；`decodeRotationLineage` :301；`decodeSourceStampCertificate` :339；`contentDigestAlgorithm` :351 |
| `src/domain/apkSignature/apkContentDigest.ts` | 内容摘要计算与匹配 | `computeApkContentDigest` :89；流式路径 :125 |
| `src/domain/apkSignature/zipEntryName.ts` | ZIP 名规范化 | `isCanonicalZipName` :75；`canonicalNameHash` :92；`compareCanonicalNames` :143；`decodeZipName` :174；`sameZipName` :202 |
| `src/domain/apkSignature/apkV1MetadataName.ts` | v1 元数据文件名 | 前缀 :2；`isV1SignatureFileName` :10；`isV1SignatureBlockName` :13；`v1SignatureFileNameForBlock` :16 |
| `src/application/ApkSignatureService.ts` | complete/摘要编排、身份检查 | 构造 :22；`inspect` :40；`requireAnalysisViewRetention` :48；safeParse+身份 :55-67；`completeProviderEvidence` :68；summary 投影 :78-88 |
| `src/application/analysisViewRetention.ts` | 视图保留契约 | `requireAnalysisViewRetention` :17；`analysisViewInputError` :32 |
| `src/apkSignature/ApkSignatureProvider.ts` | provider 编排 | class :356；`#resources` :358；`close` :361；`inspect` :368；`#analyze` :410；`decodeV1` :503；`buildDigestMatcher` 调用 :470；预算 :467/:555；limitations :537-545；`readV1` :576；`decodeScheme` :642 |
| `src/apkSignature/ApkSignatureAdmission.ts` | 扫描准入队列 | class :12；`acquire` :16（队列断言 :22）；单例 :62 |
| `src/apkSignature/ApkSignatureRelease.ts` | 身份与限额 | 身份 :2（id `apk-signature`）；`APK_SIGNATURE_LIMITS` :8（waiting :10、input :15、v1 块 :20、output :22） |
| `src/apkSignature/apkV1Signers.ts` | v1 签名者 reader 解码 | 头注释 :4；`projectedV1SignerBytes` :52；`inflateSignerBlock` :73（`createInflateRaw` :85）；`decodeV1SignerFromReader` :155；`v1SignerNotes` :234；`v1PostureFingerprint` :269；`v1SignerFacts` :277 |
| `src/apkSignature/apkCertificateFacts.ts` | X509 证书事实 | `certificateFacts` :24；`X509Certificate` :30；`certificateBytes` :58 |
| `src/apkSignature/apkSignatureFailures.ts` | 失败映射 | `mapApkBlockError` :52；`mapApkSchemeError` :105；`mapCentralDirectoryError` :126；`v1SignerCapacityError` :147；`apkOutputBudgetError` :160；`apkSignatureFailure` :181 |
| `src/resources/readStableArtifact.ts` | 唯一文件打开点 | 导出 :142；`O_RDONLY\|O_NOFOLLOW\|O_NONBLOCK` :375 |
| `src/resources/ZipArtifactReader.ts` | 通用 ZIP 底座 | class :210 |
| `src/ports/apkSignature.ts` | 端口契约 | `ApkSignatureExecution` :10；注释 :16（独立于设备/adb/网络）；`ApkSignaturePort` :17 |
| `src/composition/apkSignature.ts` | 装配模块 | `createApkSignatureService` :6；`apkSignatureModule` :10；`contract` :11；`create` :12 |
| `src/composition/capabilityServices.ts` | 服务装配 | 字段 :166；条目 :306；`createCapabilityServices` :798 |
| `src/server/offlineInspectionToolBindings.ts` | MCP 绑定条目 | 导出表 :81；`apkSignature` :305（`run` :307） |
| `src/server/serviceToolBindings.ts` | 绑定聚合 | `SERVICE_TOOL_BINDINGS` :221（spread :222）；providerOperations 绑定 :812；`ToolServices` :839；`registerServiceTools` :860 |
| `src/server/contractToolBindings.ts` | 通用注册/分发 | `createContractBindingHandler` :448（run 分支 :534）；`registerContractTools` :559；不变式 :617 |
| `src/server/createServer.ts` | MCP 装配 | `registerServices` :384；`registerToolFamilies` :389；artifact 族 :456（apkSignature :487）；服务清单 :265 |
| `src/cli/apkSignatureCommands.ts` | CLI 薄壳 | `registerContractCommand` :19；runner :37 |
| `src/cli/contractCommand.ts` | 通用契约命令 | `registerContractCommand` :259；`admittedContractInput` :117；`callerTargetPath` :149；run handler :308 起 |
| `src/cli/contractCliDescription.ts` | 命令描述 | `pathWithEvidence` :75；`describeContractCommand` :99；`cliOnlyOptions` :524；view/detail 解码 :864/:881 |
| `src/cli/contractCommandRunners.ts` | 交付 runner | `deliverWithService` :375；`deliverCompleteWithService` :406 |
| `src/cli/analysisEvidenceDeliveryOptions.ts` | 交付选项 | `detail` :7；`evidence_output` :13；`CliDeliveryDetail` :24；`cliEvidenceDeliveryInputError` :30 |
| `src/cli/analysisEvidenceDelivery.ts` | Evidence 交付 | `deliverCliAnalysisEvidence` :87；`publishCliAnalysisEvidence` :174 |

## 10. 相关篇

- [01 系统骨架](01-系统骨架.md)：工具清单与离线边界中的本工具。
- [02 模块地图与依赖方向](02-模块地图与依赖方向.md)：`src/resources/` 底座与 provider 家族结构。
- [09 Server 层：MCP 适配器](09-Server层-MCP适配器.md)：`readStableArtifact`、`ZipArtifactReader`、Evidence 保留/翻页（P1 的口径落点）。
- [12 Application 层：共享工作流](12-Application层-共享工作流.md)：效果声明（`toolEffects`）与 `availability`。
- [11 Composition 层：生产装配根](11-Composition层-生产装配根.md)：provider 注册与 `ToolServices` 装配。
- [04 主链路拆解：请求到 Evidence](04-主链路拆解-请求到Evidence.md)：`inspect_analysis_view` 与跨 provider 摘要视图面（本篇 §3.4 的展开）。
