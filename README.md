# Fortnite FPS guide for NixOS and Linux

This guide covers getting Fortnite running on NixOS with Easy Anti-Cheat (EAC Linux v2) and then raising FPS. It was written for a system with a 12th gen Intel CPU and an NVIDIA RTX 30 series GPU, using the NVIDIA open driver on KDE Plasma (Wayland).

## Getting it running

EAC Linux v2 only allows a trusted kernel. It checks for:

- Secure Boot enabled with a key from a trusted distro (a self-signed key is rejected)
- TPM 2.0 and measured boot
- IOMMU enabled, with passthrough off
- `lockdown=integrity`, kexec disabled, BPF LSM, and signed kernel modules

NixOS does not have a trusted key yet ([nixpkgs#549372](https://github.com/NixOS/nixpkgs/issues/549372)). [jaxxen-dev/nixos-eac](https://github.com/jaxxen-dev/nixos-eac) works around this by building a second NixOS system on CachyOS's signed EAC kernel and signed `nvidia-open`, booted through CachyOS's signed systemd-boot. The normal system is left alone, and you reboot into the EAC system to play.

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
    autoEnrollKeys.enable = true; # keeps Microsoft keys, which GPU option ROMs need
  };

  eac = {
    enable = true;
    autoEnrollKeys.enable = true; # adds the CachyOS EAC CA to db
  };

  # nixos-eac uses nvidia-open, so the daily system must too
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

On Gigabyte boards, enabling Secure Boot offers to install factory default keys. Decline. If they get installed, your own keys are never enrolled and you get `invalid boot signature`. To fix it, delete all keys and repeat the steps above.

### Day to day

```
sudo eac-boot       # reboot once into the EAC system
sudo eac-status     # inside the EAC boot: every check should say OK
```

`eac-boot` is not on the PATH inside the EAC boot, so use the full path there:

```
sudo /nix/var/nix/profiles/system/sw/bin/eac-boot
```

Do not run `nixos-rebuild switch` while booted into the EAC system. The two systems use different NVIDIA driver versions and switching loads the wrong one. Use `nixos-rebuild boot` and reboot instead.

### Epic Games Launcher

Download the Linux launcher AppImage from Epic into `~/Downloads` and run it with `steam-run`, overridden with `privateTmp = false`. EAC's installer unpacks into `/tmp` and starts a service outside the sandbox, so a private `/tmp` makes it fail with `service installation failed with 203`.

[`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix) is a full module with the launcher wrapper and the FPS fixes below.

## FPS fixes

### Performance mode and the Xid 109 fix

Settings > Video > Rendering Mode > Performance gave about 20% more FPS. On Linux this mode runs Fortnite's D3D12 mobile renderer (`es31`) through vkd3d-proton.

On NVIDIA 610 and 620 drivers (open modules), Performance mode hangs the GPU after a few minutes, and `journalctl -k` shows:

```
NVRM: Xid ... 109, ... CTX SWITCH TIMEOUT
```

This is a known driver bug ([open-gpu-kernel-modules#1628](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1628), [#1638](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1638)). Disabling the extension that triggers it stops the hangs:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains epic-games
```

If it still hangs, add `VKD3D_CONFIG=no_descriptor_heap,no_upload_hvv` (the launcher already sets `no_descriptor_heap`, so keep it in the list) or switch to the 580 LTS driver.

### Pin the game to the P-cores

On Intel 12th gen and later, keep the game off the efficiency cores. List the cores with:

```
lscpu --extended=CPU,CORE,MAXMHZ
```

The CPUs with the higher MAXMHZ are the P-cores. Quit the launcher completely (it keeps running in the tray), then start it pinned to those CPUs, for example 0-15:

```
taskset -c 0-15 epic-games
```

The game inherits the launcher's affinity. To check it during a match:

```
taskset -cp $(pgrep -f FortniteClient-Win64-Shipping | head -n1)
```

### Performance CPU governor

The default governor ramps up too slowly for sudden load spikes in fights. To set it once:

```
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
```

To make it permanent:

```nix
powerManagement.cpuFreqGovernor = "performance";
```

Gamemode can't be used for this. EAC protects the game process, so `gamemoded` fails with `Unable to find executable for PID: Permission denied`.

### Larger NVIDIA shader cache

NVIDIA limits its shader disk cache to 1 GB and prunes it. Fortnite outgrows that, so shaders get recompiled mid-match and cause stutters. Raise the limit:

```nix
environment.variables = {
  __GL_SHADER_DISK_CACHE_SIZE = "10737418240"; # 10 GB
  __GL_SHADER_DISK_CACHE_SKIP_CLEANUP = "1";
};
```

### Disable the E-cores in the BIOS

On 12th gen, enabling the E-cores holds the ring bus (cache clock) at about 3.6 GHz. With them disabled it can reach about 4.7 GHz, which speeds up cache and memory access. On Gigabyte boards the setting is Tweaker > Advanced CPU Settings > Active Efficient Cores, set to 0.

### Dual-channel RAM

A single stick runs in single channel at half the bandwidth, which hurts 1% lows in fights. Use two matching sticks with XMP enabled.

## In-game settings

| Setting | Value |
|---|---|
| Rendering Mode | Performance (needs the fix above) |
| Window Mode | Fullscreen |
| Frame Rate Limit | 360 or Unlimited |
| VSync | Off |
| NVIDIA Reflex | On + Boost |
| View Distance | Medium or Far |
| Meshes | Low |
| Shadows, Effects, Post Processing | Off or Low |
| Textures | Low |

The menu only offers 240 or 360. For a cap just under your refresh rate, set `FrameRateLimit` in:

```
~/.local/share/com.epicgames.eglv2/compat/compatdata/Fortnite/pfx/drive_c/users/steamuser/AppData/Local/FortniteGame/Saved/Config/WindowsClient/GameUserSettings.ini
```

## Desktop and system

In KDE, set System Settings > Display > Adaptive Sync to Always and turn on Allow Tearing, so fullscreen games skip the compositor's frame pacing.

Disable KDE's file indexer so it can't load the disk and CPU during a match:

```
balooctl6 disable
```

Enable Above 4G Decoding and Re-Size BAR Support in the BIOS. `nvidia-smi -q | grep -A3 BAR1` should show BAR1 at the size of your VRAM, not 256 MiB.

On Ethernet, turn Wi-Fi off so traffic can't go over it:

```
nmcli radio wifi off
```

## Overclocking

A GPU overclock does nothing on low settings in Performance mode, because the GPU isn't the limit (check with `nvidia-smi dmon -s u`). A CPU core overclock gives about 3 to 6% for a lot more heat. Overclocking the ring/cache helps more, and disabling the E-cores already gets most of that.

## Finding your bottleneck

Run these in a second terminal during a match.

GPU usage. Near 100% means you are GPU-bound, so lower resolution or settings:

```
nvidia-smi dmon -s u
```

CPU usage per thread. If `GameThread` is near 100%, you are CPU-bound, so see the P-core, E-core and RAM sections:

```
top -H -p $(pgrep -f FortniteClient-Win64-Shipping | head -n1)
```

Driver errors. Look for Xid 109 if the game freezes:

```
journalctl -k -f | grep -i -E 'xid|nvrm'
```

If nothing is near 100% and FPS is still low, the usual causes are memory bandwidth (single-channel RAM) or shaders compiling after an update.

## Quick start

Quit the launcher completely, then run:

```
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
```

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains taskset -c 0-15 epic-games
```

[`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix) does the same thing permanently.
