# SNK Neo Geo (MVS / AES) Core for Game Bub (Rev4)

A port of the MiSTer FPGA Neo Geo core to the **Game Bub (Rev4)** handheld (Artix-7 FPGA + 64 MiB shared SDRAM).

## Features
- **Full MVS / AES Hardware**: 68000 CPU, Z80 + YM2610 (FM / SSG / ADPCM-A / ADPCM-B), LSPC2-A2 sprite engine, and Fix layer.
- **DDR3-Free Architecture**: Custom 96 MHz 64 MiB shared SDRAM controller & 5-way arbiter handling M68K, 64-bit C-ROM sprite bursts, Fix layer, and ADPCM audio.
- **Core Settings**: Switchable MVS (Arcade) / AES (Console) mode, Aspect / Fullscreen scaling, and Soft Reset.
- **Minimum Firmware**: `1.1.0-beta4`

## Hardware Limitation (64 MiB SDRAM)
Because Game Bub Rev4 has **64 MiB of shared SDRAM**, this core supports `.neo` ROMs with a total payload **<= 64 MiB** (covering 80%+ of the Neo Geo library, including *Metal Slug 1/2/X*, *KOF '94-'97*, *Samurai Shodown 1-4*, *The Last Blade*, *Pulstar*, *Shock Troopers*, etc.). Oversized Giga Power titles (> 64 MiB) are not supported on stock 64 MiB hardware.

## Installation
1. Download `yank.NeoGeo-v1.0.0.zip` from the [Releases](https://github.com/yankaihero/gamebub-mvs/releases) page.
2. Extract the `cores/yank.NeoGeo/` folder to the root of your Game Bub SD card.
3. Prepare your `.neo` game ROMs and the 3 required Neo Geo system files (`uni-bios.rom` or `sp-s2.sp1`, `sfix.sfix`, `000-lo.lo`) on your SD card.

## File Loading Order
When launching **SNK Neo Geo**, Game Bub will prompt you for 4 files in order:
1. **Prompt 1 — Neo Geo ROM**: Select your game file (`.neo`, e.g., `mslug.neo`, `kof94.neo`)
2. **Prompt 2 — System BIOS**: Select main BIOS (`uni-bios.rom` recommended, or `sp-s2.sp1`)
3. **Prompt 3 — System SFIX**: Select system fixed font (`sfix.sfix`)
4. **Prompt 4 — Zoom Table**: Select sprite zoom table (`000-lo.lo`)

## Converting Darksoft ROMs to `.neo`
Use the included converter script in `tools/`:
```bash
python3 tools/darksoft2neo.py /path/to/darksoft_neogeo_folder -o /path/to/output_neo
```
The script automatically reports `[OK]` or `[OVER_64MB]` for each title.

## Building from Source
```bash
./mill root.buildCore --target gamebub_rev4
```

## Credits & License
- Original Neo Geo FPGA core by **Furrtek** and the **MiSTer FPGA** contributors.
- Game Bub Rev4 port & 64 MiB shared SDRAM architecture by **yank**.
- Licensed under **GPL-3.0-or-later**.
