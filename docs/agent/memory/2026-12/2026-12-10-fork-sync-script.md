# 2026-12-10 REA fork 同步脚本 sync.sh

## 结论

- 交付 `scripts/sync.sh`（未提交；初版落仓库根，用户后手动移到 `scripts/` 对齐 skill `git-fork-sync-script` 2026-12-10 新默认落位 `<仓库根>/scripts/sync.sh`）：把 fork `adrian9778/rea` 的 `main` 严格对齐到上游 `morluto/rea`，工作分支 `adrian` 承接自有提交；merge 模式（默认）保原 SHA，rebase 模式可切。
- 用法：`./scripts/sync.sh`（merge）/ `SYNC_MODE=rebase ./scripts/sync.sh`；`--dry-run` 只打印不执行；顶栏变量（UPSTREAM_URL / MAIN_REMOTE / MAIN_BRANCH=main / DOCS_BRANCH=adrian / CODEGRAPH_INDEX=auto / IGNORE_DIRS）全部可环境变量覆盖。脚本自带根目录定位，从 `scripts/` 子目录落位运行正常（移位后 dry-run 实测 rc=0）。
- 8 个场景已在 /tmp fixture bare 仓实测全过（见下方依据）；fixture 已清理，rea 工作区无残留。

## 依据

- 证据链（全部真实命令核实）：origin=git@github.adrian9778:adrian9778/rea.git；上游=morluto/rea（gh api parent.full_name 证实，ls-remote 可达）。main 领先上游 4 / 落后 3067；4 个自有提交（2 个 GitHub 网页 merge + 2 个 docs/source-reader 文档提交，作者 vincent/adrian9778）。
- 用户决策链：先选「严格对齐 reset --hard」→ 发现会丢 4 个自有提交 → 改「转 adrian 分支承接」→ 脚本定位为 main 对齐上游 + adrian 保留自有工作。
- fixture 实测矩阵（/tmp/rea-sync-test.pKixJV，8 场景全过）：
  1. merge 无冲突：rc=0，main==upstream，独有提交原 SHA 保留，backup 分支自动清。
  2. 上游推进后再跑：main 快进，adrian merge main，独有提交仍在。
  3. 既有用户 stash：脚本按 STASH_SHA 精确还原自己那条（栈顶），用户 stash 不动。
  4. merge 冲突：rc=1，trap 恢复 adrian 到 backup，工作区干净，无 MERGE_HEAD 残留。
  5. rebase 冲突：rc=1，同上恢复。
  6. rebase 无冲突：SHA 重写（e10f5a3→f29048c），force-with-lease 推送。
  7. 非法 SYNC_MODE：die 退出 1。
  8. dry-run：全部 (dry-run) 前缀打印，零副作用。
- 关键设计点：
  - 还原用 `STASH_SHA=$(git stash push ...)` 定位自己那条，`git stash pop "$STASH_SHA"`——绝不按栈位 pop，不碰用户原有 stash。
  - 失败恢复顺序：checkout -f adrian → rebase/merge --abort → reset --hard adrian-backup → 还原 stash；backup 分支只在成功后删除。
  - dry-run 模式下凡写状态命令（fetch/checkout/push/stash/branch -f）须先 `git show-ref --verify -q refs/heads/adrian` 守卫再打印，否则引用不存在的 origin/adrian 会污染 stderr 且脚本退出码非 0（实测踩过 3 轮才收敛）。
  - codegraph 收尾在 stash 还原之后（stash --include-untracked 会把未跟踪的 .codegraph 卷走）；CODEGRAPH_INDEX=auto：有 .codegraph 则 sync，无则跳过（fixture 里 off，rea 里 auto 会 init）。
  - merge-tree 预演冲突要用「同文件同一行双向改」或「同路径 add/add」；基于旧基的行尾追加、改 base 行等场景 git 会判自动合并成功，造冲突用例时先用 `git merge-tree --write-tree` 验证 rc=1 再跑。

## 影响遗留

- **真跑已完成（2026-12-10 用户自己执行，事后核查证实）**：upstream remote 已加（git@github.adrian9778:morluto/rea.git）；main == upstream/main（rev-list 0/0）；origin/main == main（ae0d8922db）；adrian = main + 5 个独有提交（2 个网页 merge b5e7fbb/6dcfe80 + 2 个 docs 提交 1e3f02e/9541eb1 + 脚本 merge 提交 e320507「merge: 同步 main 到 adrian」），4 个自有提交全部存活；stash 空栈；结束停在 adrian。
- 脚本未提交（用户拍板提交时机）；`.gitignore` 有一条孤立 `/`（用户手补忽略规则时误留，.gitignore:91）：实测会吞「二级及更深层的未跟踪目录」（如 `docs/agent/`、`docs/agent/memory/`，即开发备注目录被 ignore），但根级目录/文件不受影响——待用户点头后删该行；`.codegraph`/`.progress` 两条规则已生效（check-ignore 实测覆盖 `.codegraph/` 与 `docs/adrian/sourceReader/.progress/`）。
- skill `git-fork-sync-script` 已同步改默认落位 `<仓库根>/scripts/sync.sh`（真源+5 镜像+202 BAK 快照七处 sha256 一致，INDEX.md 第四十六轮/DIRECTORIES.md 核验戳已登记）。
