# Recoding MapPit Survey Points Without Dialogs

How to change a survey point's code, MARK value and MARK visibility
programmatically — everything "Update Points…" (`TRUPDAPT`) does for those
fields, with no dialog. This capability is exposed three ways:

| Layer | Call |
|---|---|
| MCP tool (first-class) | `mappit match_point {name: "1", template: "3"}` |
| AutoLISP (via `system.execute_lisp`) | `(tr-cli-match-point "1" "3")` |
| Building blocks | `(tr-cli-point-info name)`, `(tr-cli-set-point-code name code)`, `(tr-cli-set-point-mark name value show)` |

Implementation: [tr_cli_layers.lsp](tr_cli_layers.lsp) (+ core in
[tr_cli_core.lsp](tr_cli_core.lsp)), auto-loaded into every drawing by
`C:\MapPit2025\USR\acaddoc.lsp`. The MCP tool lives on branch `mappit-points`
of `c:\Users\user\temp\autocad-mcp` (dispatcher: `lisp-code/mcp_dispatch.lsp`).

---

## 1. Anatomy of a MapPit point

A survey point is an AutoCAD block INSERT carrying xdata under regapp
**`PIT_PNT`**. That xdata — not the block — is the authoritative record:

```lisp
((PIT_PNT (1070 . 5220)                       ; point code   (int16!)
          (1071 . 0)                          ; monument mark code, [MARKS] table, 0 = unknown
          (1000 . "NAME MARK * * HEIGHT 1")   ; attribute-mapping string
          (1040 . 0.25)))                     ; symbol scale
```

- **1070 — the point code.** Signed 16-bit: codes above 32767 cannot be stored
  (the wrappers refuse them). The block name is *derived* from this: rebuilding
  the points database, or answering OK to "Update blocks to fit current codes
  system?", resyncs the BLOCK FROM THIS VALUE. Changing the block alone
  therefore does not stick — observed directly (point 34 reverted twice before
  the xdata was being written).
- **1071 — the monument type** (יתד עץ, מסמרת, …) keyed into the `[MARKS]`
  table at the bottom of `Hanit_Pcod.INI`; slides `MARK0…MARK15,MARK20` in
  `Hanit_mark.slb` preview them. Unrelated to the MARK *attribute*.
- **1000 — the attribute mapping.** ARX format string `'%s %s %s %s %s %d'`:
  `NAME_ATT MARK_ATT HEIGHTM HEIGHTC HEIGHT digit`. When `HEIGHTC_ATT = NONE`
  (every one of the 401 HANIT codes) the metre/centimetre pair collapses to
  `* *` and the single height tag moves to slot 5. The trailing digit tracks
  `FIXED_MARK` (ON = 1). The ARX looks this mapping up **by block name**
  (its error: `"Can't find att mapping for block name %s"`), so a point whose
  block changed MUST get a mapping consistent with the new block.
- **1040 — symbol scale** (matches `[PITRON] SYMB_SCALE` in `TR_CFG.INI`).

The code table chain: `TR_CFG.INI [GENERAL] SYSTEM` → system manifest
(`HANIT\MAPI_HANIT.INI`) → `[INI] PCOD` → `HANIT\INI\Hanit_Pcod.INI`, where
`[5220]` gives `SYMB_BLOCK = M5220_E`, `LAYER_NAME = M5220`, `SYMB_DESC =
שוחה כללית`, `FIXED_MARK = ON`. Section `[0]` at the top is the *default*
entry (a copy of `[1502]`) — reverse lookups must skip it.

## 2. The MARK attribute

Coded symbols carry a fixed Hebrew abbreviation in their **MARK** attribute
(e.g. a manhole's `ש.ב.`). Facts that matter:

- The value lives **per point**; its default comes from the target block's
  ATTDEF (verified live: `M5220_E`'s MARK ATTDEF default is byte-identical to
  what inserted points carry). HANIT's INI has no `MARK_TEXT` (legacy-only key).
- **Encoding**: legacy visual-order Hebrew — either CP1255 bytes (0xE0–0xFA)
  or the SHX glyph range (0x80–0x9A), reversed for RTL display. Treat it as
  **bytes, not text**: raw bytes >126 break the JSON transport (the
  dispatcher's escaper handles only `"` and `\`), and `mpc:safe` would mangle
  them to `?`. Hence the byte-list convention everywhere:
  values in as `'(234 229 235)` / `value_bytes: "234,229,235"`, reports out as
  `bytes=(234 229 235)`.
- **Visibility** is the ATTRIB's own DXF group 70 **bit 1** (1 = invisible).
  Per attribute, per insert. The vendor never touches `ATTMODE` (zero hits in
  all vendor LISP and ARX strings) — leave that sysvar alone (`1` = Normal is
  what makes per-attribute flags govern).

## 3. What the recode must write (the dual-write + mapping rule)

1. **Block + layer** — the visible half. Layer created from
   `Hanit_Proto.ini` if missing; block auto-loaded from the code system's
   `DWG_PATH` if not defined in the drawing.
2. **xdata 1070** — or the next DB operation reverts the block.
3. **xdata 1000** — copied verbatim from a same-block sibling point when one
   exists (exact truth), else derived from the INI
   (`NAME MARK * * HEIGHT <FIXED_MARK?1:0>`), else left with an explicit
   `map=UNCHANGED` warning.
4. **Attributes reconciled with the new block.** If the old and new blocks
   declare the same tags, the insert is retargeted **in place** (handle and
   xdata untouched). Otherwise it must be **rebuilt** — `-ATTSYNC` runs clean
   but does NOT add missing ATTRIBs (observed) — reproducing position,
   scale, rotation and normal, restoring survey values (NAME, HEIGHT),
   re-attaching the xdata by hand.
5. **MARK value + visibility** — copied byte-for-byte from the template point
   (inside LISP, so the bytes never cross the transport), visibility flag
   matched by clearing/setting bit 1 of group 70 and `entupd`-ing both the
   ATTRIB and the parent insert.

`tr-cli-match-point` does all five against a template point in one guarded,
single-undo-step pass. Worked example (live, `Drawing5.dwg`):

```
(tr-cli-match-point "1" "3")
OK match-point 1 -> like 3 code=1->5220 block=M1502_P->M5220_E desc=??
   method=rebuild map=[NAME MARK * * HEIGHT 1] mark=MARK
   bytes=(234 229 235) flag70=0 vis=yes xdcode=5220
```

Point 1 had code 1 — which does not even exist in the code table (`M1502_P`
was just the `[0]`-default shape) — and an empty, hidden-by-default MARK.
After: real 5220 manhole, MARK ש-label visible, NAME/HEIGHT/position intact.

## 4. Verifying a recode

```lisp
(tr-cli-point-info "1")
; OK point 1 block=M5220_E layer=M5220 at -5.481,3.631 code=5220
;   (xdata=5220 blockimplies=5220) map=[NAME MARK * * HEIGHT 1]
;   markcode=0 scale=0.25 mark[tag=MARK bytes=(234 229 235) flag70=0 vis=yes]
;   attribs[HEIGHT=<empty> NAME=1 MARK=??? DESC=<empty>]
```

Check: `xdata=` and `blockimplies=` agree; `map` matches a native point of
that code; MARK `bytes` equal the template's; `flag70` even (bit 1 clear);
`ATTMODE` is 1. Strongest test: rebuild the points database and confirm
nothing reverts — on a drawing **with a project directory**, arm the
Cancel-only dialog watcher first (see §6).

## 5. Dead ends — do not retry these

- **`TRUPDAPT` cannot be driven.** `TRA_UTL.LSP:1012` is
  `(defun c:trupdapt () (tra_runfun traupdpt_a nil))` — a zero-argument call,
  so `traupdpt_a` IS the dialog, not a headless twin. Same shape for most
  `*_a` "twins": a resolving ARX symbol proves nothing about headlessness.
- **No ARX entry point exists** for setting a code (`trsetpcod_a` etc. absent
  from the ~230-entry registered-command table), and no vendor LISP writes a
  MARK value or an ATTRIB group 70 anywhere.
- **`-ATTSYNC` will not add attributes** missing from an insert; rebuild instead.
- **Block-only changes revert** on the next database operation (§3).
- **Raw Hebrew breaks the transport** — byte lists only.
- **`trvizhn_a`** ("Viz On/Off") is all-or-nothing per selection and its value
  handler explicitly refuses the Symb branch — not usable for a single point's
  MARK.

## 6. Dialog hazards seen on this path (and the drill)

On a drawing **without** a project directory, `trbldpts_a` fails ugly:
alert (`AutoCAD Message: Can't find … !`) → **Config Ini File** save-dialog →
possibly `Exception in TRBLDPTS_A ARX Command` — and queued IPC calls
re-trigger them, so they *stack*. The drill, scripted in
`scratchpad\drain_dialogs.ps1`:

- `AutoCAD Message` and `Exception in …` boxes → **OK** (acknowledge-only).
- `Config Ini File` (or any file picker) → **Cancel**, never Save.
- `Mappit: Verify Action — Update blocks to fit current codes system?` →
  **Cancel** (OK sweeps every block in the drawing).
- Repeat until quiet; then verify `CMDECHO=1`, `CMDACTIVE=0` and re-check the
  point. The wrappers' guard restores state even through an ARX exception.

## 7. The `mappit` MCP tool

Committed on branch `mappit-points` (autocad-mcp). **The tool appears only
after the MCP server restarts** (`/mcp` → reconnect) — the dispatcher LISP was
already hot-reloaded and its four commands (`mappit-point-info`,
`mappit-set-point-code`, `mappit-set-point-mark`, `mappit-match-point`)
verified live end-to-end at the LISP layer.

```
mappit point_info      {name: "1"}
mappit set_point_code  {name: "1", code: 5220}
mappit set_point_mark  {name: "1", value_bytes: "234,229,235", show: 1}
mappit match_point     {name: "1", template: "3"}
```

The dispatcher lazy-loads the tr_cli library if a document somehow lacks it.
A git pull of autocad-mcp keeps these commits (they are committed, not loose
edits); the CustomScripts layer is independent of that repo entirely.
