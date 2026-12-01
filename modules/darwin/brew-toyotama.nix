{ ... }: {
  # Toyotama-only homebrew packages (M4 MacBook Air)

  homebrew = {
    onActivation = {
      autoUpdate = false; # Manual update control on laptop
      upgrade = true;
      # "uninstall" removes any formula/cask not declared in this config on
      # every activation (app data is kept; "zap" would delete it too).
      cleanup = "uninstall";
    };

    casks = [
      { name = "amazon-workspaces";  greedy = true; } # AWS WorkSpaces client (toyotama-only)
      "brave-browser"                   # TEMPORARY: keep until the profile is migrated to brave-origin, then delete this line
      "geany"                           # Notepad++ replacement
      "keyclu"                          # Keyboard shortcut hints
      "Netiquette"                      # Objective-See socket monitor
      "notunes"                         # Disable iTunes
      "powershell"                      # PowerShell
      "spotify"                         # Music
      { name = "tailscale-app";      greedy = true; } # Tailscale VPN GUI
      "wifiman"                         # Ubiquiti WiFi + VPN
      { name = "wireshark-app";      greedy = true; } # Packet analysis
    ];

    brews = [
      "node"       # Node.js
      "p0f"        # Passive OS fingerprinting
      "sherlock"   # OSINT username search
      "squiid"     # TUI RPN calculator
    ];
  };
}
