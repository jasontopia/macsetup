#!/bin/bash
# shellcheck shell=bash
#
# Read-only facts about Tailscale and Remote Login (modules/remote-access.nix).
# Nothing here needs root or changes anything. Source lib/common.sh first.
#
# The functions that print a value print nothing when there is none and
# still succeed, so they are safe to call under `set -e`.
#
# The constants below are used by the scripts that source this file.
# shellcheck disable=SC2034

# Written by the system activation before it first changes Remote Login.
REMOTE_ACCESS_BEFORE="$MACSETUP_SYSROOT/var/db/macsetup/remote-access-before.txt"
# Tailscale's root service, as nix-darwin names it, and where tailscaled
# keeps the Mac's own identity in a Tailscale network.
TS_LABEL="com.tailscale.tailscaled"
TS_STATE_DIR="$MACSETUP_SYSROOT/Library/Tailscale"
# macOS's own Remote Login service, and its list of who may use it.
SSHD_LABEL="com.openssh.sshd"
SSH_GROUP="/Groups/com.apple.access_ssh"
# Apple's own sshd, by its full path: a Homebrew sshd earlier on the PATH
# would read other settings files.
SSHD_BIN="$MACSETUP_SYSROOT/usr/sbin/sshd"

# True when the system closure carries the remote-access step.
sys_declares_remote_access() {
  grep -Fq 'macsetup remote-access:' "$1/activate" 2>/dev/null
}

# The Tailscale command of a system closure.
sys_tailscale() { printf '%s' "$1/sw/bin/tailscale"; }

# One environment variable of the Tailscale service, as the closure
# declares it, or nothing.
ts_service_env() {
  local plist="$1/Library/LaunchDaemons/$TS_LABEL.plist"
  [ -r "$plist" ] || return 0
  plutil -extract "EnvironmentVariables.$2" raw -o - "$plist" 2>/dev/null || true
}

# The Tailscale settings that must stay off, one name per line, from the
# JSON that `tailscale debug prefs` prints (it never includes keys):
#   run_ssh           Tailscale's own SSH server
#   advertise_routes  this Mac offered as an exit node or subnet router
#   advertise_services  a service published from this Mac
#   accept_routes     routes taken from the Tailscale network
#   use_exit_node     internet traffic sent through another device
#   operator          an account allowed to change the settings
# Prints "unreadable" when the input is not Tailscale's settings.
ts_risky_settings() {
  awk '
    /^[[:space:]]*"RunSSH":/ { seen = 1 }
    /^[[:space:]]*"RunSSH": true/ { print "run_ssh" }
    /^[[:space:]]*"RouteAll": true/ { print "accept_routes" }
    /^[[:space:]]*"(ExitNodeI[DP]|AutoExitNode)": "[^"]/ { exit_node = 1 }
    /^[[:space:]]*"OperatorUser": "[^"]/ { print "operator" }
    /^[[:space:]]*"AdvertiseRoutes": \[/ { list = "advertise_routes" }
    /^[[:space:]]*"AdvertiseServices": \[/ { list = "advertise_services" }
    list != "" && /"[^"]*"[^:]*$|\[[[:space:]]*"/ { on[list] = 1 }
    list != "" && /\]/ { list = "" }
    END {
      for (l in on) print l
      if (exit_node) print "use_exit_node"
      if (!seen) print "unreadable"
    }'
}

# Tailscale's state word (Running, NeedsLogin, Stopped, ...), or nothing.
# Only that word is read out of the status.
ts_backend_state() {
  { "$1" status --json --peers=false 2>/dev/null || true; } |
    sed -n 's/^[[:space:]]*"BackendState":[[:space:]]*"\([A-Za-z]*\)".*/\1/p' | head -n 1
}

# True when Remote Login is on: its launchd service is loaded.
remote_login_on() {
  launchctl print "system/$SSHD_LABEL" >/dev/null 2>&1
}

# What the system configuration puts before each of them: from the
# operators' Tailscale network only, a shell and nothing else.
OPS_KEY_OPTIONS='from="100.64.0.0/10,fd7a:115c:a1e0::/48",restrict,pty'
# The key types OpenSSH 10 accepts by default.
SSH_KEY_TYPES='ssh-ed25519|sk-ssh-ed25519@openssh[.]com|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ecdsa-sha2-nistp256@openssh[.]com|ssh-rsa'

# ssh_public_keys FILE: the SSH public keys in FILE, "type key" one per
# line, in order and once each, from lines as a .pub file or an
# authorized_keys file has them: the options before a key and the comment
# after it are dropped (a comment is often a name or a mail address).
# Blank lines and # lines are skipped. Any other line (a private key, a
# typo) makes it fail, printing last only the number of the first such
# line, never the line.
ssh_public_keys() {
  awk -v types="^($SSH_KEY_TYPES)\$" '
    /^[[:space:]]*(#|$)/ { next }
    {
      for (i = 1; i < NF; i++) if ($i ~ types && $(i + 1) ~ /^AAAA[A-Za-z0-9+\/]+=*$/) break
      if (i >= NF) { print NR; bad = 1; exit }
      k = $i " " $(i + 1)
      if (!(k in seen)) { seen[k] = 1; print k }
    }
    END { exit bad }' "$1"
}

# True when the system at $1 lets the operators sign in to the maintenance
# administrator account over SSH (060-macsetup-ops.conf).
sys_declares_ops_ssh() {
  [ -n "$1" ] && [ -e "$1/etc/ssh/sshd_config.d/060-macsetup-ops.conf" ]
}

# The operators' keys the system at $1 gives the account $2, each line as
# sshd reads it, or nothing.
sys_ops_key_lines() {
  [ -n "$1" ] && [ -n "$2" ] || return 0
  sed '/^[[:space:]]*$/d' "$1/etc/ssh/nix_authorized_keys.d/$2" 2>/dev/null || true
}

# One setting as sshd applies it, from its own reading of every settings
# file, in lower case. sshd -G needs no root, unlike sshd -T. OpenSSH 10
# prints the names in mixed case, so they are matched case-insensitively.
sshd_setting() {
  { "$SSHD_BIN" -G 2>/dev/null || true; } |
    awk -v key="$1" 'tolower($1) == key { $1 = ""; sub(/^ /, ""); print tolower($0); exit }'
}

# Every value of a setting sshd adds up from all its lines (AllowUsers),
# space-separated, sorted, once each.
sshd_setting_all() {
  { "$SSHD_BIN" -G 2>/dev/null || true; } |
    awk -v key="$1" 'tolower($1) == key { for (i = 2; i <= NF; i++) print tolower($i) }' |
    LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//'
}

# One field of Remote Login's own list, the values on one line, or nothing.
ssh_group_field() {
  { dscl . -read "$SSH_GROUP" "$1" 2>/dev/null || true; } |
    sed -n "s/^$1:[[:space:]]*//p" | head -n 1
}

ssh_group_exists() {
  dscl . -read "$SSH_GROUP" RecordName >/dev/null 2>&1
}

# One field of the record written before the first change, or nothing.
remote_access_before() {
  [ -r "$REMOTE_ACCESS_BEFORE" ] || return 0
  sed -n "s/^$1=//p" "$REMOTE_ACCESS_BEFORE" | head -n 1
}
