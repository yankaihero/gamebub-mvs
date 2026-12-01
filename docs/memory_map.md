# Game Bub Rev4 Neo Geo MVS Memory & Clock Map

## 1. Clocks (MMCM from 50 MHz)
- VCO: 960.0 MHz (MULT_F=19.200, DIVCLK=1)
- clk_96m: 96.000 MHz (SDRAM / sdram_mux / MVS 4x)
- clk_sdram: 96.000 MHz (-90 deg phase shift)
- clk_48m: 48.000 MHz (clk_sys / FX68K / T80 / LSPC2 / YM2610)
- clk_192m: 192.000 MHz (SPI)

## 2. Dual-Chip 64 MiB SDRAM (addr[25] -> sdram_cs[1:0], 9-bit col / 13-bit row / 2-bit bank)
| Region | Byte Range | Size | Notes |
| :--- | :--- | :--- | :--- |
| System BIOS (MVS/UniBIOS) | 0x0000000 - 0x001FFFF | 128 KiB | Loaded from BIOS slot |
| System SFIX | 0x0020000 - 0x003FFFF | 128 KiB | Loaded from BIOS slot |
| Cart S1 ROM | 0x0080000 - 0x00FFFFF | up to 512 KiB | Fixed layer tiles |
| Cart P1 + P2 ROM | 0x0100000 - dynamic | up to 9 MiB | P1 first 1 MiB, P2 bankswitched |
| Cart C-ROM (Sprites) | CROM_BASE (1 MiB aligned) | up to ~50 MiB | 4-word burst read (64-bit) |
| Cart V1 + V2 ROM (ADPCM) | V1_BASE / V2_BASE | up to 16 MiB | Replaces MiSTer ddram.sv |

## 3. Onboard 512 KiB Async SRAM (SramV0, 16-bit bus)
- Cart M1 ROM (Z80 Audio Program): 0x00000 - 0x7FFFF (up to 512 KiB, zero-wait to 4 MHz Z80)

## 4. XC7A100T Internal BRAM (~286 KiB)
- 68K Work RAM (64 KiB), MVS Backup RAM (64 KiB), VRAM (68 KiB), Palette (16 KiB), 000-LO ROM (64 KiB), Memcard (8 KiB), Z80 RAM (2 KiB)
