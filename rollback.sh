#!/bin/bash
#
# Return the machine to the system configuration that was running before
# the last deploy.
#
#   ./rollback.sh                    roll back to the recorded previous system
#   ./rollback.sh --to <store-path>  roll back to a specific system
#   ./rollback.sh --list             show the available system generations
#   ./rollback.sh --settings         only put the always-on settings, Remote
#                                    Login and Screen Sharing back
#   ./rollback.sh --settings --only screen-sharing,remote-access
#                                    only those of them (deploy.sh uses it
#                                    after a failed activation)
#
# This re-activates the previous configuration; it does not delete files in
# any home directory. Run it in the account that deployed, the
# maintenance administrator account: the record of the last deploy is kept
# there, and everything but --list needs administrator rights.
#
# The always-on settings (power, auto-logout, macOS update installation)
# live in macOS, not in the Nix store, so re-activating an older
# configuration does not undo them. When the configuration being returned
# to does not carry them, the values recorded before they were first applied
# are put back as well. --settings does only that, for a machine that has no
# earlier configuration to return to, for these settings and for Remote
# Login alike.
#
# Remote Login and its list of who may use it also live in macOS. When the
# configuration being returned to does not carry Tailscale and SSH, the Mac
# first leaves the Tailscale network it is signed in to, and afterwards
# Remote Login and its list are put back as they were recorded, and
# Tailscale's own record of this Mac is deleted.
#
# So do Screen Sharing, its list, the legacy VNC password switch and the
# remote-desktop program's start in the maintenance administrator's desktop:
# when the configuration being returned to does not carry Screen Sharing,
# they are put back as they were recorded.
set -euo pipefail

cd "$(dirname "$0")"
# shellcheck source=lib/common.sh
. ./lib/common.sh
# shellcheck source=lib/system-guard.sh
. ./lib/system-guard.sh
# shellcheck source=lib/always-on.sh
. ./lib/always-on.sh
# shellcheck source=lib/remote-access.sh
. ./lib/remote-access.sh
# shellcheck source=lib/screen-sharing.sh
. ./lib/screen-sharing.sh
banner

# Put one machine-level preference back: delete it when it did not exist.
# A value that is already what was recorded is left alone.
restore_default() {
  local domain="$1" key="$2" type="$3" recorded="$4"
  [ "$(sys_default "$domain" "$key")" != "${recorded#absent}" ] || return 0
  case "$type:$recorded" in
    *:absent) run_mut sudo defaults delete "$domain" "$key" ;;
    -bool:1) run_mut sudo defaults write "$domain" "$key" -bool true ;;
    -bool:0) run_mut sudo defaults write "$domain" "$key" -bool false ;;
    -int:*) is_number "$recorded" && run_mut sudo defaults write "$domain" "$key" -int "$recorded" ;;
    *) return 1 ;;
  esac
}

# The same for one power setting on one power source.
restore_power() {
  local src="$1" setting="$2" recorded="$3"
  is_number "$recorded" || return 1
  ! pm_source_is "$src" "$setting" "$recorded" || return 0
  run_mut sudo pmset "-$src" "$setting" "$recorded"
}

# Put back what the system activation recorded before it first applied the
# always-on settings, check each value by reading it, and set the record
# aside so that a later activation records afresh.
restore_always_on() {
  local key value src setting failed=0

  [ -r "$ALWAYS_ON_BEFORE" ] ||
    die "没有找到 7×24 在线设置启用前的原值记录（${ALWAYS_ON_BEFORE}），无法恢复。"
  info "把电源、自动退出登录和系统更新的设置恢复为启用 7×24 在线设置之前的值..."

  # Not on stdin: sudo may want the terminal.
  while IFS='=' read -r key value <&3; do
    case "$key" in
      pmset.[bcu].sleep | pmset.[bcu].autorestart | pmset.[bcu].womp)
        src="${key#pmset.}"
        src="${src%%.*}"
        setting="${key##*.}"
        if restore_power "$src" "$setting" "$value"; then
          is_dry_run || pm_source_is "$src" "$setting" "$value" || {
            fail "pmset ${setting} 没有恢复为 ${value}（当前 $(pm_show "$setting")）"
            failed=1
          }
        else
          fail "未能恢复 pmset ${setting}（记录值「${value}」）"
          failed=1
        fi
        ;;
      autologout)
        if restore_default "$GLOBAL_PREFS" "$AUTOLOGOUT_KEY" -int "$value"; then
          is_dry_run || [ "$(sys_default "$GLOBAL_PREFS" "$AUTOLOGOUT_KEY")" = "${value#absent}" ] || {
            fail "自动退出登录的设置没有恢复为记录值「${value}」"
            failed=1
          }
        else
          fail "未能恢复自动退出登录的设置（记录值「${value}」）"
          failed=1
        fi
        ;;
      macos-update-install)
        if restore_default "$SOFTWARE_UPDATE_PREFS" "$UPDATE_INSTALL_KEY" -bool "$value"; then
          # As in modules/always-on.sh: a value written with defaults may
          # not last a restart, and nothing here can make it.
          is_dry_run || warn "「自动安装 macOS 更新」的开关已用命令写回原值。用命令写入的这个开关在一台新机器上重启后没有保持：重启后在「系统设置 > 通用 > 软件更新」里点「自动更新」旁边的 ⓘ 核对。"
          is_dry_run || [ "$(sys_default "$SOFTWARE_UPDATE_PREFS" "$UPDATE_INSTALL_KEY")" = "${value#absent}" ] || {
            fail "macOS 更新自动安装的设置没有恢复为记录值「${value}」"
            failed=1
          }
        else
          fail "未能恢复 macOS 更新自动安装的设置（记录值「${value}」）"
          failed=1
        fi
        ;;
    esac
  done 3<"$ALWAYS_ON_BEFORE"

  if is_dry_run; then
    return 0
  fi
  [ "$failed" = "0" ] ||
    die "有设置没有恢复，记录仍保留在 ${ALWAYS_ON_BEFORE}。处理上面的错误后运行 ./rollback.sh --settings 重试。"
  sudo mv -f "$ALWAYS_ON_BEFORE" "$ALWAYS_ON_BEFORE.restored"
  ok "已恢复为启用前的值（记录已改名为 ${ALWAYS_ON_BEFORE}.restored）"
  if [ -e "$AUTO_LOGIN_MARKER" ]; then
    warn "本机开启了自动登录，但断电后自动开机等设置已恢复原值。不再需要自动登录时请运行 ./auto-login.sh disable。"
  fi
}

# Sign the Mac out of the Tailscale network it is in, while the system that
# runs Tailscale is still the current one. The device then still shows in
# that network's admin page until its owner removes it.
leave_tailscale() {
  local ts
  ts="$(sys_tailscale "$1")"
  [ -x "$ts" ] && launchctl print "system/$TS_LABEL" >/dev/null 2>&1 || return 0
  if run_mut sudo "$ts" logout; then
    is_dry_run || ok "本机已退出 Tailscale 登录"
  else
    warn "未能退出 Tailscale 登录。回退后会删除本机的 Tailscale 记录，本机不会再连进那个网络；请让网络的所有者在其 Tailscale 管理页面里删除这台设备。"
  fi
}

# Put Remote Login and its list back as the system activation recorded them
# before it first changed them, check each by reading it, delete
# Tailscale's own record of this Mac, and set the record aside so that a
# later activation records afresh.
restore_remote_access() {
  local login group field value failed=0
  [ -r "$REMOTE_ACCESS_BEFORE" ] ||
    die "没有找到远程登录启用前的原状记录（${REMOTE_ACCESS_BEFORE}），无法恢复。"
  info "把远程登录（SSH）恢复为启用前的状态..."

  login="$(remote_access_before remote-login)"
  case "$login" in
    Off)
      if remote_login_on; then
        run_mut sudo launchctl bootout "system/$SSHD_LABEL" || true
        run_mut sudo launchctl disable "system/$SSHD_LABEL" || true
        is_dry_run || ! remote_login_on || {
          fail "远程登录没有关闭（launchd 服务 ${SSHD_LABEL} 仍然加载）"
          failed=1
        }
      fi
      ;;
    On) ;;
    *)
      fail "记录里的远程登录状态无法识别（「${login}」）"
      failed=1
      ;;
  esac

  group="$(remote_access_before access-group)"
  case "$group" in
    absent)
      ! ssh_group_exists || run_mut sudo dscl . -delete "$SSH_GROUP" || true
      is_dry_run || ! ssh_group_exists || {
        fail "「远程登录」的用户列表没有恢复（启用前不存在）"
        failed=1
      }
      ;;
    present)
      # Each field exactly as recorded: account names, account IDs and
      # nested groups, one word each.
      for field in GroupMembership:access-members GroupMembers:access-member-ids NestedGroups:access-nested; do
        value="$(remote_access_before "${field#*:}")"
        field="${field%%:*}"
        [ "$(ssh_group_field "$field")" != "$value" ] || continue
        if [ -n "$(ssh_group_field "$field")" ]; then
          run_mut sudo dscl . -delete "$SSH_GROUP" "$field" || true
        fi
        # shellcheck disable=SC2086
        [ -z "$value" ] || run_mut sudo dscl . -create "$SSH_GROUP" "$field" $value || true
        is_dry_run || [ "$(ssh_group_field "$field")" = "$value" ] || {
          fail "「远程登录」的用户列表没有恢复为记录的内容（${field}）"
          failed=1
        }
      done
      ;;
    *)
      fail "记录里的远程登录用户列表无法识别（「${group}」）"
      failed=1
      ;;
  esac

  if [ -e "$TS_STATE_DIR" ]; then
    run_mut sudo rm -rf "$TS_STATE_DIR" || true
    is_dry_run || [ ! -e "$TS_STATE_DIR" ] || {
      fail "未能删除 Tailscale 的本机记录（${TS_STATE_DIR}）"
      failed=1
    }
  fi

  if is_dry_run; then
    return 0
  fi
  [ "$failed" = "0" ] ||
    die "有设置没有恢复，记录仍保留在 ${REMOTE_ACCESS_BEFORE}。处理上面的错误后再运行一次 ./rollback.sh。"
  sudo mv -f "$REMOTE_ACCESS_BEFORE" "$REMOTE_ACCESS_BEFORE.restored"
  ok "远程登录已恢复为启用前的状态（记录已改名为 ${REMOTE_ACCESS_BEFORE}.restored）"
}

# Put Screen Sharing back as the system activation recorded it before it
# first changed it, check each part by reading it, and set the record aside
# so that a later activation records afresh.
restore_screen_sharing() {
  local service group field value ops ops_uid recorded failed=0
  [ -r "$SCREEN_SHARING_BEFORE" ] ||
    die "没有找到屏幕共享启用前的原状记录（${SCREEN_SHARING_BEFORE}），无法恢复。"
  info "把屏幕共享恢复为启用前的状态..."

  service="$(screen_sharing_before service)"
  case "$service" in
    not-loaded)
      if screen_sharing_on; then
        run_mut sudo launchctl bootout "system/$SS_LABEL" || true
        run_mut sudo launchctl disable "system/$SS_LABEL" || true
        is_dry_run || ! screen_sharing_on || {
          fail "屏幕共享没有关闭（launchd 服务 ${SS_LABEL} 仍然加载）"
          failed=1
        }
      fi
      ;;
    loaded) ;;
    *)
      fail "记录里的屏幕共享状态无法识别（「${service}」）"
      failed=1
      ;;
  esac

  # The list: its fields as recorded, then under the name it had. "All
  # users" (disabled) is the same list renamed aside, as System Settings
  # does it.
  group="$(screen_sharing_before access-group)"
  case "$group" in
    absent)
      ! ss_group_exists || run_mut sudo dscl . -delete "$SS_GROUP" || true
      is_dry_run || ! ss_group_exists || {
        fail "屏幕共享的用户列表没有恢复（启用前不存在）"
        failed=1
      }
      ;;
    present | disabled)
      recorded="$SS_GROUP"
      if [ "$group" = disabled ] && ! ss_group_exists && ss_group_off_exists; then
        recorded="$SS_GROUP_OFF"
      fi
      for field in GroupMembership:access-members GroupMembers:access-member-ids NestedGroups:access-nested; do
        value="$(screen_sharing_before "${field#*:}")"
        field="${field%%:*}"
        [ "$(ss_group_field "$field" "$recorded")" != "$value" ] || continue
        if [ -n "$(ss_group_field "$field" "$recorded")" ]; then
          run_mut sudo dscl . -delete "$recorded" "$field" || true
        fi
        # shellcheck disable=SC2086
        [ -z "$value" ] || run_mut sudo dscl . -create "$recorded" "$field" $value || true
        is_dry_run || [ "$(ss_group_field "$field" "$recorded")" = "$value" ] || {
          fail "屏幕共享的用户列表没有恢复为记录的内容（${field}）"
          failed=1
        }
      done
      if [ "$group" = disabled ] && [ "$recorded" = "$SS_GROUP" ]; then
        run_mut sudo dscl . -change "$SS_GROUP" RecordName "${SS_GROUP#/Groups/}" "${SS_GROUP_OFF#/Groups/}" || true
        is_dry_run || { ! ss_group_exists && ss_group_off_exists; } || {
          fail "屏幕共享没有恢复为「所有用户」"
          failed=1
        }
      fi
      ;;
    *)
      fail "记录里的屏幕共享用户列表无法识别（「${group}」）"
      failed=1
      ;;
  esac

  value="$(screen_sharing_before vnc-legacy)"
  if restore_default "$RM_PREFS" VNCLegacyConnectionsEnabled -bool "$value"; then
    is_dry_run || [ "$(sys_default "$RM_PREFS" VNCLegacyConnectionsEnabled)" = "${value#absent}" ] || {
      fail "「VNC 显示程序可以使用密码控制屏幕」没有恢复为记录值「${value}」"
      failed=1
    }
  else
    fail "未能恢复「VNC 显示程序可以使用密码控制屏幕」（记录值「${value}」）"
    failed=1
  fi

  ops="$(screen_sharing_before ops-account)"
  ops_uid="$(id -u -- "$ops" 2>/dev/null || true)"
  # Through the account's user/<uid> domain, which exists whether or not
  # the account has a desktop session. Like the activation, a failure here
  # does not hold back the rest: it is said, with the command that finishes it.
  if [ "$(screen_sharing_before uu-ops)" = enabled ] && [ -n "$ops_uid" ]; then
    run_mut sudo launchctl enable "user/$ops_uid/$UU_AGENT_LABEL" ||
      warn "未能让 UU远程 重新在账户 ${ops} 的桌面里自动启动。其余设置照常恢复；之后在管理员账户里运行：sudo launchctl enable user/${ops_uid}/${UU_AGENT_LABEL}"
  fi

  if is_dry_run; then
    return 0
  fi
  [ "$failed" = "0" ] ||
    die "有设置没有恢复，记录仍保留在 ${SCREEN_SHARING_BEFORE}。处理上面的错误后再运行一次 ./rollback.sh。"
  sudo mv -f "$SCREEN_SHARING_BEFORE" "$SCREEN_SHARING_BEFORE.restored"
  ok "屏幕共享已恢复为启用前的状态（记录已改名为 ${SCREEN_SHARING_BEFORE}.restored）"
}

auto=0
settings_only=0
# With --settings, which of the recorded settings to put back: all of them,
# unless --only names some (deploy.sh, after a failed activation, names
# only those that activation applied for the first time).
settings_parts="always-on remote-access screen-sharing"
target=""
while [ $# -gt 0 ]; do
  case "$1" in
    --auto) auto=1 ;;
    --settings) settings_only=1 ;;
    --only)
      [ $# -ge 2 ] || die "--only 需要要恢复的设置（always-on、remote-access、screen-sharing，逗号分隔）。"
      settings_parts=""
      for part in ${2//,/ }; do
        case "$part" in
          always-on | remote-access | screen-sharing) settings_parts="$settings_parts $part" ;;
          *) die "--only 里有未知的设置：$part" ;;
        esac
      done
      only_given=1
      shift
      ;;
    --list)
      info "系统配置的历史版本（$SYSTEM_PROFILE-*-link）："
      for link in "$SYSTEM_PROFILE"-*-link; do
        [ -e "$link" ] && printf '  %s -> %s\n' "$link" "$(resolve_link "$link")"
      done
      exit 0
      ;;
    --to)
      [ $# -ge 2 ] || die "--to 需要一个系统配置的路径。"
      target="$2"
      shift
      ;;
    *) die "未知参数：$1" ;;
  esac
  shift
done

require_admin "回退系统配置或恢复系统设置"

[ "${only_given:-0}" = "0" ] || [ "$settings_only" = "1" ] || die "--only 只能和 --settings 一起使用。"

if [ "$settings_only" = "1" ]; then
  [ -z "$target" ] || die "--settings 不能和 --to 一起使用。"
  # A record to put back: it exists, and it is one of those asked for.
  due() {
    case " $settings_parts " in *" $1 "*) ;; *) return 1 ;; esac
    [ -e "$2" ]
  }
  # Whichever of the records exists: a first deploy that failed may have
  # got as far as any of them.
  due always-on "$ALWAYS_ON_BEFORE" || due remote-access "$REMOTE_ACCESS_BEFORE" || due screen-sharing "$SCREEN_SHARING_BEFORE" ||
    die "没有找到 7×24 在线设置启用前的原值记录（${ALWAYS_ON_BEFORE}），无法恢复。"
  if is_dry_run; then
    ! due always-on "$ALWAYS_ON_BEFORE" || restore_always_on
    ! due remote-access "$REMOTE_ACCESS_BEFORE" || restore_remote_access
    ! due screen-sharing "$SCREEN_SHARING_BEFORE" || restore_screen_sharing
    info "[演练] 以上设置未执行。"
    exit 0
  fi
  if [ "$auto" != "1" ]; then
    confirm "将把整机的电源、自动退出登录、系统更新、远程登录（SSH）和屏幕共享设置恢复为本仓库启用它们之前的值。继续？" ||
      die "已取消。"
    ensure_sudo "恢复系统设置"
  fi
  current_system="$(resolve_link "$CURRENT_SYSTEM_LINK")"
  if due always-on "$ALWAYS_ON_BEFORE"; then
    restore_always_on
    if [ "$auto" != "1" ] && sys_declares_always_on "$current_system"; then
      warn "当前系统配置仍然包含 7×24 在线设置：在重新运行 ./bootstrap.sh 之前 ./verify.sh 会报告不一致，重新运行后这些设置会再次启用。"
    fi
  fi
  if due remote-access "$REMOTE_ACCESS_BEFORE"; then
    restore_remote_access
    if [ "$auto" != "1" ] && sys_declares_remote_access "$current_system"; then
      warn "当前系统配置仍然包含 Tailscale 和 SSH：在重新运行 ./bootstrap.sh 之前 ./verify.sh 会报告不一致，重新运行后远程登录会再次打开。"
    fi
  fi
  if due screen-sharing "$SCREEN_SHARING_BEFORE"; then
    restore_screen_sharing
    if [ "$auto" != "1" ] && sys_declares_screen_sharing "$current_system"; then
      warn "当前系统配置仍然包含屏幕共享：在重新运行 ./bootstrap.sh 之前 ./verify.sh 会报告不一致，重新运行后屏幕共享会再次打开。"
    fi
  fi
  exit 0
fi

if [ -z "$target" ]; then
  state_file="$MACSETUP_STATE_DIR/last-deploy"
  [ -r "$state_file" ] ||
    die "没有找到上次部署的记录（${state_file}）。记录在运行部署的账户里：请在那个账户里运行；或者用 ./rollback.sh --list 查看历史版本，再用 --to 指定。"
  target="$(sed -n 's/^previous=//p' "$state_file" | head -n 1)"
  [ -n "$target" ] ||
    die "上次部署是本机的首次部署，没有可回退的系统配置。只恢复 7×24 在线设置启用前的原值，可以运行 ./rollback.sh --settings。"
fi

[ -x "$target/activate" ] ||
  die "系统配置不存在或已被清理：$target"
target="$(resolve_link "$target")"

current_system="$(resolve_link "$CURRENT_SYSTEM_LINK")"
info "回退目标：$target"
ok "该配置管理的账户：$(sys_hm_users "$target" | tr '\n' ' ')"

at_target=0
if [ "$current_system" = "$target" ] && [ "$(resolve_link "$SYSTEM_PROFILE")" = "$target" ]; then
  at_target=1
fi
# The target knows nothing about the always-on settings, so returning to it
# means returning them too. Also true when an earlier run got the system
# back but stopped before the settings.
restore_settings=0
if ! sys_declares_always_on "$target" && [ -e "$ALWAYS_ON_BEFORE" ]; then
  restore_settings=1
  ok "该配置不包含 7×24 在线设置：电源、自动退出登录和系统更新设置也会恢复为启用前的值。"
fi

# The same for Tailscale and Remote Login.
restore_remote=0
if ! sys_declares_remote_access "$target" && [ -e "$REMOTE_ACCESS_BEFORE" ]; then
  restore_remote=1
  ok "该配置不包含 Tailscale 和 SSH：本机会先退出 Tailscale 登录，远程登录（SSH）也会恢复为启用前的状态。"
fi

# The same for Screen Sharing.
restore_screen=0
if ! sys_declares_screen_sharing "$target" && [ -e "$SCREEN_SHARING_BEFORE" ]; then
  restore_screen=1
  ok "该配置不包含屏幕共享：屏幕共享也会恢复为启用前的状态。"
fi

if [ "$at_target" = "1" ] && [ "$restore_settings" = "0" ] && [ "$restore_remote" = "0" ] && [ "$restore_screen" = "0" ]; then
  ok "当前系统已经是该配置，无需回退。"
  exit 0
fi

if is_dry_run; then
  [ "$at_target" = "1" ] || info "[演练] 将把系统回退到 ${target}（未执行）。"
  [ "$at_target" = "1" ] || [ "$restore_remote" = "0" ] || leave_tailscale "$current_system"
  if [ "$restore_settings" = "1" ]; then
    restore_always_on
    info "[演练] 以上设置未执行。"
  fi
  if [ "$restore_remote" = "1" ]; then
    restore_remote_access
    info "[演练] 以上设置未执行。"
  fi
  if [ "$restore_screen" = "1" ]; then
    restore_screen_sharing
    info "[演练] 以上设置未执行。"
  fi
  exit 0
fi

if [ "$auto" != "1" ]; then
  confirm "将把整机的系统配置回退到上面的版本。继续？" || die "已取消。"
  ensure_sudo "回退系统配置"
fi

if [ "$at_target" = "0" ]; then
  [ "$restore_remote" = "0" ] || leave_tailscale "$current_system"
  sudo -H "$NIX_DEFAULT_BIN/nix-env" -p "$SYSTEM_PROFILE" --set "$target"
  sudo "$target/activate"

  [ "$(resolve_link "$CURRENT_SYSTEM_LINK")" = "$target" ] ||
    die "回退后的系统与目标不一致，请联系运维。"
  ok "已回退到：$target"
fi

if [ "$restore_settings" = "1" ]; then
  restore_always_on
fi
if [ "$restore_remote" = "1" ]; then
  restore_remote_access
fi
if [ "$restore_screen" = "1" ]; then
  restore_screen_sharing
fi
