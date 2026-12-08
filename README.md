# Fortnite FPS guide for NixOS and Linux

Fortnite runs on Linux with Easy Anti-Cheat Linux v2, which Epic released as a beta in December 2026. The game runs through Proton (GE-Proton), started from Epic's own Linux launcher. This guide covers setting it up on NixOS, fixing the Performance mode crash on NVIDIA, and raising FPS and reducing stutter. The EAC setup is NixOS-specific. Most of the FPS section (CPU pinning, governor, shader cache, in-game settings) works on any distro.

For reference, it was written on a system with a 12th gen Intel (Alder Lake) CPU and an NVIDIA GPU, using the NVIDIA open driver on KDE Plasma (Wayland). The optimizations still apply to other hardware, including AMD CPUs and GPUs, using the AMD equivalent of each step.

## Play Fortnite on NixOS with Easy Anti-Cheat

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

On Gigabyte boards, enabling Secure Boot offers to install factory default keys. Decline, or you get `invalid boot signature` (see Troubleshooting).

### Booting into the EAC system

```
sudo eac-boot       # reboot once into the EAC system
sudo eac-status     # inside the EAC boot: every check should say OK
```

Do not run `nixos-rebuild switch` while booted into the EAC system. The two systems use different NVIDIA driver versions and switching loads the wrong one. Use `nixos-rebuild boot` and reboot instead.

### Epic Games Launcher

Download the Linux launcher AppImage from Epic into `~/Downloads` and run it with `steam-run`, overridden with `privateTmp = false`. EAC's installer unpacks into `/tmp` and starts a service outside the sandbox, which fails with a private `/tmp`.

[`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix) is a full module with the launcher wrapper and the FPS optimizations below.

## FPS optimizations / fixes

### Performance mode and the Xid 109 crash fix

Settings > Video > Rendering Mode > Performance gave about 20% more FPS. On Linux this mode runs Fortnite's D3D12 mobile renderer (`es31`) through vkd3d-proton.

On NVIDIA 610 and 620 drivers (open modules), Performance mode hangs the GPU after a few minutes. This is a known driver bug ([open-gpu-kernel-modules#1628](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1628), [#1638](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1638)). Disabling the extension that triggers it stops the hangs:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains epic-games
```

If it still hangs, add `VKD3D_CONFIG=no_descriptor_heap,no_upload_hvv` (the launcher already sets `no_descriptor_heap`, so keep it in the list) or switch to the 580 LTS driver.

### Pin the game to the P-cores (Intel hybrid CPUs)

Intel CPUs with both performance (P) and efficiency (E) cores, which includes most 12th to 14th gen Core i5, i7 and i9 chips and Core Ultra, can have game threads moved onto the slower E-cores by the Linux scheduler. That causes frame drops. Pinning the game to the P-cores prevents it.

The kernel lists which CPUs are P-cores:

```
cat /sys/devices/cpu_core/cpus
```

If that file doesn't exist, your CPU has no E-cores and you can skip this. Otherwise quit the launcher completely (it keeps running in the tray), then start it pinned to that list, for example 0-15:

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

Gamemode can't do this for you, because EAC blocks it from reading the game process.

### Larger NVIDIA shader cache to fix stutter

NVIDIA limits its shader disk cache (`~/.cache/nvidia/GLCache`) to 1 GB and prunes it. Fortnite fills that, so shaders get recompiled mid-match and cause stutters. The cache lives on disk, not in VRAM, so the right size depends on free disk space rather than your GPU. 10 GB is the commonly used value and leaves plenty of room. Set it system-wide; per-game launch options are reported not to work as reliably:

```nix
environment.variables = {
  __GL_SHADER_DISK_CACHE_SIZE = "10737418240"; # 10 GB
  __GL_SHADER_DISK_CACHE_SKIP_CLEANUP = "1";
};
```

### Disable the E-cores in the BIOS

On 12th gen (Alder Lake), enabling the E-cores holds the ring bus (cache clock) at about 3.6 GHz. With them disabled it can reach about 4.7 GHz, which speeds up cache and memory access. On Gigabyte boards the setting is Tweaker > Advanced CPU Settings > Active Efficient Cores, set to 0.

### Dual-channel RAM

A single stick runs in single channel at half the bandwidth, which hurts 1% lows in fights. Use two matching sticks with XMP enabled.

## Best Fortnite settings for competitive play

| Setting | Value |
|---|---|
| Rendering Mode | Performance (requires the fix above, or the game will crash) |
| Window Mode | Fullscreen |
| Frame Rate Limit | Your monitor's refresh rate (most pros use 240 or 360) |
| VSync | Off |
| NVIDIA Reflex | On + Boost |
| View Distance | Near (the lowest option) |
| Meshes | Low |
| Shadows | Off |
| Effects, Post Processing | Low |
| Textures | Low |

Epic's own competitive guide recommends Performance mode and Near view distance. View distance only affects terrain and objects, not how far away you can see players.

## Linux desktop tweaks (KDE, VRR, Resizable BAR)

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

Overclocking your GPU or CPU may be worth it if you have determined that one of them is your bottleneck (see the next section). On a 12th gen or newer Intel CPU, disabling the E-cores already gets most of the gain a ring/cache overclock would give.

## Why is my Fortnite FPS low? Finding the bottleneck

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

Check whether the GPU or the game's main thread is maxed out (see "Finding the bottleneck"). On NVIDIA, Performance mode with the Xid 109 fix is the biggest single gain.

### Why does Fortnite stutter on Linux?

Usually shader compilation. Raise the NVIDIA shader cache limit so compiled shaders aren't deleted, and expect stutter for the first match or two after a game or driver update.

### Does gamemode work with Fortnite?

No. EAC blocks gamemode from attaching to the game. Pin the launcher with `taskset` and set the CPU governor yourself.

## Quick start

Quit the launcher completely, then run:

```
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
```

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains taskset -c 0-15 epic-games
```

Replace `0-15` with the output of `cat /sys/devices/cpu_core/cpus`. [`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix) does the same thing permanently.

## Credits

- [jaxxen-dev/nixos-eac](https://github.com/jaxxen-dev/nixos-eac) for the NixOS EAC boot setup
- [CachyOS](https://cachyos.org) for the signed EAC kernel and NVIDIA modules
- [lanzaboote](https://github.com/nix-community/lanzaboote) for Secure Boot on NixOS
