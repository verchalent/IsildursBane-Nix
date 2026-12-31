{ config, pkgs, ... }:
let
  # Matrix bot that passes messages to the model running on this Mac.
  # All settings (server, token, rooms, users) are in ~/.config/local-bot/bot.env (mode 0600),
  # created by hand and never in this repo. Until that file exists the agent only waits for it.
  user = config.system.primaryUser;
  home = "/Users/${user}";

  start = pkgs.writeShellScript "local-bot" ''
    until [ -f "${home}/.config/local-bot/bot.env" ]; do sleep 60; done
    # Apple's python3 (Command Line Tools), not the nix one: macOS local-network privacy can
    # block nix-store binaries from the LAN, where the Matrix server is.
    exec /usr/bin/python3 -u ${./scripts/local_bot.py}
  '';
in
{
  launchd.user.agents.local-bot.serviceConfig = {
    ProgramArguments = [ "${start}" ];
    RunAtLoad = true;
    KeepAlive = true;
    ThrottleInterval = 60; # at least a minute between restarts
    StandardOutPath = "${home}/Library/Logs/local-bot.log";
    StandardErrorPath = "${home}/Library/Logs/local-bot.log";
  };
}
