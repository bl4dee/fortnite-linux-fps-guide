# Epic Games Launcher wrapper for Fortnite on NixOS, with the FPS fixes from the guide.
#
# Import this module next to the nixos-eac setup. It provides `epic-games`, which runs the
# official launcher AppImage from ~/Downloads with:
#   - steam-run with the host /tmp (EAC's service installer needs it)
#   - VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains (fixes the Xid 109 hang in Performance
#     mode on NVIDIA; does nothing on AMD and Intel GPUs)
#   - on Intel hybrid CPUs, the launcher and the game pinned to the P-cores (detected at launch;
#     other CPUs run unpinned)
# It also sets the performance power profile (or CPU governor) and a 10 GB shader cache for NVIDIA and Mesa.
{
  config,
  lib,
  pkgs,
  ...
}: let
  steamRun = (pkgs.steam.override {privateTmp = false;}).run;
  extraLibs = lib.makeLibraryPath (with pkgs; [libgpg-error libgcrypt e2fsprogs gmp]);

  epic-games = pkgs.writeShellApplication {
    name = "epic-games";
    runtimeInputs = with pkgs; [coreutils findutils util-linux appimage-run libnotify];
    text = ''
      newest() {
        find "$HOME/Downloads" -maxdepth 1 -name 'EpicGamesLauncher*.AppImage' -printf '%T@ %p\n' 2>/dev/null \
          | sort -rn | head -n1 | cut -d' ' -f2- || true
      }
      img=$(newest)
      if [ -z "$img" ]; then
        notify-send "Epic Games" "No EpicGamesLauncher*.AppImage in ~/Downloads" || true
        echo "Download the Linux launcher from https://launcher.epicgames.com into ~/Downloads" >&2
        exit 1
      fi

      # NVIDIA 610/620 + vkd3d-proton: this extension causes "Xid 109 CTX SWITCH TIMEOUT"
      # hangs in Fortnite's Performance mode.
      export VKD3D_DISABLE_EXTENSIONS="VK_NV_raw_access_chains''${VKD3D_DISABLE_EXTENSIONS:+,$VKD3D_DISABLE_EXTENSIONS}"
      export LD_LIBRARY_PATH="${extraLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

      # Intel hybrid CPUs list their P-cores here. Gamemode can't attach to the EAC-protected
      # game, so pin by hand; the game inherits the launcher's affinity.
      pin=()
      if [ -r /sys/devices/cpu_core/cpus ]; then
        pin=(taskset -c "$(cat /sys/devices/cpu_core/cpus)")
      fi
      cache="$HOME/.cache/appimage-run"
      while true; do
        sum=$(sha256sum "$img" | cut -d' ' -f1)
        r="$cache/$sum"
        [ -x "$r/AppRun" ] || appimage-run -x "$r" "$img" >/dev/null
        # Remove older unpacked copies of the launcher (only directories holding it).
        for d in "$cache"/*/; do
          d=''${d%/}
          [ "$d" != "$r" ] && [ -e "$d/usr/bin/EpicGamesLauncher" ] && rm -rf "$d"
        done

        # The launcher only updates itself when APPIMAGE names its AppImage; the update
        # rewrites that file and closes the launcher.
        status=0
        APPIMAGE="$img" "''${pin[@]}" ${steamRun}/bin/steam-run "$r/AppRun" "$@" || status=$?

        # Restart after a self-update; otherwise exit with the launcher's status.
        img=$(newest)
        [ -n "$img" ] && [ "$(sha256sum "$img" | cut -d' ' -f1)" != "$sum" ] || exit "$status"
        echo "Epic Games Launcher updated, restarting" >&2
      done
    '';
  };

  epic-desktop = pkgs.makeDesktopItem {
    name = "epic-games";
    desktopName = "Epic Games Launcher";
    exec = "epic-games %U";
    icon = "applications-games";
    categories = ["Game"];
    mimeTypes = ["x-scheme-handler/com.epicgames.launcher"];
  };
in {
  environment.systemPackages = with pkgs; [sbctl appimage-run epic-games epic-desktop];

  # Keeps clocks high for sudden load spikes. Raises idle power use; remove on a laptop.
  # power-profiles-daemon (KDE/GNOME default) overrides the governor, so use its performance
  # profile when it runs. Otherwise write the governor straight to sysfs
  # (powerManagement.cpuFreqGovernor needs cpupower, which the nixos-eac kernel lacks).
  systemd.services.performance-power-profile = lib.mkIf config.services.power-profiles-daemon.enable {
    description = "Set the performance power profile";
    # Hooked to the daemon itself: it starts after multi-user.target, so wantedBy
    # multi-user.target would be an ordering cycle and systemd would drop this unit.
    after = ["power-profiles-daemon.service"];
    wantedBy = ["power-profiles-daemon.service"];
    serviceConfig.Type = "oneshot";
    script = "${config.services.power-profiles-daemon.package}/bin/powerprofilesctl set performance";
  };
  systemd.tmpfiles.rules = lib.mkIf (!config.services.power-profiles-daemon.enable) [
    "w /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor - - - - performance"
  ];

  # The default shader cache limit is 1 GB and old shaders get deleted; Fortnite outgrows it.
  # Each variable is ignored by the drivers it doesn't apply to.
  environment.variables = {
    __GL_SHADER_DISK_CACHE_SIZE = "10737418240"; # NVIDIA
    __GL_SHADER_DISK_CACHE_SKIP_CLEANUP = "1"; # NVIDIA
    MESA_SHADER_CACHE_MAX_SIZE = "10G"; # AMD and Intel GPUs
  };
}
