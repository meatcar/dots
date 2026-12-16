{ config, pkgs, ... }:
let
  # Keep the incremental hash databases across Watson's ephemeral home resets.
  cache = "/persist${config.xdg.cacheHome}/worktree-dedup";
in
{
  systemd.user.services.worktree-dedup = {
    Unit = {
      Description = "Share identical whole files in the andmyaxe worktrees and /git";
      ConditionACPower = true;
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -u ${./dedup.py} ${pkgs.duperemove}/bin/duperemove ${cache}";
      KillSignal = "SIGINT";
      Nice = 19;
      IOSchedulingClass = "idle";
      CPUWeight = 10;
      IOWeight = 10;
      MemoryMax = "1G";
      MemorySwapMax = 0;
    };
  };

  systemd.user.timers.worktree-dedup = {
    Unit.Description = "Weekly whole-file Btrfs deduplication";
    Timer = {
      OnCalendar = "Sun *-*-* 04:00:00";
      Persistent = true;
      WakeSystem = false;
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
