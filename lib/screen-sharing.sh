#!/bin/bash
# shellcheck shell=bash
#
# Read-only facts about Screen Sharing (modules/screen-sharing.nix) and the
# operator Tailscale network. Nothing here needs root or changes anything.
# Source lib/common.sh first.
#
# The functions that print a value print nothing when there is none and
# still succeed, so they are safe to call under `set -e`.
#
# The constants below are used by the scripts that source this file.
# shellcheck disable=SC2034

# Written by the system activation before it first changes Screen Sharing.
SCREEN_SHARING_BEFORE="$MACSETUP_SYSROOT/var/db/macsetup/screen-sharing-before.txt"
# macOS's own Screen Sharing service, and its list of who may use it. With
# "All users" chosen in System Settings the list is renamed to the second
# name and every account may connect.
SS_LABEL="com.apple.screensharing"
SS_PLIST="/System/Library/LaunchDaemons/com.apple.screensharing.plist"
SS_GROUP="/Groups/com.apple.access_screensharing"
SS_GROUP_OFF="/Groups/com.apple.access_screensharing-disabled"
# The legacy VNC password switch ("VNC viewers may control screen with
# password") and Remote Management's own on/off record.
RM_PREFS="/Library/Preferences/com.apple.RemoteManagement"
RM_LAUNCHD="$MACSETUP_SYSROOT/Library/Application Support/Apple/Remote Desktop/RemoteManagement.launchd"
# The remote-desktop program's agent, kept out of the maintenance
# administrator's desktop, and the program's folder: its processes in that
# desktop take the Mac's remote control away from the user account until
# the Mac restarts (F-19).
UU_AGENT_LABEL="com.netease.uuremote.agent"
UU_APP_DIR="/Applications/UURemote.app"

# True when the system closure carries the screen-sharing step.
sys_declares_screen_sharing() {
  grep -Fq 'macsetup screen-sharing:' "$1/activate" 2>/dev/null
}

# True when Screen Sharing is on: its launchd service is loaded.
screen_sharing_on() {
  launchctl print "system/$SS_LABEL" >/dev/null 2>&1
}

ss_group_exists() { dscl . -read "$SS_GROUP" RecordName >/dev/null 2>&1; }
ss_group_off_exists() { dscl . -read "$SS_GROUP_OFF" RecordName >/dev/null 2>&1; }

# One field of a group (Screen Sharing's list by default), the values on
# one line, or nothing.
ss_group_field() {
  { dscl . -read "${2:-$SS_GROUP}" "$1" 2>/dev/null || true; } |
    sed -n "s/^$1:[[:space:]]*//p" | head -n 1
}

# The words of a list, sorted, one line: the same set compares equal.
sorted_words() { printf '%s\n' "$@" | tr ' ' '\n' | sed '/^$/d' | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//'; }

# True when the legacy VNC password is allowed.
vnc_legacy_on() {
  case "$(defaults read "$RM_PREFS" VNCLegacyConnectionsEnabled 2>/dev/null || true)" in
    1 | true | YES) return 0 ;;
    *) return 1 ;;
  esac
}

# True when Remote Management (Apple Remote Desktop) is on.
remote_management_on() {
  grep -q enabled "$RM_LAUNCHD" 2>/dev/null
}

# Whether launchd lets the remote-desktop agent start for one account, read
# from its user/<uid> domain, which exists with or without a desktop
# session (its gui/<uid> domain does not): disabled, enabled, or nothing
# when that cannot be read.
uu_agent_override() {
  local out
  out="$(launchctl print-disabled "user/$1" 2>/dev/null)" || return 0
  if printf '%s\n' "$out" | grep -Eq "\"$UU_AGENT_LABEL\" => (disabled|true)"; then
    printf 'disabled'
  else
    printf 'enabled'
  fi
}

# The remote-desktop program in one account's desktop, by the path of the
# program files and nothing else of the command (the same columns as the
# monitor's): "app N" when N of the program itself (UURemote) and its
# server (UURemoteServer) run there, the part that takes the remote control
# away from the user account (F-19); "agent" when only its background agent
# (UURemoteService) does, which does not; "none"; nothing when the process
# list cannot be read.
uu_in_desktop_of() {
  local out
  out="$(ps -axo pid=,user=,%cpu=,rss=,comm= 2>/dev/null)" && [ -n "$out" ] || return 0
  printf '%s\n' "$out" | awk -v u="$1" -v app="$UU_APP_DIR/Contents/" '
    $2 == u { p = $0; sub(/^ *[0-9]+ +[^ ]+ +[0-9.]+ +[0-9]+ +/, "", p)
      if (p == app "MacOS/UURemote" || p == app "Helpers/UURemoteServer") n++
      else if (p == app "MacOS/UURemoteService") a++ }
    END { if (n) print "app " n; else if (a) print "agent"; else print "none" }'
}

# One field of the record written before the first change, or nothing.
screen_sharing_before() {
  [ -r "$SCREEN_SHARING_BEFORE" ] || return 0
  sed -n "s/^$1=//p" "$SCREEN_SHARING_BEFORE" | head -n 1
}

# The Tailscale network this Mac is signed in to, by its DNS name (as
# `tailscale status` prints MagicDNSSuffix, for example <name>.ts.net), or
# nothing. Only compared, never printed by the scripts.
ts_network() {
  { "$1" status --json --peers=false 2>/dev/null || true; } |
    sed -n 's/^[[:space:]]*"MagicDNSSuffix":[[:space:]]*"\([A-Za-z0-9.-]*\)".*/\1/p' | head -n 1
}

# person_steps USER SYSTEM: the steps of a delivery that only a person can
# do, as far as this Mac shows they are still open. Source lib/monitor.sh
# too. Prints nothing when none is open.
#
#   Screen Sharing turned on by the deploy is refused on a Mac where nobody
#   ever switched it on in System Settings ("not permitted ... Disable and
#   re-enable Screen Sharing"), until it is switched off and on there once
#   (F-20). Open until the monitor has seen a Screen Sharing login succeed.
#
#   An account that never logged in at the Mac's screen runs Apple's welcome
#   screens at its first login, auto-login included, and until someone
#   clicks through them neither its desktop nor the remote-desktop program
#   starts (F-21).
person_steps() {
  local std_user="$1" system="$2" open=""
  if sys_declares_screen_sharing "$system" && [ -z "$(mon_status ss_login_seen_epoch)" ]; then
    open="${open}ss "
  fi
  if [ -n "$std_user" ] && [ "$(console_login_seen "$std_user")" = no ]; then
    open="${open}first-login "
  fi
  [ -n "$open" ] || return 0
  info "还要由人来做的步骤（脚本做不了，交付之前做完）："
  case "$open" in
    *ss\ *)
      note "屏幕共享：在本机一个管理员账户的桌面里（例如经 UU远程 打开的那个），打开「系统设置 > 通用 > 共享」，把「屏幕共享」关掉，再打开（看到它已经打开也要这样做一次）。在这之前，新机器上的屏幕共享会拒绝连接（not permitted ... Disable and re-enable），尽管 ./verify.sh 显示它已打开（F-20）。"
      ;;
  esac
  case "$open" in
    *first-login\ *)
      note "用户账户 ${std_user} 还没有在这台 Mac 的屏幕上登录过：交付之前要用它登录一次，把 macOS 的欢迎设置画面一页一页点完（不登录 Apple 账户，不打开可选项）。点完之前，它的桌面和 UU远程 都不会启动；开机自动登录也会先停在这些画面（F-21）。"
      ;;
  esac
}
