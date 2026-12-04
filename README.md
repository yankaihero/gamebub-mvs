# SNK Neo Geo (MVS / AES) Core for Game Bub

An FPGA core implementing the **SNK Neo Geo MVS / AES** arcade and home console system for the **Game Bub (rev 4)** handheld, based on the Furrtek / MiSTer FPGA Neo Geo core.

- **Core ID:** `yank.NeoGeo`
- **Version:** `1.1.0`
- **Target Hardware:** Game Bub rev 4 (`gamebub_rev4`)
- **Minimum Firmware:** `1.1.0-beta4`
- **License:** GPL-3.0-or-later

---

## Features (v1.1.0)

- **System Mode:** Switchable between **MVS (Arcade)** and **AES (Home Console)**.
- **Video & Display:**
  - Native `320×224` RGB555 @ `59.1856 Hz`.
  - **Screen Scaling:** Aspect (Default) and Fullscreen modes.
  - **CRT Scanlines:** Adjustable scanline intensity (`Off`, `25%`, `50%`, `75%`).
- **MVS Hardware DIP Controls:**
  - **Test Menu (Soft DIP):** Enter the MVS system menu to configure game difficulty, lives, blood, and other soft DIP settings.
  - **Free Play:** Toggle hardware Free Play mode directly from the core menu.
- **Memory Architecture:**
  - Dual-chip **64 MiB SDRAM** for P/C/V/S ROMs.
  - Onboard **512 KiB SRAM** dedicated to Z80 M1 audio ROM.
- **Zero-Dependency ROM Converter:** Includes a standalone Windows batch tool (`convert_neogeo.bat`) requiring no Python installation, plus a cross-platform Python script (`darksoft2neo.py`).

---

## Installation

1. Download the latest release package (`yank.NeoGeo_v1.1.0.zip`).
2. Extract the `yank.NeoGeo` folder (containing `MvsCore-gamebub_rev4.bit`, `core.json`, `files.json`, and `settings.json`) into the cores directory on your Game Bub SD card.
3. Convert your Darksoft / MiSTer Neo Geo ROM folders to `.neo` format (see below) and copy them to your SD card.

---

## Controls

| Game Bub Button | Neo Geo Input |
| :--- | :--- |
| **D-Pad** | Joystick (Up / Down / Left / Right) |
| **Y** | Button A |
| **B** | Button B |
| **X** | Button C |
| **A** | Button D |
| **L** | Macro: A + B |
| **R** | Macro: C + D |
| **Select** | Coin 1 / Select |
| **Start** | Start |

---

## Adjusting Game Difficulty (MVS Soft DIP)

Neo Geo MVS stores difficulty and game options in **Soft DIP** rather than physical DIP switches:

1. Ensure **System Mode** is set to `MVS`.
2. Open the core settings menu and set **Test Menu (Soft DIP)** to `On (Reset to Enter)`.
3. Select **Reset** to boot into the MVS Hardware Test menu.
4. Choose **Setting up the Soft DIP** to adjust difficulty, lives, and game-specific options.
5. When finished, set **Test Menu (Soft DIP)** back to `Off` and select **Reset** to start the game.

---

## ROM Conversion (Darksoft to `.neo`)

### Windows (Standalone — No Python Required)
1. Copy `tools/convert_neogeo.bat` into your MiSTer / Darksoft Neo Geo games folder (the parent folder containing individual game subfolders).
2. **Double-click `convert_neogeo.bat`** to batch-convert all games into a `neo_out` subfolder.
   - *(You can also drag and drop a single Darksoft game folder onto `convert_neogeo.bat`.)*
   - *(Optional)* Place MiSTer's `romsets.xml` in the same folder to automatically embed special cartridge chip configurations (`MVSC` header).

### Linux / macOS (Python 3)
```bash
python3 tools/darksoft2neo.py <path_to_darksoft_folder> -o neo_out
```

### Memory Limit Note
Game Bub rev 4 has **64 MiB of physical SDRAM** (with M1 audio ROM offloaded to the onboard 512 KiB SRAM). Most Neo Geo titles—including *Metal Slug X*—fit comfortably within this limit. Titles exceeding 64 MiB (e.g., *Metal Slug 3/4/5*, *Garou: Mark of the Wolves*, *The King of Fighters 2000–2003*) cannot be loaded due to the physical SDRAM ceiling.

---

## Credits

- **Furrtek** — Original Neo Geo FPGA implementation
- **MiSTer FPGA Team** — Upstream Neo Geo core & `romsets.xml` database
- **Game Bub Framework** — Handheld platform & Chisel/Vivado build system
- **yank** — Game Bub rev 4 port, CRT scanlines, DIP/Test Menu integration, and ROM tooling
