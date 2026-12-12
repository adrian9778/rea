# 06 · 域层：Evidence 与错误代数

> 版本基线同 [00 §9](00-docs-style-guide.md#9-版本基线)（提交 `ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be`，`rea-agents@7.0.0`）；本篇锚点已于 2026-12-12 按当前工作区源码复核（anchor-check issues: 0）。

> 第四层（`src/domain/`）之证据与失败篇。本篇讲两件事：**一份事实如何被类型系统固化为 Evidence**（身份、三态、封存），以及**一次失败如何被组织成可投影、可组合的错误代数**（tag→code→category、cleanup 并存）。边界澄清：Evidence 的「传输与落盘」在 contracts/CLI 层，本篇只讲域内定义；01 篇已给出域层纯度统计（无 `node:fs`/`child_process`），本篇不重复，只在其上加深机制。

## 0 速览

1. Evidence 的 `evidence_id` 是**语义内容的 SHA-256 摘要**，不是随机号：`src/domain/evidence.ts 函数：computeEvidenceId 偏移：+1` 直接对 `evidenceSemanticContent`（同文件 `函数：evidenceSemanticContent 偏移：+0`）取摘要；`caller_input_path` / `caller_input_paths` / `provider_selection` 在 schema 上标成 `.exactOptional()` 并各自带 `.describe(...)` 说明「不属于语义身份」，subject 侧的 name/local_path 由 `Type：subjectIdentitySchema`（同文件 `Const：subjectIdentitySchema`）限定为 digest/format/architecture。
2. 观察/推导/未知三态**不是散落的字段约定，而是三个正交的类型轴**：`confidence ∈ observed|derived|inferred`（`src/domain/evidence.ts Const：evidenceBaseSchema` 内 `confidence` 枚举）、`relationship_coverage` 的 complete/partial/unknown 判别联合（`src/domain/relationshipCoverage.ts Const：relationshipCoverageSchema`）、残差未知 `ResidualUnknown` 的独立状态机（`src/domain/residualUnknown.ts`）。
3. 错误代数实际形状：**21 个域 `_tag`（另有 provider 自有 tag，如 Hopper 一族）→ 23 个投影 code → 10 个 category**。tag 全集在 `src/domain/analysisErrorBase.ts`（`Const：ANALYSIS_ERROR_TAGS`、`函数：isAnalysisErrorTag 偏移：+0`、provider 侧 `Type：ProviderErrorTag` 与 `函数：providerErrorTag`）；code/category 的对外契约在 `src/domain/analysisErrorProjectionSchema.ts`（`Const：categorySchema` 10 值、discriminated union `projectedErrors` 23 个 code）。映射函数是「8 个特化 tag 走 `switch` 守卫（漏一个分支就 `TypeError`）+ 其余 tag 走 `satisfies` 全覆盖表」：`src/domain/analysisErrorClassification.ts 函数：staticClassification 偏移：+7~+15`、表 `Const：STATIC_ERROR_CLASSIFICATIONS`、入口 `函数：classifyAnalysisError 偏移：+0`。
4. cleanup 失败与主失败**并存于同一个投影**：`code = cleanupIncomplete ? "cleanup_incomplete" : underlyingCode`（`src/domain/analysisErrorProjection.ts 函数：projectError 偏移：+29`），底层 code 不丢失而是进 `details.cleanup.execution_failure`；组合由 `src/domain/analysisErrorCleanup.ts 函数：analysisErrorWithCleanupFailure 偏移：+11`（`AggregateError`）构造。
5. 确定性摘要依赖一整套规范化机制：流式 SHA-256 + RFC 8785 键序（`src/domain/canonicalDigest.ts 函数：emitCanonical 偏移：+41` 用 `Object.keys(value).sort()`），数值精度用「拼写+回写双检」保（`src/domain/exactJsonNumber.ts 函数：isExactJsonNumber 偏移：+4~+7`）。
6. 预算不变量分两类：**有上限的资源**（`src/domain/analysisResourceLimits.ts` 的常量族）与**明确拒绝人为上限的工作流集合**（`src/domain/unboundedWorkflowCollections.test.ts`，无同名生产模块，测试即不变量载体，见 §6）。

## 1 选取判据：src/domain 太大，本篇覆盖什么

`src/domain/` 实测 156,964 行非测试代码（`find`+`wc -l` 口径：全部 `.ts` 排除 `*.test.ts`、`*.fixture.ts`；01 篇与任务口径引用 159,019 行，[推导] 两数差异来自邻近测试文件的取舍口径，不构成事实矛盾，本篇数字以自测为准）。目录结构为 218 个顶层非测试 `.ts` + 28 个主题子目录（`javascript/ native/ managed/ apple/ firmware/ …`；顶层 `.ts` 含测试共 322 个）。逐行读完不现实，本篇的选取判据：

- **点名簇**：任务点名的 `evidence*`、`analysisError*`、`residualUnknown`、`canonical*`、`jsonShape`、资源预算族文件，全部读。
- **闭包簇**：被上述文件的 import 图直接拉进来的小文件（`result.ts`、`digests.ts`、`relationshipCoverage.ts`、`safeJson.ts`、`immutableJson.ts`、`jsonSerialization.ts` 等），读。
- **深读规模**：本篇与 07 篇合计深读约 75 个文件，其中约 40 个自第 1 行读到末行。
- **明确未覆盖**：`javascript/`（最大子目录，`javascriptSemanticAnalysis.ts` 2380 行）、`native/`（`nativeAotPe.ts` 1844 行）、`analysisView/`、`captures/`、`pcap/`、`wasm/`、`evm/` 等 20 余个子目录只有接口级接触；各子目录属于 08~13 篇的候选主题。`[未知]` 未覆盖部分是否存在与本篇结论冲突的约定，只能靠后续篇目回补。

按上述判据聚类，`src/domain/` 的顶层主题簇与本系列的覆盖分配：

| 主题簇 | 代表文件 | 覆盖处 |
|---|---|---|
| 证据与 bundle | `evidence*.ts`、`relationshipCoverage.ts` | 本篇 §2–3 |
| 错误与投影 | `analysisError*.ts`、各 `*Error.ts` | 本篇 §4 |
| 规范化与 JSON | `canonical*.ts`、`json*.ts`、`immutableJson.ts`、`safeJson.ts` | 本篇 §5 |
| 预算与期限 | `analysisResourceLimits.ts`、`browserDeadline.ts`、`artifactExpansionBudget.ts`、`fixedAllowanceRemediation.ts` | 本篇 §6 |
| 制品身份与格式 | `artifact*.ts`、`binary*.ts`、`elf*/pe*/dos*/gamecube*`、`zipPackageFormat.ts` | 07 篇 §1–3 |
| 符号与调用图 | `symbolAnalysis.ts`、`callPath.ts` | 07 篇 §5 |
| 重建与调查记录 | `functionComparison*.ts`、`reconstructionUnknowns.ts`、`reconstructionVerification*.ts`、`reconstructionCoverage*.ts`、`reconstructionObligation*.ts`、`evidenceCompletionLedger.ts`、`completionLedgerGeneration.ts` | 23 篇 §3–6 |
| 输入契约 | `publicInput.ts`、`reverseEngineering.ts`、`absoluteAnalysisInputPaths.test.ts` | 两篇穿插 |
| JS/Electron、native/managed、captures 子目录 | `javascript/*`、`native/*`、`managed/*`、`captures/*`、`pcap/*` | 未覆盖（后续篇候选） |

## 2 Evidence 到底是什么

### 2.1 二十个字段，一条语义分界线

`evidenceBaseSchema`（`src/domain/evidence.ts Const：evidenceBaseSchema`）是一个 `z.object({...}).strict()`，字段清单固定为 20 项：`evidence_id / evidence_format / subject / provider / analysis_profile / predicate_type / operation / parameters / caller_input_path / caller_input_paths / provider_selection / raw_result / normalized_result / confidence / authority / environment / limitations / relationship_coverage / locations / evidence_links`。其中 subject 的身份部分由 `Const：subjectIdentitySchema`（同文件，带 `superRefine` 校验 selection 与 format 匹配）限定，`Const：evidenceLocationSchema` 的 location 只有 5 种形态（address、address-range、artifact-path、file-offset、file-offset-range）。

语义分界线写在 schema 自己身上：`caller_input_path` 的 `.exactOptional().describe("Verbatim direct-request path; not part of semantic identity.")`。也就是说「你用哪个路径请求的」是宿主展示事实，不是证据承诺。同一分界由 `函数：evidenceSemanticContent 偏移：+0` 执行——它只把 `evidence.subject.identity` 与 14 个语义字段送进摘要，`subject.name` / `subject.local_path` 与三个 `.exactOptional()` 请求侧字段都不参与。

authority 词表是域内一等枚举（`Const：evidenceAuthoritySchema`）：`shipped-artifact`（出厂工件）、`controlled-replay`（受控回放）、`historical-reference`（历史参考）、`external-service`（外部服务）、`analyst-inference`（分析者推断）。它回答「这个事实从哪个信任层来」，与 `confidence`（这个事实离观察多远）正交。

### 2.2 ID = 语义摘要：生成路径与兼容路径

`createEvidence` 的流程：先 `normalizeEvidenceObservation`（`src/domain/evidence.ts 函数：normalizeEvidenceObservation 偏移：+6~+24`：`evidenceEnvelopeForAdmission` 造壳 → 按结果是否已是 immutable snapshot 选 `immutableResultEvidenceSchema` 或 `evidenceSchema` → `selectedSchema.parse(envelope)`），再 `函数：createEvidence 偏移：+14` 调 `computeEvidenceId(normalized)`。默认值不在规范化器而在 `函数：evidenceEnvelopeForAdmission 偏移：+27`（`predicate_type: observation.predicateType ?? ANALYSIS_EVIDENCE_PREDICATE`）与 `偏移：+35~+37`（`authority: observation.authority ?? (subject.identity.kind === "unknown" ? "analyst-inference" : "shipped-artifact")`，注释「Only a subject that names an identified target can support shipment authority; an unknown target names no artifact and claims none」）。没有可绑定主体时记录不丢：`Const：subjectSchema` 允许 `unknownTargetIdentitySchema`，消费者把缺主体的原因写进 limitations（例 `src/application/WebNetworkCaptureService.ts` 的 `subjectUnavailableReason`，在 digest 被标敏感时追加）——「保留部分事实与有意义的失败原因」在这里的落地是：**缺主体不丢记录，而是把缺主体的原因写进 limitations、并把 authority 降到 analyst-inference**。

两条生成路径共享同一语义核：普通路径同步取摘要（`函数：createEvidence 偏移：+13`）；协作路径 `函数：createImmutableEvidenceSteps 偏移：+5` 先要求 `isImmutableJsonSnapshot(observation.result)` 否则抛 `TypeError`，随后 `yield* canonicalJsonDigestSteps(...)` 分步计算同一个 `ev_${digest}`。

兼容细节：Evidence 身份承诺的是 `Const：EVIDENCE_FORMAT_REVISION = 2`（`src/domain/evidenceFormat.ts`，`Const：evidenceFormatSchema` 对旧 revision 直接报「evidence_format must be 2」加 recreate 指引）。持久化侧只保留一条「不改动已提交 ID」的读侧放宽：`src/domain/relationshipCoverage.ts Const：evidenceRelationshipCoverageSchema`（注释「Format-2 records written before `limited_directions` became required on live provider replies… Keeping it optional here preserves saved investigations and their committed `evidence_id`s until `EVIDENCE_FORMAT_REVISION` advances」），活体回复仍由 `Const：relationshipCoverageSchema` 严格校验、必要时经 `函数：withRequiredLimitedDirections` 补齐。（6.6 之前「删 relationship_coverage 取摘要」的旧 ID 识别代码在当前工作区已不存在。）整束校验一路拒绝非规范形态：`src/domain/evidenceBundle.ts 函数：authenticateBundle`（重复 record → `DuplicateEvidenceRecordError`；逐条 `authenticateParsedEvidence` 的 ZodError 被重挂到 `records[index]` 路径；与 canonical 重建逐段做 `equalJsonText` 比对）、对外入口 `函数：authenticateParsedEvidenceBundle`。

schema 也分认证层级：`Const：evidenceSchema` 只做 base + analysis-profile/provider 一致性 refine；`Const：authenticatedEvidenceSchema` 在 parse 时**重算摘要**，不匹配即报 "Evidence semantic identifier does not match its record"，旧 pre-6.6 ID 在此处得到专属文案「re-exporting the old bundle cannot update its identity」。[推导] 设计意图明确：「ID 与内容一致」不是构造器担保，而是每个外来入口的强制关卡——`createEvidence` 的产物天然一致，外来的必须过闸。

### 2.3 不可变快照：WeakMap 与 WeakSet 两级登记

封存体系有两个登记表，不要混：`src/domain/evidence.ts Const：immutableEvidenceSnapshots`（`new WeakMap<object, Evidence>()`）登记「已封存的 Evidence 记录」；`src/domain/immutableJson.ts Const：immutableSnapshots` 是载荷层的 `new WeakSet<object>()`。零拷贝借用由 `函数：canBorrowParsedJsonSnapshot`（`src/domain/immutableJson.ts`）决定 [推导：读其函数体，语义为「parse 前后同形状才可借」]；`createEvidence` 在判定 `sharedResult || options?.immutable === true`（`src/domain/evidence.ts 函数：createEvidence 偏移：+17`）后走 `偏移：+20~+21`，`freezeOwnedJsonTreeSnapshot(evidence)` 紧接 `immutableEvidenceSnapshots.set(evidence, evidence)`——封一次，之后任何人再 parse 只能得到同一棵冻结树。

重绑路径保留封存：`函数：rebindEvidenceToTargetPath 偏移：+21` 换的是 `subject.local_path`（展示信息），而 `函数：rememberReboundEvidence`（被它调用）在 WeakMap 里把新记录指回原载体，[推导] 这样重绑不会触发对新树的重拷贝——因为被排除出语义身份的字段变了，ID 不该变。

### 2.4 inline 与 reference：bundle 里的两种可移植形态

`src/domain/evidenceReference.ts Type：EvidenceInput` 是判别联合：完整 inline Evidence，或 `{kind: "retained-evidence", evidence_id}` 的瘦引用。bundle 侧由 `src/domain/evidenceBundle.ts Const：evidenceBundleSchema` 收 7 个数组（artifacts、providers、environments、scenarios、captures、unknowns、records；`records` 的成员即这两种形态之一）；`函数：evidenceBundleForTarget` 决定哪些记录有资格进 bundle，删除依赖不满足的记录；`函数：authenticateBundle` 用 `equalJsonText(parsed, canonical)`（`src/domain/jsonSerialization.ts 函数：equalJsonText`）拒绝「语义相同但字节形态非规范」的重放。序列化用第三方 `canonicalize`（RFC 8785）：`函数：serializeEvidenceBundle 偏移：+1`。

摘要不读全量：`src/domain/evidenceRecordSummary.ts` 的 value_flow 是四态判别联合（`observed` / `unavailable` / `not-recorded` / `unknown`，且 `observed` 分支带 `omitted_operations_lower_bound` 等**下界**字段）——「我们没记全」和「记下来是空的」在类型上是两个分支。台账 `src/domain/evidenceCompletionLedger.ts` 的 `ecl_` ID 同样走 `digestCanonicalValue`（`函数：computeLedgerId 偏移：+2`）。

### 2.5 读取与落盘：Result 通道与类型化文件失败

`src/domain/evidenceValidation.ts 函数：readEvidence 偏移：+1~+2` 是 `Result<Evidence, EvidenceIntegrityError>` 通道：内部 `函数：safeParseEvidence` 解析，失败时把 `ZodError` 包成 `EvidenceIntegrityError` 返回而不抛；`函数：readImmutableEvidence` 走同一形状但要求认证过的不可变载体；`函数：readEvidencePayload` 把同一「校验后返回」模式复用给调用方 schema（07 篇的 `callPath.ts` 用它解析地址）。[推导] 通道分工：「载体不是合法 JSON」是产品内的返回值，「语义身份不匹配/非规范形态」（§2.4 `authenticateBundle` 的 `TypeError` 三兄弟）才是编程错误——前者可恢复，后者不可。

类型化文件失败在 `src/domain/evidenceErrors.ts Class：EvidenceFileError`：`operation ∈ read/write`、reason 7 值（`not-file / exists / wrong-kind / invalid-json / missing / path-limit / io`），可选 `published` 收据（写入成功时带回发布凭据）与 `contentIssues`——注释原文「Schema issues relative to the selected file's JSON root, never the request envelope」，即错误路径锚定文件根而非请求壳。`Class：EvidenceReferenceError`（继承 `EvidenceIntegrityError`）为会话内引用保留 4 值 reason（missing/wrong_operation/wrong_predicate/identity_mismatch）加 `expected/actual` 对照，供诊断而非重写（§2.2 的 pre-6.6 同族策略）。

台账把「记录即真相」做成四重互锁（`src/domain/evidenceCompletionLedger.ts 函数：ledgerIssues`）：records 按 claim_id 排序且唯一（`偏移：+22` 消息 "Completion records must be sorted by unique claim ID"）、每条 record 的 `evidence_ids` ASCII 排序唯一（`偏移：+25~+31`）、`summary` 与 `summarize(records)` 用 `JSON.stringify` 全文对拍（`偏移：+32~+38`）、`ledger_id` 重算比对（`偏移：+39~+44`）。创建侧 `函数：createEvidenceCompletionLedger 偏移：+13/+16` 对重复 claim/evidence id 直接抛 `TypeError`。[推导] summary 只是冗余视图不是真相源——对拍失败即拒绝，杜绝「先写 summary 再补记录」的漂移。

## 3 三态在类型系统的位置

三条轴之前先说底座：`src/domain/result.ts Type：Result` 是 `ok/err` tagged union（构造器 `ok`/`err` 各一行）。域内「预期内的失败」（解析、校验、预算）以 `Result<T, E>` 返回，语义违规才走 `Error` 类族（§2.5、§4）——双通道、一个汇聚点：两者最终都进 §4.2 的同一个投影。

| 轴 | 类型 | 语义 |
|---|---|---|
| 证据强度 | `confidence: observed/derived/inferred`（`Const：evidenceBaseSchema`） | 该条 Evidence 距观察几步 |
| 关系完整性 | `relationship_coverage: complete/partial/unknown`（`Const：relationshipCoverageSchema`） | 调用者/被调用者集合的枚举完整度 |
| 残差未知 | `UnknownRevision.status: open/investigating/blocked/contradicted/resolved`（`src/domain/residualUnknown.ts`） | 显式挂起的「还不知道」，可被证据推进 |

三者互相独立：一条 `observed` 的 Evidence 完全可以带着 `unknown` 的 coverage 存在；`contradicted` 状态要求 contradicting evidence（`src/domain/residualUnknown.ts 函数：refineRevision 偏移：+31~+33`），而 `resolved` 与 `resolution` 字段一一对应（`函数：refineRevision 偏移：+20~+24`）。残差未知的稳定 ID 由 `stableUnknownId(question, domain, scope_digest, …)` 重算校验（`函数：refineRevision 偏移：+1~+13`）；revision 链用 `previous_revision_digest` 锁「只有第 1 版无前驱」（`函数：refineRevision 偏移：+15~+19`）。

「verified 决议必须有资格证据」的比较逻辑是域内唯一的 rank 表：`src/domain/evidenceBundle.ts 函数：evidenceQualifies 偏移：+9` 的 `confidenceRank = { inferred: 1, derived: 2, observed: 3 }`，证据 rank 低于未知要求的 `required_confidence` 就不算数，此外还要求 authority/environment 匹配（同文件 `函数：validateResidualUnknownAddition` 与 `函数：validateUnknownGraph`）。乐观并发：`src/domain/residualUnknown.ts Const：updateUnknownInputSchema` 携带 `expected_revision` 字段，冲突抛 `src/domain/unknownRegistryError.ts Class：UnknownRegistryError`（reason 联合含 `"revision-conflict"`），投影为 `revision_conflict` code、且属于 5 个 retryable code 之一（§4.2）。

执行观察的输入形态见 `src/domain/analysisObservation.ts Type：AnalysisObservation`：`subject` 注释明确「缺省 = 由调用方绑定默认主体；显式 `null` = 无文件主体」——缺省与显式 null 是两种不同的承诺，`函数：createAnalysisExecutionEvidence` 的注释则把「成功与被取消的保留观察提交同一组事实」写成构造约束。

revise 精炼把集合级不变量焊在 schema 上（`src/domain/residualUnknown.ts 函数：refineRevision`）：三列证据 ID（supporting/contradicting/mutation）各自去重检查（`偏移：+46~+52`）；比较结论的 scope 所指 evidence 必须属于该未知的 supporting∪contradicting（`偏移：+56~+69`，消息 "Scoped comparison Evidence must support or contradict the unknown"）；带 scope 就必须 `domain === "function-comparison"`（`偏移：+70~+79`）；同一条 evidence 不能既支持又反对（`偏移：+80~+85`）；`(type, unknown_id)` 关系对唯一（`偏移：+90~+95`）。环检测不在 revision 层而在 bundle 层：`src/domain/evidenceBundle.ts 函数：validateUnknownGraph` 只对 `depends-on` 边做遍历（`偏移：+123` 处 filter），成环报 "Residual unknown dependency graph contains a cycle"（`偏移：+130`）；同函数 `偏移：+120` 的注释说明新增节点无需全图遍历、只有既有节点的 revision 才触发图检查。

## 4 错误代数：实际形状

### 4.1 21 个域 tag + provider 自有 tag

`src/domain/analysisErrorBase.ts Const：ANALYSIS_ERROR_TAGS`（声明 :31）是 **21 项**定长清单（Analysis 族 10 项：AnalysisProtocolError/AnalysisInputError/AnalysisAccessDeniedError/AnalysisArtifactChangedError/AnalysisOutputError/AnalysisCapabilityUnavailableError/AnalysisTargetFailureError/AnalysisCancelledError/AnalysisTimeoutError/AnalysisResourceConstraintError；Provider/Browser/Artifact/Process/Evidence 族 7 项：ProviderSelectionError/ProviderAdapterError/BrowserObservationError/ArtifactOperationError/ProcessCaptureError/EvidenceIntegrityError/EvidenceFileError；其余 4 项：UnknownRegistryError/ConfigurationError/NoBinaryOpenError/BinaryTargetError）。tag 全集由 `(typeof ANALYSIS_ERROR_TAGS)[number]` 派生（`Type：AnalysisErrorTag`），并有 `函数：isAnalysisErrorTag` 与 `函数：domainErrorTag`（provider 自有错误返回 `undefined`）两个守门；provider 侧另有一套 branded tag：`Type：ProviderErrorTag` 与 `函数：providerErrorTag`（Hopper 一族 6 个定义在 `src/hopper/HopperErrors.ts`，不在本清单内）。每个 `AnalysisError` 子类以 `abstract readonly _tag: AnalysisErrorTag` 判别（同文件 `Class：AnalysisError`，声明 :279）。`AnalysisPartialObservation`（同文件 `Type：AnalysisPartialObservation`，声明 :739）是 **76 员**的类型联合（成员含 `CutterBridgeDiscovery`、`WebNetworkCapture`、`WebSourceMapReport`、内联的 `omitted-observation` / `unretained-evidence` / `retained-evidence` 三形、以及裸 `Evidence`），`retainPartialObservation`（同文件 `函数：retainPartialObservation 偏移：+1`，`??=` 保证首个观察不被后来的失败覆写）把它挂在错误上——「保留部分事实」在错误类型上的落点就是这个字段。

### 4.2 投影：tag → code → category

```mermaid
flowchart LR
  T[error._tag\n21 个域 tag\n+ provider 自有 tag] --> O{ownPresentation?}
  O -- "provider 自带 code/category/retry" --> C3[own code]
  O -- 无 --> U{classifyAnalysisError}
  U -- "8 个特化 tag\nswitch 守卫→TypeError" --> C1[特化表\nBINARY_TARGET_ / ARTIFACT_OPERATION_ /\nBROWSER_OBSERVATION_ / PROVIDER_SELECTION_ …]
  U -- "其余 tag\nSTATIC_ERROR_CLASSIFICATIONS" --> C2[satisfies 全覆盖表]
  C3 --> K{cleanupIncomplete?}
  C1 --> K
  C2 --> K
  K -- 是 --> CI[code=cleanup_incomplete\n底层 code 进\ndetails.execution_failure]
  K -- 否 --> OUT[code=underlyingCode]
  CI --> P[AnalysisErrorProjection\n23 code × 10 category\n+ retry_class + remediation]
  OUT --> P
```

图节点全部对应源码：classification 层的旧函数 underlyingErrorCode 已不存在，底层 code 由 `src/domain/analysisErrorClassification.ts 函数：classifyAnalysisError 偏移：+0` 给出——`偏移：+3~+4` 先取 `error.ownPresentation()`（provider 自有错误自带 code/category/retry），`偏移：+9~+10` 对 `AnalysisCapabilityUnavailableError`（retry 非 never）走 `函数：availableLaterCapability`，`偏移：+11~+14` 对 `AnalysisTargetFailureError` 走 `函数：kindClassification`（BinaryTargetError 的三分支已在 `函数：binaryTargetClassification`：先取 `BINARY_TARGET_CLASSIFICATIONS[constraint]`，`readPermissionDenied` 且 `constraint !== "load_selection_rejected"` 时把 code 换成 `access_denied`；`load_selection_rejected` 行本身是 `classified("invalid_request","invalid_input","change_first")`），另覆盖 ProviderSelectionError / BrowserObservationError / ArtifactOperationError（`limit` 且有准入事实 → `ARTIFACT_ADMISSION_LIMIT`）等分支；`src/domain/analysisErrorProjection.ts 函数：underlyingErrorCode 偏移：+4~+6`（同一函数只剩这一条特例：`ProcessCaptureError` 且 cleanup 未决 → `cleanup_incomplete`，否则 `classifyAnalysisError(error).code`）。特化 tag 的「不许走静态表」由 `函数：staticClassification 偏移：+7~+15` 的 `switch` 强制（8 个 tag 直接 `throw new TypeError(\`Unhandled specialized analysis error: ${tag}\`)`），其余 tag 取 `STATIC_ERROR_CLASSIFICATIONS[tag]`（`偏移：+18`）。表与 switch 的分工是**编译期强制**的：`Const：STATIC_ERROR_CLASSIFICATIONS` 尾随 `as const satisfies Readonly<Record<Exclude<AnalysisErrorTag, SpecializedErrorTag>, AnalysisErrorClassification>>`（`偏移：+59`，`SpecializedErrorTag` 是同文件非导出类型 :68），新增 tag 不配分类就编译不过。

`projectError` 的关键行：`src/domain/analysisErrorProjection.ts 函数：projectError 偏移：+10`（先 `resolvedAnalysisError` 剥掉已确认 cleanup 的壳）、`偏移：+11~+18`（诊断来源沿 `cleanupPrimary` 找第一份自带 diagnostics 的错误，组合层的另一份另存为 `cleanup_history`）、`偏移：+70~+74`（`assertKnownAnalysisError(error)` → `primaryAnalysisError` → `underlyingErrorCode(primary)` → `const code = error.cleanupIncomplete ? "cleanup_incomplete" : underlyingCode`）、`偏移：+181~+187`（`error.cleanupRetry` 决定 `recovery` 走 `cleanupRetryRecovery` 还是 `errorRecovery`，并取 `retryClass = analysisErrorRetry(error)`）、`偏移：+214~+215`（`retryable: retryClass === "same_call"` 与 `retry_class` 成对出现——注释「`retryable` keeps its contract meaning: the unchanged request may succeed. Only the producer's retry class says so」）。旧的静态 code 白名单 RETRYABLE_CODES 已不存在：可重试性改由 `函数：analysisErrorRetry 偏移：+2~+4` 推导——注释「Owned resources that are still unreleased must settle before the request can run again, so no failure with incomplete cleanup is `same_call`」，实现即 `retry === "same_call" && error.cleanupIncomplete ? "change_first" : retry`。投影终形的 code/category 清单见 `Type：AnalysisErrorProjection`（23 code、10 category，逐字抄自 `src/domain/analysisErrorProjectionSchema.ts` 的 union）。

`details` 的组装（同一函数 `偏移：+116~+153`）把三种因果分开装：`cleanup_report`（`偏移：+116~+118`，报告本身沿 `cleanupPrimary` 链取第一份存在的，注释「A finalizer can add a report above the semantic primary…」）；有 `diagnostics` 时同时保留主错误自己的 `provider_diagnostics`（`偏移：+119~+125`）；组合层的诊断另存为 `cleanup_history`（`偏移：+127~+129`）；cleanup 未决时 `cleanup: "incomplete"`、`resources`、`cleanup_reason` 与 `execution_failure: primaryDetails?.execution_failure ?? underlyingCode` 成对写入（`偏移：+131~+140`）；`captured_output`（`偏移：+142~+147`）与 `partial_observation`（`偏移：+149~+153`，已是 immutable snapshot 就不再 parse 拷贝）。`remediation.action` 由三段拼成，cleanup 未决时多插一段 `cleanupRetryRemediation(cleanupRetry)`（`偏移：+216~+221`）。[推导] 同一投影同时携带主因、次因与资源清单且互不合并，是「宁可并存不覆盖」原则在 details 层的体现。

### 4.3 cleanup 失败如何与主失败并存

组合构造函数 `analysisErrorWithCleanupFailure(primary, cleanup, operation = "close_binary")`（`src/domain/analysisErrorCleanup.ts`，`函数：analysisErrorWithCleanupFailure 偏移：+5` 处构造一个新的 `ProviderAdapterError`；`偏移：+6` 是 provider id 选择——`cleanup instanceof ProviderAdapterError ? cleanup.providerId : "rea"`）；`cleanupIncomplete:true` 不是手写的——基类构造把该标志定义为 `options?.cleanup !== undefined`（`src/domain/analysisErrorBase.ts Class：AnalysisError` 构造函数体），组合函数只要填了 `cleanup:` 字段错误就自动「未决」。

```
ProviderAdapterError { _tag:"ProviderAdapterError", cleanupIncomplete:true }
├─ cause: AggregateError([primary, cleanup], "Analysis failed and cleanup remains incomplete.", { cause: primary })   ← +10~+14
├─ cleanupPrimary: primary                            ← +9  主失败保留为「可剥壳的下层」
├─ ...composedCallerGuidance({ message: primary, remediation: cleanup })   ← +16（注释「A retry offer belongs to the owner of the composed resources, if any.」）
├─ capturedOutput: primary.capturedOutput             ← +17~+19 主失败输出原样带（undefined 则整字段不出现）
├─ partialObservation: primary.partialObservation     ← +20~+22 主失败的事实原样带
├─ cleanup.reason / cleanup.resources: 两侧资源的去重并集   ← +23~+33（reason 取 `cleanup.cleanup?.reason ?? analysisErrorUserMessage(cleanup, "invocation")`）
└─ ...childFailureDiagnostics({ primary_error:{ error: primary, omitRecovery: true, capturedOutput:"omit" }, cleanup_error:{ error: cleanup } })   ← +34~+44
```

读取侧两条互逆的剥壳函数：`src/domain/analysisErrorBase.ts 函数：resolvedAnalysisError 偏移：+1`（`while (!error.cleanupIncomplete && error.cleanupPrimary !== undefined)`——cleanup 已解决时穿到语义主错误）与 `函数：primaryAnalysisError`（无条件走到最底层主错误）。当前模型是**拉取式**而非级联唤醒：`函数：bindCleanupDependencies 偏移：+4~+7` 先做单调门（已结算的错误再绑依赖会被清掉依赖集并原样返回），`偏移：+10~+11` 只把 `dependency.cleanupIncomplete` 的依赖存进 `Set<AnalysisError>`（`偏移：+16`），并把 `resourceProjection` 记下（`偏移：+17~+18`）。判定发生在读取时：`getter cleanupIncomplete 偏移：+1~+11`——先看自身 `#ownCleanupPending()`（`偏移：+0`，无 release claim 时等价于「有没有绑依赖」，有 claim 时任一 claim `cleanupReleased` 即不算未决），再逐个读依赖的 `cleanupIncomplete`；全部清完就把 `#cleanupIncomplete` 置 false 并 `#cleanupDependencies?.clear()`、`#cleanupReleaseClaims.clear()`（注释「Completion is monotonic, so a later binding cannot reopen it」「completion is read from the owners when asked, never pushed here」）。release 侧的登记入口是 `函数：bindCleanupReleaseClaim`（注释「Read completion from a lease owner instead of having it pushed here. Binding the same claim again is a no-op, so retries do not grow it.」）与 `函数：bindCleanupResourceOwner` / `函数：bindCleanupCompletionOwner`。`WeakRef` 已挪到 `src/resources/AnalysisCleanupLease.ts`：`Class：AnalysisCleanupLease` 持 `Set<AnalysisCleanupLeaseGroup>`，`Class：AnalysisCleanupLeaseGroup`（注释「Conjunctive cleanup binding for an error covering multiple exact owners. The error reads `cleanupReleased` when asked; release is never pushed to it」）以 `new WeakRef(error)` 记住聚合错误、构造时 `error.bindCleanupReleaseClaim(this)` 并按 `preserveResourceAttribution` 选资源归属登记，`ownerReleased` 把该 owner 从 `#pending` 摘掉（`cleanupReleased` 即 `#pending.size === 0`），而 lease 侧 `函数：bindCleanupGroup 偏移：+8~+11` 会顺手 `delete` 掉 `!hasLiveError` 的组——GC 回收只切断 lease→error 这一侧。[推导] 「cleanup 状态是活的」由读取保证：同一个 cleanup 错误后来被确认解决时，其上所有层 envelope 在下次读取时一起变 resolved，投影 code 从 `cleanup_incomplete` 还原为 underlying code。

`cleanupIncomplete` 的独立子类形态还有 `src/domain/providerCleanupError.ts Class：ProviderCleanupError`（构造体内 `markCleanupIncomplete(true)` + `setCleanupResources(resources)`——该类**永远**未决，直到其 release claim 被确认；类注释「Provider resources could not be proven closed after bounded cleanup」，并带 `completedObservation` 字段，注释「Producer-attested completed output; ordinary partial observations cannot recover success.」）。

### 4.4 特化错误族怎么各自「说话」

- **输入**：`src/domain/analysisErrorCore.ts Class：AnalysisInputError` 携带 issues 数组；`Type：AnalysisInputIssue` 的 reason 为 6 值（`unknown_argument / missing_argument / invalid_type / out_of_range / invalid_value / invalid_format`），并允许 schema 作者的纠正指引 `message` 与生产者检查过的事实 `expected / observed / minimum / maximum`。`src/domain/inputIssueProjection.ts 函数：analysisInputErrorFromIssues` 把 zod issues 折成该形状：域内 `src/domain/callPath.ts` 的 `函数：buildCallPath`（输入信封 safeParse 失败即抛，偏移：+3）直接用它产出 `AnalysisInputError`；`absoluteAnalysisInputPaths.test.ts` 锁死的 8 个 `inspect*/decode*` schema 的相对路径拒绝（issue code `invalid_format`、path `["path"]`）在工具入口（`src/server/contractToolHandler.ts 函数：createRetainedSummaryToolHandler` 偏移：+25）同样汇入这条投影。
- **资源**：`Const：ANALYSIS_RESOURCE_KINDS` 5 值（memory/cpu/file-size/transport/capacity）；`Type：ResourceConstraintRecovery` 是互斥联合——要么自定义 `remediationAction`（`fixedAllowance?: never`），要么带 `fixedAllowance`（`remediationAction?: never`），两分支各有 `retryable?`。[推导] 类型层面禁止「固定配额错误再自拟恢复文案」，恢复话术只能来自 §6 的 fixedAllowanceRemediation。
- **注册表**：`src/domain/unknownRegistryError.ts Class：UnknownRegistryError` reason 6 值（not-found/already-exists/revision-conflict/invalid-transition/integrity/limit）。
- **选择**：`src/domain/providerSelectionError.ts Type：ProviderSelectionFailureReason` 5 值（unknown_provider/provider_unavailable/target_unsupported/ambiguous/invalid_options），每个候选的拒绝保留 `ProviderSelectionRejection`（providerId/code/reason）进 caller diagnostics——[推导] 这是「哪个 provider 为什么没被选」可复盘的类型保证。
- **Hopper**：6 个 tag 同族（`src/hopper/HopperErrors.ts`，其上的 provider 自有 tag 不进 `ANALYSIS_ERROR_TAGS`）；同文件构造函数注释原文「Argument presence matters: an explicit undefined is the caller's reason.」——显式传 `undefined` 与不传参数是两种不同的失败归因。- **展示**：用户文案与修复动作分别出自 `src/domain/analysisErrorPresentation.ts 函数：analysisErrorUserMessage` 与 `函数：analysisErrorRemediationAction`（返回给 §4.2 投影的 `remediation.action`）；`Const：INTEGRITY_POLICY_OPERATIONS` 限定提及完整性策略话术的 4 个操作（inventory_artifact/inspect_artifact/extract_artifact/analyze_javascript_application）；`Const：KNOWN_ERROR_TAGS`（尾随 `as const satisfies Readonly<Record<AnalysisErrorTag, true>>`）配合 `函数：assertKnownAnalysisError` 拒绝未注册 tag 出现在用户面（投影侧调用点在 `projectError 偏移：+70`）。

## 5 规范化与身份

### 5.1 为什么需要确定性 JSON 摘要

同一事实的两种键序/数值拼写若不先规范化，摘要就会漂移、`ev_`/`art_`/`ecl_` ID 全部失效。`src/domain/canonicalDigest.ts 函数：digestCanonicalValue` 用 `createHash("sha256")` 流式写：键序 `Object.keys(value).sort()`（UTF-16 code-unit 序，`偏移：+73`，与 RFC 8785 对齐）；`偏移：+16/+22` 的 8192 批处理只 flush 到 part 边界，注释明言「hashed byte stream is unchanged」；`偏移：+50~+51` 尊重 `toJSON()`；稀疏数组行为对齐第三方 `canonicalize` 库（文件头注释）。协作分步版 `src/domain/canonicalJsonDigestSteps.ts 函数：canonicalJsonDigestSteps` 走同一词序，供 `createImmutableEvidenceSteps` yield 让出事件循环。键序的另一处落点：`src/domain/unicodeCodePointOrder.ts` 的 `compositeKey` 用 `JSON.stringify` 包段，注释解释是防 `a|b` 与 `a\0|b` 类 NUL 碰撞 [推导：函数体短小，语义即「编码分隔符以保单射」]。

### 5.2 number/bigint 精度坑

`isExactJsonNumber(value, source)` 的双检：`isSafeNumber(source) && isSafeNumber(String(value))`（`src/domain/exactJsonNumber.ts 函数：isExactJsonNumber 偏移：+5~+6`）——记录的拼写和「把该 number 序列化回去的拼写」都必须无损，因此 `1e20` 与 `100000000000000000000` 同判；`!Object.is(value, -0)`（`偏移：+7`）单独拒绝 `-0`（JSON 回写会把 `-0` 变 `0`，往返不一致）。`parseExactJson` 用 reviver 拿到原生解析器保留的原始拼写做同一判定。落点：HAR/Evidence 里凡是可能被当作 ID 的数不许被静默舍入。超过 safe-integer 的量走 bigint 域（07 篇 §3.1 的 `elfDeclaredRanges`）；`Const：MAX_JSON_DEPTH`（`src/domain/jsonValue.ts`）固定 1000、注释明言「This release has no runtime override」。

### 5.3 jsonShape 的 admission 语义

`src/domain/jsonShape.ts` 的 `inferJsonShape(source, maximumBytes)` 回答的不是「结构长什么样」而是「**在本调用者剩余输出预算内，结构能可靠观察到什么程度**」：累加字节用闭包内 `reserve(bytes)`（`函数：inferJsonShape 偏移：+36`），在任何累加器对象分配**之前**按序列化字节增量预留；一旦 `requiredBytesAtLeast > maximumBytes` 即返回 `Type：JsonShapeCapacityFailure` `{kind:"capacity", maximumBytes, requiredBytesAtLeast}`（`偏移：+42` 的首个 `capacity()` 早退）。失败里 `requiredBytesAtLeast` 是「至少需要这么多」的下界——[推导] 与 evidenceRecordSummary 的 omitted 下界同一设计语法：不谎报精确值。拒绝面：`maximumBytes` 非 safe integer 直接 `RangeError`（`偏移：+4~+7`），非 UTF-8/非法 JSON 返回 `{kind:"invalid-json"}`。

### 5.4 序列化的 surrogate 安全

`src/domain/jsonSerialization.ts` 用显式栈编码（非递归，防深树爆栈），字符串转义按 surrogate pair 处理；`equalJsonText` 是「两个值规范化后是否逐字节相等」的判据，bundle 认证与测试断言共用它。

### 5.5 规范化 helper 族（全域共用的微机制）

- `src/domain/canonicalOrdering.ts 函数：uniqueSorted`（`<Value extends string>`，只按 code-unit 排字符串）与 `函数：uniqueSortedBy`（带 key selector 的泛型版）同文件并存；`src/domain/evidenceBundle.ts` 曾有的私有 `uniqueSorted` 已删除，现直接 import `uniqueSortedBy`（用于 artifacts/providers/environments 三处）。
- `src/domain/compactStringIdentity.ts 函数：compactStringIdentityKey 偏移：+3~+5`：短字符串原样保留；长度超过摘要键、或已经带 `value-sha256:` 前缀的输入改用 `value-sha256:${digest}`——前缀检查防「输入本身长得像键」的两义性。
- `src/domain/paddedBase64.ts 函数：paddedBase64ByteLength`：从带填充 Base64 拼写直接算字节数，避免为量尺寸做全量解码。
- `src/domain/safeJson.ts 函数：safeParseJson`：返回失败原因而非抛错的 JSON 入口，支持 reviver——`parseExactJson` 靠 reviver 的 `context.source` 拿到数字原始拼写（§5.2）。
- `src/domain/jsonValue.ts`：校验守卫拒绝「带访问器的数组数据属性」与「含 getter/setter 的对象」（消息 "JSON arrays require dense data properties without accessors"、"JSON objects cannot contain accessors" 为源文本），确保进入摘要域的永远是纯数据。

## 6 资源与预算

`src/domain/analysisResourceLimits.ts` 的常量组（全部 `Const：` 锚点）：`DEFAULT_ASAR_MAX_HEADER_BYTES = 16 MiB`（声明 :10）、`MAXIMUM_ASAR_MAX_HEADER_BYTES = 256 MiB`（:18）、`MAX_NODE_TIMER_DELAY_MS = 2_147_483_647`（:122）、`MINIMUM_REGEX_WORKER_HEAP_REQUEST_MIB = 7`（:197）、`MAXIMUM_REGEX_WORKER_HEAP_REQUEST_MIB = 16_384`（:205）、`DEFAULT_CAPTURE_DECODER_OLD_GENERATION_MIB = 192`（:211）、`CAPTURE_DECODER_SEMI_SPACE_MIB = 8`（:215）。文件头注释声明 7 MiB floor 是「measured」、8 MiB 对齐 semi-space；`MINIMUM_REGEX_WORKER_HEAP_REQUEST_MIB` 的注释列了 Node 版本矩阵（6 MiB 在 Node 24.21.0/24.22.1 报 `ERR_WORKER_OUT_OF_MEMORY`，7 MiB 在 22.19.0/22.23.4/24.11.0/24.18.0/24.21.0/24.22.1/26.0.0/26.12.1 通过），**未在本篇复测**（[未知] 实测有效性：需按注释矩阵跑 Node 22/24 对比，本篇未执行）。`2_147_483_647` 不再多处复制：`Const：MAX_NODE_TIMER_DELAY_MS` 是唯一定义（注释「Largest delay Node schedules exactly. A `setTimeout` delay above this signed 32-bit bound is clamped to 1 ms…」），browser/deadline 话术与 Hopper/firmware 侧一律 import 它（`src/domain/browserDeadline.ts 函数：browserDeadlineIncrease 偏移：+3~+5`、`src/hopper/HopperRequestQueue.ts`、`src/firmware/FirmwareFailures.ts`）；旧的 `MAX_BROWSER_DEADLINE_MS` / `MAX_REVERSE_COMMAND_TIMEOUT_MS` / `MAX_PROVIDER_STARTUP_TIMEOUT_MS` / `MAXIMUM_REGEX_MATCHING_DEADLINE_MS` 都不存在。超时类真源分散在 config 层：provider 启动超时在 `src/config/providerStartupTimeout.ts`（`Const：DEFAULT_SWIFTC_COMPILE_TIMEOUT_MS = 120_000`、`Const：providerStartupTimeoutSchema`），regex 匹配期限在 `src/config/regexMatchingDeadline.ts`（`Const：REGEX_MATCHING_DEADLINE_SETTING = "REA_REGEX_MATCHING_DEADLINE_MS"`、`Const：DEFAULT_REGEX_MATCHING_DEADLINE`、`函数：regexMatchingDeadlineRecovery`）；一次性命令的输出预算在 `src/domain/reverseEngineering.ts`（`Const：DEFAULT_REVERSE_COMMAND_OUTPUT_BYTES = 16 MiB`、`Const：MAX_REVERSE_COMMAND_OUTPUT_BYTES`、`函数：reverseCommandOutputLimit`）。`Const：COMMAND_TIMEOUT_OPERATIONS`（`browserDeadline.ts` 内非导出）列出 9 个可选 CDP 命令超时的操作（inspect_web_page/analyze_web_bundle/observe_web_session/observe_web_execution/inspect_web_event_listeners/discover_webmcp_tools/capture_web_screenshot/inspect_electron_page/capture_browser_scenario），由 `函数：cdpCommandTimeoutIsSelectable` 消费。deadline 话术族同在 `browserDeadline.ts`：`Const：DEFAULT_CDP_COMMAND_TIMEOUT_MS = 20_000`、`Const：CDP_DISCOVERY_RESPONSE_TIMEOUT_MS = 10_000`、`Const：CDP_CLEANUP_GRACE_MS = 5_000`；`Const：browserDeadlineRetry` 的措辞「Applies on the next call. Allow execution, cleanup and delivery headroom…」把重试建议绑上 cleanup 余量；`函数：noRuntimeOverrideSentence 偏移：+4~+8` 组装「This release has no runtime override. X does not raise it.」句式，专用于「兄弟设置抬不高这个配额」的场景；`函数：cdpCleanupGraceExpired` 给出清理宽限期耗尽的固定文案。

`src/domain/artifactExpansionBudget.ts` 的展开预算：`Const：ARTIFACT_EXPANSION_RATIO = 500`、`Const：MINIMUM_ARTIFACT_EXPANDED_BYTES = 256 MiB`（注释明言沿用 ZIP 政策「256 MiB floor、500× 编码体积」），`函数：artifactExpansionBudgetBytes` 据此计算本档案的最大明文字节；文件头注释还写明「每个可读逻辑 occurrence 都计费、含重复物理范围」与「不给单个成员固定配额」，safe-integer 上限保住 JSON number 记账的精确性。`src/domain/fixedAllowanceRemediation.ts Type：FixedAllowanceKind` 8 值（parser/count/bytes/report/input/capture/live/work），配套 `Const：unchangedRequest` = `"Repeating the unchanged request fails the same way."`——固定配额的恢复建议是**改请求，不是重试**，与 §4.2 的重试分类互斥（固定配额类错误的 retry 由 `函数：classifyAnalysisError` 给出 `change_first`，重试语义仍由投影的 `retryable`/`retry_class` 单独承载）；同文件 `函数：fixedAllowanceOptions` / `函数：fixedProducerInputAllowance` 把该文案组装进错误 options。

最尖锐的不变量在测试里：`src/domain/unboundedWorkflowCollections.test.ts` **没有同名生产模块**（`find src/domain -name 'unboundedWorkflowCollections.ts'` 为空），它锁的是「工作流集合无人为上限」：单条 bundle 接受 101 个 supporting/contradicting evidence、101 条 relationships、21 个 probes、501 条 >500 字符的 mappings、101+101 comparisons、501 correlations、20101 个 evidence_links。[推导] 这些 >100/>500 的规模若命中任何生产 slice 上限，测试会当场失败——上限必须留在 provider/应用层，不许渗进域。两个仅以测试存在的不变量文件（此篇与 07 篇 `absoluteAnalysisInputPaths.test.ts`）说明同一事实：**域层部分契约只有测试这一个载体**。[未知] 生产侧谁消费「无上限」保证（哪些 workflow 真的会超 100），当前源码无法确定；查证方向是 `src/application/` 对 `evidenceBundle` 规模的引用。

## 边界与失败模式

- **静默漂移防线**：手工规范化漂移曾经发生过——`src/domain/digests.ts` 头注释记录这些摘要/ID 形状「曾被手抄为约 30 个模块里的正则副本（32 个本地 `digestSchema` 定义加约三十个前缀哈希字面量），没有任何机制让它们同步」，现收敛为单一所有者。失败模式：新增摘要字段忘了进 `evidenceSemanticContent` → ID 不随该字段变，[推导] 同 ID 不同事实；防线是 `authenticateBundle`/`equalJsonText` 在 bundle 层拒非规范形态。
- **借用越界**：`canBorrowParsedJsonSnapshot` 只允许「parse 前后同形状」的快照借用；若上游把可变树冒充快照，`createImmutableEvidenceSteps` 的 `TypeError`（`偏移：+5`）立即终止。
- **cleanup 判定只发生在读取**：release 不回推（`AnalysisCleanupLeaseGroup` 只维护 `#pending`），错误被问 `cleanupIncomplete` 时才逐个读依赖与 claim——没人读这条错误时它保持「未决」投影（code `cleanup_incomplete`），但只要还有人持有并读取，状态必然最终一致（`src/resources/AnalysisCleanupLease.ts Class：AnalysisCleanupLeaseGroup` + `src/domain/analysisErrorBase.ts getter cleanupIncomplete 偏移：+1~+11`）。
- **`-0` 与溢出拼写**：凡进摘要的 number 都被 `isExactJsonNumber` 双检拦下；绕过它（直接构造 JS number 不经 parse）的 `-0` 会被拒绝而不是被舍入。
- **特化 tag 漏配 instanceof**：新增 7 特化 tag 之一而忘了在 `underlyingErrorCode` 加分支 → `staticErrorCode` 的 `TypeError` 在第一次投影时即爆，属响亮失败。
- **旧格式拒绝**：format revision 2 引入后（`Const：EVIDENCE_FORMAT_REVISION`），6.6 时代的旧 ID 识别代码（`usesPre66NullCoverageIdentity`）已随 `1f24b3fa57`（feat(evidence)!: name the Evidence subject by its target identity (format revision 2)）删除——旧 bundle/记录/快照不再「诊断后放行」，而是被 `Const：evidenceFormatSchema` 直接拒绝并给 recreate 指引；试图「顺手升级」旧 bundle 的 code 会撞上 `authenticateBundle` 的规范文本校验。
- **台账漂移**：`ledger_id`、`summary`、`records` 三处互锁（`src/domain/evidenceCompletionLedger.ts 函数：ledgerIssues 偏移：+4~+25`），对不上时 schema 直接拒绝而非修正。
- **零预算 JSON shape**：`inferJsonShape` 只拒非 safe-integer 与负数，`maximumBytes = 0` 合法并立刻命中 `capacity()` 早退（`src/domain/jsonShape.ts 函数：inferJsonShape 偏移：+42`），[推导] 调用方靠 `kind: "capacity" | "invalid-json"` 区分「预算太小」与「数据不合法」，不会把预算问题误报成格式问题。
- **代理对踩 regex**：`src/domain/reverseEngineering.ts` 的 objdump symbol 字段先用 `regex(/^[^\x00]*$/u)`，再单独 `refine`「不含 surrogate」，注释原文「Keep UTF-16 checks out of patterns consumed by scalar Unicode engines」[推导]——`u` 标志 regex 在标量引擎上会直接抛，这类检查只能放 refine，不能并进主 pattern。

## 问题清单

- **P1** `ANALYSIS_ERROR_TAGS` 21 项（Hopper 族 6 个 tag 不在表内，属 provider 自有 tag），投影后全部收敛到 10 个 category / 23 个 code；tag 细分的价值在 presentation 层（`src/domain/analysisErrorPresentation.ts Const：KNOWN_ERROR_TAGS` 及其后的 `函数：assertKnownAnalysisError` 断言）——若未来 tag 继续膨胀，satisfies 表与 switch 的双轨维护成本会先显形。待拍板：tag→code 表是否生成化。
- **P2** `confidenceRank`（`src/domain/evidenceBundle.ts 函数：evidenceQualifies 偏移：+9`）的 rank 相邻即允许覆盖；`inferred` 决议 `inferred` 未知是否过松，域内无更多约束。`[未知]` 是否有业务规则要求「同 rank 不可互相验证」，需问作者或查 `docs/` 规范文档。
- **P2** `AnalysisPartialObservation` 的 37 员没有集中 kind 注册表，新增成员的评审面散在各 provider。
- **P3** `evidenceRecordSummary` 的 `omitted_*` 下界在 UI 如何呈现「下界」语义，属 contracts/CLI 篇（第三层）主题。
- **P3** `reverseCommandTimeoutSchema` 的 describe 声明「preflight 的 stat+digest 共享一份预算，one-shot command 再次获得同一预算（default 120000 each）」——预算复用只写在文案字符串，类型层不强制；调用方若理解成总预算会把墙钟低估一半。`[未知]` 上层是否有总预算守卫，本篇在 `src/domain/` 内未见。

## 已知缺口

- 未覆盖：`javascript/`、`native/`、`managed/` 等 20+ 子目录的内部规范化约定（它们复用本篇机制的具体证据链未读，不臆测）。
- `analysisResourceLimits.ts` 注释中的 Node 版本矩阵未复测（风险 vs 特性：注释本身是文档化的**特性**，复测属读者可选动作）。
- `unboundedWorkflowCollections` 无生产模块是**特性**（不变量由测试承载）还是**待补的缺口**，源码未回答；本篇按现状记录。

## 源码索引

```
src/domain/evidence.ts:computeEvidenceId:563
src/domain/evidence.ts:evidenceSemanticContent:542
src/domain/evidence.ts:subjectIdentitySchema:79
src/domain/relationshipCoverage.ts:evidenceRelationshipCoverageSchema:61
src/domain/evidence.ts:createEvidence:798
src/domain/evidence.ts:createImmutableEvidenceSteps:826
src/domain/evidence.ts:authenticatedEvidenceSchema:303
src/domain/evidence.ts:normalizeEvidenceObservation:917
src/domain/evidence.ts:rebindEvidenceToTargetPath:693
src/domain/evidence.ts:immutableEvidenceSnapshots:326
src/domain/evidenceBundle.ts:evidenceBundleSchema:63
src/domain/evidenceBundle.ts:authenticateBundle:431
src/domain/evidenceBundle.ts:evidenceBundleForTarget:201
src/domain/evidenceBundle.ts:validateResidualUnknownAddition:568
src/domain/evidenceBundle.ts:evidenceQualifies:645
src/domain/evidenceBundle.ts:serializeEvidenceBundle:739
src/domain/evidenceReference.ts:retainedEvidenceReferenceSchema:11
src/domain/evidenceRecordSummary.ts:value_flow(内联联合):38
src/domain/evidenceCompletionLedger.ts:createEvidenceCompletionLedger:126
src/domain/evidenceCompletionLedger.ts:ledgerIssues:84
src/domain/evidenceCompletionLedger.ts:computeLedgerId:80
src/domain/relationshipCoverage.ts:relationshipCoverageSchema:43
src/domain/result.ts:Result:2
src/domain/reverseEngineering.ts:MAX_REVERSE_COMMAND_OUTPUT_BYTES:17
src/domain/reverseEngineering.ts:reverseCommandTimeoutSchema:47
src/domain/analysisObservation.ts:createAnalysisExecutionEvidence:80
src/domain/residualUnknown.ts:refineRevision:129
src/domain/unknownRegistryError.ts:reason(联合):11
src/domain/analysisErrorBase.ts:ANALYSIS_ERROR_TAGS:31
src/domain/analysisErrorBase.ts:AnalysisError:279
src/domain/analysisErrorBase.ts:AnalysisPartialObservation:739
`src/domain/analysisErrorBase.ts:bindCleanupDependencies:576`
src/resources/AnalysisCleanupLease.ts:AnalysisCleanupLeaseGroup:101
`src/domain/analysisErrorBase.ts:retainPartialObservation:600`
src/domain/analysisErrorBase.ts:resolvedAnalysisError:643
src/domain/analysisErrorBase.ts:primaryAnalysisError:650
src/domain/analysisErrorCore.ts:ANALYSIS_RESOURCE_KINDS:101
src/domain/analysisErrorCore.ts:ResourceConstraintRecovery:380
src/domain/analysisErrorCore.ts:AnalysisInputIssue:462
src/domain/analysisErrorProjection.ts:projectError:347
src/domain/analysisErrorProjection.ts:underlyingErrorCode:604
src/domain/analysisErrorClassification.ts:STATIC_ERROR_CLASSIFICATIONS:84
src/domain/analysisErrorClassification.ts:staticClassification:443
src/domain/analysisErrorProjection.ts:analysisErrorRetry:579
src/domain/analysisErrorProjection.ts:AnalysisErrorProjection:970
src/domain/analysisErrorCleanup.ts:analysisErrorWithCleanupFailure:19
src/domain/providerCleanupError.ts:ProviderCleanupError:9
src/domain/canonicalDigest.ts:digestCanonicalValue:5
src/domain/canonicalJsonDigestSteps.ts:canonicalJsonDigestSteps:29
src/domain/exactJsonNumber.ts:isExactJsonNumber:20
src/domain/jsonShape.ts:inferJsonShape:77
src/domain/jsonValue.ts:MAX_JSON_DEPTH:7
src/domain/jsonSerialization.ts:equalJsonText:82
src/domain/immutableJson.ts:canBorrowParsedJsonSnapshot:77
src/domain/immutableJson.ts:freezeOwnedJsonTreeSnapshot:202
src/domain/evidenceValidation.ts:safeParseEvidence:19
src/domain/evidenceValidation.ts:readEvidence:68
src/domain/evidenceValidation.ts:readEvidencePayload:102
src/domain/evidenceErrors.ts:EvidenceReferenceError:75
src/domain/evidenceErrors.ts:EvidenceFileError:105
src/domain/evidenceBundle.ts:validateUnknownGraph:485
src/domain/canonicalOrdering.ts:uniqueSortedBy:45
src/domain/residualUnknown.ts:stableUnknownId:23
src/domain/residualUnknown.ts:recordUnknownInputSchema:228
src/domain/residualUnknown.ts:updateUnknownInputSchema:262
src/domain/analysisErrorPresentation.ts:INTEGRITY_POLICY_OPERATIONS:647
src/domain/analysisErrorPresentation.ts:analysisErrorUserMessage:429
src/domain/analysisErrorPresentation.ts:KNOWN_ERROR_TAGS:814
src/domain/analysisErrorPresentation.ts:assertKnownAnalysisError:842
src/domain/inputIssueProjection.ts:analysisInputErrorFromIssues:18
src/domain/providerSelectionError.ts:ProviderSelectionFailureReason:9
src/domain/unknownRegistryError.ts:UnknownRegistryError:13
src/domain/compactStringIdentity.ts:compactStringIdentityKey:8
src/domain/canonicalOrdering.ts:uniqueSorted:15
src/domain/safeJson.ts:safeParseJson:23
src/domain/paddedBase64.ts:paddedBase64ByteLength:4
src/domain/jsonValue.ts:(accessor 守卫):125
src/domain/artifactExpansionBudget.ts:artifactExpansionBudgetBytes:16
src/domain/fixedAllowanceRemediation.ts:fixedAllowanceOptions:66
src/domain/browserDeadline.ts:DEFAULT_CDP_COMMAND_TIMEOUT_MS:14
src/config/providerStartupTimeout.ts:providerStartupTimeoutSchema:19
src/domain/analysisResourceLimits.ts:CAPTURE_DECODER_SEMI_SPACE_MIB:215
src/domain/browserDeadline.ts:COMMAND_TIMEOUT_OPERATIONS:95
src/domain/fixedAllowanceRemediation.ts:FixedAllowanceKind:15
src/domain/unboundedWorkflowCollections.test.ts:(顶层用例):27
src/domain/digests.ts:(Module 头注释):1
```

## 相关篇

- 上游：01 系统骨架（域层纯度统计）；04/05（contracts/CLI 如何消费投影）。
- 平行：07 域层·制品身份与格式声明（`art_/occ_/agm_` ID 代数与本篇 §5 的摘要机制共用同一规范化核）。
- 下游：provider 篇族（08~）看 `AnalysisPartialObservation` 各 kind 的生产者；`src/domain/` 子目录主题篇待立。
