#!/bin/bash
#
# Keep the remote-desktop program's background agent out of the
# maintenance administrator's own desktop, after something turned it back
# on (F-19).
#
# The deploy turns the agent off in that account (modules/screen-sharing.nix),
# but the program, when it starts by itself at the account's first desktop
# login, turns it back on; on a real delivery it did exactly that. This
# command turns it off again and stops a copy that is running in that
# desktop now. Run it in the maintenance administrator account, after its
# desktop has been used (docs/hand-steps.md part 10; the operator's
# delivery runner runs it in its ops-desktop phase).
#
#   ./uu-ops-off.sh             do it
#   ./uu-ops-off.sh --dry-run   only report what would be done
#
# It changes nothing in the user account, whose copy of the program is the
# one the user is reached through. It cannot help once the program itself
# (not only its agent) has run in that desktop: then only a restart gives
# the user account its remote control back, and it says so.
#
# Exit status: 0 when the agent is off and the program is not running in
# that desktop, 1 otherwise.
set -euo pipefail

cd "$(dirname "$0")"
# shellcheck source=lib/common.sh
. ./lib/common.sh
# shellcheck source=lib/system-guard.sh
. ./lib/system-guard.sh
# shellcheck source=lib/screen-sharing.sh
. ./lib/screen-sharing.sh

for arg in "$@"; do
  case "$arg" in
    --dry-run) MACSETUP_DRY_RUN=1 ;;
    *) die "未知参数：${arg}（可用：--dry-run）" ;;
  esac
done
export MACSETUP_DRY_RUN

banner
info "UU远程 的后台代理：在运维管理员账户的桌面里关闭$(is_dry_run && printf '（演练模式，不改动任何东西）' || true)"

[ "$(id -u)" -ne 0 ] || die "请在运维管理员账户里直接运行，不要使用 sudo 或 root。"
current_system="$(resolve_link "$CURRENT_SYSTEM_LINK")"
sys_declares_screen_sharing "$current_system" ||
  die "当前系统配置不包含屏幕共享和这项设置（还没有部署，或部署的是更早的版本）。先运行 ./bootstrap.sh。"
ops="$(sys_ops_user "$current_system")"
std_user="$(sys_standard_user "$current_system")"
[ -n "$ops" ] || die "当前系统配置没有登记运维管理员账户。"
[ "$(id -un)" = "$ops" ] ||
  die "本命令只在运维管理员账户 ${ops} 里运行，当前账户是 $(id -un)。"
require_admin "关闭 UU远程 的后台代理"
ops_uid="$(id -u -- "$ops")"
target="user/$ops_uid/$UU_AGENT_LABEL"
agent="gui/$ops_uid/$UU_AGENT_LABEL"

if [ "$(uu_agent_override "$ops_uid")" = disabled ]; then
  ok "后台代理在运维管理员账户 ${ops} 里已经是关闭的。"
else
  ensure_sudo "关闭 UU远程 的后台代理"
  run_mut sudo launchctl disable "$target" ||
    die "未能关闭 UU远程 的后台代理（launchctl disable ${target}）。"
  is_dry_run || ok "已关闭：UU远程 的后台代理不会再在运维管理员账户 ${ops} 的桌面里启动（用户账户 ${std_user:-} 里的不受影响）。"
fi

# A copy running in that desktop now: only while the account has a desktop
# session can it run there at all.
if launchctl print "$agent" >/dev/null 2>&1; then
  ensure_sudo "停下 UU远程 的后台代理"
  run_mut sudo launchctl bootout "$agent" ||
    warn "未能停下正在运维管理员账户 ${ops} 的桌面里运行的后台代理（launchctl bootout ${agent}）。"
  is_dry_run || ok "已停下运维管理员账户 ${ops} 桌面里正在运行的后台代理。"
else
  ok "后台代理没有在运维管理员账户 ${ops} 的桌面里运行。"
fi

is_dry_run && exit 0
status=0
[ "$(uu_agent_override "$ops_uid")" = disabled ] || {
  fail "后台代理在运维管理员账户 ${ops} 里仍然是打开的。"
  status=1
}
case "$(uu_in_desktop_of "$ops")" in
  app\ *)
    fail "UU远程 本身正在运维管理员账户 ${ops} 的桌面里运行：用户账户 ${std_user:-} 的 UU远程 这时无法被控，关掉后台代理也不会恢复。在那个桌面里关闭 UU远程 自己的「开机自动启动」并退出它，从苹果菜单退出登录，然后重启这台 Mac（docs/hand-steps.md 第十部分）。"
    status=1
    ;;
esac
exit "$status"
