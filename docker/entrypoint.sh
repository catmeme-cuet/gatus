#!/bin/sh
# 容器入口脚本: 启动前从对象存储同步 gatus 配置到本地, 运行期间定时检测本地配置变化并回传对象存储.
# 本地配置路径由 GATUS_CONFIG_PATH 决定(默认 /config/config.yaml), 仅支持单个配置文件.

set -eu

log() {
  printf '%s [config-sync] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

CONFIG_PATH="${GATUS_CONFIG_PATH:-/config/config.yaml}"
SYNC_REMOTE="${SYNC_REMOTE:-}"
SYNC_INTERVAL="${SYNC_INTERVAL:-60}"
SYNC_KEEP="${SYNC_KEEP:-10}"

if [ -z "$SYNC_REMOTE" ]; then
  log "SYNC_REMOTE is required, for example SYNC_REMOTE=obj:bucket/gatus"
  exit 1
fi
if [ -d "$CONFIG_PATH" ]; then
  log "GATUS_CONFIG_PATH=$CONFIG_PATH is a directory, only a single config file is supported"
  exit 1
fi
case "$SYNC_INTERVAL" in
  ''|*[!0-9]*)
    log "SYNC_INTERVAL=$SYNC_INTERVAL must be a positive integer"
    exit 1
    ;;
esac
case "$SYNC_KEEP" in
  ''|*[!0-9]*)
    log "SYNC_KEEP=$SYNC_KEEP must be a positive integer"
    exit 1
    ;;
esac
if [ "$SYNC_INTERVAL" -le 0 ] || [ "$SYNC_KEEP" -le 0 ]; then
  log "SYNC_INTERVAL and SYNC_KEEP must be positive integers"
  exit 1
fi

SYNC_REMOTE="${SYNC_REMOTE%/}"
REMOTE_LATEST="${SYNC_REMOTE}/latest.yaml"
REMOTE_HISTORY="${SYNC_REMOTE}/history"

# 计算文件 sha256, 文件不存在时输出空字符串
config_hash() {
  if [ -f "$1" ]; then
    sha256sum "$1" | awk '{print $1}'
  fi
}

# 清理历史快照, 文件名按 UTC 时间戳字典序排列即时间顺序, 只保留最新的 SYNC_KEEP 份
prune_history() {
  if ! listing="$(rclone lsf --files-only "$REMOTE_HISTORY" 2>/dev/null)"; then
    log "failed to list history directory $REMOTE_HISTORY, skip pruning"
    return 0
  fi
  files="$(printf '%s\n' "$listing" | grep -E '^config-[0-9TZ]+\.yaml$' | sort || true)"
  if [ -z "$files" ]; then
    return 0
  fi
  count="$(printf '%s\n' "$files" | wc -l | tr -d ' ')"
  excess=$((count - SYNC_KEEP))
  if [ "$excess" -le 0 ]; then
    return 0
  fi
  printf '%s\n' "$files" | head -n "$excess" | while IFS= read -r name; do
    if rclone deletefile "$REMOTE_HISTORY/$name"; then
      log "deleted old snapshot $name"
    else
      log "failed to delete old snapshot $name"
    fi
  done
}

# 上传当前配置: 先写带 UTC 时间戳的历史副本, 成功后再更新 latest.yaml, 最后清理超出保留份数的旧副本
upload_config() {
  path="$1"
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  snapshot="${REMOTE_HISTORY}/config-${ts}.yaml"
  if ! rclone copyto --retries 3 "$path" "$snapshot"; then
    log "failed to upload snapshot $snapshot"
    return 1
  fi
  if ! rclone copyto --retries 3 "$path" "$REMOTE_LATEST"; then
    log "failed to update $REMOTE_LATEST"
    return 1
  fi
  prune_history
  return 0
}

mkdir -p "$(dirname "$CONFIG_PATH")"
tmp_config="${CONFIG_PATH}.rclone-tmp"
tmp_err="$(mktemp)"
rc=0
rclone copyto --retries 3 "$REMOTE_LATEST" "$tmp_config" 2>"$tmp_err" || rc=$?

if [ "$rc" -eq 0 ]; then
  mv "$tmp_config" "$CONFIG_PATH"
  log "loaded config from $REMOTE_LATEST"
elif [ "$rc" -eq 3 ] || [ "$rc" -eq 4 ]; then
  # rclone 对远端文件不存在返回退出码 3(directory not found) 或 4(file not found), 视为首次启动
  rm -f "$tmp_config"
  if [ ! -f "$CONFIG_PATH" ]; then
    log "remote config $REMOTE_LATEST does not exist and local $CONFIG_PATH is missing, cannot initialize"
    exit 1
  fi
  log "remote config $REMOTE_LATEST does not exist, first startup: uploading local $CONFIG_PATH as the initial version"
  if ! upload_config "$CONFIG_PATH"; then
    log "failed to upload initial config"
    exit 1
  fi
else
  log "failed to load $REMOTE_LATEST (rclone exit $rc): $(tr '\n' ' ' < "$tmp_err")"
  rm -f "$tmp_config"
  exit 1
fi
rm -f "$tmp_err"

# 后台同步循环: 对比本地配置 sha256 与上次同步的哈希, 有变化才上传
sync_loop() {
  last_hash="$(config_hash "$CONFIG_PATH")"
  while true; do
    sleep "$SYNC_INTERVAL"
    current_hash="$(config_hash "$CONFIG_PATH")"
    if [ -z "$current_hash" ]; then
      log "local config $CONFIG_PATH is missing, skip this cycle"
      continue
    fi
    if [ -z "$last_hash" ]; then
      # 内存中没有上次同步的哈希, 先与对象存储中的最新配置比较, 相同则只记录哈希不上传
      remote_tmp="${CONFIG_PATH}.remote-tmp"
      rc=0
      rclone copyto --retries 3 "$REMOTE_LATEST" "$remote_tmp" 2>/dev/null || rc=$?
      if [ "$rc" -eq 0 ]; then
        remote_hash="$(config_hash "$remote_tmp")"
        rm -f "$remote_tmp"
        if [ "$remote_hash" = "$current_hash" ]; then
          last_hash="$current_hash"
          log "local config matches remote $REMOTE_LATEST, recorded hash $current_hash"
          continue
        fi
      elif [ "$rc" -eq 3 ] || [ "$rc" -eq 4 ]; then
        rm -f "$remote_tmp"
      else
        rm -f "$remote_tmp"
        log "failed to read $REMOTE_LATEST for comparison (rclone exit $rc), retry next cycle"
        continue
      fi
    elif [ "$current_hash" = "$last_hash" ]; then
      continue
    fi
    if upload_config "$CONFIG_PATH"; then
      last_hash="$current_hash"
      log "uploaded config change to $SYNC_REMOTE, sha256=$current_hash"
    else
      log "upload failed, retry next cycle, sha256=$current_hash"
    fi
  done
}

export GATUS_CONFIG_PATH="$CONFIG_PATH"
sync_loop &
log "started background config sync loop, interval=${SYNC_INTERVAL}s, keep=${SYNC_KEEP}, remote=$SYNC_REMOTE"
exec /gatus
