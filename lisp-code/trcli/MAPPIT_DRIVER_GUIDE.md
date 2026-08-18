# Driving MapPit 2025 / Pitron 2025 from Claude

How to run this AutoCAD add-on's commands through the `autocad-mcp` bridge without a
human dismissing dialog boxes. Read this before touching
[MAPPIT_COMMANDS.md](MAPPIT_COMMANDS.md), which is the per-command reference.

---

## 1. What MAPPIT2025 and PITRON2025 actually are

They are **not commands**. They are the titles of two pulldown menus defined in
`C:\MapPit2025\pit_sub.mnu`:

| Menu | Section | Scope |
|---|---|---|
| `[Pitron 2025]` | `***POP21` | Cadastre: parcel definition, topology, area correlation, gush/lot numbering, TZR & HANIT submission tables, L&A file import, ASCII output files |
| `[MapPit 2025]` | `***POP22` | Surveying: the points database, point import/export converters, VirtuLines, layer & layout tools, code systems, map sheets (gilyonot) |

Both menus are loaded together by the command `PITMENU` (English) or `HEBMENU`
(Hebrew) — see `C:\MapPit2025\TRA_ARX.LSP`. They share one engine: the ObjectARX
module `pit2013_x64.ARX`, which is what AutoCAD 2014 loads at startup, plus the
AutoLISP layer in `C:\MapPit2025\TRA_LSP\`.

So "use MAPPIT2025/PITRON2025" means: use the ~150 commands underneath those two
menus. That is what the catalog enumerates.

## 2. The domain, in one paragraph

This is Israeli cadastral surveying software. A **gush** is a cadastral block; a
**chelka** (lot/parcel) is a plot inside it. A **TZR** (tashrit) is a cadastral
survey plan; a **TABA** is a town-planning scheme. **HANIT** is the Survey of
Israel's digital submission standard. A **gilayon** is a map sheet. Field
measurements move around as `.SRV`, `.PNT`, `.YXZ` and `.LOT` text files. The
core workflow is: bring in measured points → connect them into coded boundary
lines → let the software work out which closed rings are parcels (**topology**) →
reconcile the computed areas against the officially registered areas
(**correlation**) → emit the tables and ASCII files the land registry wants.

## 3. Why dialogs are fatal here, and what was built

`system.execute_lisp` sends AutoLISP to AutoCAD and returns **the value of the last
expression**. It cannot read the AutoCAD command line. So:

- A modal dialog blocks the bridge until it times out, and leaves a dialog sitting
  on the user's screen that only a human can dismiss.
- An interactive prompt (`getpoint`, `ssget`, ...) does the same.
- Anything a command merely *prints* is invisible. Results must be **returned**.

Three new files in `C:\MapPit2025\CustomScripts\` solve this. They are additive —
nothing in the MapPit installation was modified:

| File | Contents |
|---|---|
| `tr_cli_core.lsp` | Engine: load guard, config snapshot/restore, selection-set builder, error trapping, results readback |
| `tr_cli_ddt.lsp` | The 11 dialog-free equivalents of the big option dialogs |
| `tr_cli_more.lsp` | The `tr_select_dlg` family, file imports, lot-block conversion, correlation calc |
| `tr_cli_layers.lsp` | Layer tools, point/lot lookup, annotation — commands blocked by a prompt rather than a dialog |
| `tr_cli_probe.lsp` | Tools to discover which ARX routines are safe to automate |
| `tr_cli_commands.lsp` | A named `tr-cli-*` wrapper for every remaining vendor command that is headless in the LISP layer (79), plus 32 quarantined behind `tr-cli-try-risky` |
| `tr_cli_selftest.lsp` | One-call verification: `(tr-cli-selftest)` read-only, `(tr-cli-selftest-write)` runs real operations |
| `verify_tr_cli.py` | Static check of all the above — parens, call arity, and whether every vendor routine referenced actually exists. No AutoCAD needed |

Plus `C:\MapPit2025\USR\acaddoc.lsp`, which loads all of it into every drawing.

### Checking it works

```lisp
(tr-cli-selftest)
```

Returns one line: `OK pass=11 fail=0 skip=0 | sanitize=PASS lengthcap=PASS ...`.
It verifies the properties that matter and cannot be checked from outside
AutoCAD — that returned strings really are JSON-safe, that `seltype` 3 is
refused, that an expression is rejected where a function name is required, and
that a config snapshot/restore round-trips exactly. It touches no geometry, no
files and no settings, so it is safe on a live drawing.

`(tr-cli-selftest-write)` additionally runs add-points, parcel definition,
correlation and export for real — **scrap drawings only**.

Verified live on AutoCAD 2014 (12/12 passing) against a HANIT-coded survey
drawing. What that run actually exercised, beyond the self-test: `pitron` 4, 5
and 6 (add points, parcel definition, areas correlation) all completing and
restoring state; `trbldpts_a` via `tr-cli-run`; the layer tools, with
`layer-to-layer` moving an exact known entity count and moving it back;
`layer-show-one` freezing 42 layers down to 2 and the **stock** `TRRESTL`
restoring all 42 — confirming the snapshot integration; and `find-lot` returning
real ITM coordinates for known parcels and `NOT-FOUND` for an absent one.

Two defects were found this way and fixed. The nested-undo stall above, and a
subtler one: guards written as `(or (check-a) (check-b))` returned `T` instead of
the error message, because **AutoLISP's `or` is a pure boolean** — unlike Common
Lisp it does not return the first non-nil value. Callers then got
`bad argument type: stringp T`. Static analysis cannot see either; only running
it can. The self-test now checks the second one permanently.

### The pattern they replace

Every stock dialog command in `TRA_LSP\TRA_DDT.LSP` and `TRA_LSP\tr_taba.lsp` has
the same shape:

```
load the .DCL  ->  dialog collects settings  ->  write settings into the ARX config
   (trapcf_a / trwrtcf_a)  ->  build a selection set (tra_ddt_ss)
   ->  call (pitron <n> <ss>)  ->  modal "Errors & Notes" dialog listing
       tr_nts.trs and tr_errs.trs
```

The wrappers keep every step except the two dialogs. The dialog's fields become
the function's **arguments**; the Errors & Notes dialog becomes the **return
value**.

## 4. Session setup

Run these in order, once per AutoCAD session.

**a. Confirm the bridge is talking to AutoCAD 2014**, not another release —
`AUTOCAD_MCP_WINDOW_MATCH` selects the target window and two AutoCAD versions are
installed side by side. `system.status` reports the connection.

**b. Nothing to load — it is automatic.** `C:\MapPit2025\USR\acaddoc.lsp` loads
the MCP dispatcher and all six wrapper modules into **every** drawing. It prints
`MapPit automation: 7/7 modules loaded.` on the command line when a drawing opens.

That file is per-document by necessity: AutoLISP namespaces are per-document, so
a function loaded in one drawing does not exist in the next. It lives in `USR`
because that folder is first on AutoCAD's support search path *and* already in
`TRUSTEDPATHS` — with `SECURELOAD = 1`, a startup file in an untrusted folder
raises a security dialog on every drawing open. It also adds `CustomScripts` and
the `autocad-mcp` folder to `TRUSTEDPATHS` so the loads themselves stay silent.
Every step is error-trapped: a missing or broken file cannot stop a drawing from
opening, it only prints a note.

Caveat: `USR` is inside the MapPit install, so a MapPit **reinstall may remove
it**. If automation silently stops working, check that file still exists.

To load by hand anyway (a session that started before this was set up):

```lisp
(load "C:/Users/user/temp/autocad-mcp/lisp-code/mcp_dispatch.lsp")   ; at the AutoCAD command line
(load "C:/MapPit2025/CustomScripts/tr_cli_core.lsp")                 ; then these via execute_lisp
(load "C:/MapPit2025/CustomScripts/tr_cli_ddt.lsp")
(load "C:/MapPit2025/CustomScripts/tr_cli_more.lsp")
(load "C:/MapPit2025/CustomScripts/tr_cli_layers.lsp")
```

Each returns a marker string, e.g. `"tr_cli_ddt 1.1 loaded"`. All are idempotent.

**c. Check the environment:**

```lisp
(tr-cli-status)
```

Returns something like
`OK tr-cli=1.0 dwg=MAP_DEMO.dwg acadver=19.1s OK basedir=C:\...\map_demo_bdir ddt-wrappers=loaded`,
or an `ERROR:` explaining what is missing.

If `basedir` reports an error, MapPit has no project directory for this drawing.
That must be fixed by a human running `TRBASEDIR` once — and it matters more
than it looks:

- Auto Topology crashes without one. The stock command opens the base-directory
  dialog first for exactly that reason.
- **The resolver itself will hang the bridge.** `trfulp_a`, which every wrapper
  uses to find `tr_nts.trs`, does not merely resolve paths — with no project
  directory configured the ARX opens a modal *Choose Base Directory* folder
  picker. That would block on the very first call.

So the library refuses to call `trfulp_a` until it has evidence a project
directory exists: a folder named `<drawing-name-lowercased>_bdir` beside the
drawing, which is MapPit's convention (`MAP_DEMO.dwg` → `map_demo_bdir`). If
your project directory lives somewhere non-standard that check cannot see it,
and you know one is set, lift the guard for the session:

```lisp
(tr-cli-allow-basedir-probe)
```

Only do that when you are confident a base directory really is configured —
otherwise you are opting back into the folder picker.

## 5. Calling convention

Every `tr-cli-*` function returns **one line** of 7-bit ASCII, beginning `OK` or
`ERROR:`, and ending with the notes and errors MapPit produced:

```
OK parcel-definition pitron=5 entities=ALL NOTES[...] ERRORS[empty]
```

Line breaks inside file content are rendered as ` | `. Hebrew text becomes `?` —
the transport is JSON and the dispatcher's escaper does not handle non-ASCII or
control characters, so sanitising is what keeps a call from silently timing out.

### The `seltype` argument

Mirrors the "Work with Entities..." radio group in the dialogs:

| Value | Meaning | Usable headless |
|---|---|---|
| `1` | **All** — the ARX walks the whole drawing (the selection set is `nil` by design) | yes |
| `2` | **Visible** — only entities on currently visible layers | yes |
| `3` | **Select** — interactive pick | **no** — rejected with an error; it would hang the bridge |

### Other shared arguments

- **`lcode`** — the parcelation layers code. `""` means no code filter (what the
  vendor stores when the "Only with code" toggle is off). `nil` means *leave the
  current configuration alone*. That `nil` = "don't change" rule applies to every
  optional setting.
- **`chkpts`** — `1` enables "check for missing points", `0` disables, `nil` leaves it.
  One exception, worth knowing before you pass `1`: in `tr-cli-linarc` the same
  config slot is relabelled by its dialog as **"Erase lines & arcs without
  points"** (`TRA_DDT.DCL:28`). Same argument, destructive meaning. Pass `0`
  there unless you actually want that deletion.
- **`doins`** — whether to run the drawing-insert step. In the stock UI it runs
  after you click OK on the Errors & Notes dialog.
  - `T` — always.
  - `nil` — never. Compute, read the errors, draw later via
    `tr-cli-insert-points` and friends.
  - `"auto"` — only if the pass reported notes or errors. This is what the
    vendor actually does: its gate is `(if (= (tr_ne_dialog) 1) ...)`, and
    `tr_ne_dialog` returns `nil` on a silent pass, so nothing gets drawn.
    Use `"auto"` when you want stock behaviour exactly.

### The 11 replaced commands

| Wrapper | Replaces | Dialog |
|---|---|---|
| `(tr-cli-points lcode seltype doins)` | `tr_points` | Add POINTS |
| `(tr-cli-linarc lcode seltype chkpts breakl replace doins)` | `tr_linarc` | Modify LINES and ARCS |
| `(tr-cli-parc lcode seltype chkpts)` | `tr_parc` | PARCELS DEFINITION |
| `(tr-cli-topo lcode seltype chkpts lotstart lotsuffix)` | `tr_topo` | Auto Topology |
| `(tr-cli-corbuild steps seltype chkpts)` | `tr_cor_build` | AREAS CORRELATION |
| `(tr-cli-setgush gushcode seltype chkpts)` | `tr_set_gush` | SET BLOCK(GUSH) TO LOTS |
| `(tr-cli-parts tabacode seltype chkpts)` | `tr_parts` | PARCELS X TABA LOTS |
| `(tr-cli-plan plancode seltype chkpts)` | `tr_plan` | SINGLE PLAN ANALYSIS |
| `(tr-cli-plans lastplancode seltype chkpts)` | `tr_plans` | MULTY PLANS ANALYSIS |
| `(tr-cli-outfiles formats seltype)` | `TRoutFILES` | OUTPUT ASCII FILES |
| `(tr-cli-get-errors)` | `tr_ne_dialog` | Errors & Notes |

Worked examples:

```lisp
; Define parcels from all coded boundary lines in the drawing
(tr-cli-parc "" 1 1)

; Auto topology, numbering new lots from 100, only on visible layers
(tr-cli-topo "" 2 1 100 "")

; Areas correlation, 3 steps (the vendor default)
(tr-cli-corbuild 3 1 1)

; Convert raw lines and arcs into MapPit objects, erasing the originals.
; Replace mode requires seltype 2 -- see the note below.
(tr-cli-linarc "" 2 0 0 1 "auto")

; Export point files, then find out where they landed
(tr-cli-outfiles '("PNT" "YXZ") 1)
```

### Coverage

Measured against every `(defun c:...)` in the MapPit LISP tree, excluding the
AutoCAD stock files MapPit ships copies of (`acad*.lsp`, `acadr*.lsp` — `ai_selall`,
`ddgrips`, `ddselect` are not MapPit commands):

| Class | Total | Reachable |
|---|---|---|
| No dialog in the LISP layer | 299 | **298** |
| File picker (`getfiled`) | 7 | **7** — via `tr-cli-with-file` |
| DCL dialog | 34 | **34** — 11 rebuilt with arguments, 23 bypassed |
| Command-line prompts | 30 | 1 |
| **Total** | **370** | **340 (92%)** |

The 29 remaining are command-line **prompts**, not dialogs — `getpoint`,
`getstring`, `entsel`. They ask in the command line rather than in a window, so
they already meet "no dialog"; they are simply not unattended, because each needs
its answers supplied per command. `c:epol`, `c:tr_pschg`,
`c:tr_image_helmrt_trans` and `c:tranamelots` are the substantial ones.

**Four vendor commands are dead** and cannot be wrapped by anyone: `c:trgall`,
`c:trgerr`, `c:trghigh` and `c:trdrawpoly_cdcd` call `trgall_a`, `trgerr_a`,
`trghigh_a` and `trdpoly_cdcd`, none of which exist in the shipped ARX (confirmed
by runtime probe). `c:trgerr` has a pure-LISP body that still works, and
`tr-cli-insert-errors` uses it.

### The rest of the commands

Beyond the 11 replaced dialogs, every vendor command defined as
`(defun c:NAME () (tra_runfun NAME_a nil))` — no dialog in the LISP layer — has a
named wrapper in `tr_cli_commands.lsp`, keeping the vendor name verbatim:

```lisp
(tr-cli-trbldpts)     ; Rebuild database      -> c:trbldpts
(tr-cli-trgushon)     ; Show gush numbers     -> c:trgushon
(tr-cli-trpflat)      ; Flatten lines         -> c:trpflat
(tr-cli-trvizdef)     ; Attribute viz default -> c:trvizdef
```

32 more are **quarantined**, because that same shape is exactly how
`c:trupdapt` hides a dialog. They are reachable only with explicit confirmation:

```lisp
(tr-cli-risky-list)              ; what is quarantined, and why
(tr-cli-try-risky "trsnp" nil)   ; explains the risk and refuses
(tr-cli-try-risky "trsnp" T)     ; runs it anyway
```

For any other vendor routine, `tr-cli-run` gives the same error
readback:

```lisp
(tr-cli-run "trbldpts_a")               ; no arguments
(tr-cli-run-args "trgfro_a" '(nil nil)) ; with arguments
```

It takes a **bare function name**, never an expression — `(read "(trapt)")`
produces a list, and evaluating a list would *call* the command and open its
dialog. Passing an expression is rejected.

### Driving prompt-based commands (no user, no dialogs)

Prompts come from two layers, and each has its own scripted-answer runner:

```lisp
; ARX-side prompts (acedGetPoint/acedGetString) read the COMMAND INPUT STREAM:
(tr-cli-command '("_trqdist" (-5.481 3.631) (0.715 5.730)))

; LISP-side prompts ((getpoint)/(getstring)/(getint)/entsel...) cannot be fed
; from (command ...) -- so the functions are shimmed for one call, same trick
; as the getfiled shim:
(tr-cli-with-inputs "c:epol" '((1.0 2.0) "In"))
```

Both run inside the full safety bracket. If a command asks for **more** input
than was scripted, the bracket cancels the remainder — `tr-cli-command`
reports `INCOMPLETE(ran out of input; remainder cancelled)` — and the bridge
never hangs. `tr-cli-with-inputs` hands out one queue to the whole `get*`
family in order (points, numbers, strings; entity for `entsel` as a handle
string `"H:1F4"`); when the queue empties every shim returns nil, which is
exactly the Enter/Esc the vendor's own cancel handling expects. The shims are
fixed at the arity that dominates the vendor code (one argument); minority
arities fail *inside the trap* as an ERROR string, never a hang. Verified
live: a synthetic getpoint/getstring/getint command captured scripted answers
exactly, and `_trqdist` consumed scripted points with clean cancellation.

Each PROMPTS row in [MAPPIT_COMMANDS.md](MAPPIT_COMMANDS.md) lists the
command's prompts in order — that is the script to feed it.

### Coverage: what "all the commands" means in practice

With the named wrappers (`tr_cli_commands.lsp` + `tr_cli_ddt.lsp` +
`tr_cli_more.lsp` + `tr_cli_layers.lsp` = **322 public `tr-cli-*` functions**)
plus the four generic runners (`tr-cli-run`, `tr-cli-command`,
`tr-cli-with-inputs`, `tr-cli-with-file`), every catalog class is handled:

| Catalog status | Route |
|---|---|
| NONE, WRAPPED | named `tr-cli-*` wrapper |
| PROMPTS | `tr-cli-command` (ARX prompts) / `tr-cli-with-inputs` (LISP prompts), script from the catalog row |
| FILE-PICKER | `tr-cli-with-file` — the `getfiled` shim |
| DCL-DIALOG (prompt-first, e.g. `trcoords`) | `tr-cli-command` — never answer the `Dialog` keyword |
| EXTERNAL-APP | runs headlessly in AutoCAD; opens Notepad/Word outside it |
| UNKNOWN | probe first (`tr-cli-probe-exists`), then one of the above |
| ARX-DIALOG | **cannot** be made dialog-free from LISP (compiled MFC/DCL-in-ARX). Documented do-not-invoke; functional equivalents built where the need is real — Update Points' recode/MARK fields are `tr-cli-set-point-code` / `tr-cli-set-point-mark` / `tr-cli-match-point` |
| dead vendor commands (`trgall`, `trgerr`, `trghigh`, `trdrawpoly_cdcd`) | call ARX routines absent from the shipped module — nothing can run them |

### Survey points: recode, MARK value, MARK visibility

Full documentation: [MAPPIT_POINT_RECODING.md](MAPPIT_POINT_RECODING.md) —
point anatomy (xdata 1070/1071/1000/1040), the mapping-string grammar, the
Hebrew byte-list convention, and the dialog-hazard drill.

```lisp
(tr-cli-point-info "1")                          ; full report incl. mark bytes + visibility
(tr-cli-match-point "1" "3")                     ; make point 1 like point 3 (code, mapping, MARK, visibility)
(tr-cli-set-point-mark "1" '(234 229 235) 1)     ; MARK value as byte codes; 1=show, 0=hide, nil=leave
```

These are also first-class MCP operations on the `mappit` tool
(`point_info` / `set_point_code` / `set_point_mark` / `match_point`) after the
server is reconnected — committed on branch `mappit-points` of autocad-mcp.

### Changing a survey point's code

"Update Points…" (`TRUPDAPT`) is the stock way to change a point's Symb Code,
and it cannot be automated — see the probe results above.

**Where the code actually lives: PIT_PNT xdata, group 1070.**

```
M4804_E -> (1070 . 4804)     M5145_E -> (1070 . 5145)
M1502_P -> (1070 . 0)        <- 0 is the DEFAULT code, whose block is M1502_P.
                                That is what the [0] section at the top of
                                Hanit_Pcod.INI is for -- it is not a duplicate
                                of [1502], it is the unclassified-point entry.
```

That value is authoritative and the block name is downstream of it. Rebuilding
the points database — or answering **OK** to "Update blocks to fit current codes
system?" — makes MapPit **resync the block from the xdata**. So changing the
block alone does not stick: the next database operation silently undoes it.
This was observed twice on a real point before the xdata was being written.

Recoding therefore means changing **both**: the block (what you see) and the
xdata code (what MapPit believes):

```lisp
(tr-cli-point-info "34")            ; block, layer, code, attributes
(tr-cli-set-point-code "34" 2801)   ; 2801 = עץ, tree
```

`tr-cli-set-point-code` resolves the code through
`TR_CFG.INI → [GENERAL] SYSTEM → [INI] PCOD` to a block and layer, loads the
symbol from the code system's `DWG_PATH` if the drawing lacks it, creates the
target layer with the colour and linetype from the prototype table, and then
either

- **retargets in place** when both blocks declare the same attributes — keeps the
  entity handle and its `PIT_PNT` xdata; or
- **rebuilds** when they differ, reproducing position, scale, rotation and normal,
  restoring the survey values, and re-attaching the xdata by hand.

The rebuild path is not optional. A tree (2801) declares `TYPE`, `DIAMETER`,
`TOP_DIAMETER` and `OH` that a height point (1502) does not, so a bare block swap
leaves an insert carrying fewer attributes than its definition declares — not
what a freshly placed symbol looks like. `-ATTSYNC` is the documented cure and
runs without error here, but it does **not** add the missing attributes, so the
insert has to be replaced.

The `PIT_PNT` xdata is what makes the block a MapPit point rather than a block
that merely looks like one; losing it drops the point out of MapPit silently.
The return value reports `xdata=kept` and `xdcode=<n>` so you can see both that
it survived and that the code was actually written.

**Verify by rebuilding, not by reading back.** Reading the entity straight after
the change proves nothing — the block is already right at that moment, and the
revert only happens later. The real test is to run the operation that resyncs:

```lisp
(tr-cli-trbldpts)                 ; rebuild the points database
(tr-cli-point-info "34")          ; code, xdata and blockimplies must all agree
```

`blockimplies` is the code the block name maps back to. When it matches `xdata`,
the point is internally consistent and will survive further database work.

### One refused combination

`tr-cli-linarc` will not run `replace` with `seltype 1`. The stock command
reaches its erase through `tra_filt_ss`, which is `(command "_.select" ss "")` —
and with `seltype 1` the selection set is `nil`, so the stock command feeds
`nil` into a live SELECT: it erases nothing and can leave the command line
wedged. Substituting "everything in the drawing" there would erase every line
and arc across frozen layers and all layouts, so the wrapper refuses and tells
you to use `seltype 2` instead.

## 5b. The wider families — `tr_cli_more.lsp`

Beyond the 11 big option dialogs, two patterns block most of the rest of the
menus. Both are removable, and `tr_cli_more.lsp` removes them.

### The `tr_select_dlg` family

About 30 commands are written as `(tra_runsel 'FUNC f1 f2 flag)`
([TRA_UTL.LSP:209](C:/MapPit2025/TRA_LSP/TRA_UTL.LSP#L209)). That calls
`tr_select_dlg`, a DCL dialog whose entire job is to ask *All / Visible /
Select*. Its "All" answer is literally `(eval (list fun nil nil))`
([TRA_SELD.LSP:22,40](C:/MapPit2025/TRA_LSP/TRA_SELD.LSP#L22)). So the headless
form of any of them is `(FUNC nil nil)`:

```lisp
(tr-cli-select-run "trtcnv_a")      ; generic — any routine in the family
```

Named wrappers exist for the ones the menus expose: `tr-cli-conv-txt`,
`tr-cli-conv-pit`, `tr-cli-conv-med`, `tr-cli-conv-esd`,
`tr-cli-points-to-blocks`, `tr-cli-lot-number-text`, `tr-cli-purge-areas`,
`tr-cli-purge-fronts`, `tr-cli-purge-arcd`, `tr-cli-points-heights`,
`tr-cli-point-names`, `tr-cli-draw-polylines`.

One menu item in this family has no wrapper: **Insert heights** (`c:trghigh`).
It calls `trghigh_a`, and no `TRGHIGH` symbol exists in `pit2013_x64.ARX` or in
any LISP source — the stock command is dead code in the shipped product, so
there is nothing to wrap.

### Supplying what the prompt would have asked for

`tra_lot_imprt` ([TRA_UTL.LSP:154](C:/MapPit2025/TRA_LSP/TRA_UTL.LSP#L154)) is
just `(getfiled ...)` followed by `(pitron <code> <fullpath>)`. Hand it the path
and the picker is gone:

```lisp
(tr-cli-import "ARE" "C:/jobs/1234/areas.are")   ; also DEF, LOT, DIGI
(tr-cli-import-srv)                              ; SRV takes no path
```

Same idea for the rest:

```lisp
(tr-cli-lot2tr "MED" "ARE*")   ; convert rival-package lot blocks; nil = default name
(tr-cli-tmp2fnl 0)             ; 0 = temporary -> final lot numbers, 1 = the reverse
(tr-cli-corcalc)               ; re-run correlation without rebuilding the database
(tr-cli-dwg-change "PNT")      ; update the drawing from a points file
```

## 5c. Commands blocked by a prompt, not a dialog — `tr_cli_layers.lsp`

A third family never had a dialog at all. They are shaped like:

```lisp
(setq lay (tr_getlayer ...))   ; ARX: prompts on the command line
...do perfectly headless work with lay...
```

The prompt is the whole problem. Pass the value in and it is gone:

```lisp
(tr-cli-layer-delete "TR_POLY*")            ; erase everything on a layer
(tr-cli-layer-set-current "BASIS_0-")
(tr-cli-layer-freeze "NUMLOT_1-")
(tr-cli-layer-show-one "GUSH_0-")           ; freeze all, thaw one
(tr-cli-layer-show-few '("BASIS_0-" "NUMLOT_0-"))
(tr-cli-layer-set-to "NEWLAYER" '((8 . "OLDLAYER")))
(tr-cli-layer-to-layer "OLDLAYER" "NEWLAYER")

(tr-cli-find-point "1024")                  ; -> coordinates
(tr-cli-find-lot "17" "TR_LOT")             ; "C1603" for the HANIT system
(tr-cli-measure '(100.0 200.0) '(150.0 240.0))
(tr-cli-annotate 1672 '(1000.0 2000.0) 2.5 0.0 "text")
```

The visibility commands take the same layer-state snapshot the stock ones take,
so the stock **Restore layers** (`TRRESTL`) still undoes them. `tr-cli-annotate`
takes rotation in **radians**, and its code must exist as a section in the
*active* annotation ini — which differs between the HANIT and legacy code
systems, so a code that works under one may not under the other.

The lookups deliberately do **not** pan the view the way the stock commands do;
they return the coordinates instead. Pan with the result if you want that.

## 5d. Everything else — `MAPPIT_HEADLESS_CALLS.md`

[MAPPIT_HEADLESS_CALLS.md](MAPPIT_HEADLESS_CALLS.md) holds the derived headless
call for every remaining command whose blocker was a value collector — 51 of
them, each with parameters, side effects, evidence, and a confidence rating.
Where a named wrapper exists the entry points at it; where one does not, the raw
expression is there to use directly (inside `mpc:with-guard`).

It also lists the 9 that were derived and then **failed** verification — cases
where removing the picker is not enough because something further in still
prompts. `Read LOT` is the one to know about: supplying the path does remove its
file dialog, but `pitron 9` then asks *"Working clockwize.. ? y/n"* through
`acedGetString` before it even opens the file. `tr-cli-import` refuses `"LOT"`
for that reason.

## 6. Commands that still cannot be automated

Some dialogs are compiled into the ARX (`trapt` "Insert Points...", `trupdapt`,
`trsect`, `trlcods`, `trecods`, `pitconf`, `trsnp`, `TREDITGROUP`, `trmapview`,
`trbasedir`). They cannot be bypassed from AutoLISP and are marked **ARX-DIALOG**
in the catalog — **do not invoke them**; the call will hang and leave a dialog on
the user's screen.

Some have headless twins with an `_a` suffix that take their settings as
arguments — the menu itself calls `(trapt_a 1)` that way. `tr_cli_probe.lsp` finds
which ones exist:

```lisp
(tr-cli-probe-all)          ; safe: reports existence only, invokes nothing
```

### Probe results (run against AutoCAD 2014, `pit2013_x64.ARX`)

**Present** — every Tier A and Tier B candidate resolved, plus four routines
whose names suggest they are twins of the unbypassable dialogs above:

| Routine | Twin of | Meaning |
|---|---|---|
| `traupdpt_a` | `trupdapt` — Update Points… | note the spelling: `trupdapt_a` is **absent**, `traupdpt_a` is present |
| `trsect_a` | `trsect` — DB Sectors… | |
| `trlcod_a` | `trlcods` — Lay codes… | the plural `trlcods_a` is absent |
| `trecod_a` | `trecods` — Ent codes… | likewise |

⚠️ **`traupdpt_a` is NOT a headless twin — it is the dialog itself.** Confirmed
by reading `TRA_UTL.LSP:1012`:

```lisp
(defun c:trupdapt () (tra_runfun traupdpt_a nil))
```

`tra_runfun` calls `(func)` with **zero arguments**, so there is no settings
argument to pass and nothing for the routine to do except open its dialog.
Calling `(traupdpt_a)` hangs the bridge exactly as `TRUPDAPT` does. Treat the
other three the same way until one is actually invoked and observed: the same
`(tra_runfun <name>_a nil)` shape covers most of them, and a resolving symbol
proves only that the name exists.

Also present: `trmapview_a`, `trchbd_a`, `TRraznizav_A`, `TRRNZRESTORE_A`,
`TR_SHOWLOTTREE_A`, `TR_SHOWTAZARUI_A`, `TRRUNDTM_A`, `TRCREATEPROFILE_A`.

**Absent** — `trupdapt_a`, `trbasedir_a`, `pitconf_a`, `trsnp_a`,
`TREDITGROUP_A`, `trlcods_a`, `trecods_a`, `trgall_a`, `trgerr_a`. The last two
confirm empirically what the ARX symbol table showed: the vendor's own
`c:trgall` and `c:trgerr` call routines that do not exist.

**Existence is not headlessness.** A symbol being registered only means the name
resolves — the routine may *be* the dialog. `trapt_a` is known headless because
the menu calls `(trapt_a 1)` directly; the four above have no such proof. Until
one is invoked and observed, treat it as unproven.

Invoking an unproven candidate is the one genuinely risky operation here. Do it
one at a time, with a short IPC timeout so a block reports quickly, on scrap data,
and only when someone can see the AutoCAD window.

## 7. Timeouts and recovery

The bridge default is 10 s (`AUTOCAD_MCP_IPC_TIMEOUT`, max 300). Rebuilding the
points database, topology and correlation over a real drawing can exceed that.
Raise the timeout for those calls.

**A timeout is not proof of failure** — and in practice it usually is not one.
Real MapPit passes routinely take longer than 10 s; the operation completes, only
the answer is lost. So every wrapper writes its result to `C:\temp\tr_cli_last.txt`
before returning. After a timeout, fetch it:

```lisp
(tr-cli-last)      ; returns instantly, even for an operation that took a minute
```

Observed exactly that: `(tr-cli-points "" 1 nil)` timed out, and `(tr-cli-last)`
returned `OK add-points pitron=4 entities=ALL post=skipped NOTES[empty] ERRORS[empty]`.
**Always check `tr-cli-last` before re-running anything that modifies the
drawing** — re-running a completed operation is how you get duplicate geometry.

After a timeout the dispatcher sends two ESC keystrokes on the next call, which
clears a pending prompt but *not* a modal dialog. Those ESCs can also cancel a
still-running ARX pass, so if a call times out, check whether AutoCAD is actually
idle before firing the next one.

### Faults the wrappers cannot trap

Every call into vendor code is wrapped in `vl-catch-all-apply`, which catches
**LISP** errors. It does not catch a fault raised inside the ARX itself.
`trfulp_a` was observed raising `Exception in TRFULP_A ARX Command`
(`C0000027`) on a drawing whose `<dwgname>_bdir` folder existed but was empty —
an uninitialised project. The ARX pops its own modal dialog, the bridge blocks,
and because each queued call re-triggers it, the dialogs **stack**: dismiss one
and the next appears. Clear them all before continuing.

The guard now requires the base-directory folder to be non-empty, not merely to
exist, which is what distinguishes a real project from a folder something
happened to create. If a call times out and AutoCAD is idle, check for a dialog.

### Commands that prompt only sometimes

This is the single most important thing to understand before running anything
unattended.

`trbldpts_a` (Rebuild database) is catalogued as headless and ran clean several
times — then popped a modal **"Mappit: Verify Action — Update blocks to fit
current codes system ?"** (OK / Cancel). `c:trptsnum` (Pts Counter), an
unrelated command, raises the *same* dialog on the same drawing.

So the prompt is not a property of the command. It is a property of the
**drawing**: once its blocks stop matching the active code system, any routine
that reads or rebuilds the points database can raise it. A command observed
headless on one drawing proves nothing about another.

There is no LISP-side way to pre-answer it — the prompt lives in the ARX.
Answering matters: **OK sweeps every point block in the drawing** to match the
code system, which is rarely what an automated caller intends; **Cancel** does
only what was asked.

Practical rule: on a drawing known to be consistent, these run clean. On an
unknown drawing, run the first points-database command with a short timeout and
someone watching. When a call times out and AutoCAD is idle, check for a dialog
before assuming the operation was merely slow.

### Why the wrappers replace the vendor's undo mark

`TRsetERROR` opens its undo group with `(command "_.undo" "_mark")`. That is fine
when a MapPit command is the running command — but over the bridge our code runs
nested inside `(c:mcp-dispatch)`, and a nested `_.undo` **stalls**: the call never
returns, so the dispatcher never writes a result and every such call died as a
timeout. This was the single cause of every write-path failure during testing.

So for the duration of a guarded call the wrappers swap `TRsetERROR`,
`TRsetERRORsnp`, `TRunsetERROR` and `TRunsetERRORsnp` for command-line-free
equivalents, and group the undo with ActiveX `StartUndoMark`/`EndUndoMark`
instead — which returns instantly and still gives you one-step undo. The
originals are restored afterwards. The family is shimmed rather than just our own
calls because vendor commands call `TRsetERROR` internally too (`c:trgerr` does),
and those nested calls would hang just the same.

## 8. Safety properties of the wrappers

Every call runs inside a bracket that restores all of this on **every** exit
path, including a vendor crash mid-run:

- **Your config is not disturbed.** The dialogs persist their settings into the
  shared MapPit configuration (`TR_CFG.INI` in the install folder). Each call
  snapshots the six affected slots (`STR 1`, `STR 3`, `SPC 12`, `SPC 13`,
  `SPC 14`, `SPC 23`), applies its arguments, and writes the originals back —
  every slot, including ones that read back empty. (Skipping those would leave
  the automation's value in the file permanently, so that a dialog you open by
  hand next week is silently pre-filled with settings you never chose.)
- **Your system variables are not disturbed.** `TRsetERROR` sets `CMDECHO`,
  `BLIPMODE` and `LIMCHECK` to 0, and the vendor's `TRunsetERROR` only restores
  them if `*error*` was non-nil on entry — which it never is in an automation
  session. So the wrappers save and restore those three themselves. Without
  that, the first automated call of a session would leave AutoCAD with command
  echo off and no obvious cause.
- **`*error*` and `tr_old_err` are restored**, so a run cannot leave a stale
  handler behind, nor leave the vendor's re-entry sentinel set (which would make
  every later MapPit command skip its own state save).
- **The command line is left idle.** If a `(command ...)` inside a wrapper died
  between tokens, the prompt would stay open and every subsequent bridge call
  would time out. The bracket cancels anything pending. It also refuses to start
  if a command is already active rather than typing into it.
- **Errors come back as text.** Every call into vendor or ARX code is trapped.
  A failure returns `ERROR: ...` instead of unwinding.
- **Layer codes are validated** the way the dialogs validate them — A–Z and 0–9
  only — so automation cannot persist a code the UI could never produce.
- **Undo works.** `TRsetERROR` / `TRunsetERROR` are called exactly as the stock
  commands call them, which sets an undo mark.
- **Previous results are archived, not destroyed.** `tr_nts.trs` and
  `tr_errs.trs` are cleared before each run so the readback describes that run
  only — but they are first copied to `tr_olnts.trs` / `tr_olerr.trs`, exactly
  as the stock Errors & Notes dialog does. Notes you have not read yet survive.
- **Returns are length-capped.** An unbounded payload would freeze AutoCAD's UI
  thread in the JSON escaper for longer than any timeout.

## 9. Where things live

| Path | What |
|---|---|
| `C:\MapPit2025\pit_sub.mnu` | Menu source; POP21 = Pitron, POP22 = MapPit |
| `C:\MapPit2025\TRA_LSP\TRA_DDT.LSP` | The DCL dialog commands being replaced |
| `C:\MapPit2025\TRA_LSP\tr_taba.lsp` | TABA-side dialog commands |
| `C:\MapPit2025\TRA_LSP\TRA_TOOL.LSP` | `tra_open` / `trfulp_a` project-path resolution |
| `C:\MapPit2025\tra_dcl\*.dcl` | Dialog layouts — what each dialog collects |
| `C:\MapPit2025\pit2013_x64.ARX` | The engine AutoCAD 2014 loads |
| project `*_bdir\` folder | Where `tr_nts.trs`, `tr_errs.trs` and all output files land |
