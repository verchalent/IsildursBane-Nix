{ ... }: {
  # Okuninushi-only homebrew packages (M6 Mac Mini)

  homebrew = {
    onActivation = {
      autoUpdate = true; # Auto-update on mini (always on)
      upgrade = true;
      # "uninstall" removes any formula/cask not declared in this config on
      # every activation (app data is kept; "zap" would delete it too).
      cleanup = "uninstall";
    };

    # Mac App Store apps for the mini only (merged with WindowsApp from brew-common).
    masApps = {
      GarageBand = 682658836;
    };

    casks = [
      "insta360-link-controller"        # Insta360 webcam
      "steam" # Steam clients
    ];

    brews = [
      "netdata" # System monitoring (mini stays powered on)
    ];
  };
}
