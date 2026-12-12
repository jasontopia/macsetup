#!/bin/bash
#
# Generate machine.nix from the live machine.
#
# Run in the maintenance administrator account, for the user
# account named by MACSETUP_USER (bootstrap.sh --user sets it), or else
# the user the running system already records.
#
# The set of managed accounts is the accounts the running system already
# manages plus the user account. It never shrinks here, so no deploy
# can drop another account. The administrator running the deploy is not
# added: it needs no Home Manager configuration of its own.
#
# The maintenance administrator account (Screen Sharing's list, see
# modules/screen-sharing.nix) is the one the running system records, or
# else MACSETUP_OPS_ACCOUNT (bootstrap.sh --ops sets it), macadmin unless
# named otherwise: never simply the account running this, which on a Mac
# with an owner may be the owner's.
#
# The operators' SSH public keys for that account (modules/remote-access.nix)
# are the ones in the file MACSETUP_OPS_KEYS_FILE names (bootstrap.sh
# --ops-keys), all of them and only them, or else the ones the running
# system has. They are configuration of this machine, never part of the
# repository.
set -euo pipefail

cd "$(dirname "$0")"
# shellcheck source=lib/common.sh
. ./lib/common.sh
# shellcheck source=lib/system-guard.sh
. ./lib/system-guard.sh
# shellcheck source=lib/remote-access.sh
. ./lib/remote-access.sh
banner

current_user="$(id -un)"
[ "$(id -u)" -ne 0 ] || die "请用运维管理员账户直接运行，不要使用 sudo 或 root。"
valid_username "$current_user" || die "账户名「${current_user}」含有不支持的字符。"

current_system="$(resolve_link "$CURRENT_SYSTEM_LINK")"
existing_users=""
primary_user=""
recorded_std_user=""
recorded_ops_user=""
if [ -n "$current_system" ]; then
  existing_users="$(sys_hm_users "$current_system")"
  primary_user="$(sys_primary_user "$current_system")"
  recorded_std_user="$(sys_standard_user "$current_system")"
  recorded_ops_user="$(sys_ops_user "$current_system")"
fi
[ -n "$primary_user" ] || primary_user="$current_user"

std_user="${MACSETUP_USER:-$recorded_std_user}"
[ -n "$std_user" ] ||
  die "没有指定用户账户，本机的系统配置里也没有登记。请用 ./bootstrap.sh --user <用户账户名> 运行。"
check_standard_account "$std_user"

ops_user="${recorded_ops_user:-${MACSETUP_OPS_ACCOUNT:-macadmin}}"
valid_username "$ops_user" || die "运维管理员账户名「${ops_user}」含有不支持的字符。"
id -u -- "$ops_user" >/dev/null 2>&1 ||
  die "本机没有运维管理员账户「${ops_user}」。请先按 docs/hand-steps.md 第一部分新建它；运维管理员用别的名字时，用 ./bootstrap.sh --ops <账户名> 运行。"
is_admin "$ops_user" || die "运维管理员账户「${ops_user}」不是管理员。"
[ "$ops_user" != "$std_user" ] || die "运维管理员账户和用户账户不能是同一个（${ops_user}）。"

if [ -n "${MACSETUP_OPS_KEYS_FILE:-}" ]; then
  [ -f "$MACSETUP_OPS_KEYS_FILE" ] && [ -r "$MACSETUP_OPS_KEYS_FILE" ] ||
    die "读不到运维公钥文件 ${MACSETUP_OPS_KEYS_FILE}。"
  ops_keys="$(ssh_public_keys "$MACSETUP_OPS_KEYS_FILE")" ||
    die "运维公钥文件 ${MACSETUP_OPS_KEYS_FILE} 第 ${ops_keys##*$'\n'} 行不是 SSH 公钥。文件里每行放一把公钥（.pub 文件里的那一行），不要放私钥。"
else
  ops_keys="$(sys_ops_key_lines "$current_system" "$ops_user" | ssh_public_keys /dev/stdin)" ||
    die "当前系统配置里运维管理员账户 ${ops_user} 的 SSH 公钥第 ${ops_keys##*$'\n'} 行读不懂。用 ./bootstrap.sh --ops-keys <公钥文件> 重新给出。"
fi

users="$(printf '%s\n%s\n' "$existing_users" "$std_user" | sed '/^$/d' | sort -u)"

for user in $users "$primary_user"; do
  valid_username "$user" || die "账户名「${user}」含有不支持的字符。"
  id -u -- "$user" >/dev/null 2>&1 ||
    die "当前系统配置管理的账户「${user}」在本机已不存在。请先由机主确认如何处理，再重新部署。"
done

# homebrew.user is "the user that owns the Homebrew installation". After
# bootstrap.sh that is the user account.
if [ -e "$BREW_PREFIX" ]; then
  homebrew_user="$(stat -f '%Su' "$BREW_PREFIX")"
  valid_username "$homebrew_user" ||
    die "无法确定 Homebrew 目录 $BREW_PREFIX 的所属账户。"
  # A deleted account's files show its number instead of a name.
  id -u -- "$homebrew_user" >/dev/null 2>&1 ||
    die "Homebrew 目录 $BREW_PREFIX 属于一个已经不存在的账户（${homebrew_user}），例如删掉的旧用户账户。请加 --hand-over-homebrew 重新运行 ./bootstrap.sh，把它交给用户账户。"
else
  homebrew_user="$std_user"
fi

tmp_file="$(mktemp ./machine.nix.XXXXXX)"
{
  printf '# 由 prepare.sh 根据本机状态生成，请勿手工修改或提交。\n'
  printf '{\n'
  printf '  primaryUser = "%s";\n' "$primary_user"
  printf '  homebrewUser = "%s";\n' "$homebrew_user"
  printf '  standardUser = "%s";\n' "$std_user"
  printf '  opsUser = "%s";\n' "$ops_user"
  printf '  users = ['
  for user in $users; do
    printf ' "%s"' "$user"
  done
  printf ' ];\n'
  printf '  opsKeys = ['
  while IFS= read -r key; do
    [ -z "$key" ] || printf '\n    "%s"' "$key"
  done <<<"$ops_keys"
  [ -z "$ops_keys" ] || printf '\n  '
  printf '];\n'
  printf '}\n'
} >"$tmp_file"
mv "$tmp_file" machine.nix

info "本机配置已生成"
ok "运行部署的账户：$current_user"
ok "用户账户（普通账户）：$std_user"
ok "运维管理员账户（可以用屏幕共享）：$ops_user"
if [ -n "$ops_keys" ]; then
  ok "运维经 SSH 登录 ${ops_user} 用的公钥：$(printf '%s\n' "$ops_keys" | wc -l | tr -d ' ') 把（只能从运维网络连）"
else
  warn "没有运维的 SSH 公钥：运维不能经 SSH 登录 ${ops_user}。交付前按 docs/hand-steps.md 第十部分用 ./bootstrap.sh --ops-keys <公钥文件> 给出。"
fi
ok "受管理的账户：$(printf '%s' "$users" | tr '\n' ' ')"
ok "主用户（system.primaryUser）：$primary_user"
ok "Homebrew 所属账户：$homebrew_user"
if [ -n "$existing_users" ] && [ "$existing_users" != "$std_user" ]; then
  ok "已保留当前系统中已有的账户配置：$(printf '%s' "$existing_users" | tr '\n' ' ')"
fi
