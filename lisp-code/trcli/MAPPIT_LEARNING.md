# Learning MapPit point types from old drawings

The goal, in the user's words: *"turn point 1 into a כוך"* — and have that work
in **any** drawing, including one that contains no כוך to copy from.

That needs knowledge the drawing itself does not carry: which numeric code כוך
is, what a correct point of that code looks like (block, layer, xdata mapping,
MARK value and visibility), and what this office actually calls things.

---

## The knowledge base

`knowledge/mappit_kb.json` — committed, travels with the repo. Keys are
`SYSTEM:code`, e.g. `HANIT:5220`, `TRA_SYS:270`.

```json
"TRA_SYS:270": {
  "system": "TRA_SYS", "code": 270,
  "desc": "כוך",  "names": ["כוך"],
  "block": "TRP0270", "layer": "2WATER_PT",
  "map": "NAME MARK HIGHTM HIGHTC HIGHTM 1",
  "mark_bytes": [138, 133, 139], "mark_visible": true,
  "seen": 1, "sources": ["ini", "drawings"]
}
```

Two sources, and they answer different questions:

- **The shipped code tables** say what is *possible*. All six installed systems
  are seeded (926 codes) — not just the active one, because the office's older
  drawings are built on the legacy system while current ones are HANIT.
- **Finished drawings** say what this office actually *does*: the real xdata,
  the MARK text as really written, whether it is shown, and vocabulary that
  exists nowhere in any INI.

**Drawings win** where they disagree. A verified example: code 259's table
entry reads ברז כיבוי אש (fire hydrant), but every drawn instance is labelled
שעון מים (water meter). Only the drawings know that.

## Why the system matters

MapPit ships six parallel code systems, and the same number means different
things in each. Learning matches a mined point to its system by **block name**
rather than assuming the active one — `TRP0670` is legacy, `M2801_E` is HANIT.
Their mapping strings differ too: legacy uses the 5-slot
`NAME MARK HIGHTM HIGHTC HIGHTM 1`, HANIT collapses to `NAME MARK * * HEIGHT 1`.

## Hebrew: two encodings, two directions

The single biggest trap.

|  | Encoding | Direction |
|---|---|---|
| INI `SYMB_DESC` | CP1255 | **logical** — reads correctly as-is |
| Drawing MARK (HANIT) | CP1255 | **visual** — `(234 229 235)` = ך ו כ → **כוך** reversed |
| Drawing MARK (legacy) | SHX glyphs `0x80..0x9A` | **visual** — `(138 133 139)` = ך ו כ → **כוך** |

Reversing the wrong one yields a mirrored string that silently fails every
lookup, so `decode_hebrew()` takes the direction explicitly instead of
guessing. Byte lists are kept alongside the decoded text, because bytes are
what must be written back into a drawing — and because raw high bytes are
invalid JSON over the bridge.

---

## Using it

```
trcli kb                                   # what is known
trcli kb   {kind: "כוך"}                   # resolve a name -> candidates + template
trcli learn {folder: "C:\\samples", limit: 50}
trcli make_point {name: "1", kind: "כוך"}  # apply the learned template
```

`make_point` resolves the name, then applies the template with
`tr-cli-apply-template`: block and layer come from the code table (so a stale
KB can never point a code at the wrong block), while the KB supplies what the
INI cannot know — the exact mapping string and the MARK as this office writes
it. Ambiguous names return the candidate list rather than guessing; answering
with `alias` teaches the KB that word permanently.

Ranking is by office practice: exemplars **seen in real drawings** first, then
the active code system, then the rest.

### Mining is read-only

Drawings are opened read-only via the live bridge, points extracted with
`ssget`/`entget`, and closed without saving. Nothing is ever written to a
sample. Values come back as byte lists, never raw Hebrew.

---

## The road to learning unattended

1. **Manual, reviewed** *(where we are)* — you point `trcli learn` at a folder,
   read the report (codes seen, new names, conflicts, anomalies), and the KB
   is committed to git so every change is diffable and revertible.
2. **Scheduled** — a routine re-runs `learn` on a watched folder. Worth doing
   once the reports stop surprising you.
3. **Whole archive** — mine the full project share off-hours. If the live
   bridge becomes the bottleneck, `accoreconsole.exe` (present on this machine)
   opens drawings headlessly and can run several at once.
4. **Anomaly reporting** — the learner already flags points whose code is in no
   table. Turn that into a review pass over new drawings: *"point 1 carries
   code 1, which does not exist; nearest office practice is 5220."* That is
   exactly the miscoding found in this project.
5. **Command-behaviour replay** — run catalog `UNKNOWN` commands against
   throwaway copies and record what each does, auto-filling the reference.

Each step is a strict superset of the one before, and each is only worth taking
once its predecessor's output has stopped being surprising.
