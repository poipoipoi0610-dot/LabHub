#!/bin/bash
# Finder entry point in the complete macOS download.
set -euo pipefail
umask 077

fail() { printf '%s\n' "$*" >&2; exit 1; }
port=${1:-7331}
[[ $# -le 1 && $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port >= 1024 && port <= 65535 )) ||
  fail '用法 / Usage: Start LabHub.command [1024–65535]'
cli="$(cd "$(dirname "$0")" && pwd)/labhub"
[[ -x "$cli" ]] || fail '请从完整 Mac 工具包启动，保留旁边的 labhub 文件。 / Open this launcher beside labhub in the extracted Mac toolkit.'
address="127.0.0.1:$port"
if /usr/bin/nc -z -w 1 127.0.0.1 "$port" 2>/dev/null; then
  fail "$address 已被占用。已有 Hub 请直接在 LabHub 设置中连接。 / Port in use. For an existing Hub, open LabHub Settings to connect."
fi

root=${LABHUB_QUICKSTART_ROOT:-"$HOME/Library/Application Support/LabHub"}
state="$root/Quickstart"
if [[ $port != 7331 ]]; then state="$root/Quickstart-$port"; fi
mkdir -p "$state"
hub="$state/hub.json"
agent="$state/my-mac.agent.json"
if [[ ! -f "$hub" && -e "$agent" ]]; then
  fail "缺少汇总端配置，请从备份恢复。 / Restore the missing Hub configuration from backup: $hub"
fi
if [[ ! -e "$hub" ]]; then "$cli" init --config "$hub"; fi
if [[ ! -e "$agent" ]]; then
  name=$(/usr/sbin/scutil --get ComputerName 2>/dev/null) || name="My Mac"
  "$cli" pair --config "$hub" --id my-mac --name "$name" --url "http://$address" --out "$agent"
fi

hub_pid=''
agent_pid=''
stop_session() {
  local child
  for child in "$agent_pid" "$hub_pid"; do
    if [[ -n "$child" ]]; then kill -TERM "$child" 2>/dev/null || true; fi
  done
  wait || true
}
trap stop_session EXIT
trap 'exit 0' INT TERM HUP
"$cli" hub --config "$hub" --listen "$address" &
hub_pid=$!
# Verify this instance owns the listener before the agent sends its first report.
for ((attempt=0; attempt<50; attempt++)); do
  if ! kill -0 "$hub_pid" 2>/dev/null; then break; fi
  if /usr/sbin/lsof -nP -a -p "$hub_pid" -iTCP@"$address" -sTCP:LISTEN >/dev/null; then
    "$cli" agent --config "$agent" &
    agent_pid=$!
    break
  fi
  sleep 0.1
done
[[ -n "$agent_pid" ]] || fail "启动失败，请查看上方信息。 / Could not start the Hub at $address. See the message above."

printf '\n在 LabHub 的「设置」中填写以下两项，再点「保存并连接」。\nIn LabHub Settings, enter these values and choose Save and Connect.\n\n'
printf '汇总端地址 / Hub address: http://%s\n查看令牌 / Viewer token:\n' "$address"
"$cli" token --config "$hub"
printf '\n保持此窗口打开。按 Control-C 停止，下次双击可继续。\nKeep this window open. Press Control-C to stop. Double-click the launcher to resume.\n\n'

while kill -0 "$hub_pid" 2>/dev/null && kill -0 "$agent_pid" 2>/dev/null; do sleep 1; done
fail '服务已退出，请查看上方信息。 / A process exited. See the message above.'
