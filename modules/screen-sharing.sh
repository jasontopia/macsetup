# shellcheck shell=bash
#
# Screen Sharing: the part of the system activation that keeps macOS's own
# Screen Sharing on as the operators' backup way onto the Mac's screen, for
# exactly two accounts: the maintenance administrator account and the user
# account. modules/screen-sharing.nix puts the code lines of this file into
# the nix-darwin activation script, after the remote-access step, with
# @opsUser@ and @standardUser@ replaced by those two accounts. It runs as
# root under `set -e` and `set -o pipefail` whenever a deploy activates the
# system, not at boot.
#
# Screen Sharing reaches the login window and a desktop that is stuck on
# Apple's own screens after a macOS upgrade, where the remote-desktop
# program does not run yet. It is reached over the Tailscale network the
# operators keep the Mac signed in to (docs/hand-steps.md part 10).
#
# It also turns off the remote-desktop program's agent in the maintenance
# administrator's own desktop: a copy started there takes the remote
# control away from the copy the user account runs, until the Mac restarts.
# The user account keeps it.
#
# Like modules/remote-access.sh, every value is written out on its own
# line, so that deploy.sh sees a later change to any of them.
#
# tests/run.sh runs this same file against stub launchctl, dscl,
# dseditgroup and defaults commands.

# verify.sh, deploy.sh and rollback.sh recognise a system that carries this
# step by this line (sys_declares_screen_sharing in lib/screen-sharing.sh).
echo "macsetup screen-sharing: Screen Sharing for the maintenance and user accounts..." >&2

macsetup_ss_ops=@opsUser@
macsetup_ss_user=@standardUser@
macsetup_ss_ops_uid="$(id -u "$macsetup_ss_ops" 2>/dev/null || true)"
if [ -z "$macsetup_ss_ops_uid" ] || ! id -u "$macsetup_ss_user" >/dev/null 2>&1; then
  echo "macsetup screen-sharing: the account $macsetup_ss_ops or $macsetup_ss_user does not exist; nothing was changed" >&2
  exit 1
fi

# Remote Management (Apple Remote Desktop) and Screen Sharing cannot be on
# together, and Remote Management is not ours to turn off: stop before any
# change and let a person decide.
if grep -q enabled "/Library/Application Support/Apple/Remote Desktop/RemoteManagement.launchd" 2>/dev/null; then
  echo "macsetup screen-sharing: Remote Management is on (System Settings > General > Sharing); it cannot be on together with Screen Sharing. Turn it off, then deploy again; nothing was changed" >&2
  exit 1
fi

# What this Mac had before the first activation: whether Screen Sharing was
# on, who was on its list, the legacy VNC password switch, and whether the
# remote-desktop program could start in the maintenance administrator's
# desktop. Rolling back the Nix generation undoes none of them: they live in
# macOS. ./rollback.sh puts them back and then renames the file, so a later
# activation records afresh.
#
# The list is the group com.apple.access_screensharing. When "Allow access
# for: All users" is chosen, System Settings renames that group to
# com.apple.access_screensharing-disabled (seen on macOS 27.2.1), and the
# missing group then means that every account may connect.
if [ ! -e /var/db/macsetup/screen-sharing-before.txt ]; then
  mkdir -p /var/db/macsetup
  {
    echo "# screen-sharing: what this Mac had before the first activation."
    echo "# Written once by the system activation, restored by ./rollback.sh."
    echo "recorded=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "ops-account=$macsetup_ss_ops"
    if launchctl print system/com.apple.screensharing >/dev/null 2>&1; then
      echo "service=loaded"
    else
      echo "service=not-loaded"
    fi
    if dscl . -read /Groups/com.apple.access_screensharing RecordName >/dev/null 2>&1; then
      echo "access-group=present"
      macsetup_ss_recorded=/Groups/com.apple.access_screensharing
    elif dscl . -read /Groups/com.apple.access_screensharing-disabled RecordName >/dev/null 2>&1; then
      echo "access-group=disabled"
      macsetup_ss_recorded=/Groups/com.apple.access_screensharing-disabled
    else
      echo "access-group=absent"
      macsetup_ss_recorded=""
    fi
    if [ -n "$macsetup_ss_recorded" ]; then
      echo "access-members=$(dscl . -read "$macsetup_ss_recorded" GroupMembership 2>/dev/null | sed -n 's/^GroupMembership:[[:space:]]*//p')"
      echo "access-member-ids=$(dscl . -read "$macsetup_ss_recorded" GroupMembers 2>/dev/null | sed -n 's/^GroupMembers:[[:space:]]*//p')"
      echo "access-nested=$(dscl . -read "$macsetup_ss_recorded" NestedGroups 2>/dev/null | sed -n 's/^NestedGroups:[[:space:]]*//p')"
    fi
    echo "vnc-legacy=$(defaults read /Library/Preferences/com.apple.RemoteManagement VNCLegacyConnectionsEnabled 2>/dev/null || echo absent)"
    if launchctl print-disabled "user/$macsetup_ss_ops_uid" 2>/dev/null | grep -E '"com\.netease\.uuremote\.agent" => (disabled|true)' >/dev/null; then
      echo "uu-ops=disabled"
    else
      echo "uu-ops=enabled"
    fi
  } >/var/db/macsetup/screen-sharing-before.txt.tmp
  mv /var/db/macsetup/screen-sharing-before.txt.tmp /var/db/macsetup/screen-sharing-before.txt
fi

# Readable from any account, whatever the umask of the deploying account.
chmod 755 /var/db/macsetup
chmod 644 /var/db/macsetup/screen-sharing-before.txt

# The list ("Allow access for: Only these users"): exactly the two
# accounts, by name and ID as System Settings adds them, no group nested in
# it (not the administrators). A list that "All users" set aside is renamed
# back, as System Settings does, and then emptied. dscl -read succeeds for
# a field that is not there, so only its "Field:" line says that it is.
if ! dscl . -read /Groups/com.apple.access_screensharing RecordName >/dev/null 2>&1; then
  if dscl . -read /Groups/com.apple.access_screensharing-disabled RecordName >/dev/null 2>&1; then
    dscl . -change /Groups/com.apple.access_screensharing-disabled RecordName com.apple.access_screensharing-disabled com.apple.access_screensharing
  else
    dseditgroup -o create -r "Screen Sharing ACL" com.apple.access_screensharing
  fi
fi
for macsetup_field in GroupMembership GroupMembers NestedGroups; do
  if dscl . -read /Groups/com.apple.access_screensharing "$macsetup_field" 2>/dev/null | grep -q "^$macsetup_field:"; then
    dscl . -delete /Groups/com.apple.access_screensharing "$macsetup_field"
  fi
done
dseditgroup -o edit -a "$macsetup_ss_ops" -t user com.apple.access_screensharing
dseditgroup -o edit -a "$macsetup_ss_user" -t user com.apple.access_screensharing

# "VNC viewers may control screen with password" off: a separate, weak
# password that bypasses the list above.
defaults write /Library/Preferences/com.apple.RemoteManagement VNCLegacyConnectionsEnabled -bool false

# Screen Sharing on: Apple's own service, as System Settings turns it on.
launchctl enable system/com.apple.screensharing
if ! launchctl print system/com.apple.screensharing >/dev/null 2>&1; then
  launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.screensharing.plist
fi

# The remote-desktop program's agent does not start in the maintenance
# administrator's desktop. This holds only together with the program's own
# "start at login" switch, turned off by hand in that desktop at delivery
# (docs/hand-steps.md part 10): while that switch is on, the program opens
# at login and turns this one back on (F-19, docs/ONBOARDING.md). That
# desktop is for emergencies only, with a restart afterwards; ./verify.sh
# and the monitor report the program running there. launchd keeps this per
# account in
# /var/db/com.apple.xpc.launchd/disabled.<uid>.plist. It is written through
# the account's user/<uid> domain, which always exists: its gui/<uid>
# domain exists only while the account has a desktop session, and is
# normally absent ("125: Domain does not support specified action"). The
# user account is not touched.
#
# Only this step does not stop the activation when it fails: Screen
# Sharing, the backup channel, matters more than keeping the program out of
# one desktop, and ./verify.sh fails until it is done.
launchctl disable "user/$macsetup_ss_ops_uid/com.netease.uuremote.agent" ||
  echo "macsetup screen-sharing: could not stop the remote-desktop program starting in $macsetup_ss_ops's desktop; Screen Sharing is set up, ./verify.sh reports it" >&2
