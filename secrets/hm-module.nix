{ config, ... }:
{
  age.secrets.aienv.file = ./aienv.age;
  age.secrets.pushover.file = ./pushover.age;
  age.secrets.gcalClientId.file = ./gcalClientId.age;
  age.secrets.gcalClientSecret.file = ./gcalClientSecret.age;
  age.secrets.spotifyClientId.file = ./spotifyClientId.age;
  age.secrets.spotifyClientSecret.file = ./spotifyClientSecret.age;
  age.secrets.cliProxyApiKey.file = ./cliProxyApiKey.age;
  age.secrets.searxngEnv.file = ./searxngEnv.age;
  age.secrets.nogonToken = {
    file = ./nogonToken.age;
    mode = "0400";
  };
  age.secrets.nixConfAccessTokens.file = ./nixConfAccessTokens.age;
  age.secrets.dynip.file = ./dynip.age;
  age.secrets.gitPushSubscriberToken = {
    file = ./gitPushSubscriberToken.age;
    mode = "0400";
  };

  nix.extraOptions = ''
    !include ${config.age.secrets.nixConfAccessTokens.path}
  '';
}
