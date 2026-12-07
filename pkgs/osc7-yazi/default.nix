{
  lib,
  yaziPlugins,
  fetchFromGitHub,
}:
yaziPlugins.mkYaziPlugin {
  pname = "osc7.yazi";
  version = "0-unstable-2026-01-24";

  src = fetchFromGitHub {
    owner = "coder0x6675";
    repo = "osc7.yazi";
    rev = "ae73046482b82dd71fc07eb300fe54720e95dc9f";
    hash = "sha256-+uX/e8pnfiv82kUdLBif8yTd5vKhdG85E2ct/t/tBzk=";
  };

  meta = {
    description = "Sync the terminal's working directory with yazi's via OSC 7";
    homepage = "https://github.com/coder0x6675/osc7.yazi";
    license = lib.licenses.mit;
  };
}
