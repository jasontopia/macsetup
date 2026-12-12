# Tailscale and SSH for the user account.
#
# Tailscale is the open-source tailscaled, installed from the Nix store and
# run by launchd as a root service: it starts at boot, before anyone logs in,
# and the user account cannot remove it. The user account is never made its
# operator, so it can read Tailscale's state but change none of its settings:
# it cannot turn on Tailscale's own SSH server, offer this Mac as an exit
# node or subnet router, take routes from elsewhere, or publish a service.
# tailscaled grants changes only to root, the operator and the macOS admin
# group (ipn/ipnauth in Tailscale's source). Tailscale's SSH server is also
# switched off outright, whatever its settings say. The operator signs the
# Mac in to the operators' own Tailscale network at handover and never signs
# it out while the Mac is served; a user who wants their own Tailscale gets
# the Mac shared into it: docs/hand-steps.md part 10. Screen Sharing
# (modules/screen-sharing.nix) is reached over it.
#
# SSH is macOS's own Remote Login: nothing is installed. It is turned on
# (services.openssh, through launchctl, which needs no Full Disk Access) with
# keys only (sshd-macsetup.conf), for the user account and the maintenance
# administrator account. The user's keys are the user's own, in
# ~/.ssh/authorized_keys. The maintenance administrator account is for the
# operators: only from the operators' Tailscale network
# (sshd-macsetup-ops.conf), and only with the operators' keys given as
# configuration (opsKeys in machine.nix, ./bootstrap.sh --ops-keys), never
# kept in this repository.
#
# remote-access.sh records what the Mac had before, for ./rollback.sh, and
# puts the two accounts alone on Remote Login's own list. Like always-on.sh
# it is included as text without its comment lines, so that the coexistence
# guard (lib/system-guard.sh) compares its code lines and tests/run.sh can
# run it.
{ standardUser, opsUser, opsKeys }:
{ lib, ... }:

let
  withUsers = builtins.replaceStrings [ "@standardUser@" "@opsUser@" ] [ standardUser opsUser ];
  isCode = line: builtins.match "[[:space:]]*(#.*)?" line == null;
  code = lib.concatStringsSep "\n" (
    lib.filter isCode (lib.splitString "\n" (withUsers (builtins.readFile ./remote-access.sh)))
  );
  # Each operator key works only from the operators' Tailscale network, and
  # opens a shell and nothing else: no port, agent or X11 forwarding.
  opsKeyOptions = ''from="100.64.0.0/10,fd7a:115c:a1e0::/48",restrict,pty'';
in
{
  services.tailscale.enable = true;
  # nix-darwin's Tailscale module links /etc/resolver/ts.net into the Nix
  # store. tailscaled (1.104) writes its own /etc/resolver files and refuses
  # to write through that link ("path escapes from parent"), so it reports
  # "failed to set the DNS configuration" for as long as it runs. It writes
  # the file itself when MagicDNS is on and removes it when it stops.
  environment.etc."resolver/ts.net".enable = false;
  launchd.daemons.tailscaled.serviceConfig = {
    # The module only starts it at load; launchd also restarts it if it
    # ever exits.
    KeepAlive = true;
    # Tailscale's own SSH server would run as root and let whoever owns the
    # Tailscale network decide who signs in as whom. Off for good: SSH is
    # macOS's own sshd.
    EnvironmentVariables.TS_DISABLE_SSH_SERVER = "1";
  };

  services.openssh.enable = true;
  environment.etc."ssh/sshd_config.d/050-macsetup.conf".text =
    withUsers (builtins.readFile ./sshd-macsetup.conf);
  environment.etc."ssh/sshd_config.d/060-macsetup-ops.conf".text =
    withUsers (builtins.readFile ./sshd-macsetup-ops.conf);
  # /etc/ssh/nix_authorized_keys.d/<account>, which sshd reads through
  # nix-darwin's 101-authorized-keys.conf. No keys, no file: then nobody can
  # sign in to the account over SSH.
  users.users.${opsUser}.openssh.authorizedKeys.keys = map (key: "${opsKeyOptions} ${key}") opsKeys;

  # After nix-darwin's own checks, before its launchd step, which turns
  # Remote Login on.
  system.activationScripts.extraActivation.text = lib.mkAfter code;
}
