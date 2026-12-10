#!/usr/bin/env bash
# ==============================================================================
# Rea 仓库 Fork 上游同步脚本 (git-fork-sync-script 范式)
# ==============================================================================
# 用途：
#   1. 自动将 fork 的 main 分支严格对齐上游 upstream/main (reset --hard)
#   2. 将工作分支 (默认 adrian) 对齐到最新 main (支持 merge 或 rebase 模式)
#   3. 全程自动 stash/恢复未提交改动(含未跟踪文件)，且只还原自己那条 stash
#   4. 收尾自动触发 codegraph 索引同步并保证工具目录正确被 gitignore 覆盖
#
# 用法：
#   ./sync.sh --dry-run                      # 演练预览
#   ./sync.sh                                # 默认 merge 模式
#   SYNC_MODE=rebase ./sync.sh               # 切 rebase 模式
# ==============================================================================

set -euo pipefail

# ── 可配置项 ──────────────────────────────────────────────────
UPSTREAM_REMOTE="${UPSTREAM_REMOTE:-upstream}"
UPSTREAM_URL="${UPSTREAM_URL:-git@github.adrian9778:morluto/rea.git}"
MAIN_REMOTE="${MAIN_REMOTE:-origin}"
MAIN_BRANCH="${MAIN_BRANCH:-main}"
DOCS_BRANCH="${DOCS_BRANCH:-adrian}"
SYNC_MODE="${SYNC_MODE:-merge}"          # merge | rebase
CODEGRAPH_INDEX="${CODEGRAPH_INDEX:-auto}" # auto | on | off
IGNORE_DIRS=(".codegraph" ".progress")
# ──────────────────────────────────────────────────────────────

DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

log()  { printf '\033[1;34m[sync]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[sync]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[sync]\033[0m %s\n' "$*" >&2; exit 1; }

run() {
  if (( DRY_RUN )); then log "(dry-run) $*"; else log "$*"; "$@"; fi
}

cd_to_git_root() {
  local toplevel
  toplevel="$(git rev-parse --show-toplevel 2>/dev/null)" \
    || die "不在 git 仓库里"
  cd "$toplevel"
}

# 1. 确保在根目录 & 非 detached HEAD
cd_to_git_root
[[ -n "$(git branch --show-current)" ]] || die "detached HEAD, 先切到分支"

# 2. 校验 SYNC_MODE
[[ "$SYNC_MODE" == "merge" || "$SYNC_MODE" == "rebase" ]] || die "SYNC_MODE 只能是 merge 或 rebase, 当前: $SYNC_MODE"

# 3. 配置 upstream remote（如果还没配或 URL 不对）
setup_upstream() {
  if ! git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then
    run git remote add "$UPSTREAM_REMOTE" "$UPSTREAM_URL"
  else
    local cur_url
    cur_url="$(git remote get-url "$UPSTREAM_REMOTE")"
    if [[ "$cur_url" != "$UPSTREAM_URL" ]]; then
      run git remote set-url "$UPSTREAM_REMOTE" "$UPSTREAM_URL"
    fi
  fi
}

# 4. Stash 管理（只管自己那条）
STASHED=0
STASH_SHA=""
stash_workdir() {
  if [[ -z "$(git status --porcelain)" ]]; then STASHED=0; return; fi
  if (( DRY_RUN )); then log "(dry-run) git stash push --include-untracked ..."; STASHED=0; return; fi
  local out
  out="$(git stash push --include-untracked -m "sync.sh auto-stash $(date '+%F %T')")" || die "stash 失败"
  log "$out"
  STASHED=1
  STASH_SHA="$(git rev-parse 'stash@{0}' 2>/dev/null || true)"
}

restore_one_stash() {
  if (( ! STASHED )); then return; fi
  if [[ -z "$STASH_SHA" ]]; then warn "未记录到本次 stash 的 SHA, 跳过自动还原"; return; fi
  local match
  match="$(git stash list --format='%H %gd' | awk -v s="$STASH_SHA" '$1==s{print $2; exit}')"
  if [[ -z "$match" ]]; then warn "本次 stash 已不在栈中, 跳过还原"; STASHED=0; return; fi
  if git stash apply --index "$match"; then
    git stash drop "$match" >/dev/null 2>&1 || true
    STASHED=0
  else
    warn "stash 还原有冲突, 改动仍保留在 $match, 请手动处理"
  fi
}
restore_stash() { restore_one_stash; }

# 5. 失败恢复钩子
BACKUP_BRANCH=""
restore_on_failure() {
  local rc=$?
  trap - EXIT
  git checkout -f "$DOCS_BRANCH" >/dev/null 2>&1 || true
  git rebase --abort >/dev/null 2>&1 || true
  git merge --abort >/dev/null 2>&1 || true
  if [[ -n "$BACKUP_BRANCH" ]] && git show-ref --verify -q "refs/heads/$BACKUP_BRANCH"; then
    git reset --hard "$BACKUP_BRANCH" >/dev/null 2>&1 || true
  else
    git reset --hard >/dev/null 2>&1 || true
  fi
  if (( STASHED )); then
    warn "中途失败(rc=$rc), 恢复现场与 stash 改动"
    restore_one_stash
  fi
  if [[ -n "$BACKUP_BRANCH" ]]; then
    warn "$DOCS_BRANCH 已恢复到同步前状态, $BACKUP_BRANCH 保留作回滚锚点"
  fi
  exit "$rc"
}

trap restore_on_failure EXIT

# 6. 同步 main
sync_main() {
  run git fetch --no-tags "$UPSTREAM_REMOTE" --prune
  run git fetch "$MAIN_REMOTE" --prune
  if (( DRY_RUN )); then
    log "(dry-run) 跳过 main 硬重置"
    run git push --force-with-lease "$MAIN_REMOTE" "$MAIN_BRANCH"
    return
  fi
  local local_main upstream_main
  local_main="$(git rev-parse "$MAIN_BRANCH")"
  upstream_main="$(git rev-parse "$UPSTREAM_REMOTE/$MAIN_BRANCH")"
  if [[ "$local_main" == "$upstream_main" ]]; then
    log "$MAIN_BRANCH 已与上游一致"
  else
    local ahead
    ahead="$(git rev-list --count "${UPSTREAM_REMOTE}/${MAIN_BRANCH}..${MAIN_BRANCH}")"
    if [[ "$ahead" -gt 0 ]]; then
      warn "本地 $MAIN_BRANCH 有 $ahead 个独有提交, 将被 reset --hard 丢弃(reflog可找回)"
    fi
    run git checkout "$MAIN_BRANCH"
    run git reset --hard "$UPSTREAM_REMOTE/$MAIN_BRANCH"
  fi
  run git push --force-with-lease "$MAIN_REMOTE" "$MAIN_BRANCH"
}

# 7. 同步工作分支 (adrian)
sync_work() {
  if ! git show-ref --verify -q "refs/heads/$DOCS_BRANCH"; then
    if git ls-remote --exit-code --heads "$MAIN_REMOTE" "$DOCS_BRANCH" >/dev/null 2>&1; then
      run git fetch "$MAIN_REMOTE" "$DOCS_BRANCH"
      run git checkout -b "$DOCS_BRANCH" "$MAIN_REMOTE/$DOCS_BRANCH"
    else
      run git checkout -b "$DOCS_BRANCH"
      run git push -u "$MAIN_REMOTE" "$DOCS_BRANCH"
    fi
    return
  fi
  run git checkout "$DOCS_BRANCH"
  if git ls-remote --exit-code --heads "$MAIN_REMOTE" "$DOCS_BRANCH" >/dev/null 2>&1; then
    run git fetch "$MAIN_REMOTE" "$DOCS_BRANCH"
    [[ "$(git rev-parse "$DOCS_BRANCH")" == "$(git rev-parse "$MAIN_REMOTE/$DOCS_BRANCH")" ]] \
      || die "本地 $DOCS_BRANCH 与远端不一致, 先手动处理"
  else
    run git push -u "$MAIN_REMOTE" "$DOCS_BRANCH"
  fi
  [[ "$(git rev-parse "$DOCS_BRANCH")" == "$(git rev-parse "$MAIN_BRANCH")" ]] && { log "工作分支已与 main 一致"; return; }

  local backup="${DOCS_BRANCH}-backup"
  run git branch -f "$backup" "$DOCS_BRANCH"
  BACKUP_BRANCH="$backup"

  local base unique
  base="$(git merge-base "$DOCS_BRANCH" "$MAIN_BRANCH")"
  unique="$(git rev-list --count "$base..$DOCS_BRANCH")"
  [[ "$unique" -eq 0 ]] && { log "无独有提交, 快进到 main"; run git reset --hard "$MAIN_BRANCH"; if [[ -n "$BACKUP_BRANCH" ]]; then git branch -D "$BACKUP_BRANCH"; BACKUP_BRANCH=""; fi; return; }

  if [[ "$SYNC_MODE" == "rebase" ]]; then
    log "$DOCS_BRANCH 有 $unique 个独有提交, [rebase] 重放到 $MAIN_BRANCH 之后"
    run git rebase "$MAIN_BRANCH"
    run git push --force-with-lease "$MAIN_REMOTE" "$DOCS_BRANCH"
    run git reset --hard "$MAIN_REMOTE/$DOCS_BRANCH"
  else
    log "$DOCS_BRANCH 有 $unique 个独有提交, [merge] 把 $MAIN_BRANCH 合并进来"
    if git merge-base --is-ancestor "$MAIN_BRANCH" "$DOCS_BRANCH"; then
      log "$MAIN_BRANCH 已包含在 $DOCS_BRANCH 中"
    else
      run git merge "$MAIN_BRANCH" --no-edit -m "merge: 同步 $MAIN_BRANCH 到 $DOCS_BRANCH"
    fi
    run git push "$MAIN_REMOTE" "$DOCS_BRANCH"
  fi
  if [[ -n "$BACKUP_BRANCH" ]] && git show-ref --verify -q "refs/heads/$BACKUP_BRANCH"; then
    run git branch -D "$BACKUP_BRANCH"
    BACKUP_BRANCH=""
  fi
}


# 8. 收尾：确保工具目录被 gitignore + 刷新 codegraph
ensure_ignored() {
  local name="$1"
  local cur
  cur="$(git branch --show-current)"
  if [[ "$cur" == "$MAIN_BRANCH" ]]; then
    git check-ignore -q "$name/" 2>/dev/null || \
      warn "$name/ 未被 gitignore 覆盖, 当前在 $MAIN_BRANCH 不做修改"
    return
  fi
  local -a paths=()
  while IFS= read -r p; do paths+=("$p"); done < <(find . -type d -name "$name" -not -path './.git/*' 2>/dev/null)
  (( ${#paths[@]} == 0 )) && paths=("$name")
  local p missing=0
  for p in "${paths[@]}"; do
    git check-ignore -q "$p/" 2>/dev/null || missing=1
  done
  (( missing == 0 )) && return 0
  p="${paths[0]}"
  [[ ! -e "$p" ]] && return
  run bash -c 'printf "\n%s/\n" >> "$1"' _ "$PWD/.gitignore" "$name"
  warn "已在 $cur 的 .gitignore 追加 $name/"
}

finalize_codegraph() {
  [[ "$CODEGRAPH_INDEX" == "off" ]] && return
  local d
  for d in "${IGNORE_DIRS[@]}"; do
    ensure_ignored "$d"
  done
  if ! command -v codegraph >/dev/null 2>&1; then
    [[ "$CODEGRAPH_INDEX" == "on" ]] && die "CODEGRAPH_INDEX=on 但 PATH 上没有 codegraph"
    return
  fi
  run codegraph status || true
  if [[ -d .codegraph ]]; then
    run codegraph sync || true
  else
    run codegraph init -y || true
  fi
}

# ── 执行主流程 ────────────────────────────────────────────────
log "=== Rea Fork 同步脚本开始 (MODE: $SYNC_MODE) ==="
setup_upstream
stash_workdir

sync_main
sync_work

trap - EXIT
restore_stash
finalize_codegraph

log "=== 同步成功！当前分支: $(git branch --show-current) ==="
