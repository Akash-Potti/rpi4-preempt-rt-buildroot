# Raspberry Pi 4 Real-Time Linux Kernel (`PREEMPT_RT`) with Buildroot

A complete, reproducible guide and configuration repository for building a **64-bit (`aarch64`) `PREEMPT_RT` real-time Linux kernel and minimal root filesystem** for the **Raspberry Pi 4** using **Buildroot (`2026.11`)**.

Tested on real Raspberry Pi 4 hardware (`Linux buildroot 6.12.61-v8 #1 SMP PREEMPT_RT aarch64`).

---

## Table of Contents

1. [Requirements & Design Decisions](#1-requirements--design-decisions)
2. [Repository Layout](#2-repository-layout)
3. [Host Prerequisites](#3-host-prerequisites)
4. [Quick Start (Reproduce This Exact Build)](#4-quick-start-reproduce-this-exact-build)
5. [Step-by-Step Guide (From Scratch)](#5-step-by-step-guide-from-scratch)
   - [Step 1: Clone Buildroot & Inspect Baseline Config](#step-1-clone-buildroot--inspect-baseline-config)
   - [Step 2: Enable `CONFIG_PREEMPT_RT` with a Config Fragment](#step-2-enable-config_preempt_rt-with-a-config-fragment)
   - [Step 3: Configure System, Peripherals & RT Tools](#step-3-configure-system-peripherals--rt-tools)
   - [Step 4: Boot Config, Core Isolation & Rootfs Overlay](#step-4-boot-config-core-isolation--rootfs-overlay)
   - [Step 5: Build `sdcard.img`](#step-5-build-sdcardimg)
   - [Step 6: Verify Built Artifacts Before Flashing](#step-6-verify-built-artifacts-before-flashing)
6. [Flash the SD Card](#6-flash-the-sd-card)
7. [First Boot, Networking & SSH](#7-first-boot-networking--ssh)
   - [Direct Ethernet (Laptop ↔ Pi 4)](#direct-ethernet-laptop--pi-4)
   - [Passwordless SSH Setup](#passwordless-ssh-setup)
   - [Wi-Fi Connection](#wi-fi-connection)
8. [Verifying Real-Time & Core Isolation](#8-verifying-real-time--core-isolation)
9. [Benchmarking Latency with `cyclictest`](#9-benchmarking-latency-with-cyclictest)
10. [Real-World Gotchas Encountered & Fixes](#10-real-world-gotchas-encountered--fixes)
11. [Rebuilding & Customizing](#11-rebuilding--customizing)

---

## 1. Requirements & Design Decisions

| Category | Target | Design Choice |
|---|---|---|
| **Hardware** | Raspberry Pi 4 (BCM2711, quad-core Cortex-A72) | `aarch64` (`arm64`), `bcm2711_defconfig`, `bcm2711-rpi-4-b.dtb` |
| **OS Scope** | Complete bootable SD card image | Buildroot `sdcard.img` (`32M` FAT32 boot + `1G` ext4 rootfs) |
| **Latency Goal** | Soft / firm real-time (**~100–500 µs worst-case**) | `CONFIG_PREEMPT_RT=y` + CPU isolation + tickless RT cores + IRQ steering |
| **Kernel Tree** | Downstream `raspberrypi/linux` **`6.12.61`** | Linux 6.12 merged native `PREEMPT_RT` for `arm64` — **no out-of-tree RT patches needed** |
| **Toolchain** | Fast, reproducible cross-compiler | Bootlin prebuilt `aarch64` glibc stable toolchain |
| **Peripherals** | Ethernet, SSH, UART, GPIO, I2C, SPI, Wi-Fi/BT, HDMI/VC4 GPU, CSI/DSI camera | `rpi-firmware`, `brcmfmac-sdio-firmware-rpi`, `mesa3d` (`vc4`/`v3d`), `libcamera`, `v4l-utils`, `libgpiod`, `i2c-tools`, `spi-tools` |
| **RT Tools** | Built-in verification & load generation | `rt-tests` (`cyclictest`), `stress-ng`, `util-linux` (`schedutils`), `htop`, `/usr/local/bin/rt-bench.sh` |

### Key Trade-off: Full Peripherals + Real-Time Latency

Wi-Fi/BT (`brcmfmac` + `ttyS0`), VC4 GPU/HDMI, and camera drivers generate extra interrupts and occasional firmware stalls. To support both peripherals and deterministic RT behavior on a 4-core Pi 4, this setup uses **asymmetric core isolation**:

- **Cores `0–1` (housekeeping):** Linux OS, SSH, Ethernet/Wi-Fi/BT, USB, display/camera, logging, and default hardware IRQs (`irqaffinity=0,1`).
- **Cores `2–3` (real-time):** Isolated from the normal scheduler (`isolcpus=2,3`), tickless (`nohz_full=2,3`), RCU callbacks offloaded (`rcu_nocbs=2,3`), and locked to the `performance` CPU frequency governor (`1.5 GHz`).

---

## 2. Repository Layout

All customizations live outside `buildroot/` so Buildroot updates never overwrite your work:

```text
rpi4-preempt-rt-buildroot/
├── README.md
├── .gitignore
└── custom/
    ├── linux-rt.fragment              # Kernel PREEMPT_RT & latency-tuning Kconfig fragment
    ├── rpi4_rt.fragment               # Buildroot package & system fragment
    ├── rpi4_rt_defconfig              # Minimal saved Buildroot defconfig (reproducible)
    ├── config_4_64bit_rt.txt          # Pi 4 boot/config.txt (UART, I2C, SPI, VC4, camera)
    ├── cmdline_rt.txt                 # Kernel cmdline (isolcpus, nohz_full, rcu_nocbs, irqaffinity)
    └── overlay/
        ├── etc/
        │   ├── udev/rules.d/
        │   │   └── 80-net-name-slot.rules -> /dev/null  # Keeps eth0/wlan0 names under eudev
        │   └── wpa_supplicant.conf.example
        └── usr/local/bin/
            └── rt-bench.sh            # Live verification + cyclictest wrapper
```

> **Note:** `buildroot/` is ignored by `.gitignore` and cloned inside this directory so the relative `../custom/...` paths inside `custom/rpi4_rt_defconfig` resolve automatically.

---

## 3. Host Prerequisites

Build on native Linux, WSL2, or a Linux VM/container. Plan for **20–30 GB free disk space** and **8+ GB RAM** recommended.

On Debian/Ubuntu:

```bash
sudo apt update
sudo apt install -y \
  build-essential sed make binutils gcc g++ bash patch gzip bzip2 perl \
  tar cpio unzip rsync file bc findutils wget git python3 \
  libncurses-dev libssl-dev
```

---

## 4. Quick Start (Reproduce This Exact Build)

```bash
git clone https://github.com/Akash-Potti/rpi4-preempt-rt-buildroot.git
cd rpi4-preempt-rt-buildroot

# Clone the exact Buildroot release this config was built & tested with
git clone -b 2026.11 https://github.com/buildroot/buildroot.git
cd buildroot

# Load the saved defconfig (references ../custom/* automatically)
make defconfig BR2_DEFCONFIG=../custom/rpi4_rt_defconfig

# Build toolchain, kernel, rootfs, and SD card image
# (Buildroot manages parallelism automatically; do NOT pass -j)
make 2>&1 | tee ../build.log
```

The flashable image is created at:

```text
buildroot/output/images/sdcard.img
```

> **Security note:** The default temporary root password in `custom/rpi4_rt_defconfig` is `rpi4rt`. Change it in `make menuconfig` before building (or immediately after first boot with `passwd`).

---

## 5. Step-by-Step Guide (From Scratch)

This section explains how each file in `custom/` was created and *why* each option matters.

### Step 1: Clone Buildroot & Inspect Baseline Config

```bash
mkdir -p ~/rpi4-rt && cd ~/rpi4-rt
git clone -b 2026.11 https://github.com/buildroot/buildroot.git
cd buildroot
make raspberrypi4_64_defconfig
```

Key lines in `configs/raspberrypi4_64_defconfig`:

- `BR2_cortex_a72=y` / `BR2_ARM_FPU_VFPV4=y`: targets the 64-bit Raspberry Pi 4 SoC.
- `BR2_TOOLCHAIN_EXTERNAL_BOOTLIN_AARCH64_GLIBC_STABLE=y`: downloads a prebuilt Bootlin cross-compiler (saves 20–40 min vs building GCC from source).
- `BR2_LINUX_KERNEL_CUSTOM_TARBALL_LOCATION=...21b410140c47ffab5668399f6f143c7d7b935c8b...`: pins `raspberrypi/linux` **6.12.61**, which already includes mainline `CONFIG_PREEMPT_RT` for `arm64` — preserving `BR2_DOWNLOAD_FORCE_CHECK_HASHES=y` with zero external patch queues.
- `BR2_LINUX_KERNEL_DEFCONFIG="bcm2711"`: uses Raspberry Pi's official Pi 4 kernel config.
- `BR2_PACKAGE_RPI_FIRMWARE=y` + `BR2_PACKAGE_RPI_FIRMWARE_VARIANT_PI4=y`: installs `start4.elf`, `fixup4.dat`, and DT overlays (`overlays/*.dtbo`).
- `BR2_TARGET_ROOTFS_EXT2_SIZE="120M"`: default size — must be increased when adding firmware, graphics, camera, and RT packages.

### Step 2: Enable `CONFIG_PREEMPT_RT` with a Config Fragment

Using a Kconfig fragment (`custom/linux-rt.fragment`) keeps kernel customizations reproducible instead of editing generated files inside `output/`:

```kconfig
# Required on Linux 6.12 to expose CONFIG_PREEMPT_RT
CONFIG_EXPERT=y

# Enable Fully Preemptible Kernel (Real-Time)
CONFIG_PREEMPT_RT=y

# Required / recommended for 100-500 us deterministic latency
CONFIG_HIGH_RES_TIMERS=y
CONFIG_NO_HZ_FULL=y
CONFIG_RCU_NOCB_CPU=y

# Keep CPU clock locked high by default (avoids frequency-scaling spikes)
CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y

# Disable heavy debug options that hurt worst-case latency
# CONFIG_DEBUG_PREEMPT is not set
# CONFIG_DEBUG_LOCKDEP is not set
# CONFIG_DEBUG_OBJECTS is not set
# CONFIG_PROVE_LOCKING is not set
# CONFIG_SLUB_DEBUG is not set
```

What these do:

- **`CONFIG_PREEMPT_RT=y`**: converts most spinlocks to sleeping rt-mutexes, threads almost all hardware IRQ handlers so RT tasks can preempt them, and enables full kernel preemption.
- **`CONFIG_HIGH_RES_TIMERS=y`**: nanosecond/microsecond-resolution timers.
- **`CONFIG_NO_HZ_FULL=y` + `CONFIG_RCU_NOCB_CPU=y`**: suppresses periodic scheduler ticks and offloads RCU callbacks away from isolated RT cores.
- **`CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y`**: keeps cores clocked at max (`1.5 GHz` on Pi 4) to prevent voltage/frequency-scaling stalls.
- **Debug flags off**: removes lock/preempt debugging overhead inside critical paths.

Wire it into Buildroot (`make menuconfig` → `Kernel` → `Additional configuration fragment files` → `../custom/linux-rt.fragment`), then run `make linux-configure` and **verify Kconfig didn't silently drop anything**:

```bash
grep -E 'CONFIG_(EXPERT|PREEMPT|HIGH_RES_TIMERS|NO_HZ_FULL|RCU_NOCB_CPU|CPU_FREQ_DEFAULT_GOV|DEBUG_PREEMPT|PROVE_LOCKING|SLUB_DEBUG)' \
  output/build/linux-custom/.config
```

Expected key lines:

```text
CONFIG_NO_HZ_FULL=y
CONFIG_HIGH_RES_TIMERS=y
# CONFIG_PREEMPT_NONE is not set
# CONFIG_PREEMPT_VOLUNTARY is not set
# CONFIG_PREEMPT is not set
CONFIG_PREEMPT_RT=y
CONFIG_RCU_NOCB_CPU=y
CONFIG_RCU_NOCB_CPU_CB_BOOST=y
CONFIG_EXPERT=y
CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y
# CONFIG_SLUB_DEBUG is not set
# CONFIG_DEBUG_PREEMPT is not set
# CONFIG_PROVE_LOCKING is not set
```

*(Note: `CONFIG_DEBUG_LOCKDEP` only exists when `LOCKDEP`/`PROVE_LOCKING` is enabled, so its absence confirms it is off.)*

### Step 3: Configure System, Peripherals & RT Tools

`custom/rpi4_rt.fragment` enables:

- **Device management:** `BR2_ROOTFS_DEVICE_CREATION_DYNAMIC_EUDEV=y` (`eudev` for dynamic module/firmware loading)
- **Rootfs size:** `BR2_TARGET_ROOTFS_EXT2_SIZE="1G"` (actual usage after build is ~`112M`, leaving generous headroom)
- **RT & utilities:** `rt-tests`, `stress-ng`, `htop`, `util-linux` (`schedutils` for full `chrt`/`taskset`)
- **Wireless firmware:** `brcmfmac-sdio-firmware-rpi` (`_WIFI` and `_BT`) for BCM43455 / BCM4345C0
- **Networking / SSH:** `dropbear`, `wpa_supplicant` (`nl80211`, CLI), `iw`, `bluez5-utils` (client + tools)
- **Buses & GPIO:** `i2c-tools`, `spi-tools`, `libgpiod` (with CLI tools)
- **Display / GPU / Camera:** `mesa3d` (`vc4`, `v3d`, EGL, OpenGL ES), `kmscube`, `libv4l` (with utils), `libcamera` (`rpi/vc4` pipeline, V4L2)

Merge it into `.config`, resolve dependencies, and save a minimal reproducible defconfig:

```bash
./support/kconfig/merge_config.sh -m .config ../custom/rpi4_rt.fragment
make olddefconfig
make savedefconfig BR2_DEFCONFIG=../custom/rpi4_rt_defconfig
```

### Step 4: Boot Config, Core Isolation & Rootfs Overlay

- **`custom/config_4_64bit_rt.txt`** (`BR2_PACKAGE_RPI_FIRMWARE_CONFIG_FILE`):
  - `kernel=Image`, `arm_64bit=1`, `gpu_mem=128`, `disable_overscan=1`
  - `enable_uart=1`, `dtoverlay=miniuart-bt` (serial console on `ttyAMA0`, BT on `ttyS0`)
  - `dtparam=i2c_arm=on`, `dtparam=spi=on`
  - `dtoverlay=vc4-kms-v3d`, `max_framebuffers=2`, `camera_auto_detect=1`, `display_auto_detect=1`
  - Optional (with active cooling): `#force_turbo=1`
- **`custom/cmdline_rt.txt`** (`BR2_PACKAGE_RPI_FIRMWARE_CMDLINE_FILE`):
  ```text
  root=/dev/mmcblk0p2 rootwait console=tty1 console=ttyAMA0,115200 isolcpus=2,3 nohz_full=2,3 rcu_nocbs=2,3 irqaffinity=0,1
  ```
- **`custom/overlay/`** (`BR2_ROOTFS_OVERLAY`):
  - `etc/udev/rules.d/80-net-name-slot.rules -> /dev/null` — disables predictable NIC renaming so `eth0` and `wlan0` keep their standard names (matching Buildroot's `/etc/network/interfaces`).
  - `usr/local/bin/rt-bench.sh` — prints kernel/isolation state and runs `cyclictest` pinned to cores `2,3` (with optional `--stress` load on cores `0,1`).
  - `etc/wpa_supplicant.conf.example` — template for Wi-Fi.

### Step 5: Build `sdcard.img`

```bash
cd buildroot
make 2>&1 | tee ../build.log
```

Buildroot compiles all packages, generates `rootfs.ext4`, copies firmware/kernel/DTBs/overlays into `boot.vfat` (`32M`), and runs `genimage` (`board/raspberrypi4-64/post-image.sh`) to pack `output/images/sdcard.img` (~`1.03 GiB`).

### Step 6: Verify Built Artifacts Before Flashing

```bash
IMG=output/images
MT=output/host/bin

# Partition layout
ls -lh "$IMG/sdcard.img"
fdisk -l "$IMG/sdcard.img"

# Kernel release string
cat output/build/linux-custom/include/config/kernel.release

# Inspect FAT32 boot partition directly without mounting
"$MT/mdir"  -i "$IMG/boot.vfat" ::
"$MT/mtype" -i "$IMG/boot.vfat" ::config.txt
"$MT/mtype" -i "$IMG/boot.vfat" ::cmdline.txt
"$MT/mdir"  -i "$IMG/boot.vfat" ::overlays | grep -E 'miniuart-bt|vc4-kms-v3d|imx219|imx708'
```

---

## 6. Flash the SD Card

`sdcard.img` is a raw disk image with its own MBR partition table, `boot` (FAT32), and `rootfs` (ext4). **Do not format the card first** — `dd` overwrites the entire disk.

1. Identify your SD card device carefully (never pick your OS drive):
   ```bash
   lsblk -o NAME,SIZE,TYPE,RM,TRAN,MOUNTPOINTS,MODEL
   ```
2. Unmount any auto-mounted partitions on the SD card (replace `/dev/sdX`):
   ```bash
   sudo umount /dev/sdX*
   ```
3. Write the image to the **whole disk** (`/dev/sdX`, not `/dev/sdX1`):
   ```bash
   sudo dd if=buildroot/output/images/sdcard.img of=/dev/sdX bs=4M status=progress conv=fsync
   sync
   lsblk /dev/sdX
   sudo eject /dev/sdX
   ```

Expected partitions on `/dev/sdX`: ~`32M` FAT32 boot (`sdX1`) and ~`1G` ext4 rootfs (`sdX2`).

---

## 7. First Boot, Networking & SSH

- **Default login:** `root` / **`rpi4rt`** (change immediately with `passwd`).
- **Automatic services at boot:**
  - `S40network` brings up **`eth0` via DHCP** (`/etc/network/interfaces`).
  - `S50dropbear` starts the **Dropbear SSH server** on port 22 with persistent host keys generated on first boot (`-R`).
- **Via router/switch:** plug into your router, find the Pi's IP (router client list, `ip neigh`, or `nmap -p 22 --open <subnet>`), and run `ssh root@<PI_IP>`.

### Direct Ethernet (Laptop ↔ Pi 4)

If connecting the Pi directly to a Linux laptop's Ethernet port (e.g., `enp3s0`), let NetworkManager act as a DHCP server on that interface:

```bash
nmcli connection add type ethernet ifname enp3s0 con-name pi4-shared ipv4.method shared ipv6.method ignore
nmcli connection up pi4-shared
```

Power-cycle the Pi, wait ~20 seconds, and find its IP (usually `10.42.0.x`):

```bash
sudo cat /var/lib/NetworkManager/dnsmasq-enp3s0.leases
ssh root@10.42.0.<x>
```

*(To remove later: `nmcli connection delete pi4-shared`.)*

### Passwordless SSH Setup

On your laptop:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519
cat ~/.ssh/id_ed25519.pub | ssh root@<PI_IP> \
  'mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'
```

Add an alias in `~/.ssh/config` (`chmod 600 ~/.ssh/config`):

```sshconfig
Host pi
    HostName 10.42.0.<x>
    User root
    IdentityFile ~/.ssh/id_ed25519
```

Now connect with just `ssh pi`.

### Wi-Fi Connection

On the Pi:

```bash
cp /etc/wpa_supplicant.conf.example /etc/wpa_supplicant.conf
vi /etc/wpa_supplicant.conf   # set country, ssid, psk
wpa_supplicant -B -i wlan0 -c /etc/wpa_supplicant.conf
udhcpc -i wlan0
```

---

## 8. Verifying Real-Time & Core Isolation

Run these on the Pi:

```bash
# Confirm PREEMPT_RT kernel
uname -a
# Example verified output:
# Linux buildroot 6.12.61-v8 #1 SMP PREEMPT_RT ... aarch64 GNU/Linux

# Confirm boot parameters, isolated CPUs & tickless CPUs
cat /proc/cmdline
cat /sys/devices/system/cpu/isolated     # 2-3
cat /sys/devices/system/cpu/nohz_full    # 2-3

# Confirm CPU frequency governor (all 4 cores locked at 1.5 GHz)
head -n 1 /sys/devices/system/cpu/cpu*/cpufreq/scaling_{governor,cur_freq}

# Default IRQ CPU bitmask (hex: 3 = binary 0011 = CPUs 0 and 1)
cat /proc/irq/default_smp_affinity

# Per-CPU interrupt counts (columns: CPU0 CPU1 CPU2 CPU3)
cat /proc/interrupts

# Confirm RCU offload threads exist for cores 2 & 3
ps | grep -E 'rcu[ogp]'
```

Verified snapshot from a booted Pi 4 using this exact image:

- `isolated`: `2-3`, `nohz_full`: `2-3`, `default_smp_affinity`: `3` (CPUs `0,1`)
- All 4 cores at `gov=performance`, `1500000` kHz (`1.5 GHz`)
- `/proc/interrupts` shows `eth0`, `ttyS0`, `mmc1/mmc0`, `xhci_hcd`, and `vc4 hvs` firing **only on CPU0 (`0` on CPUs 2–3)**, and `arch_timer` ticks heavily suppressed on CPUs 2–3 (`113871 / 3957 / 21 / 21`).

### Pinning Your Own Real-Time Application

Isolated cores do not receive normal tasks automatically. Pin RT workloads explicitly with `taskset` and `SCHED_FIFO` priority via `chrt`:

```bash
taskset -c 2 chrt -f 80 ./your_rt_program
```

---

## 9. Benchmarking Latency with `cyclictest`

Use the included helper script:

```bash
# 60s idle cyclictest pinned to isolated cores 2,3 at SCHED_FIFO priority 90
/usr/local/bin/rt-bench.sh

# 60s cyclictest on cores 2,3 with stress-ng load on housekeeping cores 0,1
/usr/local/bin/rt-bench.sh --stress 60
```

> **Tip:** Start with shorter runs (e.g., `30–60s`) and monitor board temperature (`cat /sys/class/thermal/thermal_zone0/temp`). Heavy `--io` / `--vm` stress inside a `1G` rootfs or without adequate cooling/power supply can stall housekeeping tasks or trip under-voltage/thermal throttling. For lighter synthetic CPU stress, run `taskset -c 0,1 stress-ng --cpu 2 --timeout 60s &` alongside `cyclictest`.

Target for soft/firm real-time on Pi 4 with peripherals enabled: **`Max` latency ≤ 500 µs** on cores `2,3`.

### Measured Results (Raspberry Pi 4 8 GB, `6.12.61-v8 SMP PREEMPT_RT`)

Both runs used `rt-bench.sh` (`cyclictest --mlockall --threads=2 --priority=90 --interval=200 --distance=0 --affinity=2,3 --duration=30s --quiet`, `/dev/cpu_dma_latency` set to `0 µs`, **150,000 samples per thread**):

| Test | Thread / Core | Min (µs) | Avg (µs) | Max (µs) | Target (≤ 500 µs) |
|---|---|---:|---:|---:|---|
| **Idle (30s)** | T0 (CPU 2) | 3 | 5 | **16** | PASS |
| **Idle (30s)** | T1 (CPU 3) | 5 | 5 | **12** | PASS |
| **Stressed (30s, `stress-ng` on cores 0–1)** | T0 (CPU 2) | 3 | 6 | **83** | PASS |
| **Stressed (30s, `stress-ng` on cores 0–1)** | T1 (CPU 3) | 5 | 6 | **30** | PASS |

*(Peak SoC temperature after back-to-back runs: `51.1 °C`. Note: for production validation, run a longer multi-hour / 24-hour soak test with your real workload.)*

Quick peripheral sanity checks:

```bash
ip addr                          # eth0 & wlan0
ls /dev/i2c-* /dev/spidev*       # I2C & SPI
gpiodetect                       # GPIO chips
v4l2-ctl --list-devices          # CSI / USB cameras
kmscube                          # VC4/V3D KMS/DRM test on HDMI console
```

---

## 10. Real-World Gotchas Encountered & Fixes

1. **`rpi-wifi-firmware` / `rpi-bt-firmware` do not exist in Buildroot `2026.11`.**
   - Use **`brcmfmac-sdio-firmware-rpi`** (`BR2_PACKAGE_BRCMFMAC_SDIO_FIRMWARE_RPI_WIFI=y` and `BR2_PACKAGE_BRCMFMAC_SDIO_FIRMWARE_RPI_BT=y`) instead. It installs `cyfmac43455-sdio.{bin,clm_blob}`, the Pi 4 NVRAM symlinks, and `BCM4345C0.raspberrypi,4-model-b.hcd`.
2. **`ifup eth0` hangs with `"Waiting for interface eth0 to appear"` when `eudev` is enabled.**
   - `eudev`'s default `/lib/udev/rules.d/80-net-name-slot.rules` renames interfaces to predictable MAC-based names (e.g., `enxe45f012ee36a`, `wlxe45f012ee36b`), while Buildroot's `/etc/network/interfaces` expects `eth0`.
   - **Fix (included in this repo):** symlink `/etc/udev/rules.d/80-net-name-slot.rules -> /dev/null` in `custom/overlay/`.
3. **BusyBox `ip` does not support `-brief`.**
   - Use `ls /sys/class/net` or `ip addr` / `ip link` instead (network interfaces live in `/sys/class/net`, not `/dev/`).
4. **Default `120M` ext4 rootfs is too small.**
   - `120M` fails once Wi-Fi/BT firmware, `mesa3d`, `libcamera`, `bluez5`, and RT tools are enabled. This config sets `BR2_TARGET_ROOTFS_EXT2_SIZE="1G"` (`~112M` used).
5. **Direct Ethernet laptop port defaults to `link-local` (`169.254.x.x`).**
   - Switch the laptop's Ethernet interface to NetworkManager `ipv4.method shared` so `dnsmasq` serves DHCP to the Pi's `eth0`.
6. **`/proc/irq/default_smp_affinity` outputs a hex bitmask, not a CPU list.**
   - `3` means binary `0011` = **CPUs `0` and `1`**, not CPU `3`.
7. **`cyclictest --smp` ignores `--affinity=2,3`.**
   - Passing both prints `WARN: -a ignored due to smp mode` and runs threads on housekeeping cores `0,1`. Use **`--threads=2 --affinity=2,3`** (without `--smp`), as fixed in `custom/overlay/usr/local/bin/rt-bench.sh`.
8. **Dropbear has no `sftp-server`, so default `scp` fails.**
   - Use `scp -O` (legacy protocol) or pipe files over SSH (`ssh pi 'cat > /path' < localfile`).

---

## 11. Rebuilding & Customizing

From `buildroot/`:

- **Change kernel options:** edit `../custom/linux-rt.fragment`, then run:
  ```bash
  make linux-reconfigure && make
  ```
- **Add/remove packages:** run `make menuconfig`, persist your minimal defconfig, and rebuild incrementally:
  ```bash
  make savedefconfig BR2_DEFCONFIG=../custom/rpi4_rt_defconfig
  make
  ```
- **Note on `rt-bench.sh` and `boot.vfat`:** the uncompressed `arm64` `Image` is ~`24 MB` inside the default `32M` `boot.vfat` (~`5 MB` free). If you enable many extra built-in kernel features and `genimage` overflows `32M`, switch to a custom `genimage.cfg` with `size = 64M` or use `Image.gz`.
