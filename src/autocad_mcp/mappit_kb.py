"""MapPit knowledge base: point-code templates and Hebrew name resolution.

WHY THIS EXISTS
    To answer "turn point 1 into a כוך" you need three things the drawing
    itself does not tell you: which numeric code כוך is, what a correct point
    of that code looks like (block, layer, xdata mapping string, MARK bytes
    and visibility), and what the office actually calls it.

    Two sources feed it:

      1. The code table shipped with MapPit (Hanit_Pcod.INI) -- authoritative
         for all ~400 codes, available with no drawings at all, but it only
         knows the vendor's own description and never the MARK text.
      2. Finished drawings -- the office's real exemplars. These carry the
         actual xdata, the MARK value as really used, its visibility, and
         vocabulary (כוך is a MARK value, not an INI description).

    Drawings win where they disagree: the INI says what is possible, the
    drawings say what this office does.

ENCODING
    MapPit stores Hebrew in two legacy 8-bit encodings:
      * CP1255       -- INI SYMB_DESC, and attribute values in drawings.
      * SHX glyph    -- 0x80..0x9A = alef..tav, used by LGND_DESC/MARK_TEXT.

    Direction is NOT uniform, which is the trap here. Verified byte-for-byte:
    INI SYMB_DESC is stored in LOGICAL order ([5220] reads שוחה כללית as-is),
    while MARK values inside drawings are stored VISUALLY, right-to-left
    ((234 229 235) = ך ו כ, i.e. כוך only after reversing). Reversing the
    wrong one yields a mirrored string that silently fails every lookup, so
    decode_hebrew() takes the direction explicitly rather than guessing.

    Everything is decoded to real Unicode here and stored as UTF-8 JSON, so
    the KB is greppable and diffable. Byte lists are preserved alongside the
    text because that is what has to be written back into a drawing.
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

# --- encodings --------------------------------------------------------------

# 0x80..0x9A -> alef..tav in MapPit's SHX font encoding.
_SHX_HEBREW = "אבגדהוזחטיךכלםמןנסעףפץצקרשת"


def decode_shx(raw: bytes) -> str:
    out = []
    for b in raw:
        if 0x80 <= b <= 0x9A:
            out.append(_SHX_HEBREW[b - 0x80])
        else:
            out.append(chr(b))
    return "".join(out)


def decode_cp1255(raw: bytes) -> str:
    try:
        return raw.decode("cp1255")
    except (UnicodeDecodeError, LookupError):
        return raw.decode("latin-1", "replace")


def _has_hebrew(s: str) -> bool:
    return any("֐" <= c <= "׿" for c in s)


def decode_hebrew(raw: bytes, visual: bool = True) -> str:
    """Best-effort decode of a MapPit Hebrew byte string to logical order.

    Tries CP1255 then the SHX glyph range, preferring whichever actually
    yields Hebrew letters.

    `visual` says whether the SOURCE is stored right-to-left, and MapPit is
    not consistent about this -- verified byte-for-byte against real data:

      * INI SYMB_DESC is LOGICAL      -> visual=False
        [5220] decodes directly to שוחה כללית.
      * Drawing MARK values are VISUAL -> visual=True
        (234 229 235) = ך ו כ, which reads כוך only after reversal.

    Reversing the wrong one silently produces a mirrored string that then
    fails every name lookup, so callers must pass this deliberately.
    """
    if isinstance(raw, str):
        raw = raw.encode("latin-1", "replace")
    cands = [decode_cp1255(raw), decode_shx(raw)]
    best = next((c for c in cands if _has_hebrew(c)), cands[0])
    best = best.strip()
    return best[::-1] if (visual and _has_hebrew(best)) else best


def bytes_of(s: str | list[int] | None) -> list[int]:
    if s is None:
        return []
    if isinstance(s, list):
        return [int(b) for b in s]
    return list(s.encode("latin-1", "replace"))


# --- INI parsing ------------------------------------------------------------

_SECTION_RE = re.compile(rb"^\s*\[([^\]]+)\]")
_KEY_RE = re.compile(rb"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$")


def parse_ini_sections(path: str | Path) -> dict[str, dict[str, bytes]]:
    """Parse a MapPit INI bytewise.

    Bytewise on purpose: these files mix encodings, and Python's text mode
    treats byte 0x85 (the letter vav) as a line break, which silently corrupts
    every section containing it.
    """
    out: dict[str, dict[str, bytes]] = {}
    cur: dict[str, bytes] | None = None
    with open(path, "rb") as fh:
        for raw in fh.read().split(b"\n"):
            raw = raw.rstrip(b"\r")
            if not raw.strip() or raw.lstrip().startswith(b";"):
                continue
            m = _SECTION_RE.match(raw)
            if m:
                cur = {}
                out[m.group(1).decode("latin-1").strip()] = cur
                continue
            if cur is None:
                continue
            m = _KEY_RE.match(raw)
            if m:
                cur[m.group(1).decode("latin-1").upper()] = m.group(2)
    return out


def resolve_code_table(mappit_root: str | Path) -> Path | None:
    """TR_CFG.INI [GENERAL] SYSTEM -> manifest [INI] PCOD -> the point table."""
    root = Path(mappit_root)
    cfg = root / "TR_CFG.INI"
    if not cfg.exists():
        return None
    system = parse_ini_sections(cfg).get("GENERAL", {}).get("SYSTEM")
    if not system:
        return None
    sys_path = Path(system.decode("latin-1").strip())
    if not sys_path.is_absolute():
        sys_path = root / sys_path
    if not sys_path.exists():
        return None
    pcod = parse_ini_sections(sys_path).get("INI", {}).get("PCOD")
    if not pcod:
        return None
    p = Path(pcod.decode("latin-1").strip())
    if not p.is_absolute():
        p = root / p
    return p if p.exists() else None


def build_baseline(mappit_root: str | Path) -> dict:
    """One KB entry per code in the active point-code table.

    Section [0] is skipped: it is the table's DEFAULT entry (a verbatim copy of
    [1502]), not a real code -- taking it would make every default-shaped point
    report as code 0.
    """
    table = resolve_code_table(mappit_root)
    if not table:
        return {}
    codes: dict[str, dict] = {}
    for sec, keys in parse_ini_sections(table).items():
        if sec == "0" or not sec.isdigit():
            continue
        blk = keys.get("SYMB_BLOCK")
        if not blk:
            continue
        # INI descriptions are stored in logical order -- do not reverse.
        desc = decode_hebrew(keys.get("SYMB_DESC", b""), visual=False)
        name_att = (keys.get("NAME_ATT") or b"NAME").decode("latin-1").strip()
        mark_att = (keys.get("MARK_ATT") or b"MARK").decode("latin-1").strip()
        hm = (keys.get("HEIGHTM_ATT") or b"HEIGHT").decode("latin-1").strip()
        hc = (keys.get("HEIGHTC_ATT") or b"NONE").decode("latin-1").strip()
        fixed = (keys.get("FIXED_MARK") or b"").decode("latin-1").strip().upper()
        # Only the HEIGHTC=NONE form is verified; anything else is left to the
        # drawings rather than guessed at.
        mapping = (
            f"{name_att} {mark_att} * * {hm} {1 if fixed == 'ON' else 0}"
            if hc.upper() == "NONE"
            else None
        )
        codes[sec] = {
            "desc": desc,
            "names": [desc] if desc else [],
            "block": blk.decode("latin-1").strip(),
            "layer": (keys.get("LAYER_NAME") or b"").decode("latin-1").strip(),
            "map": mapping,
            "mark_bytes": [],
            "mark_visible": None,
            "fixed_mark": fixed == "ON",
            "seen": 0,
            "sources": ["ini"],
        }
    return codes


# --- KB object --------------------------------------------------------------

DEFAULT_KB_PATH = Path(__file__).resolve().parents[2] / "lisp-code" / "trcli" / "knowledge" / "mappit_kb.json"


class KnowledgeBase:
    def __init__(self, path: str | Path = DEFAULT_KB_PATH):
        self.path = Path(path)
        self.data: dict = {"codes": {}, "meta": {}}
        if self.path.exists():
            try:
                self.data = json.loads(self.path.read_text(encoding="utf-8"))
            except (json.JSONDecodeError, OSError):
                pass
        self.data.setdefault("codes", {})
        self.data.setdefault("meta", {})

    # -- persistence
    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text(
            json.dumps(self.data, ensure_ascii=False, indent=1, sort_keys=True),
            encoding="utf-8",
        )

    @property
    def codes(self) -> dict:
        return self.data["codes"]

    # -- building
    def seed_from_ini(self, mappit_root: str | Path) -> int:
        """Add INI-derived entries. Never overwrites drawing-learned fields."""
        base = build_baseline(mappit_root)
        added = 0
        for code, entry in base.items():
            cur = self.codes.get(code)
            if not cur:
                self.codes[code] = entry
                added += 1
            else:
                for k in ("desc", "block", "layer", "fixed_mark"):
                    cur.setdefault(k, entry[k])
                if not cur.get("map"):
                    cur["map"] = entry["map"]
                for n in entry["names"]:
                    if n and n not in cur["names"]:
                        cur["names"].append(n)
                if "ini" not in cur["sources"]:
                    cur["sources"].append("ini")
        self.data["meta"]["ini_codes"] = len(base)
        return added

    def learn_points(self, points: list[dict]) -> dict:
        """Merge points extracted from one drawing.

        Each point: {code, block, layer, map, mark_bytes, mark_visible,
                     markcode, scale, att_tags}. The most frequently seen
                     exemplar per code wins.
        """
        report = {"points": len(points), "codes": {}, "new_names": [], "anomalies": []}
        for p in points:
            code = str(p.get("code"))
            if not code or code == "None":
                continue
            entry = self.codes.setdefault(
                code,
                {"desc": "", "names": [], "block": p.get("block", ""),
                 "layer": p.get("layer", ""), "map": None, "mark_bytes": [],
                 "mark_visible": None, "fixed_mark": None, "seen": 0,
                 "sources": []},
            )
            if not entry.get("desc") and code not in ("0",):
                report["anomalies"].append(
                    f"code {code} seen in a drawing but absent from the code table"
                )
            entry["seen"] = entry.get("seen", 0) + 1
            report["codes"][code] = report["codes"].get(code, 0) + 1
            if "drawings" not in entry["sources"]:
                entry["sources"].append("drawings")
            # Drawings win over the INI for the physical template.
            for field, key in (("block", "block"), ("layer", "layer"), ("map", "map")):
                if p.get(key):
                    entry[field] = p[key]
            mb = bytes_of(p.get("mark_bytes"))
            if mb:
                entry["mark_bytes"] = mb
                # MARK values are stored visually (RTL) -- reverse them.
                name = decode_hebrew(bytes(b & 0xFF for b in mb), visual=True)
                if name and name not in entry["names"]:
                    entry["names"].append(name)
                    report["new_names"].append(f"{code}={name}")
            if p.get("mark_visible") is not None:
                entry["mark_visible"] = bool(p["mark_visible"])
            for k in ("markcode", "scale"):
                if p.get(k) is not None:
                    entry[k] = p[k]
            if p.get("att_tags"):
                entry["att_tags"] = p["att_tags"]
        return report

    # -- querying
    def resolve(self, kind: str) -> list[tuple[str, dict]]:
        """Resolve a Hebrew name / description / numeric code to candidates.

        Exact name match first; only if nothing matches exactly do we fall back
        to substring, so 'שוחה כללית' cannot be shadowed by a longer name that
        merely contains it.
        """
        kind = (kind or "").strip()
        if not kind:
            return []
        if kind.isdigit() and kind in self.codes:
            return [(kind, self.codes[kind])]
        exact, partial = [], []
        for code, e in self.codes.items():
            names = [n for n in ([e.get("desc")] + list(e.get("names", []))) if n]
            if any(kind == n for n in names):
                exact.append((code, e))
            elif any(kind in n or n in kind for n in names):
                partial.append((code, e))
        hits = exact or partial
        return sorted(hits, key=lambda ce: -ce[1].get("seen", 0))

    def add_alias(self, code: str, alias: str) -> bool:
        e = self.codes.get(str(code))
        if not e or not alias:
            return False
        if alias not in e["names"]:
            e["names"].append(alias)
            return True
        return False

    def template(self, code: str) -> dict | None:
        e = self.codes.get(str(code))
        if not e:
            return None
        return {
            "code": int(code),
            "block": e.get("block"),
            "layer": e.get("layer"),
            "map": e.get("map"),
            "mark_bytes": e.get("mark_bytes") or [],
            "mark_visible": e.get("mark_visible"),
            "desc": e.get("desc"),
            "seen": e.get("seen", 0),
            "sources": e.get("sources", []),
        }

    def summary(self) -> dict:
        codes = self.codes
        return {
            "codes": len(codes),
            "from_drawings": sum(1 for e in codes.values() if "drawings" in e.get("sources", [])),
            "with_mark": sum(1 for e in codes.values() if e.get("mark_bytes")),
            "names": sum(len(e.get("names", [])) for e in codes.values()),
            "points_seen": sum(e.get("seen", 0) for e in codes.values()),
            "drawings_learned": self.data["meta"].get("drawings", 0),
        }
