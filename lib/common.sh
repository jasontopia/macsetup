#!/bin/bash
# shellcheck shell=bash
#
# Shared helpers for the Mac setup scripts.
#
# A blank Mac only ships /bin/bash 3.2, so everything here and in the
# scripts that source it must stay bash 3.2 compatible.
#
# The constants below are used by the scripts that source this file.
# shellcheck disable=SC2034

# Test hook: every absolute system path below is resolved under this prefix.
# It is empty on a real machine.
MACSETUP_SYSROOT="${MACSETUP_SYSROOT:-}"

# 1 = print what would change instead of changing it.
MACSETUP_DRY_RUN="${MACSETUP_DRY_RUN:-0}"

# 1 = answer the script's own yes/no questions with yes. It never bypasses
# macOS authorization prompts or any safety block.
MACSETUP_ASSUME_YES="${MACSETUP_ASSUME_YES:-0}"

MACSETUP_STATE_DIR="${MACSETUP_STATE_DIR:-$HOME/.local/state/macsetup}"

FLAKE_ATTR="macsetup"
CURRENT_SYSTEM_LINK="$MACSETUP_SYSROOT/run/current-system"
SYSTEM_PROFILE="$MACSETUP_SYSROOT/nix/var/nix/profiles/system"
NIX_DEFAULT_BIN="$MACSETUP_SYSROOT/nix/var/nix/profiles/default/bin"
NIX_RECEIPT="$MACSETUP_SYSROOT/nix/receipt.json"
BREW_PREFIX="$MACSETUP_SYSROOT/opt/homebrew"
# Where Homebrew is on the real machine, as written into its PATH entry.
BREW_SHOWN="/opt/homebrew"
# The system PATH entry Homebrew's installer writes, one of its last steps.
BREW_PATHS_FILE="$MACSETUP_SYSROOT/etc/paths.d/homebrew"
ZSH_BIN="$MACSETUP_SYSROOT/bin/zsh"
CLT_PLACEHOLDER="$MACSETUP_SYSROOT/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"

# Third-party installers are fetched from immutable, versioned URLs and
# checked against these hashes before anything is executed.
DETERMINATE_NIX_VERSION="v3.24.3"
DETERMINATE_NIX_URL="https://install.determinate.systems/nix/tag/${DETERMINATE_NIX_VERSION}/nix-installer-aarch64-darwin"
DETERMINATE_NIX_SHA256="538c267c0bd419e02cb36f938fbf13683aa7046444d76306da2b5a72f4e340db"
HOMEBREW_INSTALL_COMMIT="ca45114992228ce6d708d49ef6becf5fb19100a1"
HOMEBREW_INSTALL_URL="https://raw.githubusercontent.com/Homebrew/install/${HOMEBREW_INSTALL_COMMIT}/install.sh"
HOMEBREW_INSTALL_SHA256="8fd2f1a5287a7c2e3d7362924c677edcc04c5a0e16448c77132d056bc88cf1ed"
# Anthropic publishes no versioned URL for this script. It verifies the
# binary it downloads against Anthropic's own release manifest.
CLAUDE_INSTALL_URL="https://claude.ai/install.sh"

# The Claude desktop app. Its releases change several times a week and old
# ones are not promised to stay, so no version or hash is pinned here.
# The feed is the one the app itself reads to update; it names the current
# release, a zip under CLAUDE_DESKTOP_RELEASES, and Anthropic's installer
# package for the same release sits beside it with the same name ending in
# .pkg. What makes a download acceptable is its signature: the package is
# signed with Anthropic's Developer ID Installer certificate and notarized
# by Apple, and the app it installs carries this bundle identifier,
# Anthropic's developer team and a Developer ID certificate from Apple
# (install-claude-desktop.sh).
CLAUDE_DESKTOP_FEED="https://downloads.claude.ai/releases/darwin/universal/RELEASES.json"
CLAUDE_DESKTOP_RELEASES="https://downloads.claude.ai/releases/darwin/universal/"
CLAUDE_DESKTOP_ID="com.anthropic.claudefordesktop"
ANTHROPIC_TEAM="Q6L2SF6YDW"
CLAUDE_DESKTOP_REQUIREMENT="anchor apple generic and identifier \"$CLAUDE_DESKTOP_ID\" and certificate leaf[subject.OU] = \"$ANTHROPIC_TEAM\""
CLAUDE_DESKTOP_PKG_SIGNER="Developer ID Installer: Anthropic PBC ($ANTHROPIC_TEAM)"

# Where Anthropic's installer package puts the app, for every account of
# the Mac. The package installs it owned by root, group staff, with group
# write: every account of a Mac is in group staff, so the app's own updater
# can install a new version from the user account without an
# administrator, while only an administrator can remove the app itself.
CLAUDE_DESKTOP_APP="$MACSETUP_SYSROOT/Applications/Claude.app"
CLAUDE_DESKTOP_SHOWN="/Applications/Claude.app"
# The one change that gives a copy put there some other way the same
# ownership as the package's; the code signature does not cover ownership.
CLAUDE_DESKTOP_FIX="sudo chown -R root:staff $CLAUDE_DESKTOP_SHOWN && sudo chmod -R g+w $CLAUDE_DESKTOP_SHOWN"

# claude_desktop_signed APP: the whole bundle is intact and signed by
# Anthropic as the Claude desktop app.
claude_desktop_signed() {
  codesign --verify --deep --strict -R="$CLAUDE_DESKTOP_REQUIREMENT" "$1" >/dev/null 2>&1
}

# claude_desktop_version APP: the version the bundle says it is, or nothing.
claude_desktop_version() {
  plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist" 2>/dev/null || true
}

# claude_desktop_updatable APP ACCOUNT: the app's updater, running in
# ACCOUNT, can install a new version. It swaps the bundle's Contents folder
# when it cannot write the folder that holds the app, so ACCOUNT must be
# able to write the bundle and its Contents: as their owner, or through
# group staff, which every account of a Mac is in.
claude_desktop_updatable() {
  local dir info owner group mode
  for dir in "$1" "$1/Contents"; do
    info="$(stat -f '%Su:%Sg:%Lp' "$dir" 2>/dev/null)" || return 1
    owner="${info%%:*}"
    info="${info#*:}"
    group="${info%%:*}"
    mode="${info#*:}"
    case "$mode" in '' | *[!0-7]*) return 1 ;; esac
    if [ "$owner" = "$2" ]; then
      [ $((8#$mode & 8#200)) -ne 0 ] || return 1
    elif [ "$group" = staff ]; then
      [ $((8#$mode & 8#20)) -ne 0 ] || return 1
    else
      return 1
    fi
  done
}

# The PATH of the terminal window that started the setup, captured before
# any script extends PATH for its own use.
MACSETUP_WINDOW_PATH="${MACSETUP_WINDOW_PATH:-$PATH}"
export MACSETUP_WINDOW_PATH

# The Tailscale command of the running system, by its full path. A Terminal
# window opened before the first deploy has no /run/current-system/sw/bin on
# its PATH, so every instruction that names it uses this path (F-1 of the
# second fresh machine: a bare `tailscale` was not found there).
TS_SHOWN="/run/current-system/sw/bin/tailscale"

info() { printf '==> %s\n' "$*"; }
ok() { printf '  ✓ %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
# A fact worth knowing that is neither a pass nor a failure.
note() { printf '  - %s\n' "$*"; }
fail() { printf '  ✗ %s\n' "$*" >&2; }

die() {
  printf '错误：%s\n' "$*" >&2
  exit 1
}

is_dry_run() { [ "$MACSETUP_DRY_RUN" = "1" ]; }

# The machine's own short name, as it shows in the Terminal prompt, or
# nothing.
local_hostname() {
  scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null || true
}

# The machine's internal name as the monitor records it, or nothing before
# the first deploy. The monitor's configuration is readable by every
# account (lib/monitor.sh).
machine_id_now() {
  local config="$MACSETUP_SYSROOT/Library/Application Support/macsetup/monitor/config"
  [ -r "$config" ] || return 0
  sed -n 's/^MACHINE_ID=//p' "$config" 2>/dev/null | tail -n 1
}

# One line that says which machine and which account a script is running
# on, so that a command pasted into the wrong window shows it at once (on a
# real delivery one was pasted into the operator's own Mac). Printed once:
# a script run by another one does not repeat it.
banner() {
  [ "${MACSETUP_BANNER_SHOWN:-}" != 1 ] || return 0
  local host id
  host="$(local_hostname)"
  id="$(machine_id_now)"
  printf '本机 %s · 机器编号 %s · 账户 %s\n' "${host:-读不到}" "${id:-还没有}" "$(id -un)"
  MACSETUP_BANNER_SHOWN=1
  export MACSETUP_BANNER_SHOWN
}

# The account whose login session is at the Mac's screen, from the window
# server's own list of sessions (IOConsoleUsers), and whether its screen
# is locked: "<account> locked" or "<account> unlocked", or nothing when
# nobody is at the screen or it cannot be read. The owner of /dev/console
# is not used: on a new Mac it read root while the user account was at the
# screen.
console_session() {
  local plist n i on user locked
  plist="$(ioreg -n Root -d1 -a 2>/dev/null)" || return 0
  n="$(printf '%s' "$plist" | plutil -extract IOConsoleUsers raw -o - - 2>/dev/null)" || return 0
  case "$n" in '' | *[!0-9]*) return 0 ;; esac
  i=0
  while [ "$i" -lt "$n" ]; do
    on="$(printf '%s' "$plist" | plutil -extract "IOConsoleUsers.$i.kCGSSessionOnConsoleKey" raw -o - - 2>/dev/null || true)"
    if [ "$on" = true ]; then
      user="$(printf '%s' "$plist" | plutil -extract "IOConsoleUsers.$i.kCGSSessionUserNameKey" raw -o - - 2>/dev/null || true)"
      locked="$(printf '%s' "$plist" | plutil -extract "IOConsoleUsers.$i.CGSSessionScreenIsLocked" raw -o - - 2>/dev/null || true)"
      valid_username "$user" || return 0
      if [ "$locked" = true ]; then printf '%s locked\n' "$user"; else printf '%s unlocked\n' "$user"; fi
      return 0
    fi
    i=$((i + 1))
  done
}

# The user account has completed a login at the Mac's screen at least
# once: login records it, auto-login included. A never-used account's
# first login runs Apple's welcome screens (Setup Assistant), and until
# someone clicks through them neither its desktop nor the remote-desktop
# program starts (F-21). Prints yes, no, or nothing when it cannot be read.
console_login_seen() {
  local out
  out="$(last -100 "$1" 2>/dev/null)" || return 0
  if printf '%s\n' "$out" | awk -v u="$1" '$1 == u && $2 == "console" { f = 1 } END { exit !f }'; then
    printf 'yes'
  else
    printf 'no'
  fi
}

# Run a command that changes the machine, or only print it in a dry run.
run_mut() {
  if is_dry_run; then
    printf '  [演练] 将执行：%s\n' "$*"
    return 0
  fi
  "$@"
}

# Ask a yes/no question. Refuses rather than guesses when nobody can answer.
confirm() {
  local answer
  if [ "$MACSETUP_ASSUME_YES" = "1" ]; then
    return 0
  fi
  if [ ! -t 0 ]; then
    die "需要人工确认「$1」，但当前不是交互终端。请在终端中直接运行。"
  fi
  read -r -p "$1 [y/N] " answer
  [ "$answer" = "y" ] || [ "$answer" = "Y" ]
}

# macOS requires an administrator password for system changes. Ask once,
# up front, so the reason is clear.
ensure_sudo() {
  if is_dry_run; then
    return 0
  fi
  info "${1}需要管理员授权，请按提示输入当前账户的登录密码。"
  sudo -v || die "未获得管理员授权，已停止。"
}

# with_sudo_kept COMMAND...: run COMMAND, keeping the authorization that
# ensure_sudo just got alive until it ends. For an installer of someone
# else's that runs sudo itself, again and again, over many minutes:
# Homebrew's runs its last sudo steps after a download that can outlast
# sudo's 5 minutes, and then asked for the password again on a real
# machine, long after anyone was watching. Only an authorization that is
# still valid is renewed (sudo -n), so this never asks for anything itself;
# it stops when COMMAND ends, or within a minute when this script does.
with_sudo_kept() {
  local keeper rc=0 every="${MACSETUP_SUDO_KEEP_SECONDS:-60}"
  (
    while /bin/sleep "$every" && kill -0 "$$" 2>/dev/null; do
      sudo -n -v 2>/dev/null || exit 0
    done
  ) </dev/null >/dev/null 2>&1 &
  keeper=$!
  "$@" || rc=$?
  kill "$keeper" 2>/dev/null || true
  wait "$keeper" 2>/dev/null || true
  return "$rc"
}

sha256_of() {
  shasum -a 256 "$1" | cut -d' ' -f1
}

# fetch_verified URL SHA256 DEST: download over HTTPS and keep the file only
# if it matches the pinned hash.
fetch_verified() {
  local url="$1" expected="$2" dest="$3" actual
  curl --proto '=https' --tlsv1.2 -fsSL "$url" -o "$dest" ||
    die "下载失败：$url"
  actual="$(sha256_of "$dest")"
  if [ "$actual" != "$expected" ]; then
    rm -f "$dest"
    die "完整性校验失败，已删除下载内容：$url"
  fi
}

# Account names end up inside a Nix string and a shell command line.
valid_username() {
  case "$1" in
    '' | *[!a-z0-9_.-]* | -* | .*) return 1 ;;
    *) return 0 ;;
  esac
}

# True when the named account is an administrator of this Mac.
is_admin() {
  id -Gn -- "$1" 2>/dev/null | tr ' ' '\n' | grep -Fxq admin
}

# Stop unless the account running this is an administrator. The user
# account is a standard account and must never get this far.
require_admin() {
  local me
  me="$(id -un)"
  is_admin "$me" ||
    die "${1}需要管理员权限，请在运维管理员账户里运行。当前账户 ${me} 是普通账户（标准用户），不能用 sudo。"
}

# The user account must exist, must be someone other than the account
# deploying, and must be a standard account: the user never gets
# administrator rights on these Macs.
check_standard_account() {
  local std_user="$1" me
  me="$(id -un)"
  valid_username "$std_user" || die "用户账户名「${std_user}」含有不支持的字符。"
  id -u -- "$std_user" >/dev/null 2>&1 ||
    die "本机没有账户「${std_user}」。请先由机主在「系统设置 > 用户与群组」里新建这个账户，类型选「普通」（标准用户），再重新运行。"
  [ "$std_user" != "$me" ] ||
    die "用户账户不能是运行部署的账户 ${me}。部署要在运维管理员账户里运行，--user 指定用户的普通账户。"
  if is_admin "$std_user"; then
    die "用户账户「${std_user}」是管理员。用户账户必须是普通账户（标准用户）：请先取消它的管理员权限（docs/ONBOARDING.md 第 15 节的 M6），再重新运行。"
  fi
}

# Print the store path a symlink resolves to, or nothing when it is absent.
resolve_link() {
  if [ -e "$1" ]; then
    (cd -P "$1" 2>/dev/null && pwd -P)
  fi
}

use_nix_and_brew_path() {
  PATH="$NIX_DEFAULT_BIN:$BREW_PREFIX/bin:$BREW_PREFIX/sbin:$PATH"
  export PATH
}

nix_flakes() {
  nix --extra-experimental-features 'nix-command flakes' "$@"
}

# True when the terminal window that started the setup can already run
# `claude`. A window opened before the install keeps the PATH it started
# with, so it cannot, however well the install went.
window_sees_claude() {
  PATH="$MACSETUP_WINDOW_PATH" command -v claude >/dev/null 2>&1
}

# What EXPR (zsh code) prints in a newly opened Terminal window: a login,
# interactive zsh started from a clean environment rather than from this
# shell's PATH. Prints nothing when it prints nothing there. A startup
# file that hangs is cut off after 30 seconds.
fresh_zsh_print() {
  local user
  user="$(id -un)"
  env -i HOME="$HOME" USER="$user" LOGNAME="$user" SHELL=/bin/zsh \
    TERM="${TERM:-xterm-256color}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /usr/bin/perl -e 'alarm 30; exec @ARGV' \
    "$ZSH_BIN" -l -i -c "print -r -- \"MACSETUP_OUT=\$($1)\"" \
    </dev/null 2>/dev/null | sed -n 's/^MACSETUP_OUT=//p' | tail -n 1
}

# What `claude` resolves to in a newly opened Terminal window.
fresh_zsh_claude() { fresh_zsh_print 'command -v claude'; }
