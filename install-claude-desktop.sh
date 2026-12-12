#!/bin/bash
#
# Install the Claude desktop app for every account of this Mac, into
# /Applications, with Anthropic's own installer package. Run by
# bootstrap.sh in the maintenance administrator account: installing into
# /Applications needs an administrator, and the user account is not one.
#
# The package installs the app owned by root, group staff, with group
# write. The user account, like every account of a Mac, is in group staff,
# so the app's own updater can install each new version from there without
# an administrator's password; only an administrator can remove the app.
# This script only puts the first copy there:
#
#   - a copy already in /Applications that is signed by Anthropic is left
#     alone, whatever its version: a rerun never downgrades it or races its
#     updater. If the user account could not update it, this says so and
#     names the one command that fixes it, and changes nothing;
#   - the package is downloaded completely and installed only after its
#     signature (Anthropic's Developer ID Installer certificate) and
#     Apple's notarization have been checked; the app it installed is then
#     checked too (bundle identifier, Anthropic's developer team, Gatekeeper);
#   - the app is never opened, and nothing is signed in: the person using
#     the Mac signs in to their own account the first time they open it.
#
# Exits 1 when the app is not there afterwards (offline, download refused,
# signature not accepted) or the user account could not update it.
# bootstrap.sh carries on in that case and its verification reports it; a
# rerun installs it.
#
#   ./install-claude-desktop.sh --user <user account>
set -euo pipefail

cd "$(dirname "$0")"
# shellcheck source=lib/common.sh
. ./lib/common.sh
banner

std_user=""
while [ $# -gt 0 ]; do
  case "$1" in
    --user)
      [ $# -ge 2 ] || die "--user 需要用户账户名。"
      std_user="$2"
      shift
      ;;
    *) die "未知参数：${1}（用法：./install-claude-desktop.sh --user <用户账户名>）" ;;
  esac
  shift
done
[ -n "$std_user" ] || die "需要 --user <用户账户名>。"
[ "$(id -u)" -ne 0 ] || die "请在运维管理员账户里直接运行，不要使用 sudo 或 root。"

app="$CLAUDE_DESKTOP_APP"
shown="$CLAUDE_DESKTOP_SHOWN"

# Whether the user account can update the copy that is there.
report_updatable() {
  if claude_desktop_updatable "$app" "$std_user"; then
    ok "用户账户 ${std_user} 能让它自己更新，不需要管理员密码"
    return 0
  fi
  fail "用户账户 ${std_user} 不能改写 ${shown}：Claude 桌面版每次更新都会要求管理员密码，普通账户更新不了。"
  fail "在运维管理员账户里运行这一条，改成 Anthropic 安装包的归属（只改归属和权限，不改内容）：${CLAUDE_DESKTOP_FIX}"
  return 1
}

if [ -e "$app" ]; then
  if ! claude_desktop_signed "$app"; then
    fail "${shown} 已经存在，但签名检查没有通过（不是完整的、由 Anthropic 签名的 Claude 桌面版），没有替换它。"
    fail "请运维检查这一份是从哪里来的；确认可以删除后把它移到废纸篓，再重新运行 ./bootstrap.sh。"
    exit 1
  fi
  ok "Claude 桌面版 $(claude_desktop_version "$app") 已安装（${shown}），跳过：它会自己更新。"
  report_updatable || exit 1
  exit 0
fi

if is_dry_run; then
  printf '  [演练] 将执行：从 %s 下载 Claude 桌面版当前版本的官方安装包，校验 Anthropic 的签名和 Apple 的公证后，用 sudo installer 装进 /Applications\n' \
    "${CLAUDE_DESKTOP_RELEASES%/}"
  exit 0
fi

# Only an administrator can install it, so do not download it for anyone else.
require_admin "安装 Claude 桌面版"

info "下载 Claude 桌面版..."
mkdir -p "$HOME/Library/Caches"
work_dir="$(mktemp -d "$HOME/Library/Caches/macsetup-claude-desktop.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

offline() {
  fail "连不上 Anthropic 的下载服务器（downloads.claude.ai），这次没有安装 Claude 桌面版。"
  fail "其余步骤照常进行。联网后重新运行 ./bootstrap.sh 即可补装。"
  exit 1
}

curl --proto '=https' --tlsv1.2 -fsSL --connect-timeout 20 --max-time 120 \
  "$CLAUDE_DESKTOP_FEED" -o "$work_dir/RELEASES.json" 2>/dev/null || offline

# The current release, and the download the feed names for it. Anthropic's
# installer package for that release has the same name, ending in .pkg.
version="$(plutil -extract currentRelease raw -o - "$work_dir/RELEASES.json" 2>/dev/null || true)"
url=""
i=0
while release="$(plutil -extract "releases.$i.updateTo.version" raw -o - "$work_dir/RELEASES.json" 2>/dev/null)"; do
  if [ "$release" = "$version" ]; then
    url="$(plutil -extract "releases.$i.updateTo.url" raw -o - "$work_dir/RELEASES.json" 2>/dev/null || true)"
    break
  fi
  i=$((i + 1))
done
url_re="^${CLAUDE_DESKTOP_RELEASES//./\\.}[0-9]+(\\.[0-9]+)+/Claude-[0-9a-f]+\\.zip$"
if ! [[ $version =~ ^[0-9]+(\.[0-9]+)+$ ]] || ! [[ $url =~ $url_re ]] ||
  [ "${url#"$CLAUDE_DESKTOP_RELEASES$version/"}" = "$url" ]; then
  fail "Claude 桌面版的版本信息（${CLAUDE_DESKTOP_FEED}）读不出当前版本的下载地址，这次没有安装。"
  fail "其余步骤照常进行。稍后重新运行 ./bootstrap.sh；仍然这样就停下，保留输出。"
  exit 1
fi
pkg_url="${url%.zip}.pkg"
pkg="$work_dir/Claude.pkg"

info "下载 Claude 桌面版 ${version} 的官方安装包（约 420 MB）..."
curl --proto '=https' --tlsv1.2 -fsSL --connect-timeout 20 --retry 2 \
  "$pkg_url" -o "$pkg" 2>/dev/null || offline

# The package must be signed with Anthropic's own installer certificate,
# issued by Apple, and notarized by Apple. curl marks nothing as downloaded
# from the internet, so macOS would not ask this itself; it is asked here.
signature="$(pkgutil --check-signature "$pkg" 2>/dev/null || true)"
if ! printf '%s\n' "$signature" | grep -Fq 'Status: signed by a developer certificate issued by Apple for distribution' ||
  ! printf '%s\n' "$signature" | sed 's/^[[:space:]]*//' | grep -Fxq "1. $CLAUDE_DESKTOP_PKG_SIGNER" ||
  ! spctl --assess --type install "$pkg" >/dev/null 2>&1; then
  fail "下载的安装包签名检查没有通过（应当由「${CLAUDE_DESKTOP_PKG_SIGNER}」签名并经 Apple 公证），已删除，没有安装。"
  fail "其余步骤照常进行。停下，保留输出。"
  exit 1
fi

ensure_sudo "安装 Claude 桌面版"
if ! sudo installer -pkg "$pkg" -target / >/dev/null; then
  fail "macOS 的安装程序没有装好 Claude 桌面版。其余步骤照常进行。重新运行 ./bootstrap.sh；仍然这样就停下，保留输出。"
  exit 1
fi
rm -f "$pkg"

if [ ! -e "$app" ]; then
  fail "安装程序已经结束，但 ${shown} 不存在：它可能更新了本机别处的另一份 Claude.app（例如某个账户的 ~/Applications 里）。"
  fail "停下，保留输出：先找出那一份（mdfind \"kMDItemCFBundleIdentifier == '${CLAUDE_DESKTOP_ID}'\"），再决定怎么处理。"
  exit 1
fi
# What it installed is what it was signed to be, or it does not stay.
if ! claude_desktop_signed "$app" || ! spctl --assess --type execute "$app" >/dev/null 2>&1; then
  sudo rm -rf "$app"
  fail "安装后的 Claude 桌面版签名检查没有通过（应当是 Anthropic 签名的 ${CLAUDE_DESKTOP_ID}，开发者团队 ${ANTHROPIC_TEAM}，经 Apple 公证），已删除。"
  fail "其余步骤照常进行。停下，保留输出。"
  exit 1
fi
ok "Claude 桌面版 $(claude_desktop_version "$app")：${shown}（没有打开它，也没有登录任何账户）"
report_updatable || exit 1
