#!/usr/bin/env python3
import argparse, struct, sys
from pathlib import Path
import xml.etree.ElementTree as ET

MAX_SDRAM_PAYLOAD = 62 * 1024 * 1024  # 64 MiB total minus BIOS/SFIX/S1/alignment

def load_xml_cfg(xml_path: Path):
    cfg_map = {}
    if not xml_path or not xml_path.exists():
        return cfg_map
    try:
        root = ET.parse(xml_path).getroot()
        for rs in root.findall(".//romset"):
            names = [n.strip().lower() for n in rs.attrib.get("name", "").split(",") if n.strip()]
            pcm = int(rs.attrib.get("pcm", "1"))
            ct0 = int(rs.attrib.get("ct0", "0"))
            link = int(rs.attrib.get("link", "0"))
            sma = int(rs.attrib.get("sma", "0"))
            pvc = int(rs.attrib.get("pvc", "0"))
            cmc = int(rs.attrib.get("cmc", "0"))
            rom_wait = int(rs.attrib.get("rom_wait", "0"))
            p_wait = int(rs.attrib.get("p_wait", "0"))
            cart_chip = 1 if ct0 else (2 if link else 0)
            cart_pchip = 2 if pvc else (sma & 7)
            cfg = (
                ((p_wait & 3) << 29)
                | ((rom_wait & 1) << 28)
                | ((cmc & 3) << 26)
                | ((cart_chip & 3) << 24)
                | ((pcm & 1) << 23)
                | ((cart_pchip & 7) << 20)
            )
            for n in names:
                cfg_map[n] = {
                    "cfg": cfg,
                    "altname": rs.attrib.get("altname", n),
                    "vromb_offset": int(rs.attrib.get("vromb_offset", "0"), 0),
                }
    except Exception as e:
        print(f"[WARN] Failed to parse {xml_path}: {e}")
    return cfg_map

def find_ci(folder: Path, target: str):
    t = target.lower()
    for p in folder.iterdir():
        if p.is_file() and p.name.lower() == t:
            return p
    return None

def pack_one(folder: Path, out_dir: Path, xml_map: dict):
    p_file = find_ci(folder, "prom")
    c_file = find_ci(folder, "crom0")
    if not p_file or not c_file:
        return False

    s_file = find_ci(folder, "srom")
    m_file = find_ci(folder, "m1rom")
    v1_file = find_ci(folder, "vroma0")
    v2_file = find_ci(folder, "vromb0")

    p_data = p_file.read_bytes()
    s_data = s_file.read_bytes() if s_file else b""
    m_data = m_file.read_bytes() if m_file else b""
    v1_data = v1_file.read_bytes() if v1_file else b""
    v2_data = v2_file.read_bytes() if v2_file else b""
    c_data = c_file.read_bytes()

    key = folder.name.lower()
    meta = xml_map.get(key)
    if meta and meta["vromb_offset"] > 0 and not v2_data and len(v1_data) > meta["vromb_offset"]:
        off = meta["vromb_offset"]
        v2_data = v1_data[off:]
        v1_data = v1_data[:off]

    sdram_used = max(len(p_data), 0x100000) + len(c_data) + len(v1_data) + len(v2_data)
    status = "OK" if sdram_used <= MAX_SDRAM_PAYLOAD else "OVER_64MB"

    header = bytearray(0x1000)
    header[0:4] = b"NEO\x01"
    struct.pack_into("<6I", header, 4, len(p_data), len(s_data), len(m_data), len(v1_data), len(v2_data), len(c_data))
    title = (meta["altname"] if meta else folder.name).encode("ascii", "ignore")[:32]
    header[0x2C:0x2C + len(title)] = title

    if meta:
        header[0x7C:0x80] = b"MVSC"
        struct.pack_into("<I", header, 0x80, meta["cfg"])

    out_path = out_dir / f"{folder.name}.neo"
    out_dir.mkdir(parents=True, exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(header)
        f.write(p_data)
        f.write(s_data)
        f.write(m_data)
        f.write(v1_data)
        f.write(v2_data)
        f.write(c_data)

    total_mb = (0x1000 + len(p_data) + len(s_data) + len(m_data) + len(v1_data) + len(v2_data) + len(c_data)) / (1024 * 1024)
    print(f"[{status:9s}] {out_path.name:20s} | Total {total_mb:5.2f} MB (P={len(p_data)//1024}K S={len(s_data)//1024}K M1={len(m_data)//1024}K V1={len(v1_data)//1024}K V2={len(v2_data)//1024}K C={len(c_data)//1024}K)")
    return True

def main():
    ap = argparse.ArgumentParser(description="Convert Darksoft Neo Geo folders to Game Bub .neo files")
    ap.add_argument("input", help="Darksoft game folder or parent NEOGEO directory")
    ap.add_argument("-o", "--output", default="neo_out", help="Output directory for .neo files")
    ap.add_argument("--xml", help="Optional MiSTer romsets.xml for special cart chip config")
    args = ap.parse_args()

    src = Path(args.input)
    out = Path(args.output)
    xml_path = Path(args.xml) if args.xml else (src / "romsets.xml" if (src / "romsets.xml").exists() else None)
    xml_map = load_xml_cfg(xml_path)

    if find_ci(src, "prom"):
        pack_one(src, out, xml_map)
    else:
        count = 0
        for child in sorted(src.iterdir()):
            if child.is_dir() and pack_one(child, out, xml_map):
                count += 1
        print(f"Done: converted {count} game(s) into {out}")

if __name__ == "__main__":
    main()
