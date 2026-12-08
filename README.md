# Fortnite on NixOS: setup and FPS guide

How to get Fortnite running on NixOS with Easy Anti-Cheat (EAC Linux v2), then squeeze the most FPS out of it. Written from a real setup (Intel 12th gen + RTX 30 series, NVIDIA open driver, KDE Plasma Wayland, 330 Hz monitor) in December 2026.

Each tip is marked:

- **Tested**: done on the reference machine and confirmed to help or fix something.
- **Recommended**: widely reported to help, but not measured here.

---

## 1. Getting it running (EAC Linux v2)

EAC Linux v2 only lets you play on a "trusted" kernel. It checks for:

- Secure Boot on, with a key from a trusted distro (your own self-signed key is **rejected**)
- TPM 2.0 and measured boot
- IOMMU on, passthrough off
- `lockdown=integrity`, kexec disabled, BPF LSM, signed kernel modules

NixOS has no trusted key yet ([nixpkgs#549372](https://github.com/NixOS/nixpkgs/issues/549372)). The working path is [jaxxen-dev/nixos-eac](https://github.com/jaxxen-dev/nixos-eac). It builds a **second** NixOS system on CachyOS's signed EAC kernel and signed `nvidia-open`, booted through CachyOS's signed systemd-boot. Your normal system stays as it is; you reboot into the EAC system when you want to play.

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

Out-of-tree kernel modules (`it87`, `apfs`, and so on) don't exist for the EAC kernel. Make them optional, or the EAC system fails to build:

```nix
boot.extraModulePackages = builtins.filter (p: p != null) [
  (config.boot.kernelPackages.it87 or null)
];
```

### First-time Secure Boot

1. `sudo nixos-rebuild boot`, then reboot with Secure Boot **off** and the firmware in **Setup Mode** (delete all keys).
2. Let it boot once so the keys get enrolled. `sudo mokutil --pk` should show `CN=Platform Key`.
3. Turn Secure Boot **on** in the BIOS.

> **Gigabyte boards:** turning Secure Boot on offers to "install factory default keys". **Say no.** If the factory keys get installed, your own keys never get enrolled and you get `invalid boot signature`. Fix it by deleting all keys again and repeating steps 1–3.

### Day to day

```
sudo eac-boot       # reboot once into the EAC system
sudo eac-status     # inside the EAC boot: every check should say OK
```

Inside the EAC boot, `eac-boot` isn't on the PATH. Use the full path:

```
sudo /nix/var/nix/profiles/system/sw/bin/eac-boot
```

> **Never run `nixos-rebuild switch` while booted into the EAC system.** The two systems use different NVIDIA driver versions, and switching loads the wrong one. Use `nixos-rebuild boot` and reboot.

### Epic Games Launcher

Download the official Linux launcher AppImage from Epic into `~/Downloads`, then run it with `steam-run`. **Use `privateTmp = false`**: EAC's installer unpacks into `/tmp` and runs a service outside the sandbox. With a private `/tmp` you get `service installation failed with 203`.

See [`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix) for a complete module that includes every FPS fix in this guide.

---

## 2. The biggest wins

### Performance mode, plus the crash fix (Tested, about +20% FPS)

**Settings → Video → Rendering Mode → Performance.** On Linux this is **not** DX11. It's the D3D12 mobile renderer (`es31`) running through **vkd3d-proton**.

On NVIDIA drivers 610/620 (open modules), Performance mode hangs the GPU after a few minutes. `journalctl -k` shows:

```
NVRM: Xid ... 109, ... CTX SWITCH TIMEOUT
```

It's a known driver bug ([open-gpu-kernel-modules#1628](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1628), [#1638](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1638)). **Fix:** turn off the extension that triggers it.

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains epic-games
```

With this set, Performance mode has been stable. If it still hangs, try adding `VKD3D_CONFIG=no_descriptor_heap,no_upload_hvv` (the launcher already sets `no_descriptor_heap`, so keep it in the list), or use the 580 LTS driver.

### Pin the game to the P-cores (Tested)

On Intel 12th–14th gen, keep the game off the efficiency cores. Find the P-core threads with:

```
lscpu --extended=CPU,CORE,MAXMHZ
```

The CPUs with the higher MAXMHZ are the P-cores (on a 12900K that's CPU 0–15). **Quit the launcher fully** (it stays in the tray), then:

```
taskset -c 0-15 epic-games
```

The game inherits the affinity from the launcher. Check it in game:

```
taskset -cp $(pgrep -f FortniteClient-Win64-Shipping | head -n1)
```

### CPU governor: performance (Tested)

The default `powersave` or `schedutil` governor reacts too slowly to sudden load spikes in fights. For a one-off:

```
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
```

To make it permanent:

```nix
powerManagement.cpuFreqGovernor = "performance";
```

> **Gamemode doesn't work under EAC.** EAC protects the game process, so `gamemoded` can't read it (`Unable to find executable for PID: Permission denied`). Use `taskset` and the governor setting instead.

### Bigger NVIDIA shader cache (Tested)

NVIDIA caps its shader disk cache at 1 GB and prunes it. Fortnite fills it fast, so shaders get recompiled mid-match and you see stutters. Raise the cap:

```nix
environment.variables = {
  __GL_SHADER_DISK_CACHE_SIZE = "10737418240"; # 10 GB
  __GL_SHADER_DISK_CACHE_SKIP_CLEANUP = "1";
};
```

The first match or two after a driver or game update still stutters while the cache refills. That's normal.

### Turn off the E-cores in the BIOS (Recommended, Intel 12th gen)

On Alder Lake, enabling the E-cores holds the ring bus (cache clock) down to about 3.6 GHz. With them off it can run at about 4.7 GHz, which speeds up every cache and memory access. This is the trick competitive players use on 12th gen. On Gigabyte boards it's at Tweaker → Advanced CPU Settings → **Active Efficient Cores: 0**. It's fully reversible.

### Dual-channel RAM (Recommended)

Fortnite is very sensitive to memory bandwidth, especially in fights and build battles. One stick means single channel, which halves your bandwidth and hurts the **1% lows** most. Two matching sticks with XMP on is the biggest hardware upgrade for smooth fights.

---

## 3. In-game settings

The competitive baseline: low everything, except what helps you see players.

| Setting | Value | Why |
|---|---|---|
| Rendering Mode | **Performance** | Biggest FPS gain (needs the fix above) |
| Window Mode | Fullscreen | |
| Frame Rate Limit | **360** on a 330 Hz+ monitor, or Unlimited | The menu jumps from 240 to 360; `FrameRateLimit` in `GameUserSettings.ini` can be set to an exact value such as 324 |
| VSync | Off | |
| NVIDIA Reflex | On + Boost | Lower input latency |
| View Distance | Medium or Far | Most pros use Medium–Far; Epic costs FPS for little benefit |
| Meshes | Low (Performance mode) | |
| Shadows / Effects / Post Processing | Off / Low | |
| Textures | Low | |
| 3D Resolution | 100% | |

The settings file lives in the Proton prefix:

```
~/.local/share/com.epicgames.eglv2/compat/compatdata/Fortnite/pfx/drive_c/users/steamuser/AppData/Local/FortniteGame/Saved/Config/WindowsClient/GameUserSettings.ini
```

---

## 4. Desktop and system

- **VRR / tearing** (KDE): System Settings → Display → Adaptive Sync: **Always**, and **Allow Tearing** on. Fullscreen games skip the compositor's frame pacing.
- **Second monitor**: run it at a normal refresh rate (60 Hz). An overclocked or high-refresh second screen adds compositor and GPU work.
- **Close background apps**: browsers (especially with video playing), Discord with hardware acceleration, RGB and monitoring tools.
- **Turn off file indexing** (KDE Baloo) so it can't spike disk and CPU mid-match:
  ```
  balooctl6 disable
  ```
- **Resizable BAR**: enable "Above 4G Decoding" and "Re-Size BAR Support" in the BIOS. Check that it's active with `nvidia-smi -q | grep -A3 BAR1` (BAR1 should be the size of your VRAM, not 256 MiB).
- **BIOS**: XMP on, and stick to a stable BIOS release, not a beta.

### Network

- Use **Ethernet**, and turn Wi-Fi off so the system can't route over it:
  ```
  nmcli radio wifi off
  ```
- Pick the closest matchmaking region in game (Settings → Game → Matchmaking Region) and check the ping shown there.
- Close anything downloading or uploading (game updates, cloud sync, torrents) while playing.

---

## 5. Overclocking: is it worth it?

- **GPU overclock**: only helps if the GPU is the limit. Check with `nvidia-smi dmon -s u` in game. On low settings in Performance mode the GPU usually sits well under 100%, so a GPU OC does nothing.
- **CPU core overclock**: typically +3–6% for a lot more heat and voltage. A 12900K already runs about 4.9 GHz all-core at stock. Only worth it with very good cooling.
- **Ring/cache overclock**: helps Fortnite more than a core OC. Turning the E-cores off (above) gets most of that gain for free.
- **RAM**: dual channel plus XMP beats any overclock.

---

## 6. Finding your own bottleneck

Run these from a second terminal while you're in a match. They only read, so they're safe:

```
nvidia-smi dmon -s u
```

GPU usage. Near 100% means you're GPU-bound: lower your resolution or settings.

```
top -H -p $(pgrep -f FortniteClient-Win64-Shipping | head -n1)
```

Per-thread CPU. If `GameThread` is near 100%, you're CPU-bound: see the P-core, E-core and RAM tips.

```
journalctl -k -f | grep -i -E 'xid|nvrm'
```

Driver errors. Look for Xid 109 if the game freezes.

```
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
```

Should say `performance`.

If neither the GPU nor any single thread is near 100%, but FPS is still low and stuttery, look at shader compilation (first matches after an update), memory bandwidth (single-channel RAM), and background apps.

---

## Quick start

Quit the launcher fully, then:

```
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
```

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains taskset -c 0-15 epic-games
```

Or use [`examples/fortnite-launcher.nix`](examples/fortnite-launcher.nix), which does all of this for you.
