"""Convert the desktop app's bundled ArduPilot parameter descriptions (flightdeck/assets/*.pdef.xml.gz)
into compact gzipped JSON for the mobile app (assets/params/<firmware key>.json.gz).

Run:  python3 tool/gen_param_meta.py
"""
import gzip
import json
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT.parent / "flightdeck" / "assets"
DST = ROOT / "assets" / "params"
FILES = {"copter": "ArduCopter.apm.pdef.xml.gz", "plane": "ArduPlane.apm.pdef.xml.gz",
         "rover": "Rover.apm.pdef.xml.gz", "sub": "ArduSub.apm.pdef.xml.gz"}


def parse(path):
    meta = {}
    with gzip.open(path) as fh:
        for _, el in ET.iterparse(fh, events=("end",)):
            if el.tag != "param":
                continue
            name = el.get("name", "").split(":")[-1]
            if name in meta:
                el.clear()
                continue
            d = {}
            if el.get("humanName"):
                d["h"] = el.get("humanName")
            if el.get("documentation"):
                d["d"] = el.get("documentation")
            for fld in el.findall("field"):
                if fld.get("name") == "Units" and fld.text:
                    d["u"] = fld.text
                elif fld.get("name") == "Range" and fld.text:
                    d["r"] = fld.text
                elif fld.get("name") == "Increment" and fld.text:
                    d["i"] = fld.text
                elif fld.get("name") == "RebootRequired" and (fld.text or "").lower() == "true":
                    d["rb"] = 1
            vals = el.find("values")
            if vals is not None:
                v = {}
                for x in vals.findall("value"):
                    try:
                        code = float(x.get("code"))
                    except (TypeError, ValueError):
                        continue
                    v[str(int(code)) if code == int(code) else str(code)] = x.text or ""
                if v:
                    d["v"] = v
            bits = el.find("bitmask")
            if bits is not None:
                b = {}
                for x in bits:
                    try:
                        b[str(int(x.get("code")))] = (x.text or "").strip()
                    except (TypeError, ValueError):
                        pass
                if b:
                    d["b"] = b
            meta[name] = d
            el.clear()
    return meta


DST.mkdir(parents=True, exist_ok=True)
for key, fn in FILES.items():
    meta = parse(SRC / fn)
    out = DST / f"{key}.json.gz"
    out.write_bytes(gzip.compress(json.dumps(meta, separators=(",", ":")).encode(), 9))
    print(f"{out.name}: {len(meta)} params, {out.stat().st_size // 1024} KB")
