# Screen Sharing for the maintenance administrator account and the user
# account, and the remote-desktop program's agent kept out of the
# maintenance administrator's desktop.
#
# Screen Sharing is macOS's own: nothing is installed. It is the operators'
# backup way onto the screen when the remote-desktop program cannot run (the
# login window, Apple's own screens after a macOS upgrade), reached over the
# Tailscale network of modules/remote-access.nix. Who may use it is exactly
# the two accounts; the legacy VNC password stays off.
#
# screen-sharing.sh records what the Mac had before, for ./rollback.sh,
# and applies it. Like remote-access.sh it is included as text without its
# comment lines, so that the coexistence guard (lib/system-guard.sh)
# compares its code lines and tests/run.sh can run it.
{ opsUser, standardUser }:
{ lib, ... }:

let
  withUsers = builtins.replaceStrings [ "@opsUser@" "@standardUser@" ] [ opsUser standardUser ];
  isCode = line: builtins.match "[[:space:]]*(#.*)?" line == null;
  code = lib.concatStringsSep "\n" (
    lib.filter isCode (lib.splitString "\n" (withUsers (builtins.readFile ./screen-sharing.sh)))
  );
in
{
  # The maintenance administrator account, readable by every account on
  # the Mac: verify.sh checks the list against it.
  environment.etc."macsetup/ops".text = "${opsUser}\n";

  # After the remote-access step (the module comes after it in flake.nix),
  # before nix-darwin's launchd step.
  system.activationScripts.extraActivation.text = lib.mkAfter code;
}
