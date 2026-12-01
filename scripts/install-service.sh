#!/usr/bin/env bash
# Per-user services only. Run this script on the device you want to monitor.
set -euo pipefail
umask 077

usage() {
  cat <<'EOF'
Usage:
  install-service.sh agent|hub /absolute/path/labhub /absolute/path/config.json
  install-service.sh collector /absolute/path/labhub
  install-service.sh --uninstall agent|hub|collector

Installs a user LaunchAgent on macOS or a systemd user service on Linux.
Uninstall removes the service; its private configuration is retained.
EOF
}
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
marker='Managed by LabHub installer v1'
uninstall=false
if [[ ${1:-} == --help || ${1:-} == -h ]]; then usage; exit 0; fi
if [[ ${1:-} == --uninstall ]]; then uninstall=true; shift; fi
role=${1:-}
[[ $role == agent || $role == hub || $role == collector ]] || { usage; exit 2; }
shift
if $uninstall; then
  [[ $# == 0 ]] || { usage; exit 2; }
else
  if [[ $role == collector ]]; then
    [[ $# == 1 ]] || { usage; exit 2; }
  else
    [[ $# == 2 ]] || { usage; exit 2; }
    config=$2
    [[ $config == /* && -f $config ]] || fail 'Configuration must be a regular file with an absolute path.'
  fi
  binary=$1
  [[ $binary == /* && -f $binary && -x $binary ]] || fail 'Binary must be an executable regular file with an absolute path.'
fi
# Newlines are not representable safely in every service-file format.
for candidate in "${binary:-}" "${config:-}" "$HOME" "${XDG_DATA_HOME:-}" "${XDG_CONFIG_HOME:-}"; do
  [[ $candidate != *$'\n'* && $candidate != *$'\r'* ]] || fail 'Newlines in paths are unsupported.'
done
os=$(uname -s)
case "$os" in
  Darwin)
    state="$HOME/Library/Application Support/LabHub/$role"
    service="$HOME/Library/LaunchAgents/io.labhub.$role.plist"
    label="io.labhub.$role"
    command -v launchctl >/dev/null || fail 'launchctl is unavailable.'
    ;;
  Linux)
    state="${XDG_DATA_HOME:-$HOME/.local/share}/labhub/$role"
    service="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/labhub-$role.service"
    label="labhub-$role.service"
    [[ $state == /* && $service == /* ]] || fail 'XDG directories must use absolute paths.'
    command -v systemctl >/dev/null || fail 'systemd is unavailable. Run LabHub directly or use your service manager.'
    systemctl --user show-environment >/dev/null || fail 'No systemd user session. Run as the logged-in user, without sudo.'
    ;;
  *) fail "Unsupported platform: $os" ;;
esac
if [[ -e $service ]] && ! grep -Fq "$marker" "$service"; then
  fail "Refusing to replace an unmanaged service: $service"
fi
if $uninstall; then
  if [[ -e $service ]]; then
    if [[ $os == Darwin ]]; then
      launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    else
      systemctl --user disable --now "$label"
    fi
    rm -- "$service"
    [[ $os != Linux ]] || systemctl --user daemon-reload
  fi
  printf 'Service removed. Private files retained at:\n%s\n' "$state"
  exit 0
fi
if [[ -e $state && ! -f $state/.managed-by-labhub ]]; then
  fail "Refusing to overwrite an unmanaged directory: $state"
fi
mkdir -p "$state" "$(dirname "$service")"
chmod 700 "$state"
printf '%s\n' "$marker" > "$state/.managed-by-labhub"
# Stage before stopping an existing installation; installing from its own files is safe.
stage=$(mktemp -d "$state/.install.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
cp -- "$binary" "$stage/labhub"
chmod 700 "$stage/labhub"
if [[ $role != collector ]]; then
  cp -- "$config" "$stage/config.json"
  chmod 600 "$stage/config.json"
fi
if [[ -e $service ]]; then
  if [[ $os == Darwin ]]; then
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  else
    systemctl --user stop "$label"
  fi
fi
mv -f -- "$stage/labhub" "$state/labhub"
if [[ $role != collector ]]; then mv -f -- "$stage/config.json" "$state/config.json"; fi
if [[ $os == Darwin ]]; then
  xml() { printf '%s' "$1" | sed -e 's/\&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' -e "s/'/\&apos;/g"; }
  config_args=''
  if [[ $role != collector ]]; then
    config_args="<string>--config</string><string>$(xml "$state/config.json")</string>"
  fi
  cat > "$stage/service" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- $marker -->
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array>
<string>$(xml "$state/labhub")</string><string>$role</string>
$config_args
</array>
<key>WorkingDirectory</key><string>$(xml "$state")</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ThrottleInterval</key><integer>15</integer>
<key>ProcessType</key><string>Background</string>
</dict></plist>
EOF
  /usr/bin/plutil -lint "$stage/service" >/dev/null
  mv -f -- "$stage/service" "$service"
  launchctl bootstrap "gui/$(id -u)" "$service"
  printf 'Started %s. Status: launchctl print gui/%s/%s\n' "$label" "$(id -u)" "$label"
else
  systemd_path() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//%/%%}
    value=${value//\$/\$\$}
    printf '"%s"' "$value"
  }
  # WorkingDirectory consumes the complete value and does not accept shell quotes.
  systemd_directory() { local value=$1; printf '%s' "${value//%/%%}"; }
  config_args=''
  if [[ $role != collector ]]; then config_args=" --config $(systemd_path "$state/config.json")"; fi
  cat > "$stage/service" <<EOF
# $marker
[Unit]
Description=LabHub $role
After=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/env -- $(systemd_path "$state/labhub") $role$config_args
WorkingDirectory=$(systemd_directory "$state")
Restart=on-failure
RestartSec=15
UMask=0077

[Install]
WantedBy=default.target
EOF
  mv -f -- "$stage/service" "$service"
  systemctl --user daemon-reload
  systemctl --user enable --now "$label"
  printf 'Started %s. Logs: journalctl --user -u %s -f\n' "$label" "$label"
  printf 'To keep it running after logout, enable lingering for your user: loginctl enable-linger %s\n' "$(id -un)"
fi
if [[ $role != collector ]]; then
  printf 'Private configuration copied to:\n%s/config.json\n' "$state"
  printf 'Future pairing or configuration changes must update this installed copy.\n'
fi
