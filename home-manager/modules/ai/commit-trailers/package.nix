{
  lib,
  pkgs,
}:
let
  resolveLib = pkgs.writeText "agent-trailers-resolve.sh" (builtins.readFile ./resolve.sh);

  gitHook = pkgs.writeTextFile {
    name = "git-prepare-commit-msg-agent";
    executable = true;
    destination = "/bin/git-prepare-commit-msg-agent";
    text =
      builtins.replaceStrings
        [
          "@resolve_lib@"
          "@tr@"
          "@grep@"
        ]
        [
          "${resolveLib}"
          "${pkgs.coreutils}/bin/tr"
          "${pkgs.gnugrep}/bin/grep"
        ]
        (builtins.readFile ./prepare-commit-msg.sh);
    meta.mainProgram = "git-prepare-commit-msg-agent";
  };

  wrapJujutsu =
    jjPkg:
    let
      wrapper = pkgs.writeTextFile {
        name = "jj-agent-wrapper";
        executable = true;
        destination = "/bin/jj";
        text =
          builtins.replaceStrings
            [
              "@real_jj@"
              "@resolve_lib@"
              "@sed@"
              "@tr@"
            ]
            [
              "${lib.getExe jjPkg}"
              "${resolveLib}"
              "${pkgs.gnused}/bin/sed"
              "${pkgs.coreutils}/bin/tr"
            ]
            (builtins.readFile ./jj-wrapper.sh);
      };
    in
    pkgs.symlinkJoin {
      name = "jujutsu-wrapped-${jjPkg.version}";
      paths = [ jjPkg ];
      postBuild = ''
        rm "$out/bin/jj"
        ln -s ${wrapper}/bin/jj "$out/bin/jj"
      '';
      inherit (jjPkg) meta;
      passthru = (jjPkg.passthru or { }) // {
        unwrapped = jjPkg;
      };
    };

  commitTrailersTemplate = ''
    concat(
      if(config("agent.co_author") && config("agent.co_author").as_string() != "" && !trailers.any(|t| t.key().lower() == "co-authored-by"),
        "Co-authored-by: " ++ config("agent.co_author").as_string() ++ "\n"
      ),
      if(config("agent.amp_thread") && config("agent.amp_thread").as_string() != "" && !trailers.any(|t| t.key().lower() == "amp-thread-id"),
        "Amp-Thread-ID: " ++ config("agent.amp_thread").as_string() ++ "\n"
      ),
      if(config("agent.session") && config("agent.session").as_string() != "" && !trailers.any(|t| t.key().lower() == "agent-session") && !trailers.any(|t| t.key().lower() == "amp-thread-id"),
        "Agent-Session: " ++ config("agent.session").as_string() ++ "\n"
      ),
    )
  '';
in
{
  inherit
    resolveLib
    gitHook
    wrapJujutsu
    commitTrailersTemplate
    ;
}
