#!/bin/bash
#
# Mac mini setup: the system part, the single entry point for it.
#
# Run it in the maintenance administrator account, never in the
# user's account: the user account is a standard account without
# administrator rights. It checks the machine, installs whatever is
# missing, hands Homebrew to the user account, deploys the system
# configuration, installs the machine monitor and the Claude desktop app
# and verifies the result. Everything already in place is
# skipped, so it is safe to rerun after a failure.
#
#   ./bootstrap.sh --user <account>            do it
#   ./bootstrap.sh --user <account> --dry-run  only report what would be done
#   ./bootstrap.sh                                 rerun for the user already recorded
#
#   --ops <account>        the maintenance administrator account
#                          this must run in (default macadmin, or MACSETUP_OPS_ACCOUNT)
#   --ops-keys <file>      the operators' SSH public keys for that account, one
#                          per line; replaces the ones the running system has
#                          (an empty file removes them all)
#   --machine-id <id>      the internal name the monitor records for this machine
#                          (default: the one already configured, or a new random one)
#   --hand-over-homebrew   also hand over a Homebrew that belongs to another
#                          account, such as the machine owner's; only with the
#                          owner's consent
#
# The user's own part (Claude Code and the shell setup for brew, npm
# and casks) is user-setup.sh, run afterwards in the user account.
#
# macOS asks for the account password (administrator authorization) and may
# show its own install dialogs; those cannot be automated away.
set -euo pipefail

# Where it was started from: a file named on the command line is read from
# there.
start_dir="$PWD"
cd "$(dirname "$0")"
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

usage="用法：./bootstrap.sh --user <用户账户名> [--ops <运维管理员账户名>] [--ops-keys <运维公钥文件>] [--machine-id <机器编号>] [--hand-over-homebrew] [--dry-run]"
std_user="${MACSETUP_USER:-}"
# The default name is awaiting the owner's confirmation (docs/ONBOARDING.md,
# 「五个设置问题的默认做法」).
ops="${MACSETUP_OPS_ACCOUNT:-macadmin}"
hand_over_foreign_brew=0
machine_id=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) MACSETUP_DRY_RUN=1 ;;
    --user)
      [ $# -ge 2 ] || die "--user 需要用户账户名。$usage"
      std_user="$2"
      shift
      ;;
    --ops)
      [ $# -ge 2 ] || die "--ops 需要运维管理员账户名。$usage"
      ops="$2"
      shift
      ;;
    --ops-keys)
      [ $# -ge 2 ] || die "--ops-keys 需要运维公钥文件。$usage"
      case "$2" in
        /*) MACSETUP_OPS_KEYS_FILE="$2" ;;
        *) MACSETUP_OPS_KEYS_FILE="$start_dir/$2" ;;
      esac
      [ -f "$MACSETUP_OPS_KEYS_FILE" ] && [ -r "$MACSETUP_OPS_KEYS_FILE" ] || die "读不到运维公钥文件 ${2}。"
      export MACSETUP_OPS_KEYS_FILE
      shift
      ;;
    --hand-over-homebrew) hand_over_foreign_brew=1 ;;
    --machine-id)
      [ $# -ge 2 ] || die "--machine-id 需要机器编号。$usage"
      machine_id="$2"
      shift
      ;;
    *) die "未知参数：${1}。$usage" ;;
  esac
  shift
done
export MACSETUP_DRY_RUN

# The operators' keys are read and counted before anything is installed, so
# a wrong file stops the run at once and every run, a dry run on a blank
# Mac included, says how many there are. prepare.sh reads the same file
# again when it writes the configuration.
ops_keys_n=""
if [ -n "${MACSETUP_OPS_KEYS_FILE:-}" ]; then
  ops_keys="$(ssh_public_keys "$MACSETUP_OPS_KEYS_FILE")" ||
    die "运维公钥文件 ${MACSETUP_OPS_KEYS_FILE} 第 ${ops_keys##*$'\n'} 行不是 SSH 公钥。文件里每行放一把公钥（.pub 文件里的那一行），不要放私钥。"
  ops_keys_n="$(printf '%s' "$ops_keys" | grep -c . || true)"
fi

# What a dry run could not actually install, so later steps know why
# something is missing.
pending=""

clt_installed() {
  local dir
  dir="$(xcode-select -p 2>/dev/null)" || return 1
  [ -e "$MACSETUP_SYSROOT$dir/usr/bin/git" ]
}

nix_installed() { [ -x "$NIX_DEFAULT_BIN/nix" ]; }
brew_installed() { [ -x "$BREW_PREFIX/bin/brew" ]; }

# Homebrew's own installer, once its download is in place, writes the
# system PATH entry (with sudo), runs a first `brew update --force` and, as
# the very last thing it changes, records in its git configuration that the
# analytics message was shown. An installer stopped earlier (on a real
# machine: three mistyped passwords at the PATH entry) leaves a brew command
# behind without them, so the command alone does not mean it is installed.
brew_finished() {
  [ "$(cat "$BREW_PATHS_FILE" 2>/dev/null)" = "$BREW_SHOWN/bin" ] &&
    awk '/^\[/ { in_section = ($0 ~ /^\[homebrew\]/) }
      in_section && $1 == "analyticsmessage" && $3 == "true" { found = 1 }
      END { exit !found }' "$BREW_PREFIX/.git/config" 2>/dev/null
}

step_preflight() {
  local os_major free_gb
  info "[1/8] 检查本机环境..."

  [ "$(uname -s)" = "Darwin" ] && [ "$(uname -m)" = "arm64" ] ||
    die "仅支持 Apple Silicon Mac。"
  [ "$(id -u)" -ne 0 ] ||
    die "请用运维管理员账户直接运行，不要使用 sudo 或 root。"
  is_admin "$(id -un)" ||
    die "当前账户 $(id -un) 不是管理员。本脚本要在运维管理员账户里运行；用户账户是普通账户，它自己的部分用 ./user-setup.sh。"
  # The primary user of a new system is the account deploying it, and it
  # can never change afterwards: deploy only from the ops account, not from
  # the owner's.
  [ "$(id -un)" = "$ops" ] ||
    die "当前账户 $(id -un) 不是运维管理员账户 ${ops}。请在 ${ops} 里运行；这台机器的运维管理员用别的名字时，加 --ops <账户名>。"

  # On a rerun the running system remembers the user; otherwise the
  # default name, awaiting the owner's confirmation.
  [ -n "$std_user" ] || std_user="$(sys_standard_user "$(resolve_link "$CURRENT_SYSTEM_LINK")")"
  [ -n "$std_user" ] || std_user="macuser"
  check_standard_account "$std_user"
  export MACSETUP_USER="$std_user"
  export MACSETUP_OPS_ACCOUNT="$ops"

  os_major="$(sw_vers -productVersion | cut -d. -f1)"
  [ "$os_major" -ge 14 ] 2>/dev/null ||
    die "需要 macOS 14 或更新版本（当前 $(sw_vers -productVersion)）。"

  free_gb="$(df -g "$HOME" | awk 'NR == 2 { print $4 }')"
  [ "${free_gb:-0}" -ge 15 ] 2>/dev/null ||
    die "磁盘可用空间不足：需要至少 15 GB，当前 ${free_gb:-未知} GB。"

  ok "Apple Silicon，macOS $(sw_vers -productVersion)，可用空间 ${free_gb} GB"
  ok "运行部署的运维管理员账户：$(id -un)；用户账户（普通账户）：$std_user"
  report_ops_keys
}

# How many operator keys the deploy will give the maintenance administrator
# account: always when a file was given, and in every dry run.
report_ops_keys() {
  local current n
  if [ -n "$ops_keys_n" ]; then
    if [ "$ops_keys_n" -gt 0 ]; then
      ok "运维公钥：${ops_keys_n} 把（${MACSETUP_OPS_KEYS_FILE}），部署后运维只能从运维网络用它们经 SSH 登录 ${ops}"
    else
      warn "运维公钥文件 ${MACSETUP_OPS_KEYS_FILE} 里没有公钥：部署后运维不能经 SSH 登录 ${ops}。"
    fi
    return 0
  fi
  is_dry_run || return 0
  current="$(resolve_link "$CURRENT_SYSTEM_LINK")"
  n="$(sys_ops_key_lines "$current" "$(sys_ops_user "$current")" | grep -c . || true)"
  if [ "${n:-0}" -gt 0 ]; then
    note "运维公钥：没有给出 --ops-keys，沿用当前系统配置里的 ${n} 把"
  else
    warn "运维公钥：0 把。没有给出 --ops-keys，部署后运维不能经 SSH 登录 ${ops}（用 --ops-keys <公钥文件> 给出）。"
  fi
}

step_clt() {
  local label waited=0
  info "[2/8] Xcode Command Line Tools..."
  if clt_installed; then
    ok "已安装，跳过。"
    return 0
  fi
  if is_dry_run; then
    printf '  [演练] 将执行：通过 softwareupdate 安装 Xcode Command Line Tools\n'
    pending="$pending clt"
    return 0
  fi

  ensure_sudo "安装 Xcode Command Line Tools"
  # The placeholder makes softwareupdate offer the Command Line Tools, the
  # same way Homebrew's installer does it.
  sudo /usr/bin/touch "$CLT_PLACEHOLDER"
  label="$(softwareupdate -l 2>/dev/null |
    sed -n 's/^.*Label: \(Command Line Tools.*\)$/\1/p' | sort -V | tail -n 1)"
  if [ -n "$label" ]; then
    info "正在安装 ${label}（需要几分钟）..."
    if sudo softwareupdate -i "$label"; then
      sudo xcode-select --switch /Library/Developer/CommandLineTools
    else
      warn "softwareupdate 安装未成功，改用系统安装对话框。"
    fi
  fi
  sudo /bin/rm -f "$CLT_PLACEHOLDER"

  if ! clt_installed; then
    info "请在弹出的系统对话框中点击「安装」，完成后本脚本会自动继续。"
    xcode-select --install >/dev/null 2>&1 || true
    while ! clt_installed; do
      [ "$waited" -lt 3600 ] ||
        die "等待 Xcode Command Line Tools 安装超时。安装完成后重新运行本命令即可。"
      sleep 10
      waited=$((waited + 10))
    done
  fi
  ok "安装完成。"
}

step_nix() {
  local work_dir
  info "[3/8] Determinate Nix..."
  if nix_installed; then
    ok "已安装，跳过（$("$NIX_DEFAULT_BIN/nix" --version)）。"
    return 0
  fi
  [ ! -e "$NIX_RECEIPT" ] ||
    die "检测到不完整的 Nix 安装（存在 $NIX_RECEIPT 但没有 nix 命令）。请先运行 /nix/nix-installer uninstall 再重试。"
  if is_dry_run; then
    printf '  [演练] 将执行：下载并校验 Determinate Nix 安装器 %s，然后安装\n' "$DETERMINATE_NIX_VERSION"
    pending="$pending nix"
    return 0
  fi

  work_dir="$(mktemp -d)"
  info "下载并校验 Determinate Nix 安装器 $DETERMINATE_NIX_VERSION..."
  fetch_verified "$DETERMINATE_NIX_URL" "$DETERMINATE_NIX_SHA256" "$work_dir/nix-installer"
  chmod u+x "$work_dir/nix-installer"
  ensure_sudo "安装 Determinate Nix"
  "$work_dir/nix-installer" install --no-confirm ||
    die "Determinate Nix 安装失败。按上面的提示处理后重新运行本命令即可。"
  rm -rf "$work_dir"
  nix_installed || die "Determinate Nix 安装后仍找不到 nix 命令。"
  ok "安装完成。"
}

step_brew() {
  local work_dir
  info "[4/8] Homebrew..."
  if brew_installed; then
    check_brew_finished
  elif is_dry_run; then
    printf '  [演练] 将执行：下载并校验 Homebrew 官方安装脚本（%s），然后安装\n' "$HOMEBREW_INSTALL_COMMIT"
    printf '  [演练] 安装后将把 %s 交给用户账户 %s\n' "$BREW_PREFIX" "$std_user"
    pending="$pending brew"
    return 0
  else
    work_dir="$(mktemp -d)"
    install_brew "$work_dir"
  fi
  hand_over_brew
}

# A brew command is there. Whether its installer finished, and if not, how
# to finish it: run the installer again over this account's own unfinished
# install, which it is made for (it fetches into the same place and does its
# remaining steps); or, for one an earlier run already handed over, do its
# last steps as the user account (finish_users_brew). Another account's
# Homebrew is not touched here; hand_over_brew reports it.
check_brew_finished() {
  local owner
  if brew_finished; then
    ok "已安装。"
    return 0
  fi
  owner="$(stat -f '%Su' "$BREW_PREFIX")"
  if [ "$owner" = "$std_user" ]; then
    finish_users_brew
  elif [ "$owner" = "$(id -un)" ]; then
    if is_dry_run; then
      printf '  [演练] 上次的 Homebrew 安装没有做完（%s），将重新运行校验过的官方安装脚本（%s）把它做完\n' \
        "$BREW_PATHS_FILE" "$HOMEBREW_INSTALL_COMMIT"
      return 0
    fi
    warn "上次的 Homebrew 安装没有做完（没有系统 PATH 设置 ${BREW_PATHS_FILE}，或没有做完第一次 brew update），重新运行官方安装脚本把它做完。"
    install_brew "$(mktemp -d)"
  fi
}

# install_brew WORK_DIR: Homebrew's official installer, checked against its
# pinned hash, run in WORK_DIR.
install_brew() {
  local work_dir="$1"
  info "下载并校验 Homebrew 官方安装脚本..."
  fetch_verified "$HOMEBREW_INSTALL_URL" "$HOMEBREW_INSTALL_SHA256" "$work_dir/install.sh"
  ensure_sudo "安装 Homebrew"
  # It asks sudo for itself several times, the last ones after its
  # download: the authorization given just now is kept alive until it ends,
  # so it does not ask again halfway through.
  with_sudo_kept env NONINTERACTIVE=1 /bin/bash "$work_dir/install.sh" ||
    die "Homebrew 安装失败。按上面的提示处理后重新运行本命令即可：没有做完的安装会被接着做完。"
  rm -rf "$work_dir"
  brew_installed || die "Homebrew 安装后仍找不到 brew 命令。"
  brew_finished || die "Homebrew 安装脚本结束了，但没有做完它最后几步（${BREW_PATHS_FILE}、第一次 brew update）。保留上面的输出交给运维。"
  ok "安装完成。"
}

# An earlier run handed an unfinished Homebrew over to the user account (the
# brew command alone was taken for an installed Homebrew). Its installer
# cannot be run again from here: it would take the folder back for this
# account. So its last steps are done as it does them: the system PATH
# entry as root, the first update as the account that owns Homebrew, then
# its record that it has finished.
finish_users_brew() {
  local shown_bin="$BREW_SHOWN/bin"
  if is_dry_run; then
    printf '  [演练] 用户账户 %s 的 Homebrew 安装没有做完，将补上安装脚本的最后几步：写入 %s，以 %s 运行一次 brew update --force\n' \
      "$std_user" "$BREW_PATHS_FILE" "$std_user"
    return 0
  fi
  warn "用户账户 ${std_user} 的 Homebrew 是一次没有做完的安装（没有系统 PATH 设置，或没有做完第一次 brew update），补上安装脚本的最后几步。"
  ensure_sudo "补完 Homebrew 的安装"
  if [ "$(cat "$BREW_PATHS_FILE" 2>/dev/null)" != "$shown_bin" ]; then
    { sudo mkdir -p "${BREW_PATHS_FILE%/*}" &&
      printf '%s\n' "$shown_bin" | sudo /usr/bin/tee "$BREW_PATHS_FILE" >/dev/null &&
      sudo chown root:wheel "$BREW_PATHS_FILE" && sudo chmod 644 "$BREW_PATHS_FILE"; } ||
      die "未能写入 ${BREW_PATHS_FILE}。修复上面的错误后重新运行本命令即可。"
  fi
  # From /, which the user account can read; this account's folder it cannot.
  (cd / && sudo -u "$std_user" -H "$BREW_PREFIX/bin/brew" update --force --quiet) ||
    die "以用户账户 ${std_user} 运行 brew update 失败。检查网络后重新运行本命令即可。"
  { sudo -u "$std_user" -H /usr/bin/git config --file "$BREW_PREFIX/.git/config" --replace-all homebrew.analyticsmessage true &&
    sudo -u "$std_user" -H /usr/bin/git config --file "$BREW_PREFIX/.git/config" --replace-all homebrew.caskanalyticsmessage true; } ||
    die "未能记下 Homebrew 安装已经做完。修复上面的错误后重新运行本命令即可。"
  brew_finished || die "补完之后，Homebrew 的安装仍然没有做完。保留上面的输出交给运维。"
  ok "Homebrew 的安装已补完。"
}

# Homebrew has exactly one owner, and only that account can install with
# it. Give the copy this account just installed to the user, with the
# ownership and permissions Homebrew's own installer gives a standard
# account (owner, its group staff, not writable by anyone else), so that
# `brew install` in the user account needs no password. A Homebrew that
# belongs to another account, such as the machine owner's, is not ours to
# hand over and is only reported.
hand_over_brew() {
  local owner
  owner="$(stat -f '%Su' "$BREW_PREFIX")"
  if [ "$owner" = "$std_user" ]; then
    ok "Homebrew 属于用户账户 ${std_user}。"
    return 0
  fi
  if ! id -u -- "$owner" >/dev/null 2>&1 && [ "$hand_over_foreign_brew" != "1" ]; then
    warn "Homebrew（${BREW_PREFIX}）属于一个已经不存在的账户（${owner}），例如删掉的旧用户账户。加 --hand-over-homebrew 重新运行，把它交给用户账户 ${std_user}。"
    return 0
  fi
  if [ "$owner" != "$(id -un)" ] && [ "$hand_over_foreign_brew" != "1" ]; then
    warn "Homebrew（${BREW_PREFIX}）属于账户 ${owner}，不属于用户账户 ${std_user}。本脚本默认不改动别的账户的 Homebrew，所以在这台机器上用户不能自己 brew install。是否交给用户由机主决定；机主同意后加 --hand-over-homebrew 重新运行，见 docs/ONBOARDING.md 第 15 节的 M5。"
    return 0
  fi
  if [ "$owner" != "$(id -un)" ]; then
    warn "将把属于账户 ${owner} 的 Homebrew 交给用户账户 ${std_user}：此后 ${owner} 不能再用它安装软件。"
    is_dry_run || confirm "机主已经同意把账户 ${owner} 的 Homebrew 交给用户账户 ${std_user}？" ||
      die "已取消，Homebrew 没有改动。"
  fi
  if is_dry_run; then
    printf '  [演练] 将执行：sudo chown -R %s:staff %s，然后 sudo chmod -R go-w %s\n' \
      "$std_user" "$BREW_PREFIX" "$BREW_PREFIX"
    return 0
  fi
  ensure_sudo "把 Homebrew 交给用户账户"
  if ! { sudo chown -R "$std_user:staff" "$BREW_PREFIX" && sudo chmod -R go-w "$BREW_PREFIX"; }; then
    die "未能把 ${BREW_PREFIX} 交给用户账户 ${std_user}。修复上面的错误后重新运行本命令即可。"
  fi
  [ "$(stat -f '%Su' "$BREW_PREFIX")" = "$std_user" ] ||
    die "${BREW_PREFIX} 的所属账户仍然不是 ${std_user}。"
  ok "Homebrew 已交给用户账户 ${std_user}：只有这个账户能用它安装和卸载，不需要管理员密码。"
}

step_deploy() {
  info "[5/8] 系统配置..."
  if [ -n "$pending" ]; then
    printf '  [演练] 依赖尚未安装（%s），无法构建和检查系统配置；实际运行时会在此构建、检查并切换。\n' "${pending# }"
    return 0
  fi
  ./deploy.sh
}

# The machine monitor (monitor.sh, docs/monitoring.md): part of every setup,
# so a new machine is fully ready after this one run.
step_monitor() {
  info "[6/8] 监测程序..."
  if [ -n "$pending" ] || { is_dry_run && [ -z "$(resolve_link "$CURRENT_SYSTEM_LINK")" ]; }; then
    printf '  [演练] 将安装并启动监测程序（launchd 服务 com.macsetup.monitor，每 5 分钟记录一次）\n'
    return 0
  fi
  ./monitor.sh install ${machine_id:+--machine-id "$machine_id"}
}

# The Claude desktop app, from Anthropic's installer package into
# /Applications (install-claude-desktop.sh). Not part of the system
# configuration: it is only ever added when missing, never replaced, so it
# changes nothing that is already there. Without a network connection it is
# left out and the verification reports it; a rerun installs it.
step_claude_desktop() {
  info "[7/8] Claude 桌面版..."
  ./install-claude-desktop.sh --user "$std_user" || true
}

step_verify() {
  info "[8/8] 验证..."
  if is_dry_run; then
    printf '  [演练] 演练模式不做部署后验证。\n'
    return 0
  fi
  ./verify.sh
}

banner
info "Mac mini 部署：系统部分$(is_dry_run && printf '（演练模式，不改动系统）' || true)"
step_preflight
step_clt
step_nix
use_nix_and_brew_path
step_brew
step_deploy
step_monitor
step_claude_desktop
step_verify

if is_dry_run; then
  info "演练结束，系统没有任何改动。"
else
  info "系统部分部署完成。"
  info "接下来在用户账户 ${std_user} 里运行用户入口命令（docs/hand-steps.md 第 13 步，或由运维给出），装好 Claude Code 和 brew、npm 的使用环境。"
  if sys_declares_remote_access "$(resolve_link "$CURRENT_SYSTEM_LINK")"; then
    info "交付时由运维把本机登录到运维网络（之后一直不退出），并放入使用者的 SSH 公钥（docs/hand-steps.md 第十部分）。"
    info "这个终端窗口是部署之前打开的，在它里面直接输入 tailscale 找不到：用完整路径 ${TS_SHOWN}，或新开一个终端窗口。"
  fi
  # deliver.sh lists them itself, after the network join.
  [ "${MACSETUP_PERSON_STEPS_LATER:-}" = 1 ] || person_steps "$std_user" "$(resolve_link "$CURRENT_SYSTEM_LINK")"
fi
