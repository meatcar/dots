_: {
  programs.firefox = {
    enable = true;
    profiles.default = {
      settings = {
        # fix youtube stutter
        "layers.acceleration.force-enabled" = true;
      };
    };
  };
}
