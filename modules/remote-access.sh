# shellcheck shell=bash
#
# Remote access: the part of the system activation that prepares Remote
# Login (SSH) for the user account and for the operators in the maintenance
# administrator account. modules/remote-access.nix puts the code lines of
# this file into the nix-darwin activation script, ahead of the step that
# turns Remote Login on (services.openssh), with @standardUser@ replaced by
# the user account and @opsUser@ by the maintenance administrator account.
# It runs as root under `set -e` and
# `set -o pipefail` whenever a deploy activates the system, not at boot.
#
# Tailscale itself needs nothing here: nix-darwin installs it and runs it as
# a root service. Who signs it in, and with which settings, is
# docs/hand-steps.md part 10.
#
# Like modules/always-on.sh, every value is written out on its own line, so
# that deploy.sh sees a later change to any of them.
#
# tests/run.sh runs this same file against stub systemsetup, dscl and
# dseditgroup commands.

# verify.sh and rollback.sh recognise a system that carries this step by
# this line (sys_declares_remote_access in lib/remote-access.sh).
echo "macsetup remote-access: Remote Login for the user account..." >&2

macsetup_ssh_user=@standardUser@

# What this Mac had before the first activation: whether Remote Login was on,
# and who was on its list. Rolling back the Nix generation does not undo
# either: they live in macOS. ./rollback.sh puts them back and then renames
# the file, so a later activation records afresh.
if [ ! -e /var/db/macsetup/remote-access-before.txt ]; then
  macsetup_remote_login="$(systemsetup -getremotelogin 2>/dev/null | sed -n 's/^Remote Login: //p')"
  if [ "$macsetup_remote_login" != On ] && [ "$macsetup_remote_login" != Off ]; then
    echo "macsetup remote-access: could not read whether Remote Login is on (systemsetup -getremotelogin); nothing was changed" >&2
    exit 1
  fi
  mkdir -p /var/db/macsetup
  {
    echo "# remote-access: what this Mac had before the first activation."
    echo "# Written once by the system activation, restored by ./rollback.sh."
    echo "recorded=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "remote-login=$macsetup_remote_login"
    if dscl . -read /Groups/com.apple.access_ssh RecordName >/dev/null 2>&1; then
      echo "access-group=present"
      echo "access-members=$(dscl . -read /Groups/com.apple.access_ssh GroupMembership 2>/dev/null | sed -n 's/^GroupMembership:[[:space:]]*//p')"
      echo "access-member-ids=$(dscl . -read /Groups/com.apple.access_ssh GroupMembers 2>/dev/null | sed -n 's/^GroupMembers:[[:space:]]*//p')"
      echo "access-nested=$(dscl . -read /Groups/com.apple.access_ssh NestedGroups 2>/dev/null | sed -n 's/^NestedGroups:[[:space:]]*//p')"
    else
      echo "access-group=absent"
    fi
  } >/var/db/macsetup/remote-access-before.txt.tmp
  mv /var/db/macsetup/remote-access-before.txt.tmp /var/db/macsetup/remote-access-before.txt
fi

# Readable from any account, whatever the umask of the deploying account.
chmod 755 /var/db/macsetup
chmod 644 /var/db/macsetup/remote-access-before.txt

# Remote Login's own list ("Allow access for: Only these users" in System
# Settings): the user account, then the maintenance administrator account
# for the operators. macOS keeps it as the group
# com.apple.access_ssh; with the group missing, every account may sign in,
# and with only the administrators nested in it, the user may not. sshd's
# AllowUsers (sshd-macsetup.conf, sshd-macsetup-ops.conf) says the same, so
# either one alone keeps every other account out. The list is emptied
# (names, account IDs and nested groups), and dseditgroup adds the two
# accounts by name and ID, as System Settings does. dscl -read succeeds for
# a field that is not there, so only its "Field:" line says that it is.
if ! dscl . -read /Groups/com.apple.access_ssh RecordName >/dev/null 2>&1; then
  dseditgroup -o create -r "SSH Service ACL" com.apple.access_ssh
fi
for macsetup_field in GroupMembership GroupMembers NestedGroups; do
  if dscl . -read /Groups/com.apple.access_ssh "$macsetup_field" 2>/dev/null | grep -q "^$macsetup_field:"; then
    dscl . -delete /Groups/com.apple.access_ssh "$macsetup_field"
  fi
done
dseditgroup -o edit -a "$macsetup_ssh_user" -t user com.apple.access_ssh
macsetup_ssh_ops_user=@opsUser@
dseditgroup -o edit -a "$macsetup_ssh_ops_user" -t user com.apple.access_ssh
