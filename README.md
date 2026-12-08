# Fortnite FPS guide for NixOS and Linux

Fortnite runs on Linux with Easy Anti-Cheat Linux v2, which Epic released as a beta in December 2026. The game runs through Proton (GE-Proton), started from Epic's own Linux launcher. This guide covers setting it up on NixOS, fixing the Performance mode crash on NVIDIA, and raising FPS and reducing stutter. The EAC setup is NixOS-specific. The FPS section works on any distro.

For reference, the guide was written on a system with a 12th gen Intel CPU and an NVIDIA GPU, using the NVIDIA open driver on KDE Plasma (Wayland).

**Contents**

- [Play Fortnite on NixOS with Easy Anti-Cheat](#play-fortnite-on-nixos-with-easy-anti-cheat)
- [FPS optimizations / fixes](#fps-optimizations--fixes): [Performance mode and Xid 109 fix](#performance-mode-and-the-xid-109-crash-fix-nvidia) · [CPU cores](#which-cpu-cores-to-use) · [Power profile](#performance-power-profile) · [Shader cache](#larger-shader-cache-to-fix-stutter)
- [Best Fortnite settings for competitive play](#best-fortnite-settings-for-competitive-play)
- [Linux desktop tweaks](#linux-desktop-tweaks-vrr-resizable-bar)
- [Why is my Fortnite FPS low? Finding the bottleneck](#why-is-my-fortnite-fps-low-finding-the-bottleneck)
- [Troubleshooting](#troubleshooting) · [FAQ](#faq) · [Quick start](#quick-start)

## Play Fortnite on NixOS with Easy Anti-Cheat

EAC Linux v2 only allows a trusted kernel. It checks for:

- Secure Boot enabled with a key from a trusted distro (a self-signed key is rejected)
- TPM 2.0 and measured boot
- IOMMU enabled, with passthrough off
- `lockdown=integrity`, kexec disabled, BPF LSM, and signed kernel modules

NixOS does not have a trusted key yet ([nixpkgs#549372](https://github.com/NixOS/nixpkgs/issues/549372)). [jaxxen-dev/nixos-eac](https://github.com/jaxxen-dev/nixos-eac) works around this by building a second NixOS system on CachyOS's signed EAC kernel, booted through CachyOS's signed systemd-boot. The normal system is left alone, and you reboot into the EAC system to play.

On other distros, follow Epic's per-distro instructions instead and skip to the FPS section.

### Flake inputs

```nix
inputs = {
  lanzaboote = {
    url = "github:nix-community/lanzaboote/v1.2.0";
    inputs.nixpkgs.follows = "nixpkgs";
  };
  nixos-eac.url = "github:jaxxen-dev/nixos-eac";
};
```

### Host config

```nix
{ inputs, lib, ... }: {
  imports = [
    inputs.lanzaboote.nixosModules.lanzaboote
    inputs.nixos-eac.nixosModules.default
  ];

  # lanzaboote replaces systemd-boot
  boot.loader.systemd-boot.enable = lib.mkForce false;
  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
    autoGenerateKeys.enable = true;
    autoEnrollKeys.enable = true; # keeps Microsoft keys, which GPU option ROMs and Windows need
  };

  eac = {
    enable = true;
    autoEnrollKeys.enable = true; # adds the CachyOS EAC CA to db
  };

  # NVIDIA only: the EAC system uses nvidia-open, so the daily system must too
  hardware.nvidia.open = true;
}
```

Out-of-tree kernel modules such as `it87` or `apfs` are not built for the EAC kernel. Make them optional or the EAC system fails to build:

```nix
boot.extraModulePackages = builtins.filter (p: p != null) [
  (config.boot.kernelPackages.it87 or null)
];
```

### First-time Secure Boot

1. Run `sudo nixos-rebuild boot`, then reboot with Secure Boot off and the firmware in Setup Mode (delete all keys).
2. Let it boot once so the keys are enrolled. `sudo mokutil --pk` should show `CN=Platform Key`.
3. Enable Secure Boot in the BIOS.

On Gigabyte boards, enabling Secure Boot offers to install factory default keys. Decline, or you get `invalid boot signature` (see Troubleshooting).

### Booting into the EAC system

```
sudo eac-boot       # reboot once into the EAC system
sudo eac-status     # inside the EAC boot: every check should say OK
```

Do not run `nixos-rebuild switch` while booted into the EAC system. The two systems can use different GPU driver versions and switching loads the wrong one. Use `nixos-rebuild boot` and reboot instead.

### Epic Games Launcher

Download the Linux launcher AppImage from Epic into `~/Downloads` and run it with `steam-run`, overridden with `privateTmp = false`. EAC's installer unpacks into `/tmp` and starts a service outside the sandbox, which fails with a private `/tmp`.

The repo is a flake with a full module: the launcher wrapper (including launcher self-updates) and the FPS optimizations below.

```nix
inputs.fortnite-fps.url = "github:bl4dee/fortnite-linux-fps-guide";
```

```nix
imports = [ inputs.fortnite-fps.nixosModules.default ];
```

Then put the launcher AppImage in `~/Downloads` and run `epic-games`. The module is in [`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix). It pins to the P-cores on Intel hybrid CPUs; AMD X3D CPUs need a `taskset` list added by hand.

## FPS optimizations / fixes

### Performance mode and the Xid 109 crash fix (NVIDIA)

Settings > Video > Rendering Mode > Performance gave about 20% more FPS on the reference system. On Linux this mode runs Fortnite's D3D12 mobile renderer (`es31`) through vkd3d-proton.

On NVIDIA 610 and 620 drivers (open modules), Performance mode hangs the GPU after a few minutes. This is a known driver bug ([open-gpu-kernel-modules#1628](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1628), [#1638](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1638)). Disabling the extension that triggers it stops the hangs:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains epic-games
```

If it still hangs on NVIDIA, add `VKD3D_CONFIG=no_descriptor_heap,no_upload_hvv` (the launcher already sets `no_descriptor_heap`, so keep it in the list) or switch to the 580 LTS driver.

### Which CPU cores to use

Only Intel hybrid and dual-CCD AMD X3D CPUs need this.

Intel hybrid CPUs (most 12th to 14th gen Core i5, i7 and i9, and Core Ultra) have performance (P) and efficiency (E) cores. The scheduler can move game threads onto the slower E-cores, which causes frame drops. The P-cores are listed by:

```
cat /sys/devices/cpu_core/cpus
```

AMD Ryzen X3D chips with two CCDs (7900X3D, 7950X3D, 9900X3D, 9950X3D) have the extra 3D V-Cache on only one CCD, and games run fastest there. The CPUs with the larger L3 size are on the V-Cache CCD:

```
grep . /sys/devices/system/cpu/cpu*/cache/index3/size
```

Pin to the whole group, not only the fastest one or two cores. Fortnite runs several busy threads at once (GameThread, RenderThread, RHIThread and workers), and the scheduler already puts the busiest one on the fastest core.

To pin, quit the launcher completely (it keeps running in the tray), then start it with your CPU list. The game inherits it. On an Intel hybrid CPU:

```
taskset -c "$(cat /sys/devices/cpu_core/cpus)" epic-games
```

To check it during a match:

```
taskset -cp $(pgrep -f FortniteClient-Win64-Shipping | head -n1)
```

### Performance power profile

The default balanced settings can be slow to raise clocks for sudden load spikes in fights.

On desktops running power-profiles-daemon (the default on KDE Plasma and GNOME), switch to its performance profile. It's remembered across reboots and can also be changed from the desktop's power menu:

```
powerprofilesctl set performance
```

Without power-profiles-daemon, set the CPU governor instead (until the next reboot):

```
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
```

To make the governor permanent on NixOS (`powerManagement.cpuFreqGovernor` fails to build with the nixos-eac kernel, which lacks `cpupower`):

```nix
systemd.tmpfiles.rules = ["w /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor - - - - performance"];
```

Gamemode can't do this for you, because EAC blocks it from reading the game process.

### Larger shader cache to fix stutter

GPU drivers keep compiled shaders in a disk cache with a 1 GB limit and delete old entries when it fills. Fortnite fills it, so shaders get recompiled mid-match and cause stutters. 10 GB is the commonly used value. Set it system-wide; per-game launch options are reported not to work as reliably.

NVIDIA (`~/.cache/nvidia/GLCache`):

```nix
environment.variables = {
  __GL_SHADER_DISK_CACHE_SIZE = "10737418240"; # 10 GB
  __GL_SHADER_DISK_CACHE_SKIP_CLEANUP = "1";
};
```

AMD and Intel GPUs (Mesa, `~/.cache/mesa_shader_cache`):

```nix
environment.variables.MESA_SHADER_CACHE_MAX_SIZE = "10G";
```

On other distros, put the same variables in `/etc/environment` and log out and back in.

### Check your RAM speed and channels

Check that XMP or EXPO is active:

```
sudo dmidecode -t memory | grep -E 'Locator|Size|Speed|Part Number'
```

On NixOS, where dmidecode isn't installed by default:

```
sudo nix shell nixpkgs#dmidecode -c dmidecode -t memory | grep -E 'Locator|Size|Speed|Part Number'
```

`Configured Memory Speed` is the current speed. Compare it with the speed in the kit's part number or on its label (for example 3600 in `F4-3600C16`). If it's lower, enable XMP or EXPO.

Dual-channel memory makes a noticeable difference when the game is CPU-limited, which competitive low settings usually are. The gain shows up mostly in 1% lows and shrinks when the GPU is the limit.

## Best Fortnite settings for competitive play

| Setting | Value |
|---|---|
| Rendering Mode | Performance (on NVIDIA, requires the Xid 109 fix `VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains`, or the game will crash) |
| Window Mode | Fullscreen |
| Frame Rate Limit | Unlimited (a higher frame rate lowers input latency) |
| VSync | Off |
| NVIDIA Reflex | On + Boost (NVIDIA only) |
| View Distance | Near |
| Meshes | Low |
| Shadows | Off |
| Effects, Post Processing | Low |
| Textures | Low |

Epic's own competitive guide recommends Performance mode and Near view distance. View distance only affects terrain and objects, not how far away you can see players.

## Linux desktop tweaks (VRR, Resizable BAR)

Turn on variable refresh rate (VRR, FreeSync or G-Sync Compatible) in your desktop's display settings. In KDE Plasma, set System Settings > Display > Adaptive Sync to Always and turn on Allow Tearing.

On KDE Plasma, disable the file indexer so it can't load the disk and CPU during a match.

```
balooctl6 disable
```

Enable Above 4G Decoding and Re-Size BAR Support in the BIOS. On NVIDIA, `nvidia-smi -q | grep -A3 BAR1` should show BAR1 at the size of your VRAM, not 256 MiB.

On Ethernet with NetworkManager, turn Wi-Fi off so traffic can't go over it.

```
nmcli radio wifi off
```

## Overclocking

Overclocking your GPU or CPU may be worth it if you have determined that one of them is your bottleneck (see the next section).

## Why is my Fortnite FPS low? Finding the bottleneck

Run these in a second terminal during a match.

GPU usage on NVIDIA. Near 100% means you are GPU-bound, so lower resolution or settings:

```
nvidia-smi dmon -s u
```

GPU usage on AMD (percent, one line per GPU):

```
cat /sys/class/drm/card*/device/gpu_busy_percent
```

CPU usage per thread. If `GameThread` is near 100%, you are CPU-bound, so see the CPU core and RAM speed sections:

```
top -H -p $(pgrep -f FortniteClient-Win64-Shipping | head -n1)
```

Driver errors on NVIDIA. Look for Xid 109 if the game freezes:

```
journalctl -k -f | grep -i -E 'xid|nvrm'
```

If nothing is near 100% and FPS is still low, the usual causes are memory bandwidth (single-channel RAM) or shaders compiling after an update.

## Troubleshooting

### `NVRM: Xid 109 ... CTX SWITCH TIMEOUT`, Fortnite freezes or crashes in Performance mode

The NVIDIA driver bug described above. Launch with `VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains`.

### `service installation failed with 203`

The EAC service installer can't run because `steam-run` is using a private `/tmp`. Use `(pkgs.steam.override { privateTmp = false; }).run`.

### `invalid boot signature` after enabling Secure Boot

The firmware installed its factory keys, so your own keys were never enrolled. Delete all Secure Boot keys (Setup Mode), decline the factory keys, boot once with Secure Boot off, then enable it.

### `Unable to find executable for PID: Permission denied` from gamemode

EAC protects the game process, so gamemode can't attach to it. Use `taskset` and the performance power profile instead.

### `Update failed: We found an update but couldn't download it automatically`

The launcher only updates itself when the `APPIMAGE` environment variable points to its AppImage file, which isn't set when the AppImage is unpacked and run through `steam-run`. Set `APPIMAGE` to the AppImage's path when starting it. The update replaces that file and closes the launcher; start it again to use the new version. The flake module does all of this automatically.

### `eac-boot: command not found` inside the EAC system

`eac-boot` is only on the PATH in the normal system. Use the full path:

```
sudo /nix/var/nix/profiles/system/sw/bin/eac-boot
```

## FAQ

### Does Fortnite work on Linux?

Yes, since Easy Anti-Cheat Linux v2 (December 2026, beta). It requires a Secure Boot chain signed by a trusted distro, so it doesn't work on every kernel.

### Can I play Fortnite on NixOS?

Yes, with [nixos-eac](https://github.com/jaxxen-dev/nixos-eac), which boots CachyOS's signed EAC kernel. See the setup section above.

### Why is my Fortnite FPS low on Linux?

Check whether the GPU or the game's main thread is maxed out (see "Finding the bottleneck"). Performance mode is the biggest single gain, and on NVIDIA it needs the Xid 109 fix.

### Why does Fortnite stutter on Linux?

Usually shader compilation. Raise the shader cache limit so compiled shaders aren't deleted, and expect stutter for the first match or two after a game or driver update.

### Does gamemode work with Fortnite?

No. EAC blocks gamemode from attaching to the game. Pin the launcher with `taskset` and set the power profile yourself.

## Quick start

Quit the launcher completely. Switch to the performance power profile (or governor, see above):

```
powerprofilesctl set performance
```

On an Intel hybrid CPU with an NVIDIA GPU:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains taskset -c "$(cat /sys/devices/cpu_core/cpus)" epic-games
```

On any other CPU with an NVIDIA GPU:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains epic-games
```

[`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix) does all of this permanently.

## Credits

- [jaxxen-dev/nixos-eac](https://github.com/jaxxen-dev/nixos-eac) for the NixOS EAC boot setup
- [CachyOS](https://cachyos.org) for the signed EAC kernel and NVIDIA modules
- [lanzaboote](https://github.com/nix-community/lanzaboote) for Secure Boot on NixOS
