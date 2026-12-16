_: {
  # NixOS enables systemd-oomd but leaves slices at ManagedOOM*=auto, so it
  # never acts. Opt user slices in, but leave the root slice off: hibernation
  # preallocation racks up ~60s of root memory PSI even when user slices are
  # idle, risking false kills right after resume.
  systemd.oomd = {
    enable = true;
    enableRootSlice = false;
    enableUserSlices = true;
  };

  # Swap exhaustion arm. Root slice only; needs RAM and swap both over 90%.
  systemd.slices."-".sliceConfig.ManagedOOMSwap = "kill";
}
