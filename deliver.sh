#!/bin/bash
#
# Delivery of a new Mac, the system part, in one command: everything that
# needs the maintenance administrator's own Terminal, in order, with every
# command by its full path.
#
#   deliver.sh --pack <file> --release <name> --machine-id <id> --nickname <name>
#              [--ops-keys <file>] [--auth-key-file <file>]
#              [--user <account>] [--ops <account>]
#
# It is started by the one line on the delivery card (tools/deliver-cards.sh
# prints it with this machine's values), which first checks the pack the
# remote-desktop program brought over against its SHA-256, unpacks it into a
# temporary folder and runs this file from there. Nothing in the pack runs
# before that check.
#
# What it does, after the person at the keyboard has typed the machine's
# nickname from the card (the line above the question says which Mac and
# which account this is):
#   1. takes the operator network's one-off auth key, when one was brought
#      over, out of the shared folder into a file only this account can
#      read, and deletes it there; never prints it;
#   2. puts the pack into ~/macsetup;
#   3. deploys (bootstrap.sh, with the operators' keys and the machine id
#      of the card);
#   4. records the operators' network name, asked for at a prompt, so it is
#      never on a card or in a command history (monitor.sh configure);
#   5. joins the operators' network as the machine id, with the auth key
#      when there is one, and deletes the key; without one, Tailscale prints
#      a login link to open on the operator's Mac (the fallback);
#   6. puts a copy of the pack into the user account's ~/macsetup, for the
#      user account's own part, which runs after its first login;
#   7. lists what is left that only a person can do.
#
# Everything already done is skipped, so it can be run again after a stop.
# macOS asks for this account's password once; Homebrew's installer may ask
# again.
set -euo pipefail

start_dir="$PWD"
cd "$(dirname "$0")"
src_dir="$PWD"
# shellcheck source=lib/common.sh
. ./lib/common.sh
# shellcheck source=lib/system-guard.sh
. ./lib/system-guard.sh
# shellcheck source=lib/monitor.sh
. ./lib/monitor.sh
# shellcheck source=lib/remote-access.sh
. ./lib/remote-access.sh
# shellcheck source=lib/screen-sharing.sh
. ./lib/screen-sharing.sh

usage="用法：deliver.sh --pack <部署包> --release <版本> --machine-id <机器编号> --nickname <机器昵称> [--ops-keys <运维公钥文件>] [--auth-key-file <网络认证文件>] [--user <用户账户>] [--ops <运维管理员账户>]"
pack=""
release=""
machine_id=""
nickname=""
ops_keys=""
auth_file=""
std_user="macuser"
ops="${MACSETUP_OPS_ACCOUNT:-macadmin}"

absolute() {
  case "$1" in
    /*) printf '%s' "$1" ;;
    *) printf '%s/%s' "$start_dir" "$1" ;;
  esac
}

while [ $# -gt 0 ]; do
  case "$1" in
    --pack | --release | --machine-id | --nickname | --ops-keys | --auth-key-file | --user | --ops)
      [ $# -ge 2 ] || die "$1 需要一个值。$usage"
      case "$1" in
        --pack) pack="$(absolute "$2")" ;;
        --release) release="$2" ;;
        --machine-id) machine_id="$2" ;;
        --nickname) nickname="$2" ;;
        --ops-keys) ops_keys="$(absolute "$2")" ;;
        --auth-key-file) auth_file="$(absolute "$2")" ;;
        --user) std_user="$2" ;;
        --ops) ops="$2" ;;
      esac
      shift
      ;;
    *) die "未知参数：${1}。$usage" ;;
  esac
  shift
done

[ -n "$pack" ] && [ -n "$release" ] && [ -n "$machine_id" ] && [ -n "$nickname" ] || die "$usage"
case "$release" in '' | *[!A-Za-z0-9._-]* | -* | .*) die "版本「${release}」含有不支持的字符。" ;; esac
case "$machine_id" in '' | *[!A-Za-z0-9._-]*) die "机器编号「${machine_id}」只能用字母、数字、点、下划线和连字符。" ;; esac
[ "${#machine_id}" -le 63 ] || die "机器编号太长（最多 63 个字符）。"
case "$nickname" in '' | *[!A-Za-z0-9._-]*) die "机器昵称「${nickname}」只能用字母、数字、点、下划线和连字符。" ;; esac
valid_username "$ops" || die "运维管理员账户名「${ops}」含有不支持的字符。"
[ -f "$pack" ] && [ -r "$pack" ] || die "读不到部署包 ${pack}。"

banner
info "Mac mini 交付：系统部分，部署、接入运维网络（一条命令）"

# ------------------------------------------------- checks, nothing changed

[ "$(id -u)" -ne 0 ] || die "请用运维管理员账户直接运行，不要使用 sudo 或 root。"
[ "$(id -un)" = "$ops" ] ||
  die "当前账户是 $(id -un)，不是运维管理员账户 ${ops}。在 ${ops} 的终端里运行这一条（例如在别的账户的终端里先 su - ${ops}）。什么都没有改。"
is_admin "$ops" || die "运维管理员账户 ${ops} 不是管理员。什么都没有改。"
check_standard_account "$std_user"

# The card's machine id must be this Mac's, when it already has one: a card
# for another machine stops here.
id_now="$(machine_id_now)"
if [ -n "$id_now" ] && [ "$id_now" != "$machine_id" ]; then
  die "这台 Mac 的机器编号是 ${id_now}，卡片上的是 ${machine_id}：不是卡片上的那台机器，或者它已经用别的编号部署过。停下，把这一行发回。什么都没有改。"
fi

if [ -n "$ops_keys" ]; then
  [ -f "$ops_keys" ] && [ -r "$ops_keys" ] || die "读不到运维公钥文件 ${ops_keys}。什么都没有改。"
  keys="$(ssh_public_keys "$ops_keys")" ||
    die "运维公钥文件 ${ops_keys} 第 ${keys##*$'\n'} 行不是 SSH 公钥。文件里每行放一把公钥（.pub 文件里的那一行），不要放私钥。什么都没有改。"
  [ -n "$keys" ] || die "运维公钥文件 ${ops_keys} 里没有公钥。什么都没有改。"
else
  current="$(resolve_link "$CURRENT_SYSTEM_LINK")"
  [ -n "$(sys_ops_key_lines "$current" "$(sys_ops_user "$current")")" ] ||
    die "没有给出运维公钥文件（--ops-keys），这台 Mac 上也还没有：交付之后运维就不能经 SSH 登录。什么都没有改。"
fi

# The person at the keyboard says which Mac this is. The line at the top
# names this Mac and this account; a card for another machine, or a
# window on the wrong Mac, is caught here, before anything changes.
[ -t 0 ] || die "需要在终端里输入机器昵称确认，但当前不是交互终端。什么都没有改。"
printf '\n'
note "将在上面这一行的 Mac 上交付：部署系统部分，接入运维网络（机器编号 ${machine_id}），用户账户 ${std_user}。"
read -r -p "对照上面这一行，确认这是卡片上的那台 Mac：请输入卡片上的机器昵称（nickname）：" answer
[ "$(printf '%s' "$answer" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')" = \
  "$(printf '%s' "$nickname" | tr '[:upper:]' '[:lower:]')" ] ||
  die "输入的不是卡片上的机器昵称。已停止，什么都没有改。"
ok "机器昵称已确认：${nickname}"

ensure_sudo "交付"

# ------------------------------------------------------ 1. the auth key

# The one-off key goes into a file only this account can read, for the
# few minutes until Tailscale uses it, and is deleted from the shared
# folder at once. Its content is never printed, never on a command line
# (Tailscale reads it from the file), and never kept.
key_file=""
cleanup() { [ -z "$key_file" ] || rm -f "$key_file"; }
trap cleanup EXIT
if [ -n "$auth_file" ]; then
  if [ ! -e "$auth_file" ] && ! sudo test -e "$auth_file"; then
    note "没有找到运维网络的认证文件（${auth_file}）：改用登录链接接入运维网络。"
  elif [ -L "$auth_file" ] || ! sudo test -f "$auth_file"; then
    die "运维网络的认证文件 ${auth_file} 不是一个普通文件。删掉它，重新传一次。"
  else
    key_file="$(mktemp "${TMPDIR:-/tmp}/macsetup-ts.XXXXXX")"
    chmod 600 "$key_file"
    # Written by this account, so only it can read the copy; read by root
    # when another account owns the original.
    if [ -r "$auth_file" ]; then cat "$auth_file"; else sudo cat "$auth_file"; fi >"$key_file"
    if [ -O "$auth_file" ]; then rm -f "$auth_file"; else sudo rm -f "$auth_file"; fi
    if [ -e "$auth_file" ] || sudo test -e "$auth_file"; then
      die "未能从共享文件夹删除运维网络的认证文件 ${auth_file}。"
    fi
    # One line, a Tailscale auth key: it begins with tskey-. Checked without
    # showing it, then kept without the line break or blanks around it.
    if [ "$(grep -c . "$key_file" || true)" != 1 ] || ! grep -Eq '^[[:space:]]*tskey-[A-Za-z0-9_-]+[[:space:]]*$' "$key_file"; then
      die "运维网络的认证文件里不是一把 Tailscale 认证密钥（一行，以 tskey- 开头）。它已从共享文件夹删除；在管理页面撤销它，重新生成一把带交付标签的一次性密钥再传，或者不带它重新运行，改用登录链接。"
    fi
    printf '%s' "$(tr -d '[:space:]' <"$key_file")" >"$key_file"
    ok "运维网络的认证密钥已从共享文件夹取走并删除（内容不显示），接入网络后也删掉。"
  fi
fi

# ------------------------------------------------- 2. the pack, 3. deploy

target="$HOME/macsetup"
if [ "$(cd -P "$target" 2>/dev/null && pwd -P)" != "$(pwd -P)" ]; then
  info "把部署包放进 ${target}..."
  rm -rf "$target.new" "$target.previous"
  mkdir "$target.new"
  (cd "$src_dir" && tar -cf - .) | tar -xf - -C "$target.new"
  printf '%s\n' "$release" >"$target.new/.macsetup-commit"
  [ ! -e "$target" ] || mv "$target" "$target.previous"
  mv "$target.new" "$target"
  rm -rf "$target.previous"
  ok "部署包 ${release} 已在 ${target}"
fi

# The person steps come last, from this script, once.
export MACSETUP_PERSON_STEPS_LATER=1
with_sudo_kept "$target/bootstrap.sh" --user "$std_user" --ops "$ops" --machine-id "$machine_id" \
  ${ops_keys:+--ops-keys "$ops_keys"} ||
  die "部署没有完成。按上面的提示处理后，重新运行卡片上的同一条命令即可：做完的部分会跳过。"

# ------------------------------------- 4. and 5. the operators' network

system="$(resolve_link "$CURRENT_SYSTEM_LINK")"
ts="$(sys_tailscale "$system")"
info "运维网络..."
ops_net="$(mon_config OPS_NETWORK)"
if [ -z "$ops_net" ]; then
  [ -t 0 ] || die "需要在终端里输入运维网络的名字，但当前不是交互终端。"
  read -r -p "运维网络的名字（管理页面「DNS」里以 .ts.net 结尾的那个；只在这里输入，不写进任何记录）（network）：" ops_net
  ops_net="$(printf '%s' "$ops_net" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
  case "$ops_net" in
    *.ts.net) ;;
    *) die "运维网络的名字应当以 .ts.net 结尾。重新运行卡片上的同一条命令，再输入一次。" ;;
  esac
  case "${ops_net%.ts.net}" in
    '' | *[!a-z0-9.-]* | .* | *.) die "运维网络的名字含有不支持的字符。重新运行卡片上的同一条命令，再输入一次。" ;;
  esac
  "$target/monitor.sh" configure --ops-network "$ops_net" >/dev/null ||
    die "未能记下运维网络的名字。重新运行卡片上的同一条命令即可。"
  ok "运维网络的名字已记下（不显示）。"
fi

state="$(ts_backend_state "$ts")"
if [ "$state" = Running ] && [ "$(ts_network "$ts")" = "$ops_net" ]; then
  ok "本机已经在运维网络里，跳过。"
  [ -z "$key_file" ] || note "认证密钥没有用到，已删除：在运维网络的管理页面「Settings > Keys」里撤销它（不撤销也会在一天后失效）。"
elif [ "$state" = Running ]; then
  die "Tailscale 已经登录在另一个网络里，不是运维网络：本命令不替它退出登录。由运维确认之后处理（docs/hand-steps.md 第十部分），再重新运行卡片上的同一条命令。"
else
  # Only these settings, as docs/hand-steps.md part 10 has them: never
  # Tailscale's own SSH, never an exit node or routes, never an operator
  # account (which would let the user account change the settings). No tags
  # flag either: a newly delivered Mac is tagged by its auth key, which is
  # made with the delivery tag, or on the admin page after a login link.
  set -- --hostname="$machine_id" --ssh=false --advertise-exit-node=false \
    --advertise-routes= --accept-routes=false
  if [ -n "$key_file" ]; then
    info "用一次性认证密钥接入运维网络（不需要在浏览器里批准）..."
    sudo "$ts" up "$@" --auth-key="file:$key_file" --timeout=5m || {
      rm -f "$key_file"
      die "用认证密钥接入运维网络没有成功：密钥可能已过期、已经用过，或者被撤销。密钥已删除。在管理页面生成一把新的、带交付标签的一次性密钥再传，或者不带它重新运行卡片上的命令，改用登录链接。"
    }
  else
    info "接入运维网络：下面会出现一行 https://login.tailscale.com/... 的登录链接。在运维 Mac 的浏览器里打开它，用运维网络的管理员身份登录，批准这台设备；批准后这里自己继续（最多等 15 分钟）。"
    sudo "$ts" up "$@" --timeout=15m ||
      die "15 分钟内没有接入运维网络（登录链接没有被批准）。重新运行卡片上的同一条命令即可。"
  fi
  rm -f "$key_file"
  key_file=""
  state="$(ts_backend_state "$ts")"
  [ "$state" = Running ] || die "Tailscale 没有连上（状态：${state:-读不到}）。重新运行卡片上的同一条命令即可。"
  [ "$(ts_network "$ts")" = "$ops_net" ] ||
    die "Tailscale 登录的不是输入的运维网络。由运维确认之后处理（docs/hand-steps.md 第十部分），不要退出登录。"
  ok "已接入运维网络，名字 ${machine_id}。"
fi

# ------------------------------------- 6. a copy for the user account

user_home="$(dscl . -read "/Users/$std_user" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory:[[:space:]]*//p')"
[ -n "$user_home" ] || die "读不到用户账户 ${std_user} 的主目录。"
info "把部署包放进用户账户 ${std_user} 的 ~/macsetup（用户部分在它第一次登录之后运行）..."
# Unpacked by the user account itself, from the pack this account reads,
# so that every file is the user account's own.
# shellcheck disable=SC2016,SC2024
(cd / && sudo -u "$std_user" -H /bin/bash -c '
  set -e
  t="$1/macsetup"
  rm -rf "$t.new" "$t.previous"
  mkdir "$t.new"
  tar -xf - -C "$t.new" --strip-components 1
  printf "%s\n" "$2" >"$t.new/.macsetup-commit"
  [ ! -e "$t" ] || mv "$t" "$t.previous"
  mv "$t.new" "$t"
  rm -rf "$t.previous"' deliver "$user_home" "$release" <"$pack") ||
  die "未能把部署包放进用户账户 ${std_user} 的主目录。重新运行卡片上的同一条命令即可。"
ok "用户账户 ${std_user} 的 ~/macsetup 已就绪（版本 ${release}）"

# ----------------------------------------------- 7. what is left to do

"$target/verify.sh" --section tailscale,ssh || true

info "系统部分交付完成。接下来要由人来做的："
note "运维网络管理页面「Machines」里找到 ${machine_id}：确认它带着交付标签（用登录链接接入的，用「Edit ACL tags」加上）；确认「Expiry disabled」（不是就点「Disable key expiry」）；「Share」给运维的账号，并在运维 Mac 的 Tailscale 里接受。"
person_steps "$std_user" "$system"
note "之后在运维 Mac 上运行交付卡上的 check 那一步（tools/deliver-run.sh ${nickname} check）。"
note "在这个终端窗口里直接输入 tailscale 找不到：用完整路径 ${TS_SHOWN}，或新开一个终端窗口。"
