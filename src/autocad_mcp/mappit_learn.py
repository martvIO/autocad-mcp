"""Learn MapPit point templates from finished drawings.

Reads drawings READ-ONLY through the live AutoCAD bridge and merges what it
finds into the knowledge base. Nothing is ever written to a sample drawing.

The extractor runs inside AutoCAD as LISP and returns one compact record per
point. It deliberately reports Hebrew attribute values as BYTE LISTS: raw
high bytes are invalid JSON over the bridge, and mpc:safe would flatten them
to '?', losing exactly the information we are trying to learn.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

# One drawing's worth of extraction, returned as a single line of ASCII.
# Format per point:  code|block|layer|mapping|markbytes|markvis|markcode|scale|tags
# Fields are separated by | and points by ~ so the whole payload stays a flat,
# transport-safe string that Python can split without a JSON parser in LISP.
EXTRACT_LISP = r"""
(defun trcli-mine-current ( / ss n i en d xd blk lay mp mb mv mc sc tags out e ad tag)
  (setq ss (ssget "x" (list (list -3 (list "PIT_PNT"))))
        n  (if ss (sslength ss) 0)
        i  0 out "")
  (while (< i n)
    (setq en  (ssname ss i)
          d   (entget en (list "PIT_PNT"))
          xd  (cdr (assoc -3 d))
          blk (cdr (assoc 2 d))
          lay (cdr (assoc 8 d))
          mp  "" mb "" mv "?" mc "" sc "" tags "")
    (if xd
      (progn
        (setq xd (cdr (car xd)))
        (if (assoc 1000 xd) (setq mp (cdr (assoc 1000 xd))))
        (if (assoc 1070 xd) (setq mc (itoa (cdr (assoc 1070 xd)))))
        (if (assoc 1071 xd) (setq sc (itoa (cdr (assoc 1071 xd)))))))
    ;; walk attributes: collect tags, and the MARK value as bytes
    (setq e (entnext en))
    (while (and e (/= (cdr (assoc 0 (setq ad (entget e)))) "SEQEND"))
      (if (= (cdr (assoc 0 ad)) "ATTRIB")
        (progn
          (setq tag (cdr (assoc 2 ad)))
          (setq tags (strcat tags (if (= tags "") "" ",") tag))
          (if (= tag (trcli-mark-tag mp))
            (progn
              (setq mb (trcli-bytes-csv (cdr (assoc 1 ad))))
              (setq mv (if (= 0 (logand (cdr (assoc 70 ad)) 1)) "1" "0"))))))
      (setq e (entnext e)))
    (setq out (strcat out (if (= out "") "" "~")
                      mc "|" blk "|" lay "|" mp "|" mb "|" mv "|" sc "|" tags))
    (setq i (1+ i)))
  (strcat "PTS " (itoa n) " " out))

;; mark tag = token 2 of the mapping string, else MARK
(defun trcli-mark-tag (m / p toks)
  (if (and m (/= m ""))
    (progn
      (setq toks nil p 1)
      (setq toks (trcli-split m " "))
      (if (and (cadr toks) (/= (cadr toks) "*")) (cadr toks) "MARK"))
    "MARK"))

(defun trcli-split (s ch / out cur i c)
  (setq out nil cur "" i 1)
  (while (<= i (strlen s))
    (setq c (substr s i 1))
    (if (= c ch)
      (progn (if (/= cur "") (setq out (cons cur out))) (setq cur ""))
      (setq cur (strcat cur c)))
    (setq i (1+ i)))
  (if (/= cur "") (setq out (cons cur out)))
  (reverse out))

(defun trcli-bytes-csv (s / i out)
  (setq out "" i 1)
  (if (= (type s) 'STR)
    (while (<= i (strlen s))
      (setq out (strcat out (if (> i 1) "," "") (itoa (ascii (substr s i 1))))
            i (1+ i))))
  out)
"""


def parse_extract(payload: str) -> list[dict]:
    """Turn the flat extractor payload into point dicts."""
    if not payload or not payload.startswith("PTS "):
        return []
    rest = payload[4:]
    parts = rest.split(" ", 1)
    if len(parts) < 2 or not parts[1].strip():
        return []
    points = []
    for rec in parts[1].split("~"):
        f = rec.split("|")
        if len(f) < 8:
            continue
        code, blk, lay, mp, mb, mv, mc, tags = f[:8]
        points.append({
            "code": code.strip() or None,
            "block": blk.strip() or None,
            "layer": lay.strip() or None,
            "map": mp.strip() or None,
            "mark_bytes": [int(b) for b in mb.split(",") if b.strip().isdigit()],
            "mark_visible": None if mv == "?" else (mv == "1"),
            "markcode": int(mc) if mc.strip().lstrip("-").isdigit() else None,
            "att_tags": [t for t in tags.split(",") if t],
        })
    return points


def list_drawings(folder: str | Path) -> list[Path]:
    p = Path(folder)
    if not p.exists():
        return []
    return sorted([f for f in p.rglob("*.dwg") if not f.name.startswith("~")])


def lisp_open_readonly(path: str) -> str:
    """LISP that opens a drawing read-only and makes it current.

    vla-Open (not (command "_.open")): AutoCAD refuses document-switching
    commands from inside a LISP context, silently doing nothing.
    """
    fwd = str(path).replace("\\", "/")
    return (
        '(progn (vl-load-com) '
        f'(setq r (vl-catch-all-apply \'vla-Open (list (vla-get-Documents (vlax-get-acad-object)) "{fwd}" :vlax-true))) '
        '(if (vl-catch-all-error-p r) (strcat "ERROR: " (vl-catch-all-error-message r)) "OK opened"))'
    )


def summarize_report(rep: dict) -> str:
    lines = [
        f"drawings read : {rep.get('drawings', 0)}",
        f"points seen   : {rep.get('points', 0)}",
        f"codes touched : {len(rep.get('codes', {}))}",
    ]
    if rep.get("new_names"):
        lines.append("new names     : " + ", ".join(rep["new_names"][:20]))
    if rep.get("anomalies"):
        uniq = sorted(set(rep["anomalies"]))
        lines.append(f"anomalies     : {len(uniq)}")
        lines.extend("  - " + a for a in uniq[:10])
    if rep.get("failed"):
        lines.append("failed        : " + ", ".join(rep["failed"][:10]))
    return "\n".join(lines)
