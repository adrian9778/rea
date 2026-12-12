# 2026-12-10 sourceReader 同步 · 02 篇定稿要点

> 2026-12-12 追加：本文件后段「全库 6.8.0→7.0.0 同步总台账」是本轮操作的完整记录；上段是早期 02 篇单篇定稿笔记，保留作过程留痕。

## 结论
02-模块地图与依赖方向.md 已全文重写并过官方校验（tools/anchor-check.mjs、link-check.mjs 中 00/01/02 零问题；全库 782 个问题全在未刷新的 03–25）。state.json：completedTasks=[00,01,02]，current=03。

---

# 全库 6.8.0→7.0.0 同步总台账（2026-12-10 ~ 12-12）

## 一句话结论
docs/adrian/sourceReader/ 全库（00 规范 + 01~25 专题 + README + 新增 26 篇，共 28 个 md）已从 6.8.0 基线（`1173c0a9dc1b352a60943a491462294db8f353ae`）全量同步到 7.0.0（`ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be`，2026-12-12 复核）；全库 anchor-check `docs: 28  issues: 0`、link-check `files: 28  broken links: 0  pending prefixes: 0  naming conflicts: 0`（同文件简写 sym+N 共 ~1906 处，工具不验偏移，属已知口径）。

## 环境 / 前置
- 仓库 /Users/vincent/workspace/16_AI/rea，HEAD `ba5e4b5ce0`（rea-agents 7.0.0，committed 2026-12-10）；工作区含本库改动，无 node_modules/dist——**全程未跑 build/测试/任何引擎（IDA/Hopper/Ghidra 等）**，符合任务红线。
- 校验命令（吃目录参数，不是文件参数）：
  `node docs/adrian/sourceReader/tools/anchor-check.mjs docs/adrian/sourceReader`
  `node docs/adrian/sourceReader/tools/link-check.mjs docs/adrian/sourceReader`
  全库单跑约 90s；单篇排查可落盘 /tmp 再 grep。

## 执行方式
- 逐篇「先生产后开发」双层走源码 → 修复失效锚点（符号+偏移记法按 00 规范）→ 补 7.0.0 新能力（允许新增专题篇）→ 每篇过两道检查。由主 agent 与多个子代理分批完成；子代理多次被上游截断，靠「每完成一节立即 edit 落盘」的小步纪律恢复，未丢已写内容。
- 新增专题篇：26-APK签名工具.md（apkSignature 家族 7.0.0 专深走读）。
- README：篇目表/学习路径/进度补 26 行与 12 月两条记录；库级规模数字实测复核（src 非测试 3,679 文件/936,317 行、bridge 46、scripts 997、tests 3,393，与现值一致）。
- 00 规范 §9 基线变更记录已在 12-11 写入；各篇基线行统一为「版本基线同 00 §9（提交 ba5e4b5ce040…）+ 复核日期」（11/13/18 等自带头部格式的篇保留其更详格式）。

## 关键产物（diff 总量）
- 27 个既有 md 共 ~3000 insertions / ~2600 deletions，另有新增 26 篇与台账本文件；一次 commit（`docs(sourceReader): sync library to rea-agents 7.0.0`），不 push。
- 未跟踪 `.anchor-probe/` 为校验器产物，不提交。

## 可复用复核语句
```bash
cd /Users/vincent/workspace/16_AI/rea
git show --stat HEAD -- docs/adrian/sourceReader | tail -5
node docs/adrian/sourceReader/tools/anchor-check.mjs docs/adrian/sourceReader   # 期望 docs: 28  issues: 0
node docs/adrian/sourceReader/tools/link-check.mjs docs/adrian/sourceReader     # 期望 broken links: 0
grep -rL "ba5e4b5ce040adcafa42dce0c127cc1ae8dd08be\|版本基线同\|基准：rea-agents@7.0.0" docs/adrian/sourceReader/[0-9][0-9]-*.md   # 期望仅 00（规范自身定义基线处除外）
```

## 遗留 / 未实测（均为「未实测，待补」口径，已在篇内标注）
- 全部「引擎真机行为」（Hopper/Ghidra/IDA/Kuna/JEB/Cutter/adb 等 GUI 拉起、认证、设备侧行为）未实测；stryker mutation、test:built 各项目、checker 二进制未本地跑（无 node_modules/chromium）。
- 同文件简写偏移（~1906 处）工具不校验，仅符号级保证；跨层行号抽查过、未逐条人工验。
- 待拍板项按篇保留（如 15 篇门禁判据 transport vs platform、11 篇 Kuna/Hopper 构造探测、24 篇 ciTestSequencer 归属）。


## 依据（关键事实，HEAD=ba5e4b5ce0，非测试口径）
- src/ = 63 目录 + 14 根级 .ts。入度（唯一文件数，排除 .test/.fixture、自引、组内）：domain 1737、kernel 534、resources 521、ports 418、filesystem 296、process 282、contracts 177、config 151、providers 151、application 150、platform 147、composition 60；native 27、desktop 17、windows 17、browser 15、firmware 8、artifacts 5、cli 组 0、server 6、main 1、sqlite 1。
- 行数/文件（非测试）：domain 347,251/1322；application 130,681/463；native 49,141/134；browser 39,612/136；artifacts 50,493/152；cli 27,020/141；kernel 252/16；platform 23/1；ports 3,103/88；resources 8,211/32；composition 3,417/90；server 14,265/62；main 1,732/13。
- 7.0.0 结构故事：kernel/platform/ports/resources 四个新横切层；artifacts 底座（ArtifactFileAdmission/SafeOutputTree*/ArtifactReader/Stable*）迁 resources，入度 232→5；server 69 个 register*.ts → createServer+EvidenceMcpServer*+ProgressiveToolCatalog+7 个 *ToolBindings+准入文件；docs/architecture.mermaid 删除（commit a67525cdf1，2026-11-08）；scripts/ 997 文件；bridge/ 51 文件（ghidra java 13、nativeaot 4）。
- 旧图 4 条 APP 边结案：application 直达 import——reference 5（src/application/ReferenceSourceImport.ts:16 readReferenceSource 等）、desktop 1、artifacts 1；firmware/android/evm/browser/native/compression 0（已端口化）。
- cli 组外唯一 import：src/main/mcpHttpArguments.ts:1 formatCommandHelp from "../cli/help.js"。
- import( 动态导入 608（旧 113）。
- 02 §3 新表 + §6 P1 结案/P2 新（四新层无仓库级归属文档）/P3 更新（compression 4 文件 668 行不再是单文件；platform 1 文件、objdump 2 文件 62 行仍极小）。

## 影响 / 遗留
- 01:206 与 00:95 的 architecture.mermaid 引用已改（AGENTS.md:Architecture and Cleanup:60）；05/11 的 mermaid 引用待各自刷新时修。
- 02 链接文件名教训：真实名是 19-Web与浏览器**观测**.md、25-构建与发布.md（不是概测/发布链）。
- 官方校验器跑全库约 90s，建议落盘 /tmp/anchor-full.txt 再 grep 单篇。
