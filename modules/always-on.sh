# shellcheck shell=bash
#
# Always-on: the part of the system activation that keeps a Mac
# online. modules/always-on.nix puts this file, exactly as it is, into the
# nix-darwin activation script. It runs as root under `set -e` and
# `set -o pipefail` whenever a deploy activates the system, not at boot.
#
# Everything here is machine-wide: it applies to the owner's account exactly
# as much as to the user's.
#
# Every value is written out on its own line on purpose. deploy.sh compares
# activation scripts line by line, so a later change to any value is seen
# and refused unless it is explicitly allowed. Do not move the values into
# variables or into a helper script in the Nix store.
#
# tests/run.sh runs this same file against stub pmset and defaults commands.

# verify.sh, deploy.sh and rollback.sh recognise a system that carries these
# settings by this line (sys_declares_always_on in lib/always-on.sh).
echo "macsetup always-on: machine-wide settings..." >&2

# The power settings this Mac has, one name per line. One it does not have
# is neither recorded nor written.
macsetup_power_caps="$(pmset -g cap)"

# What this Mac had before the first always-on activation. Rolling back the
# Nix generation does not undo the settings below: they live in macOS, not
# in the Nix store. ./rollback.sh puts these values back and then renames
# the file, so a later activation records afresh.
if [ ! -e /var/db/macsetup/always-on-before.txt ]; then
  mkdir -p /var/db/macsetup
  {
    echo "# always-on: the values this Mac had before the first activation."
    echo "# Written once by the system activation, restored by ./rollback.sh."
    echo "# pmset.<power source>.<setting>: c = wall power, b = battery, u = UPS."
    echo "recorded=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    pmset -g custom | awk '
      /^Battery Power:/ { src = "b"; next }
      /^AC Power:/ { src = "c"; next }
      /^UPS Power:/ { src = "u"; next }
      ($1 == "sleep" || $1 == "autorestart" || $1 == "womp") && (src == "" || NF != 2 || $2 !~ /^[0-9]+$/) {
        print "unreadable=" $0
        next
      }
      src != "" && NF == 2 && ($1 == "sleep" || $1 == "autorestart" || $1 == "womp") {
        print "pmset." src "." $1 "=" $2
      }'
    echo "autologout=$(defaults read /Library/Preferences/.GlobalPreferences com.apple.autologout.AutoLogOutDelay 2>/dev/null || echo absent)"
    echo "macos-update-install=$(defaults read /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates 2>/dev/null || echo absent)"
  } >/var/db/macsetup/always-on-before.txt.tmp
  # Nothing is changed unless the current power settings could be read:
  # without them there would be nothing to restore. That holds for every
  # one of them: a setting this Mac has but whose value is not in the record
  # would be changed below and never put back, and ./rollback.sh would not
  # even notice. The awk above marks a line it cannot record; a setting with
  # no line at all is marked here.
  if ! grep -q '^pmset\.' /var/db/macsetup/always-on-before.txt.tmp; then
    rm -f /var/db/macsetup/always-on-before.txt.tmp
    echo "macsetup always-on: could not read the current power settings (pmset -g custom); nothing was changed" >&2
    exit 1
  fi
  for macsetup_setting in sleep autorestart womp; do
    if grep -qx "[[:space:]]*$macsetup_setting" <<<"$macsetup_power_caps" &&
      ! grep -q "^pmset\.[bcu]\.$macsetup_setting=" /var/db/macsetup/always-on-before.txt.tmp; then
      echo "unreadable=$macsetup_setting (this Mac has the setting, but no value was read for it)" >>/var/db/macsetup/always-on-before.txt.tmp
    fi
  done
  if grep '^unreadable=' /var/db/macsetup/always-on-before.txt.tmp >&2; then
    rm -f /var/db/macsetup/always-on-before.txt.tmp
    echo "macsetup always-on: could not read every current power setting listed above (pmset -g custom); nothing was changed" >&2
    exit 1
  fi
  mv /var/db/macsetup/always-on-before.txt.tmp /var/db/macsetup/always-on-before.txt
fi

# deploy.sh, verify.sh and rollback.sh read the record without root, from
# any account. The activation inherits the umask of the account that
# deploys, so the modes are set outright, on every activation: a record
# left unreadable by an earlier one is repaired here.
chmod 755 /var/db/macsetup
chmod 644 /var/db/macsetup/always-on-before.txt

# A power setting this Mac does not have is skipped rather than failing the
# whole activation. verify.sh then reports it as skipped.
macsetup_pmset() {
  if grep -qx "[[:space:]]*$1" <<<"$macsetup_power_caps"; then
    pmset -a "$1" "$2"
  else
    echo "macsetup always-on: this Mac has no '$1' power setting, skipped" >&2
  fi
}

# No idle system sleep. displaysleep is not touched, so the display still
# turns off.
macsetup_pmset sleep 0
# Start up again when power returns after a power failure.
macsetup_pmset autorestart 1
# Wake for network access, where the Mac supports it.
macsetup_pmset womp 1

# Idle auto-logout off. 0 means off; macOS's own default is no key at all.
defaults write /Library/Preferences/.GlobalPreferences com.apple.autologout.AutoLogOutDelay -int 0

# Turn off the switch for installing macOS updates unattended. The aim is
# that an update never restarts the Mac by itself and that a person installs
# updates in a planned maintenance window. Whether this switch alone holds
# updates back on macOS 27 is not verified until docs/test-plan.md, section
# C, step 4.2. Checking for updates, their notifications, and the automatic
# security data and background security updates are not touched.
defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false

# On a freshly set up Mac the switch above was found on again after a
# restart, while the same switch turned off in System Settings stayed off.
# Apple documents no command-line way to set this switch without device
# management, and nothing here can make the written value last: restarting
# softwareupdated so that it reads the value again, as scripts in the wild
# do, is refused while System Integrity Protection is on ("Operation not
# permitted while System Integrity Protection is engaged", exit 150, on a
# real M4 with macOS 26.6.2), which it is on any Mac where nobody turned
# it off. So the value is only written and read back here. ./verify.sh says
# whether it has lasted a restart, and the hand steps turn it off in System
# Settings when it has not.
if [ "$(defaults read /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates 2>/dev/null || true)" != 0 ]; then
  echo "macsetup always-on: the switch for installing macOS updates does not read back as off; turn it off in System Settings > General > Software Update > Automatic Updates" >&2
fi
# When the switch was last written. ./verify.sh compares it with the last
# startup: a value read before any restart since says nothing about whether
# it lasts.
date -u +%s >/var/db/macsetup/update-switch-written
chmod 644 /var/db/macsetup/update-switch-written
