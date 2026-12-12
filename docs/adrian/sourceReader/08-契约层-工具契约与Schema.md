# 08 · 契约层：工具契约与 Schema

> 定位：`src/contracts/` 是调用方可见的**工具契约声明层**——每个公开 MCP/CLI 工具一份 `ToolContract`（名字、说明、zod input/output schema、effects、annotations、examples），纯声明、被 CLI 与 MCP 两个适配器共同消费。它属于分层依赖里 `domain ← contracts ← provider ← application ← CLI/MCP` 的第二环；不要与 `src/domain/` 的语义 schema（Evidence、错误代数）混淆，也不要与 `src/server/register*.ts` 的注册动作混淆——注册在 server 层，契约只是它绑定的名字与类型。

实测基线：提交 `ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be`（`rea-agents` 7.0.0，committed 2026-12-10）、Node `v26.13.1`（本机实测；`.nvmrc` 钉 24.22.1）、darwin、2026-12-12 复核、无 `node_modules/` 与 `dist/`（故不含运行时实测）。文件/行数由 `find src/contracts -name '*.ts' ! -name '*.test.ts' ! -name '*.fixture.ts'` 与 `wc -l` 实测：**根级非测试 `.ts` 88 文件 / 15,680 行**，全目录（含子目录）**145 文件 / 21,653 行**，**33 个领域子目录**（口径：非测试 `.ts`，含 `*.fixture.ts`）。与 02 篇 §2 的 old 基线对比：旧基线（提交 `9541eb1f26cd7d3895b62d515e0edbbae554fcde`，2026-10-27）为 23 个领域子目录、54 个根级非测试 `.ts`、12,698 行——本次 `git diff --name-status 9541eb1f2 HEAD -- src/contracts` 取证：新增的领域子目录即 `catalog/`、`deb/`、`java/`、`labview/`、`nuget/`、`oci/`、`uefi/`、`v8/`、`vsix/`、`yara/`（10 个，均为 7.0.0 新增装配/格式族）；`managed/`、`native/`、`javascript/` 等目录在旧基线已存在。33−23=10，正好与新增目录数闭合。

## 0 速览

1. 一份契约的字段集是封闭的：`ToolContract`（见 `src/contracts/toolContractTypes.ts Type：ToolContract`，泛型 `<Name, InputSchema, OutputSchema>`）字段为 `name/title/description/kind/availability?/cli?/inputSchema/outputSchema/effects/sessionEffects/annotations/returnsTargetContent/examples`——`requiresActiveTarget?` 在 7.0.0 **已删除**（当前源码 grep 零命中），改为 `availability?`（`ToolAvailabilityDeclaration`）表达「工具运行前需要什么」。其中 `title/effects/sessionEffects/annotations/returnsTargetContent` 五项由 `toolContractMetadata(name, audit)` 生成：`src/contracts/toolEffects.ts 函数：toolContractMetadata 偏移：+0`（声明 :159），签名 `(name: string, audit: EffectAudit) => …`，第二个参数 `audit: EffectAudit`（`src/contracts/toolEffects.ts Type：EffectAudit` :72 = `ToolEffects | { session: ToolEffects; global: Partial<ToolEffects> }`，注释「A tool's audited effects: one set, or the effects the tool owns in a session plus the additions possible across every supported provider profile.」）——**效果数据不再查任何表**，7.0.0 已删除旧 `TOOL_EFFECTS` 审计表与「缺审计直接抛 `Missing effect audit for <name>`」的逻辑（当前源码对该文本零命中），而是每个契约站点的构造代码**显式传入**一段效果数据（如 `toolContractMetadata("inspect_apk_signature", evidenceEffects)`），`sessionEffects = "session" in audit ? audit.session : audit`、`annotations = annotationsFromEffects(effects)`（:101，注释「Derive MCP annotations without tool-name or tool-family heuristics」，由九个 mutation 标志推导 `readOnlyHint/destructiveHint/idempotentHint/openWorldHint`）。
2. 全量契约按数组聚合于 `TOOL_CONTRACTS`（`src/contracts/toolContracts.ts Const：TOOL_CONTRACTS` :146），注释自称「Complete ordered public inventory used by registration and verification」。7.0.0 起它**不再是字面 spread 数组**：改为 `Const：CATALOG_CONTRACT_GROUPS`（:67，**59 个具名组**，注释「Canonical contract-array owners in public catalog order. Each public contract belongs to exactly one of these groups.」）→ `export const TOOL_CONTRACTS = Object.values(CATALOG_CONTRACT_GROUPS).flat()`（:146-147）；`TOOL_CONTRACT_GROUPS`（:133）在 catalog 组之上再加 `BROWSER_TOOL_CONTRACTS`/`BROWSER_SCENARIO_TOOL_CONTRACTS` 两个**provider 子集**（均属 `BROWSER_PROVIDER_TOOL_CONTRACTS`，不进 `TOOL_CONTRACTS` 本身，供 capability 声明按组整体选择）。按名解析用 `Const：TOOL_CONTRACTS_BY_NAME`（:156，`ReadonlyMap<string, ToolContractEntry>`，注释「Resolve a public contract entry in catalog order in O(1)」）+ `函数：toolContractEntry`（:161，O(1)）；旧的 `函数：toolContract` 线性 `find` 仍在 :166，现在改用 `TOOL_CONTRACTS_BY_NAME` 而非数组 `find`（见 §2.3）。
3. catalog 的**身份**（digest）与数组顺序无关：`src/contracts/catalog/catalogIdentity.ts 函数：sortByName`（偏移 +0~+5，按 Unicode 码点排序名字）先对契约排序再做投影与 sha256；handler 通过 `toolContract("字面量名字")` 按名解析绑定，不按位置选取。**观测到一处顺序依赖残留**：`toolContract` 用 `.find` 取首个同名项，若存在重名契约则数组顺序会决定选中哪一份——是否在装配边界强制「名字唯一」，当前源码未在同一文件内找到显式守卫（见 §2 与已知缺口）。[推导] 结合 AGENTS.md 的约束与 sortByName/按名绑定，可判定「catalog 顺序选中 operation/schema」在 digest 与 handler 绑定两条路径上均不成立。
4. 输出 schema 目录形态由环境变量 `REA_MCP_OUTPUT_SCHEMA_PROFILE`（`off`（默认）/`compact`，`full` 已移除）切换：`src/config/mcpOutputSchemaProfile.ts Const：profileConstraint 偏移：+0`（文案「The "full" output profile was removed: remove the setting or select "compact"」）→ `src/server/createServer.ts 函数：outputSchemaProfile 偏移：+0`（:649，经 `src/contracts/mcpSchemaPresentation.ts 函数：resolveMcpOutputSchemaProfile 偏移：+0` 兜底 `off`）解析；`off` 时 `tools/list` 省略 `outputSchema`、但服务端仍按契约校验每个成功结果——省略在注册层（`src/server/EvidenceMcpServerCore.ts:404-411`，`presentation.output === undefined` 且输出根为对象时走 `src/contracts/toolSchemaMetadata.ts 函数：omitAdvertisedOutputJsonSchema 偏移：+0`）与出网报文层（`src/server/ErrorEvidenceTransport.ts 函数：presentOutputSchemasForToolsList 偏移：+0`，tools/list 时经 `src/contracts/advertisedTool.ts 函数：advertiseToolOutput 偏移：+0` 省略或按 4 KiB 预算压缩）。
5. 错误契约是单一判别联合：`src/domain/analysisErrorProjectionSchema.ts Const：analysisErrorProjectionSchema 偏移：+0`（23 个 `code` 分支的 `z.discriminatedUnion("code", …)`），注释明确「Stable discriminated schema shared by every CLI and MCP error surface」，并与 `src/domain/analysisErrorProjection.ts` 的 `AnalysisErrorProjection` 类型通过 `as unknown as z.ZodType<AnalysisErrorProjection>` 强制对齐。
6. 契约层**不知道任何 provider 的实现**：对 `src/contracts/` 全目录 grep `from "../providers|from "../ghidra|from "../hopper|from "../ida|from "../jeb"`（排除测试）零命中；`kind` 字段（`TOOL_KINDS`，17 个适配器家族名）只是字符串标签，不产生反向依赖。
7. **7.0.0 新增「工具家族」第三维**：`src/contracts/toolFamilyIds.ts Const：TOOL_FAMILY_IDS`（:8，**19 个可选集 id**）定义词汇表，`src/contracts/toolFamilies.ts Const：TOOL_FAMILY_DEFINITIONS`（:16，完整有序清单）把每个契约**恰当归到一族**；`REA_MCP_TOOL_FAMILIES` 按族裁剪 `tools/list`（广告侧）与 CLI 注册，未选时全量广告。家族与 `kind` 不同——`kind` 是适配器家族（`TOOL_KINDS`，17 个），family 是**可裁剪的发布粒度**（19 个，一 families 可覆盖多 kind）。详见新增 §8。

## 1 契约是什么：一份 ToolContract 的逐字段走读

### 1.1 字段定义

`src/contracts/toolContractTypes.ts` 共 90 行，导出 `Type：ToolExample`、`Const：TOOL_KINDS`、`Type：ToolKind`、`Const：REA_MCP_META_KEY`、`Type：ToolFamilyMeta`、`Type：ToolContract`（旧版在此文件定义的 `ToolAnnotations` 类型已移出——现行 annotations 类型是 `src/contracts/toolEffects.ts Type：DerivedToolAnnotations`，四个布尔 `readOnlyHint/destructiveHint/idempotentHint/openWorldHint`，由 `函数：annotationsFromEffects` 派生）：

- `Type：ToolExample`：`{ title, input }`，一条经过校验的示例请求（注释「One validated example request for an MCP tool contract」）。
- `Const：TOOL_KINDS`：17 个适配器家族（`official-proxy`、`enhanced`、`native-provider`、`artifact-provider`、`managed-provider`、`android-provider`、`apktool-provider`、`flutter-provider`、`jeb-provider`、`adb-provider`、`firmware-provider`、`browser-provider`、`electron-provider`、`runtime-provider`、`pcap-provider`、`application`、`session`），注释「Canonical adapter families responsible for public MCP tools」。
- `Const：REA_MCP_META_KEY`（:39）= `"io.github.morluto/rea"`，配合 `Type：ToolFamilyMeta`（:47）在每条 `tools/list` 项上广告 `{ family }`（见 §8.3）。
- `Type：ToolContract<Name, InputSchema, OutputSchema>`（:52）：泛型把 `name` 与两个 zod schema 的类型钉在每个契约实例上，供下游 `Extract` 精确取型；字段集见 §0 第 1 条（13 个字段，`availability?`/`cli?` 可选）。

注意：契约本身**不携带错误 schema 字段**。错误形态在全局层面由 `errorSchemas.ts` 统一（见 §4），而不是逐契约声明。

### 1.2 实例走读一：`inspect_apk_signature`（apkSignature 子目录）

`src/contracts/apkSignature/apkSignatureToolContracts.ts` 全文件只有 40 行、一个契约加一个聚合数组，正好呼应 03/04 篇走的那条链（现行逐字）：

```ts
export const INSPECT_APK_SIGNATURE_CONTRACT = {
  name: "inspect_apk_signature",
  availability: "standalone",
  cli: true,
  ...toolContractMetadata("inspect_apk_signature", evidenceEffects),  // title/effects/sessionEffects/annotations/returnsTargetContent
  kind: "artifact-provider",
  description: "Inspect declared APK v1/v2/v3/v3.1 signers, …",  // 长文，含能力边界与未验证声明
  inputSchema: inspectApkSignatureInputSchema,        // ← 来自 domain/apkSignature/apkSignatureQuery.js
  outputSchema: evidenceResultOf(z.union([apkSignatureResultSchema,
    apkSignatureSummaryViewResultSchema, apkSignaturePageViewResultSchema])),
  examples: [{ title: "Identify who signed an APK and under which schemes",
               input: { path: "/artifacts/app.apk" } }],
} as const satisfies ToolContract;
```

要点（锚点：`src/contracts/apkSignature/apkSignatureToolContracts.ts Const：INSPECT_APK_SIGNATURE_CONTRACT`）：

- 7.0.0 起这份契约里**没有 `requiresActiveTarget`**，改用 `availability: "standalone"`（`src/contracts/toolAvailability.ts Type：ToolAvailabilityDeclaration` = `"standalone" | "active-target" | { host: HostRestrictedFeature }`）加 `cli: true`（注释「The CLI exposes this contract as the one-shot command named by its kebab-case name」→ `rea inspect-apk-signature`）。
- `toolContractMetadata` 传**第二参数 `evidenceEffects`**（`src/contracts/toolEffects.ts Const：evidenceEffects` :50 = `toolEffects({ mutatesSession: true })`）——效果即在此显式给出，不再查名字表。
- input/output schema **不在 contracts 层造**，而是从 `../../domain/apkSignature/apkSignatureQuery.js`、`…/apkSignatureReport.js`、`../../domain/analysisView/summarySchemas/apkSignatureSummarySchema.js` 导入——契约层的职责是「组合 + 元数据 + 交付形态」，语义仍归 domain。
- `evidenceResultOf`（`src/contracts/toolOutputSchemaPrimitives.ts 函数：evidenceResultOf 偏移：+0~+5`）把结果 schema 包进统一的 Evidence 信封；`analysisDetail` 的 complete/summary 双形态在输出侧用 `z.union` 表达（配合 `src/contracts/analysisDetail.ts 函数：analysisDetailOutputSchemaOf 偏移：+0~+6`）。
- description 里写明了「Content-digest equality is not cryptographic signature verification」这类**不可越级声明**，即契约文本本身就是事实分级载体。
- 聚合数组 `Const：APK_SIGNATURE_TOOL_CONTRACTS` 的注释「Keep the public catalog in its existing order, using its named contract」说明子目录数组的**拼接顺序只为可读性维护**，身份另有机制（§2）。

### 1.3 实例走读二：`official()` 工厂（official-proxy 家族）

`src/contracts/officialToolContracts.ts 函数：official 偏移：+0~+23`（:63）是一个局部工厂（现行签名多了一个 `audit` 参数）：

```ts
const official = <Name extends keyof typeof officialOutputSchemas, Schema extends z.ZodObject>(
  name: Name, audit: EffectAudit, description: string, inputSchema: Schema,
  retainedSummary?: ToolContract["retainedSummary"],
) => {
  const strictInputSchema = inputSchema.strict();
  return { name, ...toolContractMetadata(name, audit), description,
    kind: "official-proxy",
    ...(OFFICIAL_CLI_CONTRACTS.has(name) ? { cli: true as const } : {}),
    availability: "active-target",
    inputSchema: strictInputSchema,
    outputSchema: requireOutputSchema(officialOutputSchemas, name),
    examples: examplesFor(name, strictInputSchema) } satisfies ToolContract<Name, typeof strictInputSchema>;
};
```

- 输入一律 `.strict()`：未知键在 schema 层即拒。
- 官方工具统一 `availability: "active-target"`（注释见 `src/contracts/toolAvailability.ts` 的 `Const：ACTIVE_TARGET_PREREQUISITE` —— "Needs an open target: call open_binary first."），`cli: true` 由 `src/contracts/officialToolContracts.ts Const：OFFICIAL_CLI_CONTRACTS`（:47，一个 `ReadonlySet`）按名字挑选，不是全部官方工具都出 CLI。
- 输出 schema 不在本文件写，而是按名字从 `officialOutputSchemas` 表查找，`requireOutputSchema`（`src/contracts/toolOutputSchemaPrimitives.ts 函数：requireOutputSchema`）查不到就抛——即「名字→输出 schema」是**查表而非按序**。
- `OFFICIAL_TOOL_CONTRACTS`（`src/contracts/officialToolContracts.ts Const：OFFICIAL_TOOL_CONTRACTS`，约 40 个条目）逐条给出名字、面向分析师的长 description、以及 `z.object({ document, address: optionalAddress })` 这类从 `src/contracts/toolContractHelpers.ts` 复用的公共字段（`document`/`address`/`procedure` 都带 `.describe(...)`，见同文件 `函数：document` 偏移 +0~+6）。
- 文件尾 `src/contracts/officialToolContracts.ts Type：OfficialToolName` 把全部官方 operation 名收成一个联合类型，供下游穷举检查。

## 2 注册与聚合：从 TOOL_CONTRACTS 到 tools/list

```
src/contracts/<domain>/*.ts ──导出 <X>_TOOL_CONTRACTS──┐
src/contracts/officialToolContracts.ts 等根文件 ────────┤
                                                       ▼
                          src/contracts/toolContracts.ts  Const：CATALOG_CONTRACT_GROUPS（59 组）→ Const：TOOL_CONTRACTS = Object.values(…).flat()
                                     │                    │
                     按名解析 toolContract("name")         │ 全量投影
                                     ▼                    ▼
        src/server/register<域>Tools.ts（每域一个）      src/catalogIdentity.ts
          contract = toolContract(...) → server.registerTool(        函数：sortByName ↓
              contract.name, registrationOptions(contract),          函数：createToolCatalog ↓
              handler(contract))                                     函数：createCatalogDigests → tools_sha256
                                     │                                 函数：createCatalogIdentity
                                     ▼
                  EvidenceMcpServerCore.registerTool（compact 输入改写）
                                     ▼
                  MCP SDK Server → tools/list（声明）+ tools/call（校验与交付）
```

图里的 `<域>` 占位对应一组同构文件；以 sqlite 域为例，`src/server/offlineInspectionToolBindings.ts Const：OFFLINE_INSPECTION_TOOL_BINDINGS 偏移：+230`（:311 的 `sqliteDatabase` 分支绑 `inspect_sqlite_database`）+ `src/server/contractToolBindings.ts 函数：registerContractTools 偏移：+0`（:559，:580 `toolContractEntry(name)` 按名取契约、:607 `server.registerTool(contract.name, …)`）就是那套「按名取契约 → `server.registerTool`」的实体。

### 2.1 消费者清单

非测试代码里引用 `TOOL_CONTRACTS` 的模块（`grep -rl "TOOL_CONTRACTS" --include="*.ts" src/ | grep -v .test.ts | grep -v ^src/contracts/` 实测）包括 `src/server/createServer.ts`、`src/server/contractToolBindings.ts`、`src/native/NativeMacOSProviderMetadata.ts`、`src/native/NativeWindowsProviderMetadata.ts`、`src/native/NativeUiProviderMetadata.ts`、`src/native/NativeMacosErrorProjection.ts`，以及一批 CLI 命令文件（`src/cli/coreBinaryCommands.ts`、`src/cli/managedCommands.ts`、`src/cli/binaryDiagnosticsCommands.ts`、`src/cli/cutterCommands.ts` 等）——聚合、注册、能力清单（`src/application/CapabilityInventory.ts`）、CLI 派生四条路径都从同一份数组出发。注意 **7.0.0 已不再有 `src/server/registerArtifactTools.ts` / `registerOfficialTools.ts` / `registerNativeTools.ts` / `registerManagedTools.ts` 这类按域注册的独立文件**（当前 `src/server/` 下只有 `*ToolBindings.ts` 与 `registerPrompts.ts`、`registerSessionTools.ts`），注册动作集中到 `src/server/contractToolBindings.ts 函数：registerContractTools`（:559）与 `src/server/createServer.ts` 的族 registrar（:389）。同样 `src/catalogIdentity.ts` 已移入 `src/contracts/catalog/catalogIdentity.ts`。`src/application/binary/BinarySession.ts` 现在不再引用 `TOOL_CONTRACTS`。观察。

### 2.2 catalog 组装（tools/list 的真值来源）

7.0.0 把这段身份逻辑从 `src/catalogIdentity.ts` 搬进 **`src/contracts/catalog/`**（新目录，5 个文件 496 行），并拆成「身份层 + 发现层 + 构建事实」：

- `src/contracts/catalog/catalogIdentity.ts`（256 行）：
  - `函数：createToolCatalog 偏移：+0~+17`（:58）：把每个契约投影成客户端可见字段对象——`name/title/surface(=kind)/description/effects/returns_target_content/annotations/input_schema/output_schema`。7.0.0 变化一：`description` 现在经 `describeToolPrerequisite(contract.description, contract.availability)` 包装（前置条件句「Needs an open target…」被并进 description 本体）；变化二：output schema 走 `advertisedOutputJsonSchema(contract)`（`src/contracts/toolSchemaMetadata.ts 函数：advertisedOutputJsonSchema` :236），与 `advertisedInputJsonSchema`（:170）对称。
  - `函数：presentToolCatalog 偏移：+0~+20`（:79）：按 presentation 再过一遍 `advertiseTool`（`src/contracts/advertisedTool.ts 函数：advertiseTool` :145）——紧凑预算裁剪 input schema、按 profile 决定 output schema 是否进目录；注释「An omitted output advertisement still digests the canonical reply contract the server validates」。
  - `函数：sortByName`（:112）：`[...contracts].sort(...compareUnicodeCodePoints)`；旧篇的 `Const：sortedToolContracts` 排序副本**已删除**，排序改为在 `createCatalogDigests`/`createCatalogIdentity` 内联调用。
  - `函数：digestCatalogs 偏移：+0~+27`（:131）：`canonicalize` + sha256 得 `tools_sha256 / prompts_sha256 / combined_sha256`；`tools` 文档形如 `{ output_schema_profile, catalog }`（profile 不同则 digest 不同）；combined 文档 = `{"cli":…,"prompts":…,"tools":…}` 由三段 canonical JSON 拼接（注释解释 RFC 8785 允许这种复用）；`Const：CLI_COMMAND_NAMES`（:56，`cliCommandNames(TOOL_CONTRACTS)`）也进身份。
  - `函数：createCatalogDigests 偏移：+0~+17`（:162）：参数化入口，默认 `(TOOL_CONTRACTS, PROMPT_CONTRACTS, COMPACT_INPUT_SCHEMA_PRESENTATION, resolveMcpOutputSchemaProfile(undefined))`，供测试证明身份覆盖了哪些字段；生产用 `DEFAULT_CATALOG_IDENTITY`。
  - `函数：createCatalogIdentity 偏移：+0~+30`（:198）：返回 `{ counts: { cli_commands, mcp_tools, mcp_prompts }, get digests() }`；digests 惰性求值并缓存。7.0.0 新增**录制摘要回退**：内置预算 + 全量契约时直接用 `RECORDED_CATALOG_DIGEST_PROFILES?.[outputSchemaProfile]`（来自 `src/contracts/catalog/recordedCatalogDigests.ts Const：RECORDED_CATALOG_DIGEST_PROFILES` :31），任何自定义范围（非默认 budget / 裁剪过的契约集 / 非 default profile）则算 undefined、首次使用时现算——注释「Recorded digests describe the complete catalog at the built-in budget only; a scoped tool or prompt set, or a custom budget, computes from its own inputs on first use.」
  - `Const：DEFAULT_CATALOG_IDENTITY`（:234）：默认身份（compact input + output schemas omitted，注释「Default MCP advertisement: compact input, output schemas omitted」）。
  - `函数：catalogIdentityForToolFamilies 偏移：+0~+16`（:241）：**7.0.0 新增**——给定 `(compactPresentation, outputSchemaProfile, advertisedToolFamilies)`，全默认时复用 `DEFAULT_CATALOG_IDENTITY`，否则用 `contractsForToolFamilies(…)` + `promptsForToolFamilies(…)` 现算「只覆盖被广告契约」的身份；注释「Composition reuses it when a deferred server attaches its runtime, so both paths derive the same value from the same scope」（消费点 grep 实测：`src/server/EvidenceMcpServer.ts` 的 `super(...)` 实参 :49、`src/server/createServer.ts` 调用点 :129 与 :294、`src/application/DirectAnalysisStatus.ts` 调用点 :38）。
  - 旧篇的 `Const：FULL_CATALOG_IDENTITY` 与「full/compact × full/off 四组合 `createCatalogDigestProfiles`」**已删除**——现行只有一个默认身份 + 按 profile 录制的摘要表（`RECORDED_CATALOG_DIGEST_PROFILES` 的 key 即 profile）。
- `src/contracts/catalog/catalogDiscovery.ts`（120 行）：`Const：HOT_TOOL_NAMES`（:7）、`Const：DISCOVERY_REFRESH_GUIDANCE`（:77）、`Const：DISCOVER_TOOLS`（:80）、`函数：progressiveCatalogIdentity`（:96）——「先 discover_tools 再热工具」的渐进目录身份。
- `src/contracts/catalog/defaultCatalogIdentity.ts`（14 行）：`函数：loadDefaultCatalogIdentity`（:11，async）= `RECORDED_DEFAULT_CATALOG_IDENTITY ?? (await import("./catalogIdentity.js")).DEFAULT_CATALOG_IDENTITY`——**uncompiled 源码运行回退到现场求值**，编译产物用录制事实（`src/contracts/catalog/recordedCatalogDigests.ts Const：RECORDED_DEFAULT_CATALOG_IDENTITY` :40）。

### 2.3 「catalog 顺序不得选中 operation/schema」的核查

- **digest 路径**：`createCatalogDigests`/`createCatalogIdentity` 消费的都是 `sortByName(contracts)` 的输出（`src/contracts/catalog/catalogIdentity.ts 函数：createCatalogDigests 偏移：+9`），数组拼接顺序不进摘要 → 顺序不影响 catalog 身份。观察。
- **handler 绑定路径**：绑定表全部按**字面量名字**声明工具，例：`src/server/offlineInspectionToolBindings.ts:312` `inspect_sqlite_database: { admission: "application", run: … }`；`src/server/contractToolBindings.ts 函数：registerContractTools` 用 `toolContractEntry(name)`（`src/contracts/toolContracts.ts:161`，`TOOL_CONTRACTS_BY_NAME.get(name)`）按名取契约，再 `server.registerTool(contract.name, …)` → 选哪个 operation/schema 由名字决定，与数组位置无关。观察。
- **例外/残留（7.0.0 已改机制）**：旧版 `toolContract` 用 `TOOL_CONTRACTS.find(…)` 取**首个**同名项；现行 `src/contracts/toolContracts.ts 函数：toolContract 偏移：+5~+9` 改走 `TOOL_CONTRACTS_BY_NAME.get(name)?.contract`（:171），而该 Map 由 `new Map(TOOL_CONTRACTS.map((contract, index) => [contract.name, { contract, index }]))` 构建——`new Map` 对重复键**后者覆盖前者**，所以重名契约现在解析到**最后一个**数组项（与旧版「首个胜出」相反），`index` 字段也记录最后一个位置。若两个契约重名，前一份的 schema 会被静默忽略。本轮 grep 未在 `toolContracts.ts`/`catalogIdentity.ts` 生产代码中找到显式的重名拒绝（存在 `src/contracts/tupleSchemaParity.test.ts` 等 parity 测试，是否在其中锁定名字唯一**未读取确认**）。[推导] 由于所有生产调用点传入的是编译期字面量，重名一旦引入会先被 `OfficialToolName`/`Extract` 类型或 doctor 的 digest 比对暴露，但「数组顺序决定重名解析到第几项」这一路径在类型层面仍不是硬保证。→ 已列入问题清单 P1-1。
- **tools/list 的返回顺序**：由 MCP SDK 的注册顺序（各 `register<X>Tools` 调用序）决定，本轮未读 SDK 内部实现；不臆测（已知缺口）。

## 3 Schema 生成与压缩

### 3.1 zod → JSON Schema 的边界：toolSchemaMetadata.ts

`src/contracts/toolSchemaMetadata.ts`（7.0.0 从 318 行涨到 **439 行**）：

- `函数：advertisedInputJsonSchema`（偏移 +0~+4）：经 zod v4 的 `~standard.jsonSchema.input({ target: "draft-2020-12" })` 投影输入 schema——声明方言为 JSON Schema **draft-2020-12**。`函数：advertisedOutputJsonSchema`（:236）对称地投影输出 schema。两者都经 `函数：oncePerContract`（:40）记忆化：`WeakMap` 缓存 `advertisedInputSchemas` / `advertisedOutputSchemas`（:37-38），同一契约只转换一次。
- `函数：toolInputSchemaWithMetadata`（:122）/ `函数：toolOutputSchemaWithMetadata`（:195）：把 zod schema 包上 REA 的 `_meta` 元数据；属性描述补齐不在本文件，而在 7.0.0 新增的 `src/contracts/propertyFallbackDescriptions.ts`（204 行，`Const：PROPERTY_DESCRIPTIONS` :9 是一张公共属性描述表，查表点在 :189-190）。
- `函数：transformAdvertisedInputJsonSchema`（:282）：对「已投影」的 schema 做再变换而**不重跑 zod 转换**，靠 `函数：hasRelativeSchemaReference`（:324）判断是否可安全改写，并用 `函数：memoizeByTarget`（:427）缓存——服务端校验始终用原 zod schema，压缩只发生在广告形态。注释：「Kimi expands schema-local references … Canonical server-side validation remains unchanged」（`src/contracts/compactInputSchema.ts` 文件头）。
- 输出侧还有 `函数：hasGuaranteedObjectOutputRoot`（:249）与 `函数：omitAdvertisedOutputJsonSchema`（:259）：后者按 profile 省略带对象根的输出 schema（`Const：OBJECT_ROOT_OUTPUT_STUB` :245）；`Const：COMPLETE_OBSERVATION_GUIDANCE`（:56）是给 observation 类工具的完整观测提示常量。

### 3.2 压缩与呈现

- `src/contracts/compactInputSchema.ts`（229 行）：
  - `Type：AdvertisedInputSchemaPresentation`（:27）取 `"inline" | "reduced"` 两档；`Type：CompactInputSchemaPresentation`（:30）= `{ budgetBytes }` 一个字段；`Type：CompactedInputSchema`（:34）= `{ schema, guidance?, presentation }`。
  - `函数：compactAdvertisedInputSchema 偏移：+0~+71`（:134）五级降级：①`inlineWithinBudget(schema, INPUT_EXPANSION_MAX_BYTES, { stripAnnotations: true, references })`（`src/contracts/compactInputSchema.ts Const：INPUT_EXPANSION_MAX_BYTES` :46 = `13 * 1024`）把 `$ref` 内联展开、剥掉纯注解键（`description/examples/default/title`，`annotationKeys` 集合在 `src/contracts/compactJsonSchema.ts` :18），再 `retainRootPropertyGuidance`（:53）+ `projectToAdvertisedDialect` 投到可移植方言，若 `函数：fitsInline`（:118）通过则 `presentation: "inline"`；②`fitsInline` 三道闸 = 字节预算 ∧ `schemaDepth ≤ 10`（`src/contracts/compactJsonSchema.ts Const：COMPACT_SCHEMA_MAX_DEPTH` :82 = `10`）∧ `!hasAdvertisedInputDialectViolation`；③只是超过深度闸时走 `函数：pruneSchemaBeyondDepth`（`src/contracts/compactJsonSchema.ts` :351）——注释「Only the branches past the depth limit are elided; the rest of the validation structure stays advertised instead of a whole reduction」，追加 `src/contracts/compactInputSchema.ts Const：INPUT_PRUNED_GUIDANCE`（:77）；④真放不下才 `reduceToShallowProperties` 收成浅层对象（追加 `Const：INPUT_REDUCED_ANNOTATION` :48），并按 `[keepScalarRules, keepDescription]` 三档递进（保全部描述 → 只保 `函数：isAuthoredDescription` :105 → 连描述也丢），逐档试到装进预算；⑤极端根属性数下输出「空对象 + reduced 注解」的诚实壳而不是超限 schema（注释「A future contract with an extreme root-property count still advertises an honest, budget-fitting shape instead of an oversized one.」）。示例指导另有 `函数：exampleGuidance`（:88，上限 `EXAMPLE_GUIDANCE_MAX_BYTES` :81 = 1024）；公共默认值指导 `函数：canonicalDefaultGuidance`（:110）。
  - 客户兼容事实集中在 `src/contracts/advertisedDialect.ts`（652 行，`Const：ADVERTISED_INPUT_SCHEMA_MAX_BYTES` :106 = `5_000`）的注释里，是「为什么可移植方言长这样」的一手记录：「Gemini, Moonshot and Ark reject type lists and untyped nodes (#7103…)」「VS Code and OpenAI reject arrays without `items`; Gemini rejects `items` …」「Gemini accepts only non-empty string enums (#4025, #5201)」「Anthropic and Gemini property-name rules」。旧篇提到的 `hasGatewayIncompatibleShape` 这个符号**已不存在**，其职责由 `hasAdvertisedInputDialectViolation`（同文件 :578、:623 调用点）承担。
  - `函数：presentAdvertisedInput`（:215）：按 `budgetBytes` 记忆化（`Const：compacted` WeakMap :212，同 schema 只压缩一次）；经 `src/contracts/advertisedTool.ts 函数：advertiseToolInput 偏移：+0`（:90，模块内私有 `函数：presentInput` :71 调 `presentAdvertisedInput`）供两路消费：digest 投影（`src/contracts/catalog/catalogIdentity.ts 函数：presentToolCatalog 偏移：+0`，:79 → `advertiseTool` :145）与注册改写（`src/server/EvidenceMcpServerCore.ts` 私有 `函数：presentInput` :495，`~standard.jsonSchema.input` 投影后经 `advertiseToolInput`）。
- `src/contracts/advertisedTool.ts`（**7.0.0 新增**，168 行）：把「一份 canonical 契约 → 一种广告形态」收成一个模块。`Type：AdvertisedToolPresentation`（:28）= `{ input: { budgetBytes }, output: … | undefined | RecordedOutputAdvertisement }`；`Type：RecordedOutputAdvertisement`（:16）带 `recordedTools: ReadonlySet<string>`（构建期录制过的工具名单，deferred 路径用它决定能否直接发录制广告）；`函数：advertiseToolInput`（:90）、`函数：advertiseToolOutput`（:111，`compactedOutput` WeakMap :105 记忆化）、`函数：advertiseTool`（:145，一次处理 description/input/output 三件）。`src/contracts/mcpSchemaPresentation.ts`（**新增**，79 行）是 profile 词汇表：`Const：COMPACT_INPUT_SCHEMA_BUDGET_BYTES`（:13）、`Const：COMPACT_INPUT_SCHEMA_PRESENTATION`（:21）、`Const：COMPACT_OUTPUT_SCHEMA_BUDGET_BYTES`（:34 = `4 * 1024`，注释给出实测依据：「4 KiB bounds the output advertisement to ~276 KiB and the complete `tools/list` response to ~577 KiB, leaving margin under the one-megabyte frame reported in #2512」）、`Const：MCP_OUTPUT_SCHEMA_PROFILES`（:37 = `["off","compact"]`）、`函数：resolveMcpOutputSchemaProfile`（:48，默认 `"off"`，注释「complete output schemas were about 92% of `tools/list`」）、`Const：COMPACT_OUTPUT_SCHEMA_PRESENTATION`（:53）、`函数：advertisedToolPresentation`（:58）、私有 `函数：advertisedOutputPresentation`（:67，`"recorded"` 分支产 `RecordedOutputAdvertisement`）。
- `src/contracts/inputSchemaPresentation.ts`（516 行）：`函数：presentInputJsonSchema 偏移：+0`（:504）：先 `presentDiscriminatedRoot 偏移：+0`（:398，把判别式根 union 折叠成人类可读形态），再建 `JsonSchemaReferences` 引用索引、`describeSchema 偏移：+0`（:50，按调用方传入的 `PropertyDescriber` 补属性描述）；根对象联的摊平在 `flattenRootObjectUnion 偏移：+0`（:282）。调用方为 `toolSchemaMetadata.ts`（grep 实测 `presentInputJsonSchema` 的非测试引用者只有该文件）。
- `src/contracts/jsonSchemaKeywords.ts`（175 行）：集合常量 `Const：schemaMaps`（:2）/`Const：schemaArrays`（:10 = `allOf/anyOf/oneOf/prefixItems`）/`Const：schemaChildren`（:11）/`Const：schemaLiteralValues`（:127）+ 遍历器 `函数：schemaSubschemas`（:27）、`函数：mapSchemaChildren`（:99）、`函数：schemaPointerSteps`（:146）——「哪里嵌着子 schema、哪里是实例字面量值」的方言词汇表，被 `compactInputSchema.ts` 与 `jsonSchemaReferences.ts` 共同 import，是遍历 JSON Schema 树时的**唯一切片规则来源**。
- `src/contracts/jsonSchemaReferences.ts`（323 行）：`Dialect`（:10，`"draft-07" | "draft-2020-12"`，私有类型）+ `Class：JsonSchemaReferences`（:109）：先索引 `$id`/`$defs` 再解析本地引用（注释 :144「Index resources before consumers resolve anything, so later duplicate IDs …」），私有 `dialectOf`（:39）按 `$schema` 关键字判定方言、默认 `draft-2020-12`。它是压缩前「引用展开/保留」的机制层。
- `src/contracts/enhancedInputs.ts`（138 行）：`Const：enhancedInputSchemas`（:23）一张「名字 → zod 输入 schema」的表（`trace_native_values`、`inspect_native_dispatch_metadata`、`get_objc_classes`、`get_objc_protocols`、`batch_decompile`、`analyze_function` 等 18 项），注释「Input schemas shared by MCP registration and enhanced application dispatch」——enhanced 家族把输入形状放这里复用；`Type：EnhancedToolName`（:138）收名；`Const：MAX_ENHANCED_RECORDS`（:14）= 20 000。注意注释（:97）里的一条边界：「Provider input excludes delivery detail, which belongs to the MCP tool contract.」——即同一工具在 CLI/provider 边界与 MCP 广告边界上的输入 schema 是两份，投递选项不污染 provider 协议。
- `src/contracts/analysisDetail.ts`（36 行）：三个交付档位符号。`Const：analysisDetailSchema`（:6）默认省略（省略 = complete Evidence 装得下就内联，装不下转 retained summary，.describe 里写明 32768 字节预算与恢复路径）；`Const：analysisDetailSummaryDefaultSchema`（:18）默认 `"summary"`（注释给出理由：完整 native dossier 可达数 MB value-flow 与 references，token 预算上默认从简，翻页走 `normalized_result.parent_evidence_id` + `inspect_analysis_view`）；`函数：analysisDetailOutputSchemaOf`（:30）把「complete Evidence ∪ summary 视图」包成输出 schema。

### 3.3 REA_MCP_OUTPUT_SCHEMA_PROFILE 的上下行

- 配置定义在 contracts 层之外：`src/config/mcpOutputSchemaProfile.ts Const：mcpOutputSchemaProfileSchema`（`z.enum(["full","off"])`）与 `函数：parseMcpOutputSchemaProfile`；`src/config/mcpOutputSchemaProfile.ts Const：profileConstraint 偏移：+1`（第 14 行的匿名字符串常量）写明 off 语义（原文为英文，此处中译）：「tools/list 省略 output schemas，但 REA 仍按 canonical 契约校验每个成功结果并返回完整 structured content」——**off 只改广告形态，不改服务端校验**。观察。
- 往上（启动路径）：`src/main.ts 函数：run 偏移：+0`（:101）的 deferred 快速启动分支（:121-127）不读输出 profile——`Const：recordedOutputCatalog = true`（src/main.ts:115，注释「The deferred server serves build-recorded output advertisements for both profiles (omitted, or compact when recorded at build time).」）+ `RECORDED_MCP_CATALOG_SHA256` 存在（`src/recordedMcpCatalog.ts:34`，构建期注入）+ 非 http / 无 hopper / 非 hot-cold 分级目录 / 无自定义依赖时走 `runDeferred`（:130），否则 `runEager`（:132）；两种输出 profile 的广告都取自构建期录制 catalog。观察。
- 往下（服务路径）：`src/server/createServer.ts 函数：outputSchemaProfile 偏移：+0`（:649）解析环境得 profile，:170 传入 `EvidenceMcpServer` 构造；`src/server/EvidenceMcpServerCore.ts` ctor :350-374 组装 `this.presentation = advertisedToolPresentation(outputSchemaProfile, compactPresentation, recordedTools)`（:370-374）；出网报文层在 `src/server/EvidenceMcpServerCore.ts:598-603` 的 `connect` 里包 `ErrorEvidenceTransport`（:609 传 `this.presentation.output`），tools/list 时 `presentOutputSchemasForToolsList`（:207）调 `advertiseToolOutput` 省略或压缩输出 schema；注册层在 `EvidenceMcpServerCore` 的 `registerTool`（:404-411）用 `omitAdvertisedOutputJsonSchema` 省略带对象根的输出 schema；输入 schema 则用 `compactPresentation` 在注册前改写（`presentInput` :495，观察）。
- 姊妹开关：`REA_MCP_INPUT_SCHEMA_PROFILE`（唯一预算 `src/contracts/mcpSchemaPresentation.ts Const：COMPACT_INPUT_SCHEMA_BUDGET_BYTES 偏移：+0` = `ADVERTISED_INPUT_SCHEMA_MAX_BYTES`（`src/contracts/advertisedDialect.ts:106`，5 000 字节）），`src/server/createServer.ts 函数：selectCompactInputSchemaPresentation 偏移：+0`（:660）消费——注释「Only `compact` remains; the setting is still parsed so a removed value fails closed.」（:659），解析后恒返 `COMPACT_INPUT_SCHEMA_PRESENTATION`；输出侧 `off`/`compact` 两种 profile 的目录身份由 `src/contracts/catalog/catalogIdentity.ts 函数：createCatalogDigestProfiles 偏移：+0`（:178，构建期身份「share schema conversion across both output profiles」）逐一预计算——7.0.0 里它只被 `scripts/record-catalog-digests.mjs`（录制进 `recordedCatalogDigests.ts`）与 `tests/boundary/mcp/serverIdentity.test.ts` 引用，生产代码走惰性 `createCatalogIdentity` + 录制表回退。观察。
- server 侧身份比对：`src/process/ServerIdentity.ts` :99-101 把客户端上报的 `input.expected.catalog_digest` 与本地 `catalog.digests.combined_sha256` 比较，不一致 push `catalog_digest_mismatch` 原因——profile 选错的服务器会在握手时被判不对齐，这是「catalog 真值」的第二道闸。观察。

## 4 错误契约

- `src/domain/analysisErrorProjectionSchema.ts Const：analysisErrorProjectionSchema 偏移：+0`（:126，`projectedErrors as unknown as z.ZodType<AnalysisErrorProjection>`）：`const projectedErrors = z.discriminatedUnion("code", …)`（:53），22 个 `generic(…)` 系分支（19 个内联 + 3 个具名导出包装 `analysisInputErrorProjectionSchema`/`analysisResourceErrorProjectionSchema`/`evidenceIntegrityErrorProjectionSchema`）+ 1 个带结构化 `details` 的 `artifact_integrity_mismatch` 分支（:62-104，`z.union` 三形态：sha256 对 / md5 对（`algorithm: z.literal("md5")`）/ crc32 对（`dfu-crc32 | crc32`），各自 `catchall(jsonValueSchema)`）。每个分支共享非导出 `Const：common`（:25：`category` 十值枚举（:7-18）、`message`、`retryable`、`retry_class`（optional）、`remediation`、可选 `recovery`——schema 来自同目录 `analysisErrorRecovery.js`）。
- 与 domain 的 tagged error 对应关系：文件尾 `as unknown as z.ZodType<AnalysisErrorProjection>`（偏移 +81）把 schema 类型**强制锚定**到 `src/domain/analysisErrorProjection.ts` 的 `AnalysisErrorProjection`。[推导] 这是单向的「schema ⊆ 域类型」断言：域类型新增 code 而 schema 未补，编译期即红；反向（schema 有、类型无）由同一断言的 `unknown as` 转换掩盖，只能靠测试兜底（本轮未读对应测试，见缺口）。domain 侧的映射函数群（如 reason→code 表）在 `src/domain/analysisErrorProjection.ts` 内（观测到 `函数：projectError` 类出口与 `Record<BrowserObservationError["reason"], AnalysisErrorProjection["code"]>` 映射表存在）。
- CLI 外壳：`Const：analysisCliErrorEnvelopeSchema`（偏移 +85~+105）用 `superRefine` 把「CLI label + 输入诊断」拆掉后，剩余部分必须能通过 canonical 投影 schema——即 CLI 错误信封**内嵌而非替代** MCP 错误形态，注释「Stable discriminated schema shared by every CLI and MCP error surface」。
- 文档投影：`Const：analysisErrorJsonSchema`（偏移 +112）= `z.toJSONSchema(analysisErrorProjectionSchema)`，供生成的 API 文档与客户端。
- 「SDK 转换后按声明方言校验」的证据有四处：①`src/contracts/toolSchemaMetadata.ts` 的 `~standard.jsonSchema` 转换显式钉 `target: "draft-2020-12"`；②`src/contracts/jsonSchemaReferences.ts` 携带 `Dialect` 类型并按 `$schema` 判定 draft-07/draft-2020-12；③`src/contracts/compactInputSchema.ts` 文件头与 `inlineWithinBudget` 注释记录真实客户端（Kimi/Gemini）兼容行为、并声明「the compact catalog test fails if a tool would advertise this presentation」；④**测试侧真的把 SDK 产物喂给方言校验器**——`src/contracts/canonicalBase64Metadata.test.ts` 把 input/output 投影分别交给 `Ajv2020`（draft-2020-12）与 `Ajv`（draft-07）`compile()`，再用三个样例把 Ajv 判定与 `safeParse` 判定逐例对齐；`src/contracts/tupleSchemaParity.test.ts`、`src/contracts/javascriptRouteDeliveryContracts.test.ts`、`src/contracts/toolSchemaMetadata.test.ts` 等 12 个 contracts 测试直接断言 `ajv.validateSchema(projected) === true`（官方 meta-schema 校验），`tests/boundary/mcp/` 下另有 20+ 个 MCP 边界测试对注册产物跑同一校验。观察（`grep -rn "validateSchema(" src/ tests/ --include="*.ts" | wc -l` 实测 111 处；`src/contracts/`（含测试）里 `"draft-2020-12"` 出现 40 次、`"draft-07"` 41 次）。→ 该条要求已被实现闭合，不再列为缺口。

## 5 示例与 advertised inputs：会不会带出敏感值/真实路径

- 示例来源一：契约文件内联 `examples` 字段（如 §1.2 的 `{ path: "/artifacts/app.apk" }`）。观察：apkSignature 与 `TOOL_EXAMPLE_OVERRIDES` 中出现的均为 `/artifacts/firmware.bin`、`0x1000`、`"main"` 这类**合成占位路径/地址**（`src/contracts/toolContractExamples.ts Const：TOOL_EXAMPLE_OVERRIDES` 前 30 行实测），未见用户真实绝对路径或凭证形态字面值。
- 示例来源二：`函数：examplesFor`（`src/contracts/toolContractHelpers.ts` 偏移 +7~+16）：把 `TOOL_EXAMPLE_OVERRIDES[name] ?? {}` 过一遍 `inputSchema.parse`（**校验后才成为示例**），再包一层 `exampleInputSchema` 归一为 JSON 值——示例与 schema 的一致性在构造点就被 zod 锁住。
- 广告压缩与脱敏改写：`src/contracts/advertisedInputExamples.ts 函数：advertisedInputExamples`——遍历契约 examples，把内嵌的**完整 Evidence 记录**（能被 domain `evidenceSchema.safeParse` 通过且带 `evidence_id`/`normalized_result` 的对象）替换为同会话保留引用 `{ kind: "retained-evidence", evidence_id }`；若替换后不再能通过 input schema（只接受 inline Evidence 的工具），该示例**退出广告**但保留在契约与可执行测试里。文件头注释解释了动机：宿主每轮把 input schema 全量转发给模型，内嵌完整 Evidence 会重复上轮结果的字节。→ [推导] 该机制客观上防止了「示例携带整段目标内容/Evidence 文本进目录」；去重靠 `JSON.stringify` 作键（观察）。调用方：`toolSchemaMetadata.ts`（grep 实测唯一非测试消费者）。
- `src/contracts/investigationExamples.ts`：在**模块加载期**真实调用 `parseFunctionEvidence`/`compareFunctions`/`parseProcessCapture` 构建 `Const：FUNCTION_COMPARISON_EVIDENCE` 等示例 Evidence（偏移 +11~+40），失败即 `throw`（fail-closed，注释「Canonical examples for contracts whose required inputs have no defaults」在 `toolContractExamples.ts`）；其输入是 `functionComparisonExample.js` 等 domain 级合成样例。观察：这些示例最终经 `advertisedInputExamples` 的引用替换再进广告。
- 目标内容标记与示例无关但同属交付安全：`src/contracts/toolEffects.ts Const：TARGET_CONTENT_FREE_TOOLS`（:136）只豁免 **7 个**审计过的工具（`inspect_analysis_settings`、`update_analysis_settings`、`export_evidence_bundle`、`search_guidance`、`read_guidance_section`、`guided_workflows`、`record_unknown`；文件头注释点名 `close_binary`/`binary_session`/`adb`/`apktool` 探针刻意不在其列），`函数：toolReturnsTargetContent`（:151，`!TARGET_CONTENT_FREE_TOOLS.has(name)`）对未知名字一律返回 true——「未审计的新工具默认带 untrusted 标记」，与示例机制构成两道独立防线。观察。

## 6 双适配器共用：CLI 侧消费点

7.0.0 的 CLI 消费形状整体换血：旧篇点名的 `analysisProviderSelectorSchema`（已回 `src/domain/providerSelection.ts`，CLI 不再直接 import）、`swiftSymbolsSchema`/`managedMembersInputSchema`/`matchNativeFunctionsInputSchema`/`sessionToolSchemas`/`FRIDA_KEEPALIVE_INTERVAL_DESCRIPTION`/`isValidFridaRemoteAddress`/`compareSourceToBundleCliInputSchema` 这些 import **全部从 `src/cli/` 消失**（grep 实测 0 命中）。现行形状是**每个命令文件整表 import 契约数组**——`grep -rln "from \"../contracts/" src/cli/*.ts` 实测 **81 个**非测试 CLI 文件直接消费契约，抽样：

- 各域命令文件 import 域契约数组：`src/cli/adbCommands.ts`（`ADB_TOOL_CONTRACTS`，来自 `src/contracts/adb/adbToolContracts.ts`）、`src/cli/apktoolCommands.ts`（`APKTOOL_TOOL_CONTRACTS`）、`src/cli/artifactCommands.ts`（`ARTIFACT_TOOL_CONTRACTS` + `OPEN_BINARY_TOOL_CONTRACT`，来自 `src/contracts/openBinaryToolContract.ts`）、`src/cli/coreBinaryCommands.ts`（`OFFICIAL_TOOL_CONTRACTS` + `ENHANCED_TOOL_CONTRACTS` + `JAVASCRIPT_APPLICATION_CONTRACT`）、`src/cli/binaryDiagnosticsCommands.ts`（`BINARY_DIAGNOSTICS_TOOL_CONTRACTS`）……契约数组 → CLI 命令的派生规则在 `src/contracts/cliCommandNames.ts 函数：cliCommandFor 偏移：+0`（:12，契约名 kebab-case → 命令 id）与 `Const：CLI_COMMANDS`（:17，冻结表）；`src/cli/contractCliSchemaProjection.ts` import 同一 `cliCommandFor` 做 schema→CLI 旗标投影（细节归 10 篇）。
- 家族维度参与 CLI 组装：`src/cli/cliCommandRegistrations.ts` :4 import `TOOL_FAMILY_IDS`/`isToolFamilyId`（见 §8.3，`Const：CLI_REGISTRATION_ORDER` 按族摊开）。
- 错误信封共用：`src/cli/analysisEvidenceDelivery.ts` import `splitCliErrorEnvelope`（`src/contracts/errorSchemas.ts`）——CLI 错误输出复用 §4 的 canonical 投影。
- `src/cli/analysisViewCommands.ts` :10 import `sessionToolSchemas`（`src/contracts/sessionToolSchemas.ts`）——保留了一个直接的输入 schema 复用点。

MCP 侧消费即 §2 的 `toolContractEntry(name)` + `registerTool`。CLI option 如何从 schema 生成旗标，细节归 10 篇。

## 7 契约与 provider 的绑定关系（依赖方向核查）

- grep 证据：`src/contracts/`（排除 `*.test.ts`）内 `from "../providers`、`from "../ghidra`、`from "../hopper`、`from "../ida`、`from "../jeb"` **零命中**（本轮实测）。契约层 import 的上游只有 `../domain/*` 与同目录兄弟文件（如 `apkSignatureToolContracts.ts` 的三行 domain import）。
- 契约对 provider 的全部感知是**字符串标签**：`kind: "artifact-provider"` 等 `TOOL_KINDS` 成员，以及 description 文本里对 provider 行为（Ghidra ephemeral DB、Hopper 1024 UTF-16 符号上限等）的如实描述。`outputSchema` 侧用 `providerCapability`（`toolOutputSchemaPrimitives.ts` 的判别联合）表达「能力是否可用」的事实形状，仍是纯数据声明。
- 反方向（provider 适配器 import contracts）大量存在：`src/native/NativeMacOSProvider.ts` :66（`type NativeMacOSToolName`）、`src/dotnet/ManagedStaticProvider.ts` :22（`managedToolContracts` 一组类型）、`src/ida/IdaInput.ts` :1（`toolContractEntry`）均引用契约——符合 `domain ← contracts ← provider ← …` inward 依赖。观察。

## 8 工具家族（family 维度）：7.0.0 新增的发布裁剪粒度

### 8.1 词汇表与设计动机

`src/contracts/toolFamilyIds.ts`（53 行）刻意**不含任何契约 schema**：

- 文件头注释（:2-6）说明动机：`TOOL_FAMILY_IDS` 与契约定义分离，好让**启动期配置校验 `REA_MCP_TOOL_FAMILIES` 不必加载 canonical schema 图**（deferred MCP 运行时刻意避免加载整个 schema 图）。
- `Const：TOOL_FAMILY_IDS`（:8）——**19 个可选集 id**，目录序：`direct, enhanced, native, artifact, managed, firmware, uefi, android, pcap, flutter, frida, apktool, jeb, adb, browser, electron, javascript-runtime, application, session`。
- `Type：ToolFamilyId`（:30）= `(typeof TOOL_FAMILY_IDS)[number]`。
- `函数：isToolFamilyId`（:33）：`(value): value is ToolFamilyId => (TOOL_FAMILY_IDS as readonly string[]).includes(value)`。
- `函数：isToolFamilyAdvertised`（:37）：`(selection, family) => selection === undefined || (family !== undefined && selection.has(family))`，注释「An absent selection advertises every tool. A selected scope admits known families only.」——**未选即全量广告**是默认，选中后只认已知族。
- `函数：registerToolFamilies`（:49）：`(registrars: { readonly [Id in ToolFamilyId]: () => void }) => { for (const id of TOOL_FAMILY_IDS) registrars[id](); }`，注释「Invoke one registrar per published family, in `TOOL_FAMILY_IDS` order. Both CLI and MCP pass a complete map; a new id fails those call sites.」——**新增 family id 会立刻让 CLI/MCP 的完整 map 编译期报错**（fail-closed）。

### 8.2 家族定义：一份契约恰属一族

`src/contracts/toolFamilies.ts`（185 行）：

- `Type：ToolFamilyDefinition`（:5）＝ `{ id; surface: string; contracts: readonly contracts[] }`——`surface` 是 `kind` 值（如 `native-provider`、`artifact-provider`），`contracts` 是该族发布的契约组。
- `Const：TOOL_FAMILY_DEFINITIONS`（:16），注释「Complete ordered tool-family inventory. Every contract in `TOOL_CONTRACTS` belongs to exactly one family; runtime advertising scopes and the product catalog both derive from this single grouping.」。**19 族、一族一条**，`surface` 与 `kind` 重合（`direct→official-proxy`、`enhanced→enhanced`、`native→native-provider`、`artifact→artifact-provider`、`managed→managed`、`firmware→firmware-provider`、`uefi→firmware-provider`、`android→android-provider`、`pcap→pcap-provider`、`flutter→flutter-provider`、`frida→instrumentation-provider`、`apktool→apktool-provider`、`jeb→jeb-provider`、`adb→adb-provider`、`browser→browser-provider`、`electron→electron-provider`、`javascript-runtime→runtime-provider`、`application→application-workflow`、`session→session`）。
- 从 `TOOL_FAMILY_DEFINITIONS` 建反向索引：`函数：toolFamilyId`（:170，`(name: string): ToolFamilyId | undefined`，内部 `familyByTool` Map）与 `函数：contractsForToolFamilies`（:177，`(selection) => selection === undefined ? TOOL_CONTRACTS : TOOL_CONTRACTS.filter(({name}) => { const family = toolFamilyId(name); return family !== undefined && selection.has(family); })`）——**裁剪即 `TOOL_CONTRACTS.filter`**，未选时直通全量。

### 8.3 消费点（grep 实测）

- **CLI**：`src/cli/cliCommandRegistrations.ts` import `ToolFamilyId`（:3）；`Const：CLI_FAMILY_REGISTRATIONS`（:328）类型为 `{ readonly [Family in "setup" | ToolFamilyId]: readonly CliCommandRegistrationId[] }`，每条族一个注册 id 列表（如 `native: ["reverseEngineering", "cutter", "utility", "binaryDiagnostics"]`、`artifact: [wasm, apkSignature, capture, signal, evm, desktopApplication, releaseExposure, go, il2cpp, labview, model, gpu, rust, pythonPyc, baml, protobufDescriptors, managedFeatureInventory, debPackage, nugetNupkg, vsixPackage, ociImageLayout, yara, erlang, v8CodeCache, mavenGradleMetadata, sqlite, artifact]`）；`Const：CLI_REGISTRATION_ORDER`（:409）＝ `["setup" as const, ...TOOL_FAMILY_IDS].flatMap((family) => CLI_FAMILY_REGISTRATIONS[family])`（注释「Registration order: setup, then each family in catalog order.」）。
- **MCP 广告侧**：`src/server/createServer.ts 函数：selectAdvertisedToolFamilies`（:694，内部 `parseMcpToolFamilies(environment.REA_MCP_TOOL_FAMILIES)` :697）解析配置得 `ReadonlySet<string> | undefined`（调用点 :175）；`registerToolFamilies({...})`（:389）传一张 **19-key 完整 registrar map**，每条 `family: () => registerServices({...})`。`src/server/EvidenceMcpServer.ts 函数：advertisesTool`（:65 override）＝ `isToolFamilyAdvertised(this.advertisedToolFamilies, toolFamilyId(name))`，注释（:62-64）「Out-of-scope tools stay registered but disabled: `tools/list` omits them and calls fail with the SDK's disabled-tool error」。`src/server/DeferredEvidenceMcpServer.ts:89` 同用 `isToolFamilyAdvertised(families, catalog.toolFamilies[tool])`（deferred 路径直接读录制目录的族字段）。
- **配置**：`src/config/mcpToolFamilies.ts` `toolFamiliesConstraint`（:13）＋ `toolFamilyIdSchema = z.enum(TOOL_FAMILY_IDS)`（:17）＋ `函数：parseMcpToolFamilies = optionalSettingParser("REA_MCP_TOOL_FAMILIES", …)`（:40）；`src/config/environment.ts:53` `REA_MCP_TOOL_FAMILIES`；`src/config/parseConfig.ts:130-132` 映射入 `config.value.mcpToolFamilies`。
- **指令注入**：`src/server/serverInstructions.ts 函数：serverInstructions`（:24）`(hasSession, advertisesTool)` 按 `advertisesTool("analyze_function")` 是否成立条件追加 `FUNCTION_DOSSIER_INSTRUCTIONS`。
- **指令与 catalog**：`src/contracts/promptToolFamilyScope.ts`（31 行）`promptsForToolFamilies(selection, contracts)`（:16）用 `isToolFamilyAdvertised(selection, toolFamilyId(tool))` 保留「必需工具全广告」的契约；`src/contracts/catalog/catalogIdentity.ts:253` `contracts: contractsForToolFamilies(advertisedToolFamilies)`。
- **能力声明**：`src/contracts/toolContractTypes.ts` 的 `ToolFamilyMeta`（`REA_MCP_META_KEY = "io.github.morluto/rea"`）在每条 `tools/list` 项上广告 `{ family }`，供懒索引客户端无名字启发式分组。

### 8.4 契约目录 → 工具名 → 所属 family 表

7.0.0 新增/改组的契约目录及其归属（由 `TOOL_FAMILY_DEFINITIONS` 的 contracts 数组逐条核对）：

| 契约目录/文件 | 工具名（抽查） | 所属 family |
|---|---|---|
| `uefi/uefiToolContracts.ts` | `inspect_uefi_firmware` / `extract_uefi_firmware` / `inspect_uefi_nvram` | `uefi` |
| `v8/v8CodeCacheToolContracts.ts` | `inspect_v8_code_cache` | `artifact` |
| `vsix/vsixPackageToolContracts.ts` | `inspect_vsix_package` | `artifact` |
| `yara/yaraToolContracts.ts` | `inspect_yara_matches` | `artifact` |
| `oci/ociImageLayoutToolContracts.ts` | `inspect_oci_image_layout` | `artifact` |
| `nuget/nupkgToolContracts.ts` | `inspect_nuget_nupkg` | `artifact` |
| `labview/labviewToolContracts.ts` | `inspect_labview_artifact` | `artifact` |
| `deb/debPackageToolContracts.ts` | `inspect_deb_package` | `artifact` |
| `java/mavenGradleMetadataToolContracts.ts` | `inspect_maven_gradle_metadata` | `artifact` |
| `managed/bamlToolContracts.ts` | `inspect_baml` | `managed` |
| `managed/protobufDescriptorToolContracts.ts` | `recover_protobuf_descriptors` | `managed` |
| `managed/managedFeatureInventoryToolContracts.ts` | `inventory_managed_features` | `managed` |
| `managed/managedToolContracts.ts` | `inspect_managed_artifact` / `inspect_managed_members` / `inspect_managed_native_boundaries` | `managed` |
| `managed/managedWorkflowToolContracts.ts` | `compare_managed_members` / `import_managed_reconstruction` / `project_managed_application_graph` / `verify_managed_native_boundaries` | `managed` |
| `native/binaryDiagnosticsToolContracts.ts` | `inspect_binary_*`（`inspect_binary_hardening`、`inspect_binary_layout`、`inspect_apple_ips`、`inspect_devicetree`、`inspect_elf_debug_link`、`inspect_macho_function_starts` 等 29 个一诊断一工具） | `native` |
| `native/nativeToolContracts.ts` | `inspect_macho` / `inspect_plist` / `inspect_signature` / `list_architectures` / `observe_native_calls` / `observe_native_ui` / `capture_native_ui_scenario` / `sample_windows_process` / `demangle_swift` | `native` |
| `javascript/electronToolContracts.ts` | `inspect_electron_fuses` / `inspect_electron_page` / `list_electron_targets` / `capture_electron_scenario` / `reconcile_javascript_runtime` | `electron` |
| `javascript/javascriptRuntimeObservationToolContracts.ts` | `list_javascript_runtime_targets` / `observe_javascript_runtime` | `javascript-runtime` |
| `javascript/javascriptRecoveryToolContracts.ts` | `recover_javascript_sources` | `application` |
| `catalog/`（5 文件，新增目录） | 不含契约：`catalogIdentity.ts`、`catalogDiscovery.ts`、`defaultCatalogIdentity.ts`、`mcpDoctorCatalog.ts`、`recordedCatalogDigests.ts`——按族裁剪后的目录身份层（§2.2 与 §8.3） | — |

观察：`native` 族在一份 `TOOL_FAMILY_DEFINITIONS.contracts` 里是显式数组 `[NATIVE, BINARY_DIAGNOSTICS, CUTTER, REVERSE_ENGINEERING, GDB, RIZIN_DEBUG]`（6 个契约组），`artifact` 族是最大数组（约 24 组）；这解释了为什么 family 数（19）与 `TOOL_KINDS` 数（17）不同——`kind` 描述适配器实现方，family 描述**发布裁剪单位**，一个 family 可横跨多个 kind。

## 边界与失败模式

| 边界 | 行为 | 静默出错的方式 | 锚点 |
|---|---|---|---|
| 契约 effects 来源 | 7.0.0 不再有全局审计表：每个契约站点显式传 `audit` 给 `toolContractMetadata(name, audit)` | 旧「缺审计即抛」的 import 期崩不再存在；漏传/错传由 TypeScript 的 `EffectAudit` 类型与注释契约约束 | `src/contracts/toolEffects.ts 函数：toolContractMetadata 偏移：+0` |
| `sessionEffects` 推导 | `toolContractMetadata` 里 `"session" in audit ? audit.session : audit` | 传单一 `ToolEffects` 时 session/global 同形，不会误判 | `src/contracts/toolEffects.ts 函数：toolContractMetadata 偏移：+1` |
| 官方输出 schema 表缺名 | `requireOutputSchema` 抛 | 同上，import 期失败 | `src/contracts/toolOutputSchemaPrimitives.ts 函数：requireOutputSchema` |
| 重名契约 | `TOOL_CONTRACTS_BY_NAME` 由 `new Map(TOOL_CONTRACTS.map(...))` 构建：重名时**后者覆盖前者**，`toolContract` 解析到数组最后一项 | 同名前一份契约的 schema 被静默忽略；旧版 `find` 是「首项胜出」，方向相反（未见生产侧显式去重守卫） | `src/contracts/toolContracts.ts 函数：toolContract 偏移：+5~+9` |
| profile=off 被误读为「不校验」 | off 只省广告；服务端仍按契约校验 | 若未来有人拿 `tools/list` 输出形态推断校验强度会得出假结论 | `src/config/mcpOutputSchemaProfile.ts Const：mcpOutputSchemaProfileSchema 偏移：+7~+14` |
| compact 压缩破坏语义 | 五级降级 + `hasAdvertisedInputDialectViolation` 方言闸 + 引用感知遍历（`jsonSchemaReferences.ts` 注释：先索引后解析，后到重复 `$id` 不被误用） | 客户端（Kimi/Gemini/Moonshot/Ark）形状兼容靠测试锁，新客户端行为不在保证内 | `src/contracts/compactInputSchema.ts 函数：compactAdvertisedInputSchema 偏移：+1~+26` |
| 示例内嵌整段 Evidence | 广告层替换为 retained 引用；替换不过校验则该例退出广告 | 契约测试里仍有 inline 例；只看广告看不到完整输入形状 | `src/contracts/advertisedInputExamples.ts 函数：advertisedInputExamples 偏移：+12~+20` |
| 未审计新工具 | `toolReturnsTargetContent` 默认 true（保守） | 无：默认即安全；豁免需显式加入集合 | `src/contracts/toolEffects.ts 函数：toolReturnsTargetContent 偏移：+1` |
| catalog digest 漂移 | `serverIdentity` 比对 `catalog_digest_mismatch`；`mcpDoctor`/`recordedMcpCatalog` 用构建期录制 sha 判进程是否过期 | 录制 digest 缺失（`RECORDED_MCP_CATALOG_SHA256` 可为 undefined）时 deferred 路径自动退回 eager | `src/main.ts 函数：run 偏移：+11~+13` |

## 问题清单

- **P1**（影响正确性/信任，应尽快核实）
  - P1-1：契约名唯一性是否有装配期守卫？7.0.0 的 `toolContract` 走 `TOOL_CONTRACTS_BY_NAME.get(name)?.contract`（`src/contracts/toolContracts.ts 函数：toolContract 偏移：+5`），该 Map 由 `new Map(TOOL_CONTRACTS.map((contract, index) => [contract.name, { contract, index }]))`（:156-158）构建——**重名时后者静默覆盖前者**（旧版 `find` 是首项胜出，方向相反），前一份契约的 schema 与 `index` 从此不可达。需读 `tupleSchemaParity.test.ts` 与 catalog 测试确认是否已锁名字唯一，若无守卫则补一个「名字集合大小 == 数组长度」断言是廉价修法。
- **P2**（设计缺口/文档-代码落差）
  - P2-1（复核后撤回）：AGENTS.md 要求 schema「validated after SDK conversion against their declared dialect and actual clients」。初稿把它记成「未见独立的 dialect meta-validation 步骤」，实测不成立：`src/contracts/bytecodeDeliveryContracts.test.ts`、`javascriptRouteDeliveryContracts.test.ts`、`tupleSchemaParity.test.ts`、`toolInputReferences.test.ts` 均以 `ajv.validateSchema(...)` 对投影产物做官方 meta-schema 断言，`canonicalBase64Metadata.test.ts` 进一步按 `target` 分别用 `Ajv2020`/`Ajv` 编译并把判定与 Zod 逐例对齐（见 §3 证据④）。锚点：`src/contracts/toolSchemaMetadata.ts 函数：toolOutputSchemaWithMetadata`、`src/contracts/compactJsonSchema.ts 函数：inlineWithinBudget 偏移：+0`。残余可议项只有一个：meta-schema 断言集中在若干代表性契约的测试里，而非对全量 catalog 逐工具遍历——是否需要「全量遍历」属产品取舍，不是实现缺失。
  - P2-2：`src/domain/analysisErrorProjectionSchema.ts:126` 的 `as unknown as z.ZodType<AnalysisErrorProjection>` 是断言不是校验；「schema 覆盖全部域 code」若靠测试维持，应点名该测试。锚点：`src/domain/analysisErrorProjectionSchema.ts Const：analysisErrorProjectionSchema 偏移：+0`。
  - P2-3：`examplesFor` 对无 override 的工具用 `{}` parse 输入 schema——凡是**必填字段**的官方工具，这条 `{}` 路径只有在 schema 有默认值时才不抛；重名/漏 override 会 import 期抛，属正确 fail-closed，但把「示例库完整性」变成启动依赖。锚点：`src/contracts/toolContractHelpers.ts 函数：examplesFor 偏移：+3~+5`。
- **P3**（卫生/口径）
  - P3-1：`apkSignature/` 只有 1 个文件却单开目录，与 `jeb/`、`adb/` 等多文件目录不同粒度；注释已自解释（「Keep the public catalog in its existing order」），接受现状即可。
  - P3-2：`TOOL_CONTRACTS` 的 59 组分组顺序（`Const：CATALOG_CONTRACT_GROUPS`）与 `TOOL_KINDS` 顺序无对应关系，纯历史排布；现已有注释「Canonical contract-array owners in public catalog order. Each public contract belongs to exactly one of these groups.」，身份由 `sortByName` 保证——读者误读风险已由注释兜住，接受现状。锚点：`src/contracts/toolContracts.ts Const：CATALOG_CONTRACT_GROUPS 偏移：+0`。
- **待拍板**
  - D-1：deferred 快速启动条件（`src/main.ts 函数：run 偏移：+20~+29`）= 存在构建期注入的 `RECORDED_MCP_CATALOG_SHA256` ∧ 非 http transport ∧ 无 hopper 目标 ∧ `recordedOutputCatalog`（:115 恒 `true`，注释「The deferred server serves build-recorded output advertisements for both profiles (omitted, or compact when recorded at build time).」）∧ 非 hot-cold 分级目录 ∧ 未注入自定义 `createServer`/`loadOptionalProviders`。**旧篇记的「仅 full profile 且存在录制 digest」已过时**：7.0.0 两种输出 profile（off/compact）都可走 deferred（off 用默认录制表、compact 取 `RECORDED_CATALOG_DIGEST_PROFILES["compact"]`），条件里已无 profile 分支。剩余问题：7.0.0 删除了 full profile 后这条恒真的 `recordedOutputCatalog = true` 是过渡残留还是防御位？源码未注释原因。

## 已知缺口

1. 未读：`mcpDoctor.ts`/`application/Doctor.ts` 如何用 catalog digest 做运行期体检的细节（已确认入口：`src/mcpDoctor.ts` :611-624 用 `RECORDED_CATALOG_DIGEST_PROFILES[resolvedOutputProfile]` 比对、:643 动态 import `mcpDoctorCatalog.ts`）；`scripts/record-catalog-digests.mjs` 的录制生成流程（只观测了消费点）。
2. 未读：MCP SDK 内部 `tools/list` 响应的组装顺序与 `_meta` 处理——「返回顺序由注册顺序决定」仅为 [假设]，未读 SDK 源码不臆测。
3. 未验证：`tupleSchemaParity.test.ts`、`compactInputSchema.test.ts` 等测试是否恰好锁住了 P1-1（名字唯一）与 P2-2（error schema↔域类型全覆盖）；本轮预算内未读测试正文。
4. 未覆盖：33 个领域子目录中仅逐行读了 `apkSignature/`，`evm/wasm/jeb/catalog/…` 等其余目录只确认了聚合入口与文件名；各 `*Example.ts` 只看了 import 关系，未读内容。
5. 未查证：`REA_MCP_INPUT_SCHEMA_PROFILE` 自定义预算值的解析细节，位于 `src/config/mcpInputSchemaProfile.ts`，本轮只观测其两个导出名。
6. 02 篇 §2 曾记 contracts「22 个子目录 + 82 个根文件」；本次按 `ls`/`find`/`wc -l` 实测修正为 **33 个子目录 + 88 个根级非测试 `.ts`（15,680 行；全目录 145 文件 21,653 行）**，两篇现已一致（差异来源见篇首基线行的 `git diff --name-status` 取证）。

## 源码索引

- `src/contracts/toolContractTypes.ts:ToolContract:52`
- `src/contracts/toolContractTypes.ts:TOOL_KINDS:15`
- `src/server/RequestTrackingMcpServer.ts:ToolAnnotations:8`
- `src/contracts/toolContracts.ts:TOOL_CONTRACTS:146`
- `src/contracts/toolContracts.ts:toolContract:166`
- `src/contracts/apkSignature/apkSignatureToolContracts.ts:INSPECT_APK_SIGNATURE_CONTRACT:13`
- `src/contracts/apkSignature/apkSignatureToolContracts.ts:APK_SIGNATURE_TOOL_CONTRACTS:38`
- `src/contracts/officialToolContracts.ts:official:63`
- `src/contracts/officialToolContracts.ts:OFFICIAL_TOOL_CONTRACTS:89`
- `src/contracts/officialToolContracts.ts:OfficialToolName:431`
- `src/contracts/toolEffects.ts:TARGET_CONTENT_FREE_TOOLS:136`
- `src/contracts/toolEffects.ts:toolReturnsTargetContent:151`
- `src/contracts/toolEffects.ts:toolContractMetadata:159`
- `src/contracts/errorSchemas.ts:analysisErrorProjectionSchema:4`
- `src/contracts/errorSchemas.ts:analysisCliErrorEnvelopeSchema:7`
- `src/contracts/analysisErrorJsonSchema.ts:analysisErrorJsonSchema:6`
- `src/contracts/toolOutputSchemaPrimitives.ts:evidenceResultOf:32`
- `src/contracts/toolOutputSchemaPrimitives.ts:requireOutputSchema:42`
- `src/contracts/toolSchemaMetadata.ts:toolInputSchemaWithMetadata:122`
- `src/contracts/toolSchemaMetadata.ts:advertisedInputJsonSchema:170`
- `src/contracts/toolSchemaMetadata.ts:toolOutputSchemaWithMetadata:195`
- `src/contracts/toolSchemaMetadata.ts:transformAdvertisedInputJsonSchema:282`
- `src/contracts/compactInputSchema.ts:CompactInputSchemaPresentation:30`
- `src/contracts/compactInputSchema.ts:compactAdvertisedInputSchema:134`
- `src/contracts/compactInputSchema.ts:presentAdvertisedInput:215`
- `src/contracts/inputSchemaPresentation.ts:presentInputJsonSchema:504`
- `src/contracts/jsonSchemaKeywords.ts:schemaMaps:2`
- `src/contracts/jsonSchemaReferences.ts:JsonSchemaReferences:109`
- `src/contracts/analysisDetail.ts:analysisDetailSchema:6`
- `src/contracts/analysisDetail.ts:analysisDetailSummaryDefaultSchema:18`
- `src/contracts/analysisDetail.ts:analysisDetailOutputSchemaOf:30`
- `src/contracts/enhancedInputs.ts:enhancedInputSchemas:23`
- `src/contracts/enhancedInputs.ts:EnhancedToolName:138`
- `src/contracts/advertisedInputExamples.ts:advertisedInputExamples:47`
- `src/contracts/toolContractHelpers.ts:examplesFor:28`
- `src/contracts/toolContractExamples.ts:TOOL_EXAMPLE_OVERRIDES:12`
- `src/contracts/investigationExamples.ts:FUNCTION_COMPARISON_EVIDENCE:21`
- `src/contracts/catalog/catalogIdentity.ts:sortByName:112`
- `src/contracts/catalog/catalogIdentity.ts:createToolCatalog:58`
- `src/contracts/catalog/catalogIdentity.ts:presentToolCatalog:79`
- `src/contracts/catalog/catalogIdentity.ts:createCatalogDigests:162`
- `src/contracts/catalog/catalogIdentity.ts:createCatalogIdentity:198`
- `src/contracts/catalog/catalogIdentity.ts:createCatalogIdentity:198`
- `src/config/mcpOutputSchemaProfile.ts:mcpOutputSchemaProfileSchema:10`
- `src/config/mcpOutputSchemaProfile.ts:parseMcpOutputSchemaProfile:15`
- `src/main.ts:run:101`
- `src/server/createServer.ts:outputSchemaProfile:649`
- `src/server/offlineInspectionToolBindings.ts:OFFLINE_INSPECTION_TOOL_BINDINGS:81`
- `src/server/EvidenceMcpServerCore.ts:bindTool:558`
- `src/process/ServerIdentity.ts:createServerIdentity:68`
- `src/domain/providerSelection.ts:analysisProviderSelectorSchema:13`

## 相关篇

- 最小例子走读（apkSignature 链）→ [03 最小例子-一次全路径走读](03-最小例子-一次全路径走读.md)
- 请求到 Evidence 的主链路 → [04 主链路拆解-请求到Evidence](04-主链路拆解-请求到Evidence.md)
- 域层 Evidence 与错误代数（契约输出/错误 schema 的语义来源）→ [06 域层-Evidence与错误代数](06-域层-Evidence与错误代数.md)
- 制品身份与格式声明 → [07 域层-制品身份与格式声明](07-域层-制品身份与格式声明.md)
- 契约的交付与运行期校验 → [09 Server层-MCP适配器](09-Server层-MCP适配器.md)
- CLI 侧 option 生成与契约消费 → [10 CLI 层](10-CLI层-一次性命令适配器.md)
