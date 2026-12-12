#!/bin/bash
#
# Build the system configuration, prove it keeps every account the running
# system manages, then switch to it. Rolls back if activation fails.
#
# Run in the maintenance administrator account (bootstrap.sh runs
# it). The user account is taken from MACSETUP_USER or the running
# system, see prepare.sh.
#
# Safe to rerun: nothing is activated when the built configuration is
# already the running one.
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

use_nix_and_brew_path

require_admin "切换系统配置"
command -v nix >/dev/null 2>&1 ||
  die "未找到 Nix。请运行 ./bootstrap.sh，它会检查并安装缺失的依赖。"
[ -x "$BREW_PREFIX/bin/brew" ] ||
  die "未找到 Homebrew。请运行 ./bootstrap.sh，它会检查并安装缺失的依赖。"

./prepare.sh

info "构建系统配置（只构建，不改动系统）..."
new_system="$(nix_flakes build "path:$PWD#darwinConfigurations.$FLAKE_ATTR.system" \
  --no-link --print-out-paths)"
[ -n "$new_system" ] && [ -x "$new_system/activate" ] ||
  die "构建没有产出可用的系统配置。"
new_system="$(resolve_link "$new_system")"
ok "新配置：$new_system"

current_system="$(resolve_link "$CURRENT_SYSTEM_LINK")"
profile_system="$(resolve_link "$SYSTEM_PROFILE")"

info "检查新配置是否会影响本机已有的账户..."
if [ -z "$current_system" ]; then
  ok "本机还没有 nix-darwin 系统配置，这是首次部署。"
elif problems="$(guard_compare "$current_system" "$new_system")"; then
  ok "当前系统管理的账户、服务和命令在新配置中全部保留。"
else
  printf '%s\n' "$problems" | while IFS= read -r line; do fail "$line"; done

  # Everything the operator needs to decide what to do, in one file, so
  # nobody has to run diagnostic commands by hand.
  report="$MACSETUP_STATE_DIR/guard-report.txt"
  mkdir -p "$MACSETUP_STATE_DIR"
  {
    printf '部署被安全检查拦截 %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    printf '部署版本：%s\n' "$(cat .macsetup-commit 2>/dev/null || printf '未知')"
    printf '运行部署的账户：%s\n' "$(id -un)"
    printf '用户账户：%s\n\n' "$(sed -n 's/^[[:space:]]*standardUser = "\(.*\)";$/\1/p' machine.nix)"
    printf '当前系统：%s\n' "$current_system"
    printf '  版本信息：%s\n' "$(tr -d '\n' <"$current_system/darwin-version.json" 2>/dev/null)"
    printf '  主用户：%s\n' "$(sys_primary_user "$current_system")"
    printf '  用户账户：%s\n' "$(sys_standard_user "$current_system")"
    printf '  Home Manager 账户：%s\n\n' "$(sys_hm_users "$current_system" | tr '\n' ' ')"
    printf '新配置：%s\n' "$new_system"
    printf '  主用户：%s\n' "$(sys_primary_user "$new_system")"
    printf '  用户账户：%s\n' "$(sys_standard_user "$new_system")"
    printf '  Home Manager 账户：%s\n\n' "$(sys_hm_users "$new_system" | tr '\n' ' ')"
    printf '拦截原因：\n%s\n\n' "$problems"
    printf '闭包差异（nix store diff-closures）：\n'
    nix_flakes store diff-closures "$current_system" "$new_system" 2>&1 |
      sed -E $'s/\x1b\\[[0-9;]*m//g' || true
  } >"$report"

  cat >&2 <<EOF

已停止，系统没有任何改动。
nix-darwin 的系统配置是整机唯一的一份：切换到新配置后，上面列出的内容
将被移除或改变。这通常说明本机当前的配置不是由本仓库的同一版本生成的
（例如机主有自己的 nix-darwin 配置，或本机部署的是旧版本）。
诊断信息已保存，请把这个文件发给运维：
  $report
EOF
  exit 3
fi

# The always-on settings are written by the activation itself. They are due
# when the new configuration carries them and nothing on this machine shows
# they were applied: no record of the values from before. That is the case
# on a first rollout, and again after ./rollback.sh --settings.
always_on_due=0
if sys_declares_always_on "$new_system" && [ ! -e "$ALWAYS_ON_BEFORE" ]; then
  always_on_due=1
fi

# The same for Tailscale and Remote Login.
remote_access_due=0
if sys_declares_remote_access "$new_system" && [ ! -e "$REMOTE_ACCESS_BEFORE" ]; then
  remote_access_due=1
fi

# Operator SSH into the maintenance administrator account: new on this
# Mac, or with other keys than now.
ops_ssh_due=0
if sys_declares_ops_ssh "$new_system" && { ! sys_declares_ops_ssh "$current_system" ||
  [ "$(sys_ops_key_lines "$current_system" "$(sys_ops_user "$current_system")")" != \
    "$(sys_ops_key_lines "$new_system" "$(sys_ops_user "$new_system")")" ]; }; then
  ops_ssh_due=1
fi

# The same for Screen Sharing.
screen_sharing_due=0
if sys_declares_screen_sharing "$new_system" && [ ! -e "$SCREEN_SHARING_BEFORE" ]; then
  screen_sharing_due=1
fi

if [ "$current_system" = "$new_system" ] && [ "$profile_system" = "$new_system" ] &&
  [ "$always_on_due" = "0" ] && [ "$remote_access_due" = "0" ] && [ "$screen_sharing_due" = "0" ]; then
  ok "新配置已经是当前系统，无需切换。"
  exit 0
fi

if [ -n "$current_system" ] && [ "$current_system" != "$new_system" ]; then
  info "与当前系统相比的变化："
  changes="$(nix_flakes store diff-closures "$current_system" "$new_system" 2>&1 || true)"
  if [ -n "$changes" ]; then
    printf '%s\n' "$changes"
  else
    note "软件包没有增加、减少或版本变化。"
  fi
fi

if [ "$always_on_due" = "1" ]; then
  # A change to the activation script alone does not show in the closure
  # difference above, and these settings reach every account on the Mac.
  info "本次切换会启用 7×24 在线设置。它们对整机生效，机主的账户同样受影响："
  note "系统空闲时不再自动睡眠（显示器仍按原设置自动关闭）"
  note "断电后恢复供电时自动开机"
  note "开启「唤醒以供网络访问」（本机支持时）"
  note "关闭闲置后自动退出登录"
  note "关闭「自动安装 macOS 更新」的开关，更新改为在维护时段由人安装（这个开关在 macOS 27 上能否挡住自动安装和重启，尚未在真机验证，见 docs/test-plan.md C 节阶段 4 的 4.2）；检查更新、更新通知和安全数据的自动安装不变"
  note "改动前的原值会记录在 ${ALWAYS_ON_BEFORE}，可用 ./rollback.sh 恢复"
fi
if [ "$remote_access_due" = "1" ]; then
  info "本次切换会安装 Tailscale 并打开远程登录（SSH）。它们对整机生效："
  note "安装 Tailscale，作为系统服务开机即运行；交付时由运维登录运维网络，之后一直不退出（docs/hand-steps.md 第十部分），用户账户不能更改它的设置"
  note "Tailscale 自带的 SSH 服务器彻底关闭"
  note "打开「远程登录」，只允许用户账户 $(sys_standard_user "$new_system") 用密钥登录，不能用密码；另外只有运维能从运维网络用运维公钥登录运维管理员账户 $(sys_ops_user "$new_system")；其他账户（包括机主）都不能通过 SSH 登录"
  note "改动前远程登录的状态会记录在 ${REMOTE_ACCESS_BEFORE}，可用 ./rollback.sh 恢复"
fi
if [ "$ops_ssh_due" = "1" ]; then
  ops_keys_n="$(sys_ops_key_lines "$new_system" "$(sys_ops_user "$new_system")" | wc -l | tr -d ' ')"
  info "本次切换让运维可以经 SSH 登录运维管理员账户 $(sys_ops_user "$new_system")："
  note "只能从运维网络（Tailscale 的地址）连，只能用配置的运维公钥，不能用密码；这个账户自己的 ~/.ssh/authorized_keys 不起作用"
  if [ "$ops_keys_n" -gt 0 ]; then
    note "配置的运维公钥：${ops_keys_n} 把，每把只能从运维网络用，只能开终端，不能转发端口"
  else
    note "现在没有配置运维公钥，运维还不能经 SSH 登录。用 ./bootstrap.sh --ops-keys <公钥文件> 给出（docs/hand-steps.md 第十部分）"
  fi
  note "用户账户 $(sys_standard_user "$new_system") 的 SSH 不变；./rollback.sh 回到之前的系统配置时一起去掉"
fi
if [ "$screen_sharing_due" = "1" ]; then
  info "本次切换会打开屏幕共享，作为运维的后备通道。它对整机生效："
  note "打开「屏幕共享」，「仅这些用户」只有运维管理员账户 $(sys_ops_user "$new_system") 和用户账户 $(sys_standard_user "$new_system")，不含管理员组，不是「所有用户」"
  note "在从没有人在「系统设置」里打开过屏幕共享的 Mac 上，这样打开的屏幕共享会拒绝连接，直到有人在「系统设置 > 通用 > 共享」里把它关掉再打开一次（F-20）：这一步要由人来做，部署结束时会再列出"
  note "关闭「VNC 显示程序可以使用密码控制屏幕」；「远程管理」打开着时部署停下，什么都不改"
  note "UU远程 的后台代理在运维管理员账户 $(sys_ops_user "$new_system") 里关闭；用户账户里的不变。交付时还要在那个桌面里关闭 UU远程 自己的「开机自动启动」（docs/hand-steps.md 第十部分）"
  note "在运维管理员账户 $(sys_ops_user "$new_system") 的桌面里打开的 UU远程 会让用户账户的 UU远程 无法被控，直到重启；关掉它自己的「开机自动启动」之前不要登录那个桌面"
  note "改动前的状态会记录在 ${SCREEN_SHARING_BEFORE}，可用 ./rollback.sh 恢复"
fi

if is_dry_run; then
  info "[演练] 将把系统切换到 ${new_system}（未执行）。"
  exit 0
fi

if [ -n "$current_system" ]; then
  if [ "$always_on_due" = "1" ] || [ "$remote_access_due" = "1" ] || [ "$screen_sharing_due" = "1" ] || [ "$ops_ssh_due" = "1" ]; then
    confirm "将切换整机的系统配置，并启用上面列出的整机设置（已确认现有账户的配置保持不变）。继续？" ||
      die "已取消，系统没有任何改动。"
  else
    confirm "将切换整机的系统配置（已确认不影响现有账户）。继续？" ||
      die "已取消，系统没有任何改动。"
  fi
fi

# Record what to return to. When only the boot profile lags behind an
# already running system, the earlier record still names the real
# predecessor and is kept.
if [ "$current_system" != "$new_system" ]; then
  mkdir -p "$MACSETUP_STATE_DIR"
  {
    printf 'previous=%s\n' "$current_system"
    printf 'new=%s\n' "$new_system"
    printf 'allow_system_changes=%s\n' "${MACSETUP_ALLOW_SYSTEM_CHANGES:-0}"
    printf 'at=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  } >"$MACSETUP_STATE_DIR/last-deploy"
fi

ensure_sudo "切换系统配置"

# The same two steps `darwin-rebuild switch` performs, applied to exactly
# the closure that was checked above.
info "激活系统配置..."
activated=0
if sudo -H "$NIX_DEFAULT_BIN/nix-env" -p "$SYSTEM_PROFILE" --set "$new_system" &&
  sudo "$new_system/activate"; then
  activated=1
fi

if [ "$activated" != "1" ] || [ "$(resolve_link "$CURRENT_SYSTEM_LINK")" != "$new_system" ]; then
  fail "激活失败。"
  rolled_back=0
  if [ -n "$current_system" ] && [ "$current_system" != "$new_system" ]; then
    info "正在回退到之前的系统配置..."
    ./rollback.sh --auto || die "自动回退失败。请联系运维，并保留以上全部输出。"
    rolled_back=1
  fi
  # This activation was the one to apply the always-on settings for the
  # first time and may have stopped halfway through them. Returning to a
  # configuration without them has put them back already; in every other
  # case (the same configuration, an earlier one that carries them too, or
  # none at all) it is done here, so a failed activation leaves none behind.
  # Only what this activation applied for the first time: settings that an
  # earlier deploy applied (Remote Login on a Mac already handed over, for
  # one) stay as they are.
  restore_parts=""
  [ "$always_on_due" = "1" ] && [ -e "$ALWAYS_ON_BEFORE" ] && restore_parts="$restore_parts,always-on"
  [ "$remote_access_due" = "1" ] && [ -e "$REMOTE_ACCESS_BEFORE" ] && restore_parts="$restore_parts,remote-access"
  [ "$screen_sharing_due" = "1" ] && [ -e "$SCREEN_SHARING_BEFORE" ] && restore_parts="$restore_parts,screen-sharing"
  if [ -n "$restore_parts" ]; then
    info "正在把整机设置恢复为原值..."
    ./rollback.sh --auto --settings --only "${restore_parts#,}" ||
      die "自动恢复设置失败。请联系运维，并保留以上全部输出。"
  fi
  if [ "$rolled_back" = "1" ]; then
    die "激活失败，已回退到之前的系统配置。修复上面的错误后可以重新运行。"
  elif [ -n "$current_system" ]; then
    die "激活失败，系统配置没有变化。修复上面的错误后可以重新运行。"
  fi
  die "激活失败。本机此前没有系统配置可回退；修复上面的错误后重新运行即可。"
fi

ok "系统配置已激活：$new_system"
