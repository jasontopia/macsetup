#!/bin/bash
#
# Post-deploy verification. Read-only: it changes nothing and can be rerun
# at any time, from any account. Exits non-zero if any check fails.
#
#   ./verify.sh                        run every check
#   ./verify.sh --section NAME[,NAME]  only these sections, in the order below
#   ./verify.sh --credentials          the same as --section credentials
#
# The sections, by stable names that the operator's delivery runner and the
# delivery cards use instead of cutting the output by its headings:
#   deps            Command Line Tools, Nix, Homebrew
#   system          the system configuration, the user account, the commands
#   always-on       the 7x24 settings
#   tailscale       Tailscale and the operators' network
#   ssh             Remote Login (SSH) and the operators' keys
#   screen-sharing  Screen Sharing
#   uu              the remote-desktop program kept out of the maintenance
#                   administrator's desktop
#   claude-desktop  the Claude desktop app
#   restart         what a restart means here: FileVault, auto-login, the
#                   user account's first login
#   monitor         the machine monitor
#   user            the user account's own setup (from that account only)
#   credentials     leftover GitHub credentials
#
# The machine-wide checks are the same from every account. What lives in
# the user's own account (Claude Code, brew and npm in a new Terminal
# window) can only be seen from there, so those checks run when the
# user account runs this, and are only named otherwise. The credential
# scan covers the account running it.
set -uo pipefail

cd "$(dirname "$0")" || exit 1
# shellcheck source=lib/common.sh
. ./lib/common.sh
# shellcheck source=lib/system-guard.sh
. ./lib/system-guard.sh
# shellcheck source=lib/always-on.sh
. ./lib/always-on.sh
# shellcheck source=lib/monitor.sh
. ./lib/monitor.sh
# shellcheck source=lib/remote-access.sh
. ./lib/remote-access.sh
# shellcheck source=lib/screen-sharing.sh
. ./lib/screen-sharing.sh

use_nix_and_brew_path

failures=0
pass() { ok "$1"; }
flunk() {
  fail "$1"
  failures=$((failures + 1))
}
check() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then pass "$label"; else flunk "$label"; fi
}

# Classic and fine-grained personal tokens, OAuth/app tokens, and URLs that
# carry a credential before the host name.
credential_pattern='(gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}|https?://[^/@[:space:]]+@github\.com)'

# Report where a credential sits, never the credential itself.
scan_file() {
  local file="$1" lines
  [ -f "$file" ] && [ -r "$file" ] || return 0
  lines="$(LC_ALL=C grep -InE -- "$credential_pattern" "$file" 2>/dev/null | cut -d: -f1 | tr '\n' ' ')"
  if [ -n "$lines" ]; then
    flunk "发现疑似 GitHub 凭据：${file}（第 ${lines% } 行）"
  fi
}

check_credentials() {
  local before="$failures" file name
  info "检查是否遗留 GitHub 凭据..."

  for name in .gitconfig .config/git/config .git-credentials .netrc \
    .config/gh/hosts.yml .zsh_history .bash_history \
    .zprofile .zshrc .zshenv .bash_profile .bashrc; do
    scan_file "$HOME/$name"
  done
  if [ -d "$HOME/.zsh_sessions" ]; then
    for file in "$HOME/.zsh_sessions"/*; do scan_file "$file"; done
  fi

  # Everything shipped in or generated into the setup directory.
  while IFS= read -r file; do
    scan_file "$file"
  done <<EOF
$(find "$PWD" -type f -not -path '*/tests/*' 2>/dev/null)
EOF

  if [ -f "$HOME/.config/gh/hosts.yml" ] &&
    grep -q 'oauth_token' "$HOME/.config/gh/hosts.yml" 2>/dev/null; then
    flunk "GitHub CLI 的登录信息仍保存在 $HOME/.config/gh/hosts.yml"
  fi

  for name in GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN HOMEBREW_GITHUB_API_TOKEN; do
    if [ -n "$(printenv "$name" 2>/dev/null)" ]; then
      flunk "环境变量 $name 中有 GitHub 凭据"
    fi
  done

  if security find-internet-password -s github.com >/dev/null 2>&1; then
    flunk "登录钥匙串中保存了 github.com 的密码或令牌"
  fi
  if security find-generic-password -s 'gh:github.com' >/dev/null 2>&1; then
    flunk "登录钥匙串中保存了 GitHub CLI 的令牌"
  fi

  if [ "$failures" = "$before" ]; then
    pass "未发现遗留的 GitHub 凭据（配置文件、命令历史、部署目录、环境变量、钥匙串）"
  else
    warn "请删除上述凭据并在 GitHub 上吊销对应的令牌，然后重新运行 ./verify.sh。"
  fi
}

# check_power SETTING VALUE SKIPPED PASSED FAILED: one power setting. The
# activation (modules/always-on.sh) skips a setting this Mac does not have,
# so here it is reported as skipped, not as a failure.
check_power() {
  if ! pm_supported "$1"; then
    warn "$3"
  elif pm_is "$1" "$2"; then
    pass "$4"
  else
    flunk "${5}：pmset $1 应为 ${2}，当前 $(pm_show "$1")"
  fi
}

# The always-on settings are machine-wide and are applied when a deploy
# activates, not continuously: if someone changes one in System Settings
# afterwards, this is where it shows.
check_always_on() {
  local value key written boot
  info "检查 7×24 在线设置（整机生效，对所有账户相同）..."
  if ! sys_declares_always_on "$current_system"; then
    warn "当前系统配置不包含 7×24 在线设置（部署的是更早的版本）。重新运行 ./bootstrap.sh 后才会启用。"
    return 0
  fi

  check_power sleep 0 \
    "本机没有「系统空闲时自动睡眠」这项设置，已跳过。" \
    "系统空闲时不会自动睡眠（显示器仍按原设置自动关闭）" \
    "系统空闲时仍会自动睡眠"
  check_power autorestart 1 \
    "本机没有「断电后恢复供电时自动开机」这项设置，已跳过：部署无法让本机在断电恢复供电后自己开机，./auto-login.sh enable 在本机也因此不可用。" \
    "断电后恢复供电时自动开机" \
    "断电后恢复供电时不会自动开机"
  check_power womp 1 \
    "本机没有「唤醒以供网络访问」这项设置，已跳过。" \
    "唤醒以供网络访问已开启" \
    "唤醒以供网络访问未开启"

  value="$(sys_default "$GLOBAL_PREFS" "$AUTOLOGOUT_KEY")"
  if [ -z "$value" ] || [ "$value" = "0" ]; then
    pass "闲置后不会自动退出登录"
  else
    flunk "闲置 ${value} 秒后会自动退出登录（应为关闭）"
  fi

  value="$(sys_default "$SOFTWARE_UPDATE_PREFS" "$UPDATE_INSTALL_KEY")"
  written="$(cat "$UPDATE_SWITCH_WRITTEN" 2>/dev/null || true)"
  boot="$(boot_epoch)"
  # Only the switch can be read. What it does to a pending update is not
  # known until it has been watched on a real machine. On one new Mac the
  # value the deploy wrote did not last a restart, so a value read before
  # any restart since it was written is reported as such.
  if [ "$value" = "0" ]; then
    if is_number "$written" && is_number "$boot" && [ "$written" -lt "$boot" ]; then
      pass "「自动安装 macOS 更新」的开关已关闭，部署写入之后经过重启仍然关闭（更新要在维护时段由人安装）"
    else
      pass "「自动安装 macOS 更新」的开关已关闭（更新要在维护时段由人安装）"
      note "这个开关是本次开机之后才由部署写入的，还没有经过重启：有一台新机器重启后它又打开了。重启之后再运行一次 ./verify.sh 确认。"
    fi
    note "这个开关在 macOS 27 上能否挡住更新自动安装和重启，尚未在真机验证（docs/test-plan.md C 节阶段 4 的 4.2）。"
  else
    flunk "「自动安装 macOS 更新」的开关没有关闭：${UPDATE_INSTALL_KEY} 应为 0，当前 ${value:-未设置}。由运维管理员在「系统设置 > 通用 > 软件更新」里点「自动更新」旁边的 ⓘ，关闭「安装 macOS 更新」，然后重新运行 ./verify.sh"
  fi
  # Left alone by the deploy. Off means the machine no longer hears about
  # updates or no longer gets security data: worth saying, not ours to fix.
  for key in AutomaticCheckEnabled CriticalUpdateInstall ConfigDataInstall; do
    if [ "$(sys_default "$SOFTWARE_UPDATE_PREFS" "$key")" = "0" ]; then
      warn "软件更新的 ${key} 已被关闭（不是本部署改的）。建议在「系统设置 > 通用 > 软件更新 > 自动更新」里重新打开检查更新和安全数据的自动安装。"
    fi
  done

  if [ -r "$ALWAYS_ON_BEFORE" ]; then
    pass "启用前的原值已记录，可用 ./rollback.sh 恢复（${ALWAYS_ON_BEFORE}）"
  else
    flunk "没有找到启用前的原值记录（${ALWAYS_ON_BEFORE}），这些设置无法自动恢复"
  fi
}

# Tailscale and Remote Login (modules/remote-access.nix): what must hold for
# them to stay safe on a Mac in someone's home, and that the Mac is in the
# operators' Tailscale network, which carries Screen Sharing (the
# operators' backup channel) and SSH.
check_tailscale() {
  local ts risky state value ops_net
  info "检查 Tailscale 和运维网络..."
  if ! sys_declares_remote_access "$current_system"; then
    warn "当前系统配置不包含 Tailscale 和 SSH（部署的是更早的版本）。重新运行 ./bootstrap.sh 后才会启用。"
    return 0
  fi

  if launchctl print "system/$TS_LABEL" >/dev/null 2>&1; then
    pass "Tailscale 系统服务已加载（launchd 服务 ${TS_LABEL}，开机即启动，不需要有人登录）"
  else
    flunk "Tailscale 系统服务没有加载（launchd 服务 ${TS_LABEL}）"
  fi
  if [ "$(ts_service_env "$current_system" TS_DISABLE_SSH_SERVER)" = 1 ]; then
    pass "Tailscale 自带的 SSH 服务器已彻底关闭（SSH 只用 macOS 自带的远程登录）"
  else
    flunk "Tailscale 服务没有设置 TS_DISABLE_SSH_SERVER=1：Tailscale 自带的 SSH 服务器可能被打开"
  fi

  ts="$(sys_tailscale "$current_system")"
  risky="$({ "$ts" debug prefs 2>/dev/null || true; } | ts_risky_settings)"
  case "$risky" in
    '') pass "Tailscale 的设置安全：没有打开自带 SSH、没有把本机作为出口节点或子网路由、没有发布服务、没有接收路由、没有使用出口节点、没有设置可以改设置的账户" ;;
    unreadable) flunk "读不到 Tailscale 的设置（${ts} debug prefs）" ;;
    *)
      for value in $risky; do
        case "$value" in
          run_ssh) flunk "Tailscale 自带的 SSH 服务器被打开了（RunSSH）。在运维管理员账户里运行：sudo ${TS_SHOWN} set --ssh=false" ;;
          advertise_routes) flunk "本机被设为 Tailscale 出口节点或子网路由（AdvertiseRoutes），机主家里的网络会被别人使用。运行：sudo ${TS_SHOWN} set --advertise-exit-node=false --advertise-routes=" ;;
          advertise_services) flunk "本机在 Tailscale 网络里发布了服务（AdvertiseServices）。在运维管理员账户里对每个服务运行：sudo ${TS_SHOWN} serve drain <服务名>" ;;
          accept_routes) flunk "本机在接收 Tailscale 网络里的路由（RouteAll），本机的流量可能改走别处。运行：sudo ${TS_SHOWN} set --accept-routes=false" ;;
          use_exit_node) flunk "本机的上网流量被设为经过 Tailscale 出口节点。运行：sudo ${TS_SHOWN} set --exit-node=" ;;
          operator) flunk "Tailscale 设置了可以改设置的账户（OperatorUser），用户账户可能借此改 Tailscale 设置。运行：sudo ${TS_SHOWN} set --operator=" ;;
        esac
      done
      ;;
  esac
  # The operators' network, by its DNS name, is configuration
  # (./monitor.sh configure --ops-network), never part of this repository.
  # Until it is configured the Mac has not been handed over yet, and only
  # its state is said; from then on the Mac must be in that network. Only
  # whether it is, never the name itself, is printed.
  state="$(ts_backend_state "$ts")"
  ops_net="$(mon_config OPS_NETWORK)"
  if [ -z "$ops_net" ]; then
    warn "运维网络还没有配置，没有检查本机是否在运维网络里（Tailscale 现在的状态：${state:-读不到}）。交付前必须按 docs/hand-steps.md 第十部分配置并登录运维网络。"
  elif [ "$state" != Running ]; then
    flunk "Tailscale 没有连着运维网络（状态：${state:-读不到}）：运维经屏幕共享的后备通道和经 Tailscale 的 SSH 都连不上本机。按 docs/hand-steps.md 第十部分登录运维网络"
  elif [ "$(ts_network "$ts")" != "$ops_net" ]; then
    flunk "Tailscale 登录的不是配置的运维网络：运维经屏幕共享的后备通道和经 Tailscale 的 SSH 都连不上本机。按 docs/hand-steps.md 第十部分切回运维网络（不要退出登录）"
  else
    pass "Tailscale 在运维网络里，正在运行（运维经屏幕共享的后备通道走这里）"
    note "密钥是否会过期本机读不到：在运维网络的管理页面里确认这台机器显示「Expiry disabled」。"
  fi
}

# Remote Login (SSH): keys only, which accounts, the operators' keys.
check_ssh() {
  local value ops want keys n bad
  info "检查 SSH（远程登录）..."
  if ! sys_declares_remote_access "$current_system"; then
    warn "当前系统配置不包含 Tailscale 和 SSH（部署的是更早的版本）。重新运行 ./bootstrap.sh 后才会启用。"
    return 0
  fi

  if remote_login_on; then
    pass "远程登录（SSH）已打开"
  else
    flunk "远程登录（SSH）没有打开：launchd 服务 ${SSHD_LABEL} 没有加载"
  fi
  value="$(sshd_setting authenticationmethods)"
  if [ "$value" = publickey ] && [ "$(sshd_setting passwordauthentication)" = no ] &&
    [ "$(sshd_setting kbdinteractiveauthentication)" = no ]; then
    pass "SSH 只能用密钥登录，不能用账户密码登录"
  else
    flunk "SSH 没有限定为只用密钥登录（sshd 实际生效：AuthenticationMethods ${value:-读不到}）。检查 /etc/ssh/sshd_config 和 /etc/ssh/sshd_config.d/ 里排在 050-macsetup.conf 前面的设置"
  fi
  value="$(sshd_setting permitrootlogin)"
  if [ "$value" = no ]; then
    pass "SSH 不允许 root 登录"
  else
    flunk "SSH 允许 root 登录（PermitRootLogin ${value:-读不到}）"
  fi
  # A system from before the operators could sign in to the maintenance
  # administrator account allows the user account alone.
  ops=""
  sys_declares_ops_ssh "$current_system" && ops="$(sys_ops_user "$current_system")"
  value="$(sshd_setting_all allowusers)"
  if [ -z "$ops" ]; then
    if [ -n "$std_user" ] && [ "$value" = "$std_user" ]; then
      pass "SSH 只允许用户账户 ${std_user} 登录"
    else
      flunk "SSH 允许登录的账户不是只有用户账户${std_user:+ ${std_user}}（AllowUsers ${value:-未限定}）"
    fi
    want="$std_user"
  else
    want="$(sorted_words "$std_user" "$ops@100.64.0.0/10" "$ops@fd7a:115c:a1e0::/48")"
    if [ -n "$std_user" ] && [ "$value" = "$want" ]; then
      pass "SSH 只允许用户账户 ${std_user}，和从运维网络登录的运维管理员账户 ${ops}"
    else
      flunk "SSH 允许登录的账户不是只有用户账户${std_user:+ ${std_user}} 和从运维网络登录的运维管理员账户 ${ops}（AllowUsers ${value:-未限定}）"
    fi
    want="$(sorted_words "$std_user" "$ops")"
  fi
  if ssh_group_exists && [ "$(sorted_words "$(ssh_group_field GroupMembership)")" = "$want" ] &&
    [ -z "$(ssh_group_field NestedGroups)" ]; then
    pass "「远程登录」的「仅这些用户」只有 ${want}"
  else
    flunk "「远程登录」的「仅这些用户」不是只有 ${want}（系统设置 > 通用 > 共享 > 远程登录）：重新运行 ./bootstrap.sh"
  fi
  # The operators' keys: the ones the system configuration gives, each
  # only from the operators' network, and no key the account keeps itself
  # (the file sshd reads them from is the system's, unchanged).
  if [ -n "$ops" ]; then
    if ! cmp -s "$MACSETUP_SYSROOT/etc/ssh/sshd_config.d/060-macsetup-ops.conf" \
      "$current_system/etc/ssh/sshd_config.d/060-macsetup-ops.conf"; then
      flunk "运维管理员账户的 SSH 设置文件 /etc/ssh/sshd_config.d/060-macsetup-ops.conf 不是当前系统配置里的那个：重新运行 ./bootstrap.sh"
    fi
    keys="$(sed '/^[[:space:]]*$/d' "$MACSETUP_SYSROOT/etc/ssh/nix_authorized_keys.d/$ops" 2>/dev/null || true)"
    if [ "$keys" != "$(sys_ops_key_lines "$current_system" "$ops")" ]; then
      flunk "运维的 SSH 公钥文件 /etc/ssh/nix_authorized_keys.d/${ops} 和当前系统配置里的不一样：重新运行 ./bootstrap.sh"
    elif [ -z "$keys" ]; then
      warn "没有配置运维的 SSH 公钥：运维还不能经 SSH 登录 ${ops}。交付前按 docs/hand-steps.md 第十部分用 ./bootstrap.sh --ops-keys <公钥文件> 给出。"
    else
      n="$(printf '%s\n' "$keys" | wc -l | tr -d ' ')"
      bad="$(printf '%s\n' "$keys" | grep -cvF "$OPS_KEY_OPTIONS " || true)"
      if [ "$bad" = 0 ]; then
        pass "运维能经 SSH 登录运维管理员账户 ${ops}：${n} 把运维公钥，每把只能从运维网络用；不能用密码，账户自己的 ~/.ssh/authorized_keys 不起作用"
      else
        flunk "运维的 SSH 公钥里有 ${bad} 把没有限定只能从运维网络用：重新运行 ./bootstrap.sh"
      fi
    fi
  fi

  if [ -r "$REMOTE_ACCESS_BEFORE" ]; then
    pass "远程登录启用前的原状已记录，可用 ./rollback.sh 恢复（${REMOTE_ACCESS_BEFORE}）"
  else
    flunk "没有找到远程登录启用前的原状记录（${REMOTE_ACCESS_BEFORE}），无法自动恢复"
  fi
}

# Screen Sharing (modules/screen-sharing.nix): on, for exactly the
# maintenance administrator account and the user account, without the
# legacy VNC password and without Remote Management; and the
# remote-desktop program kept out of the maintenance administrator's
# desktop.
check_screen_sharing() {
  local ops members want seen
  info "检查屏幕共享（运维的后备通道）..."
  if ! sys_declares_screen_sharing "$current_system"; then
    warn "当前系统配置不包含屏幕共享（部署的是更早的版本）。重新运行 ./bootstrap.sh 后才会启用。"
    return 0
  fi
  ops="$(sys_ops_user "$current_system")"
  want="$(sorted_words "$ops" "$std_user")"

  # Loaded is not the same as accepting a login: on a Mac where nobody ever
  # switched it on in System Settings, Screen Sharing turned on this way
  # refuses every connection until it is switched off and on there once
  # (F-20). Only a login the monitor has seen succeed shows that it works.
  seen="$(mon_status ss_login_seen_epoch)"
  if ! screen_sharing_on; then
    flunk "屏幕共享没有打开：launchd 服务 ${SS_LABEL} 没有加载。重新运行 ./bootstrap.sh，或在「系统设置 > 通用 > 共享」里打开「屏幕共享」"
  elif is_number "$seen"; then
    pass "屏幕共享已打开，并且已经有人经它登录成功过（最早一次在 $(date -u -r "$seen" '+%Y-%m-%d %H:%M UTC')）：登录窗口和系统更新后的设置画面也能连"
  else
    warn "屏幕共享已由部署打开（launchd 服务 ${SS_LABEL}），但还没有看到有人经它登录成功过。在从没有人在「系统设置」里打开过它的 Mac 上，第一次连接之前要由人在「系统设置 > 通用 > 共享」里把「屏幕共享」关掉再打开一次，否则它拒绝连接（F-20）。监测程序看到第一次成功登录之后（最多一小时），这里才算通过。"
  fi
  if ! ss_group_exists; then
    if ss_group_off_exists; then
      flunk "屏幕共享允许所有用户连接（选了「所有用户」）：应当是「仅这些用户」，只有 ${want}。重新运行 ./bootstrap.sh"
    else
      flunk "屏幕共享没有「仅这些用户」的名单，所有用户都能连接：重新运行 ./bootstrap.sh"
    fi
  else
    members="$(sorted_words "$(ss_group_field GroupMembership)")"
    if [ "$members" = "$want" ] && [ -z "$(ss_group_field NestedGroups)" ]; then
      pass "屏幕共享的「仅这些用户」正好是 ${want}（没有管理员组）"
    else
      flunk "屏幕共享的「仅这些用户」不是正好 ${want}（现在：${members:-无}$([ -z "$(ss_group_field NestedGroups)" ] || printf '，另有群组')）：重新运行 ./bootstrap.sh"
    fi
  fi
  if vnc_legacy_on; then
    flunk "屏幕共享允许「VNC 显示程序可以使用密码控制屏幕」：这是一个绕过上面名单的单独密码，应当关闭。重新运行 ./bootstrap.sh"
  else
    pass "屏幕共享不接受单独的 VNC 密码"
  fi
  if remote_management_on; then
    flunk "「远程管理」打开着：它和屏幕共享不能同时打开，部署不会关它。由运维在「系统设置 > 通用 > 共享」里关闭「远程管理」，再重新运行 ./bootstrap.sh"
  else
    pass "「远程管理」没有打开"
  fi

  if [ -r "$SCREEN_SHARING_BEFORE" ]; then
    pass "屏幕共享启用前的原状已记录，可用 ./rollback.sh 恢复（${SCREEN_SHARING_BEFORE}）"
  else
    flunk "没有找到屏幕共享启用前的原状记录（${SCREEN_SHARING_BEFORE}），无法自动恢复"
  fi
}

# The remote-desktop program kept out of the maintenance administrator's
# desktop (modules/screen-sharing.nix, F-19).
check_uu() {
  local ops ops_uid uu
  info "检查 UU远程 没有进入运维管理员账户的桌面..."
  if ! sys_declares_screen_sharing "$current_system"; then
    warn "当前系统配置不包含屏幕共享（部署的是更早的版本）。重新运行 ./bootstrap.sh 后才会启用。"
    return 0
  fi
  ops="$(sys_ops_user "$current_system")"

  # UU远程 itself (and its server) started in the maintenance desktop takes
  # the remote control away from the user account until the Mac restarts
  # (F-19). Two things keep it out: the program's own "start at login"
  # switch in that account, turned off by hand at delivery, which keeps the
  # program itself from opening (while it is on, the program opens at login
  # and turns the other one back on); and launchd's switch for its
  # background agent, which keeps the agent out too. The agent alone does no
  # harm. Only launchd's switch can be read.
  ops_uid="$(id -u -- "$ops" 2>/dev/null || true)"
  case "$(uu_agent_override "$ops_uid")" in
    disabled) pass "UU远程 的后台代理在运维管理员账户 ${ops} 里是关闭的（用户账户 ${std_user} 里的不受影响）" ;;
    enabled) flunk "UU远程 的后台代理在运维管理员账户 ${ops} 里是打开的：多半是 UU远程 在那个桌面里打开过，把它改了回来。在运维管理员账户 ${ops} 里运行：~/macsetup/uu-ops-off.sh；再按 docs/hand-steps.md 第十部分在那个桌面里关闭 UU远程 自己的「开机自动启动」" ;;
    *) note "UU远程 的后台代理在运维管理员账户 ${ops} 里是否关闭，从当前账户读不到。" ;;
  esac
  note "UU远程 在运维管理员账户 ${ops} 里自己的「开机自动启动」是否关闭，脚本读不到：交付时在那个桌面里关闭它（docs/hand-steps.md 第十部分）。它开着时，UU远程 在那个桌面登录时打开，让用户账户的 UU远程 无法被控，还会把上面的后台代理重新打开。"
  uu="$(uu_in_desktop_of "$ops")"
  case "$uu" in
    "") note "读不到进程列表，无法判断 UU远程 是否在运维管理员账户 ${ops} 的桌面里运行。" ;;
    app\ *) flunk "UU远程 正在运维管理员账户 ${ops} 的桌面里运行：用户账户 ${std_user} 的 UU远程 这时无法被控，退出登录也不会恢复。在那个桌面里关闭 UU远程 自己的「开机自动启动」并退出它，从苹果菜单退出登录，然后重启这台 Mac，再交还给用户（docs/hand-steps.md 第十部分）" ;;
    agent) warn "只有 UU远程 的后台代理在运维管理员账户 ${ops} 的桌面里运行（UU远程 本身没有运行），用户账户 ${std_user} 的 UU远程 不受影响。后台代理应当是关闭并且停下的：在运维管理员账户 ${ops} 里运行 ~/macsetup/uu-ops-off.sh" ;;
    *) pass "UU远程 没有在运维管理员账户 ${ops} 的桌面里运行" ;;
  esac
  if [ -n "$ops_uid" ] && launchctl print "gui/$ops_uid" >/dev/null 2>&1; then
    note "运维管理员账户 ${ops} 的桌面还登录着。用完从苹果菜单退出登录，不要只关窗口：留着的桌面几小时后可能再也解不开锁。"
  fi
}

# Apple's welcome screens (Setup Assistant) open in ACCOUNT's desktop.
# After a macOS upgrade they take the desktop auto-login opens, and until
# someone clicks through them neither the desktop nor the remote-desktop
# program starts. Read from the process list, by the program's path.
SETUP_ASSISTANT_APP="/System/Library/CoreServices/Setup Assistant.app/Contents/MacOS/Setup Assistant"
setup_assistant_open() {
  { ps -axo pid=,user=,%cpu=,rss=,comm= 2>/dev/null || true; } |
    awk -v u="$1" -v app="$SETUP_ASSISTANT_APP" '
      { line = $0; sub(/^ *[0-9]+ +/, "", line); split(line, f, " "); if (f[1] != u) next
        p = line; sub(/^[^ ]+ +[0-9.]+ +[0-9]+ +/, "", p); if (p == app) found = 1 }
      END { exit !found }'
}

# What a restart means on this machine. Mostly information: whether the
# disk unlocks by itself and whether anyone is logged in afterwards decide
# if a remote-desktop tool can come back without a person.
report_restart_state() {
  local login_user marker_user lock_agent session
  info "重启后会发生什么（取决于 FileVault 和自动登录）..."
  login_user="$(auto_login_user)"
  marker_user="$(auto_login_marker user)"

  if filevault_is_off; then
    note "FileVault 已关闭：重启后不会停在磁盘解锁界面。"
  else
    note "FileVault 没有关闭（系统的回答：$(filevault_status)）：重启后需要有人在机器旁输入密码才能继续启动，在此之前任何远程软件都连不上。"
  fi

  if [ -n "$marker_user" ]; then
    if ! filevault_is_off; then
      flunk "本机登记为自动登录账户 ${marker_user}，但 FileVault 没有关闭，自动登录不会生效"
    elif [ "$login_user" != "$marker_user" ]; then
      flunk "本机登记为自动登录账户 ${marker_user}，但系统当前的自动登录账户是「${login_user:-无}」"
    elif [ ! -e "$KCPASSWORD" ]; then
      flunk "本机登记为自动登录账户 ${marker_user}，但保存的登录凭据（${KCPASSWORD}）不存在"
    else
      pass "重启后自动登录账户 ${marker_user}（由 auto-login.sh 于 $(auto_login_marker enabled) 设置）"
    fi
    lock_agent="$(auto_login_marker lock_agent)"
    if [ -z "$lock_agent" ]; then
      note "登录后不会自动锁屏：重启后桌面处于已解锁状态。"
    elif [ "$lock_agent" != "$LOCK_AGENT" ] && [ "$marker_user" != "$me" ]; then
      # An earlier version put it in the user's ~/Library, which
      # another account cannot look into.
      note "登录后立即锁屏的登录项在账户 ${marker_user} 的目录里（旧版本的位置），从当前账户无法检查。"
    elif [ -e "$lock_agent" ]; then
      note "登录后立即关闭显示器并锁屏的登录项已安装（是否生效、锁屏后 UU远程 能否连接，尚未在真机验证）。"
    else
      flunk "本机登记为登录后立即锁屏，但登录项文件不存在：$lock_agent"
    fi
  elif [ -n "$login_user" ]; then
    warn "系统已开启自动登录（账户 ${login_user}），但不是通过 ./auto-login.sh 设置的。"
  else
    note "自动登录未启用：重启后停在登录窗口，需要有人登录后才有用户会话。"
  fi
  if [ -n "$std_user" ] && setup_assistant_open "$std_user"; then
    flunk "用户账户 ${std_user} 的桌面停在 macOS 的设置画面（设置助理：账户第一次登录时，或 macOS 升级之后会出现）：点完之前，这个桌面和里面的 UU远程 都不会启动。运维经屏幕共享以 ${std_user} 登录（输入 ${std_user} 的登录密码），把设置画面点完（docs/hand-steps.md 第十部分）"
  elif [ -n "$std_user" ] && [ "$(console_login_seen "$std_user")" = no ]; then
    # Not a failure before delivery, where it is the normal state; a step
    # that only a person can do (F-21).
    warn "没有找到用户账户 ${std_user} 在本机屏幕上登录过的记录：交付之前要用它登录一次（重启后自动登录时，或经屏幕共享以它登录），把 macOS 的欢迎设置画面点完（F-21）。点完之前，它的桌面和 UU远程 都不会启动。"
  fi

  # Service names as observed in UU远程 4.48.1. Loaded is not the same as
  # reachable: the permissions and the sign-in cannot be read from here.
  if launchctl print system/com.netease.uuremote.daemon >/dev/null 2>&1; then
    note "UU远程 系统服务：已加载。"
  else
    note "UU远程 系统服务：未加载（未安装，或版本不同）。"
  fi
  # Only this account's own graphical session can be looked into, and only
  # from inside it. Under su or SSH, gui/<uid> is a session this Terminal
  # is not in, if there is one at all.
  session="$(login_session)"
  case "$session" in
    own)
      if launchctl print "gui/$(id -u)/com.netease.uuremote.agent" >/dev/null 2>&1; then
        note "UU远程 在当前登录会话（账户 ${me} 的桌面）中：已加载。"
      else
        note "UU远程 在当前登录会话（账户 ${me} 的桌面）中：未加载。"
      fi
      ;;
    other\ *)
      note "UU远程 在登录会话中：无法判断。这个终端是从账户 ${session#other } 的桌面用 su 等方式切换到账户 ${me} 的，不在 ${me} 自己的登录会话里。要查看哪个账户的桌面，就在那个账户自己的桌面里打开「终端」运行 ./verify.sh。"
      ;;
    *)
      note "UU远程 在登录会话中：无法判断。这个终端不在任何桌面登录会话里（例如经 SSH 登录，或在别的账户的终端里用 su - 切换过来）。要查看哪个账户的桌面，就在那个账户自己的桌面里打开「终端」运行 ./verify.sh。"
      ;;
  esac
  note "UU远程 的登录状态、「允许本设备被控」「开机自动启动」和「辅助功能」「录屏与系统录音」权限无法由脚本读取，需人工确认。"
  note "登录窗口或锁屏状态下 UU远程 能否无人值守连接，尚未在真机验证（docs/test-plan.md C 节阶段 2）。"
  note "上次开机：$(sysctl -n kern.boottime 2>/dev/null | sed 's/^.*} //')"
}

# The user account as the system records it: managed, a standard
# account, and the owner of Homebrew. Readable from every account.
check_user_account() {
  local owner
  info "检查用户账户..."
  if [ -z "$std_user" ]; then
    flunk "当前系统配置没有登记用户账户（部署的是更早的版本）。请按 docs/ONBOARDING.md 第 15 节「已经部署过的机器」部署新版本。"
    return 0
  fi
  if sys_hm_users "$current_system" | grep -Fxq -- "$std_user"; then
    pass "用户账户 $std_user 由系统配置管理"
  else
    flunk "用户账户 $std_user 不在系统配置管理的账户中"
  fi
  if ! id -u -- "$std_user" >/dev/null 2>&1; then
    flunk "用户账户 $std_user 在本机不存在"
  elif is_admin "$std_user"; then
    flunk "用户账户 $std_user 是管理员，应为普通账户（标准用户）"
  else
    pass "用户账户 $std_user 是普通账户（标准用户），没有管理员权限"
  fi
  owner="$(stat -f '%Su' "$BREW_PREFIX" 2>/dev/null || true)"
  if [ "$owner" = "$std_user" ]; then
    pass "Homebrew（${BREW_PREFIX}）属于用户账户 ${std_user}：用户 brew install 不需要管理员密码"
  else
    flunk "Homebrew（${BREW_PREFIX}）属于账户「${owner:-不存在}」，不属于用户账户 ${std_user}：用户不能自己 brew install"
  fi
}

# The Claude desktop app in /Applications, for every account: there,
# signed by Anthropic, and updatable by the user account, which its own
# updater needs to install a new version without an administrator.
check_claude_desktop() {
  local app="$CLAUDE_DESKTOP_APP" shown="$CLAUDE_DESKTOP_SHOWN" version
  info "检查 Claude 桌面版..."
  if [ ! -e "$app" ]; then
    flunk "Claude 桌面版没有安装（${shown}）。联网后在运维管理员账户里重新运行 ./bootstrap.sh。"
    return 0
  fi
  if ! claude_desktop_signed "$app"; then
    flunk "${shown} 签名检查没有通过：不是完整的、由 Anthropic（开发者团队 ${ANTHROPIC_TEAM}）签名的 Claude 桌面版。"
    return 0
  fi
  version="$(claude_desktop_version "$app")"
  pass "Claude 桌面版${version:+ ${version}} 已安装在 /Applications，由 Anthropic（开发者团队 ${ANTHROPIC_TEAM}）签名"
  [ -n "$std_user" ] || return 0
  if claude_desktop_updatable "$app" "$std_user"; then
    pass "用户账户 ${std_user} 能让 Claude 桌面版自己更新，不需要管理员密码"
  else
    flunk "用户账户 ${std_user} 不能改写 ${shown}：Claude 桌面版每次更新都会要求管理员密码。在运维管理员账户里运行：${CLAUDE_DESKTOP_FIX}"
  fi
}

# What lives in the user's own account, seen from that account.
check_std_user_home() {
  local expected_home active_home resolved
  if [ -z "$std_user" ] || [ "$me" != "$std_user" ]; then
    info "用户账户里的检查（Home Manager、Claude Code、brew、npm）..."
    note "这些只能在用户账户${std_user:+ ${std_user} }里检查：在那里运行 ~/macsetup/verify.sh。"
    return 0
  fi

  info "检查用户账户 ${me} 的使用环境..."
  expected_home="$(resolve_link "$(sys_hm_generation "$current_system" "$me")")"
  active_home="$(resolve_link "$HOME/.local/state/home-manager/gcroots/current-home")"
  if [ -n "$expected_home" ] && [ "$active_home" = "$expected_home" ]; then
    pass "当前账户的 Home Manager 配置已生效"
  else
    flunk "当前账户的 Home Manager 配置未生效（期望 ${expected_home:-未知}，实际 ${active_home:-无}）"
  fi

  check "Claude Code 已安装" "$HOME/.local/bin/claude" --version
  # Being installed is not the same as being found: test what a newly
  # opened terminal window resolves, not an absolute path.
  resolved="$(fresh_zsh_claude)"
  if [ "${resolved#/}" != "$resolved" ] && [ -x "$resolved" ]; then
    pass "新开的终端窗口能找到 claude 命令（${resolved}）"
  else
    flunk "新开的终端窗口找不到 claude 命令。请确认 ~/.zprofile 里有这一行：export PATH=\"\$HOME/.local/bin:\$PATH\"，并且 ~/.zshrc 没有重设 PATH。"
  fi

  resolved="$(fresh_zsh_print 'command -v brew')"
  if [ "$resolved" = "$BREW_PREFIX/bin/brew" ]; then
    pass "新开的终端窗口能找到 brew 命令（${resolved}）"
  else
    flunk "新开的终端窗口找不到 ${BREW_PREFIX}/bin/brew（找到的是「${resolved:-无}」）。请运行 ./user-setup.sh。"
  fi
  # shellcheck disable=SC2016
  resolved="$(fresh_zsh_print 'print -r -- $HOMEBREW_CASK_OPTS')"
  if [ "$resolved" = "--appdir=$HOME/Applications" ]; then
    pass "brew install --cask 把应用装进 ~/Applications（/Applications 只有管理员能写）"
  else
    flunk "新开的终端窗口里 HOMEBREW_CASK_OPTS 不是 --appdir=$HOME/Applications（当前「${resolved}」）：装应用会需要管理员密码。请运行 ./user-setup.sh。"
  fi
  resolved="$(sed -n 's/^prefix[[:space:]]*=[[:space:]]*//p' "$HOME/.npmrc" 2>/dev/null | head -n 1)"
  case "$resolved" in
    "$HOME"/*) pass "npm install -g 装进本账户（${resolved}）" ;;
    *) flunk "$HOME/.npmrc 没有把 npm 的安装位置设在本账户里（当前「${resolved:-未设定}」）：npm install -g 会写只读的 Nix 目录而失败。请运行 ./user-setup.sh。" ;;
  esac

  # The account's default keychain. Without one, macOS asks "Keychain Not
  # Found" whenever a program stores a password, as UU远程 does at sign-in.
  resolved="$(security default-keychain -d user 2>/dev/null | sed -n 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' | head -n 1)"
  if [ -n "$resolved" ] && [ -e "$resolved" ]; then
    pass "本账户的默认钥匙串在（${resolved##*/}）：程序可以保存密码"
  else
    flunk "本账户没有可用的默认钥匙串：程序保存密码时 macOS 会弹出「找不到钥匙串」（Keychain Not Found）。在本账户的桌面里，那个对话框出现时点「重设为默认」（Reset To Defaults），然后再运行 ./verify.sh（docs/hand-steps.md 第五部分）"
  fi

  # SSH keys are the user's own: how many, never which.
  if sys_declares_remote_access "$current_system"; then
    resolved="$(grep -cEv '^[[:space:]]*(#|$)' "$HOME/.ssh/authorized_keys" 2>/dev/null || true)"
    note "SSH 登录用的公钥：${resolved:-0} 把（~/.ssh/authorized_keys）。换用户之前要删掉这个文件（docs/hand-steps.md 第十部分）。"
  fi
}

# The machine monitor: installed, running, writing fresh records, the hash
# chain intact, and uploading when an upload target is configured.
check_monitor() {
  local last age today yesterday files upload ok_at err options
  info "检查监测程序..."
  if ! mon_installed; then
    flunk "监测程序没有安装（${MON_PLIST}）。运行 ./monitor.sh install，或重新运行 ./bootstrap.sh。"
    return 0
  fi
  pass "监测程序已安装（${MON_PROG}）"
  if mon_loaded; then
    pass "监测程序在运行（launchd 服务 $MON_LABEL 已加载）"
  else
    flunk "监测程序没有在运行：launchd 服务 $MON_LABEL 没有加载。在运维管理员账户里运行 ./monitor.sh install。"
  fi
  if mon_ssh_loaded; then
    pass "SSH 登录记录在运行（launchd 服务 $MON_SSH_LABEL 已加载）"
  else
    flunk "SSH 登录记录没有在运行：launchd 服务 $MON_SSH_LABEL 没有加载，每小时的 SSH 登录次数会记 unknown。在运维管理员账户里运行 ./monitor.sh install。"
  fi
  last="$(mon_status last_run_epoch)"
  if [ -z "$last" ]; then
    flunk "监测程序还没有写出任何记录（${MON_STATUS} 不存在）"
  else
    age=$(($(date -u +%s) - last))
    if [ "$age" -le "$MON_STALE_SECONDS" ]; then
      pass "最近一次记录在 $((age / 60)) 分钟前（序号 $(mon_status last_seq)，机器编号 $(mon_status machine)）"
    else
      flunk "最近一次记录在 $((age / 60)) 分钟前，超过 15 分钟：监测程序可能停了"
    fi
  fi
  [ "$(mon_status rejected)" = 0 ] || [ -z "$(mon_status rejected)" ] ||
    flunk "上一轮有 $(mon_status rejected) 条记录因为含有字段清单以外的内容没有写入"

  today="$MON_RECORDS/$(date -u '+%Y-%m-%d').jsonl"
  yesterday="$MON_RECORDS/$(date -u -r $(($(date -u +%s) - 86400)) '+%Y-%m-%d').jsonl"
  if [ ! -r "$MON_RECORDS" ] || ! ls "$MON_RECORDS" >/dev/null 2>&1; then
    note "记录只有管理员能读：在运维管理员账户里运行 ./verify.sh 才会检查哈希链。"
  else
    files=""
    [ ! -r "$yesterday" ] || files="$yesterday"
    [ ! -r "$today" ] || files="$files${files:+
}$today"
    options="$(mon_config DETAIL_ADDRESSES | sed 's/^1$/DETAIL_ADDRESSES/;/^0$/d'),$(mon_config DETAIL_FINGERPRINT | sed 's/^1$/DETAIL_FINGERPRINT/;/^0$/d')"
    if [ -z "$files" ]; then
      flunk "今天还没有记录文件（${today}）"
    elif printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 /bin/bash "$MON_PROG" check --quiet --options "$options" >/dev/null 2>&1; then
      pass "哈希链完整，每条记录都只含字段清单里的字段（$(printf '%s\n' "$files" | wc -l | tr -d ' ') 个记录文件）"
    else
      flunk "记录的哈希链或字段检查没有通过。查看详情：/bin/bash \"$MON_PROG\" check $(printf '%s\n' "$files" | sed 's/.*/"&"/' | tr '\n' ' ')"
    fi
  fi

  upload="$(mon_status upload)"
  ok_at="$(mon_status last_upload_ok_epoch)"
  err="$(mon_status last_upload_error)"
  case "$upload" in
    configured)
      if [ -n "$ok_at" ] && [ $(($(date -u +%s) - ok_at)) -le 7200 ]; then
        pass "记录已上传到机器外（最近一次成功：$(date -u -r "$ok_at" '+%Y-%m-%d %H:%M UTC')）"
      else
        flunk "记录最近 2 小时没有上传成功${err:+（最近一次失败：${err}）}"
      fi
      ;;
    credential-missing)
      flunk "已配置上传目标，但上传凭证不存在，或不是只有 root 能读：./monitor.sh configure --upload-credential"
      ;;
    *)
      warn "上传目标没有配置：监测记录只保存在本机，没有传到机器外。要机主提供的东西见 docs/monitoring.md「要机主提供或决定的事」。"
      ;;
  esac
  [ "$(mon_status timestamps)" = configured ] ||
    warn "每日时间戳没有配置：记录文件的指纹没有交给时间戳服务。"
  [ -z "$(mon_status detail_options)" ] ||
    warn "已开启超出默认记录范围的加记：$(mon_status detail_options)。只有机主决定开启时才应如此。"
}

finish() {
  if [ "$failures" -eq 0 ]; then
    info "验证通过。"
    exit 0
  fi
  info "验证未通过：$failures 项失败。"
  exit 1
}

check_deps() {
  info "检查基础依赖..."
  check "Xcode Command Line Tools" xcode-select -p
  check "Nix" nix --version
  check "Homebrew" "$BREW_PREFIX/bin/brew" --version
}

# The running system configuration itself, the user account it records and
# the commands it brings.
check_system() {
  local state_file deployed previous allowed problems
  info "检查系统配置..."
  pass "当前系统：$current_system"
  if [ "$(resolve_link "$SYSTEM_PROFILE")" = "$current_system" ]; then
    pass "开机后生效的系统配置与当前系统一致"
  else
    flunk "开机后生效的系统配置（${SYSTEM_PROFILE}）与当前系统不一致"
  fi

  state_file="$MACSETUP_STATE_DIR/last-deploy"
  if [ -r "$state_file" ]; then
    deployed="$(sed -n 's/^new=//p' "$state_file" | head -n 1)"
    previous="$(sed -n 's/^previous=//p' "$state_file" | head -n 1)"
    if [ "$deployed" = "$current_system" ]; then
      pass "当前系统就是上次部署的配置"
    else
      flunk "当前系统不是上次部署的配置（${deployed}）"
    fi
    if [ -n "$previous" ] && [ -r "$previous/activate" ]; then
      # Hold the result to what was allowed when it was deployed.
      allowed="$(sed -n 's/^allow_system_changes=//p' "$state_file" | head -n 1)"
      if problems="$(MACSETUP_ALLOW_SYSTEM_CHANGES="${allowed:-0}" guard_compare "$previous" "$current_system")"; then
        pass "部署前已有的账户、服务和命令全部保留"
      else
        flunk "部署前已有的内容发生了变化：$(printf '%s' "$problems" | tr '\n' ' ')"
      fi
    fi
  fi

  pass "系统配置管理的账户：$(sys_hm_users "$current_system" | tr '\n' ' ')"
  check_user_account

  check "系统命令 git" "$current_system/sw/bin/git" --version
  check "系统命令 node" "$current_system/sw/bin/node" --version
  check "系统命令 python3" "$current_system/sw/bin/python3" --version
  check "系统命令 uv" "$current_system/sw/bin/uv" --version
  check "开机自动激活服务 org.nixos.activate-system" \
    launchctl print system/org.nixos.activate-system
}

# Every section, in the order they run; the ones in SYSTEM_SECTIONS need a
# running system configuration and are left out, with one failure, without
# one.
SECTIONS="deps system always-on tailscale ssh screen-sharing uu claude-desktop restart monitor user credentials"
SYSTEM_SECTIONS=" system always-on tailscale ssh screen-sharing uu claude-desktop "

run_section() {
  case "$1" in
    deps) check_deps ;;
    system) check_system ;;
    always-on) check_always_on ;;
    tailscale) check_tailscale ;;
    ssh) check_ssh ;;
    screen-sharing) check_screen_sharing ;;
    uu) check_uu ;;
    claude-desktop) check_claude_desktop ;;
    restart) report_restart_state ;;
    monitor) check_monitor ;;
    user) check_std_user_home ;;
    credentials) check_credentials ;;
  esac
}

wanted=""
case "${1:-}" in
  "") wanted="$SECTIONS" ;;
  --credentials) wanted="credentials" ;;
  --section)
    [ -n "${2:-}" ] || die "--section 需要一个或几个部分的名字，用逗号隔开：$(printf '%s' "$SECTIONS" | tr ' ' ',')"
    for name in $(printf '%s' "$2" | tr ',' ' '); do
      case " $SECTIONS " in
        *" $name "*) ;;
        *) die "没有这一部分：${name}。可用：$(printf '%s' "$SECTIONS" | tr ' ' ',')" ;;
      esac
    done
    # In the order of SECTIONS, each once, whatever the order asked.
    for name in $SECTIONS; do
      case ",$2," in *",$name,"*) wanted="$wanted $name" ;; esac
    done
    ;;
  *) die "未知参数：${1}。用法：./verify.sh [--section 名字,名字...] [--credentials]" ;;
esac

me="$(id -un)"
current_system="$(resolve_link "$CURRENT_SYSTEM_LINK")"
std_user="$(sys_standard_user "$current_system")"

banner
no_system_said=0
for name in $wanted; do
  case "$SYSTEM_SECTIONS" in
    *" $name "*)
      if [ -z "$current_system" ]; then
        if [ "$no_system_said" = 0 ]; then
          info "检查系统配置..."
          flunk "没有正在运行的 nix-darwin 系统配置"
          no_system_said=1
        fi
        continue
      fi
      ;;
  esac
  run_section "$name"
done
finish
