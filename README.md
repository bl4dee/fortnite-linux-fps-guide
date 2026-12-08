# Fortnite FPS guide for NixOS and Linux

Fortnite runs on Linux with Easy Anti-Cheat Linux v2, which Epic released as a beta in December 2026. The game runs through Proton (GE-Proton), started from Epic's own Linux launcher. This guide covers setting it up on NixOS, fixing the Performance mode crash on NVIDIA, and raising FPS and reducing stutter. The EAC setup is NixOS-specific. The FPS section works on any distro.

Each step says which hardware it applies to. Steps for hardware you don't have can be skipped. Every change here can be undone, and the section says how when it isn't obvious.

For reference, the guide was written on a system with a 12th gen Intel (Alder Lake) CPU and an NVIDIA GPU, using the NVIDIA open driver on KDE Plasma (Wayland).

## Play Fortnite on NixOS with Easy Anti-Cheat

EAC Linux v2 only allows a trusted kernel. It checks for:

- Secure Boot enabled with a key from a trusted distro (a self-signed key is rejected)
- TPM 2.0 and measured boot
- IOMMU enabled, with passthrough off
- `lockdown=integrity`, kexec disabled, BPF LSM, and signed kernel modules

NixOS does not have a trusted key yet ([nixpkgs#549372](https://github.com/NixOS/nixpkgs/issues/549372)). [jaxxen-dev/nixos-eac](https://github.com/jaxxen-dev/nixos-eac) works around this by building a second NixOS system on CachyOS's signed EAC kernel, booted through CachyOS's signed systemd-boot. The normal system is left alone, and you reboot into the EAC system to play. Check the nixos-eac README for the hardware it supports.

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

Before you start, check that your BIOS has an option to restore the factory Secure Boot keys, so you can go back if something goes wrong.

1. Run `sudo nixos-rebuild boot`, then reboot with Secure Boot off and the firmware in Setup Mode (delete all keys).
2. Let it boot once so the keys are enrolled. `sudo mokutil --pk` should show `CN=Platform Key`.
3. Enable Secure Boot in the BIOS.

The Microsoft keys are kept, so a Windows install on the same PC still boots.

On Gigabyte boards, enabling Secure Boot offers to install factory default keys. Decline, or you get `invalid boot signature` (see Troubleshooting).

### Booting into the EAC system

```
sudo eac-boot       # reboot once into the EAC system
sudo eac-status     # inside the EAC boot: every check should say OK
```

Do not run `nixos-rebuild switch` while booted into the EAC system. The two systems can use different GPU driver versions and switching loads the wrong one. Use `nixos-rebuild boot` and reboot instead.

### Epic Games Launcher

Download the Linux launcher AppImage from Epic into `~/Downloads` and run it with `steam-run`, overridden with `privateTmp = false`. EAC's installer unpacks into `/tmp` and starts a service outside the sandbox, which fails with a private `/tmp`.

[`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix) is a full module with the launcher wrapper and the FPS optimizations below. It works unchanged on any hardware: it pins to the P-cores only on Intel hybrid CPUs, and its GPU settings are ignored by drivers they don't apply to. It doesn't pin AMD X3D CPUs; add a `taskset` list for those by hand.

## FPS optimizations / fixes

### Performance mode and the Xid 109 crash fix (NVIDIA)

Settings > Video > Rendering Mode > Performance gave about 20% more FPS on the reference system. On Linux this mode runs Fortnite's D3D12 mobile renderer (`es31`) through vkd3d-proton.

On NVIDIA 610 and 620 drivers (open modules), Performance mode hangs the GPU after a few minutes. This is a known driver bug ([open-gpu-kernel-modules#1628](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1628), [#1638](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1638)). Disabling the extension that triggers it stops the hangs:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains epic-games
```

AMD and Intel GPUs don't have this extension, so they don't need the fix, and setting it there does nothing.

If it still hangs on NVIDIA, add `VKD3D_CONFIG=no_descriptor_heap,no_upload_hvv` (the launcher already sets `no_descriptor_heap`, so keep it in the list) or switch to the 580 LTS driver.

### Which CPU cores to use

Most CPUs have identical cores, and the scheduler handles them fine. Two kinds of CPU benefit from pinning the game to specific cores.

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

Pinning only lasts until the launcher is closed. To compare, play the same spot with and without it and watch average FPS and 1% lows.

### Performance CPU governor

The `powersave` and `schedutil` governors can be slow to raise clocks for sudden load spikes in fights. The `performance` governor keeps clocks high. It raises idle power use and heat, so on a laptop only use it while plugged in. Note your current governor first so you can go back to it:

```
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
```

To switch until the next reboot:

```
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
```

To make it permanent on NixOS:

```nix
powerManagement.cpuFreqGovernor = "performance";
```

Gamemode can't switch it for you, because EAC blocks it from reading the game process.

### Larger shader cache to fix stutter

GPU drivers keep compiled shaders in a disk cache with a 1 GB limit and delete old entries when it fills. Fortnite fills it, so shaders get recompiled mid-match and cause stutters. The cache is on disk, not in VRAM, so the right size depends on free disk space rather than your GPU. 10 GB is the commonly used value. Set it system-wide; per-game launch options are reported not to work as reliably.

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

### Disable the E-cores in the BIOS (Intel 12th gen only, optional)

On 12th gen (Alder Lake), the ring bus (cache clock) is held at about 3.6 GHz while the E-cores are enabled and can reach about 4.7 GHz with them disabled, which speeds up cache and memory access. This limit was removed in 13th and 14th gen, so it doesn't apply there. The setting is usually called Active Efficient Cores (set to 0) in the CPU section of the BIOS. Set it back to Auto to undo it. The FPS gain wasn't measured on the reference system.

### Check your RAM speed and channels

RAM runs at a slow default speed until XMP (Intel) or EXPO (AMD) is enabled in the BIOS. To see what it's running at:

```
sudo dmidecode -t memory | grep -E 'Locator|Size|Speed|Part Number'
```

On NixOS, where dmidecode isn't installed by default:

```
sudo nix shell nixpkgs#dmidecode -c dmidecode -t memory | grep -E 'Locator|Size|Speed|Part Number'
```

`Configured Memory Speed` is the current speed. Compare it with the speed in the kit's part number or on its label (for example 3600 in `F4-3600C16`). If it's lower, enable XMP or EXPO. Slots showing `No Module Installed` are empty. A single stick means the memory runs in single channel.

Dual-channel memory (two matching sticks in the slots your motherboard manual marks for it) makes a noticeable difference when the game is CPU-limited, which competitive low settings usually are. The gain shows up mostly in 1% lows and shrinks when the GPU is the limit. See the tests by [TechSpot](https://www.techspot.com/article/3066-single-stick-vs-dual-channel-ram/) and [PC Gamer](https://www.pcgamer.com/hardware/memory/single-channel-dram-is-bad-news-for-pc-gaming-but-depending-on-what-cpu-you-have-its-not-actually-as-awful-as-you-might-think/).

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

On KDE Plasma, disable the file indexer so it can't load the disk and CPU during a match. `balooctl6 enable` turns it back on.

```
balooctl6 disable
```

Enable Above 4G Decoding and Re-Size BAR Support in the BIOS. On NVIDIA, `nvidia-smi -q | grep -A3 BAR1` should show BAR1 at the size of your VRAM, not 256 MiB.

On Ethernet with NetworkManager, turn Wi-Fi off so traffic can't go over it. `nmcli radio wifi on` turns it back on.

```
nmcli radio wifi off
```

## Overclocking

Overclocking your GPU or CPU may be worth it if you have determined that one of them is your bottleneck (see the next section). Raise clocks in small steps and test stability after each one. On a 12th gen Intel CPU, disabling the E-cores gets most of the gain a ring/cache overclock would give.

## Why is my Fortnite FPS low? Finding the bottleneck

Run these in a second terminal during a match. They only read information.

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

EAC protects the game process, so gamemode can't attach to it. Use `taskset` and the performance governor instead.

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

No. EAC blocks gamemode from attaching to the game. Pin the launcher with `taskset` and set the CPU governor yourself.

## Quick start

Quit the launcher completely. Set the governor until the next reboot:

```
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
```

On an Intel hybrid CPU with an NVIDIA GPU:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains taskset -c "$(cat /sys/devices/cpu_core/cpus)" epic-games
```

On any other CPU with an NVIDIA GPU:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains epic-games
```

On AMD or Intel GPUs, start `epic-games` as usual.

[`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix) does all of this permanently.

## Credits

- [jaxxen-dev/nixos-eac](https://github.com/jaxxen-dev/nixos-eac) for the NixOS EAC boot setup
- [CachyOS](https://cachyos.org) for the signed EAC kernel and NVIDIA modules
- [lanzaboote](https://github.com/nix-community/lanzaboote) for Secure Boot on NixOS
