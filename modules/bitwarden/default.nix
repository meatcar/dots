{ inputs, ... }:
{
  imports = [ inputs.bw-broker.nixosModules.default ];

  services.bw-broker.enable = true;
}
