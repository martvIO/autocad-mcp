;;; ==========================================================================
;;; tr_cli_core.lsp -- Dialog-free driver core for MapPit 2025 / Pitron 2025
;;; ==========================================================================
;;;
;;; PURPOSE
;;;   Lets an automation client (Claude via the autocad-mcp `execute_lisp`
;;;   bridge) run MapPit/Pitron operations with NO dialog boxes and NO
;;;   interactive prompts, and get the results back as a plain return value.
;;;
;;; WHY THIS EXISTS
;;;   The stock commands (c:tr_points, c:tr_parc, ...) in TRA_LSP\TRA_DDT.LSP
;;;   and TRA_LSP\tr_taba.lsp all follow the same shape:
;;;       load DCL -> dialog collects settings -> write settings to the ARX
;;;       config -> build a selection set -> call (pitron <n> <ss>) -> show a
;;;       modal "Errors & Notes" dialog listing tr_nts.trs / tr_errs.trs.
;;;   Every one of those dialogs blocks the IPC bridge until a human clicks.
;;;   This file reproduces the non-dialog half of that shape.
;;;
;;; TWO HARD CONSTRAINTS FROM THE BRIDGE (do not "simplify" these away)
;;;   1. The result is transported as JSON, and the dispatcher's escaper
;;;      (mcp-escape-string in mcp_dispatch.lsp) escapes ONLY " and \ .
;;;      A raw newline/tab in a returned string produces invalid JSON, the
;;;      Python side never parses it, and the call dies as a TIMEOUT.
;;;      => Everything returned from here is single-line 7-bit ASCII, and
;;;         length-capped. See mpc:safe.
;;;   2. Any modal dialog or pending command prompt hangs the dispatcher.
;;;      => Nothing here may call tralert_a, alert, getfiled, tra_chk_loaded
;;;         (it alerts + exits), tra_load_dlg, tr_ne_dialog or tredit.
;;;
;;; WHAT THIS FILE GUARANTEES
;;;   Every public function returns a STRING beginning "OK" or "ERROR:", and
;;;   on every exit path -- including a vendor crash mid-run -- restores:
;;;     the MapPit config, *error*, tr_old_err, TRsel_T, tra_ss,
;;;     CMDECHO / BLIPMODE / LIMCHECK, and an idle command line.
;;;   The vendor's own TRsetERROR/TRunsetERROR pair does NOT restore those
;;;   sysvars when *error* was nil on entry (see TRA_UTLS.LSP:114-178), which
;;;   is why the bracket below saves them separately -- otherwise the first
;;;   automated call of a session would leave the user's AutoCAD with echo off.
;;;
;;; CONVENTIONS
;;;   mpc:*    internal helper        tr-cli-*  public entry point
;;;   An argument of nil means "leave the current setting alone".
;;;
;;; Loaded on demand. The only vendor file this can modify is the shared
;;; MapPit config (TR_CFG.INI), which is snapshotted and restored per call.
;;; Requires: MapPit ARX + TRA_LSP already loaded (the normal startup chain).
;;; ==========================================================================

(vl-load-com)

(setq *TR-CLI-VERSION* "1.1")

;;; Caps. The dispatcher's escaper and mpc:safe both walk strings a character
;;; at a time, so an unbounded payload freezes AutoCAD's UI thread for longer
;;; than any timeout. Nothing returned from here may exceed these.
(setq *MPC-MAX-LINE*   400)     ; per source line
(setq *MPC-MAX-FIELD* 1200)     ; per notes/errors block

;;; --------------------------------------------------------------------------
;;; String hygiene
;;; --------------------------------------------------------------------------

;;; Make any value safe to hand back through the JSON bridge: single line,
;;; printable 7-bit ASCII, length-capped. Hebrew (CP862/1255) bytes in vendor
;;; output become "?" -- they cannot survive the transport and are not worth
;;; a hang. Accumulates in chunks so it stays roughly linear.
(defun mpc:safe-n (s maxlen / i n c code chunk parts out)
  (if (null s) (setq s ""))
  (if (/= (type s) 'STR) (setq s (vl-princ-to-string s)))
  (if (> (strlen s) maxlen) (setq s (strcat (substr s 1 maxlen) "~")))
  (setq i 1 n (strlen s) chunk "" parts nil)
  (while (<= i n)
    (setq c    (substr s i 1)
          code (ascii c)
          chunk (cond
                  ((or (= code 10) (= code 13)) (strcat chunk " | "))
                  ((< code 32)                  (strcat chunk " "))
                  ((> code 126)                 (strcat chunk "?"))
                  (t                            (strcat chunk c)))
          i    (1+ i))
    (if (> (strlen chunk) 120) (setq parts (cons chunk parts) chunk "")))
  (setq parts (cons chunk parts) out "")
  (foreach p (reverse parts) (setq out (strcat out p)))
  out)

(defun mpc:safe (s) (mpc:safe-n s *MPC-MAX-LINE*))

(defun mpc:join (lst sep / out)
  (setq out "")
  (foreach s lst
    (if (and s (/= s ""))
      (setq out (if (= out "") s (strcat out sep s)))))
  out)

(defun mpc:num (n) (mpc:safe-n (vl-princ-to-string n) 40))

;;; --------------------------------------------------------------------------
;;; Load guard -- the no-dialog replacement for tra_chk_loaded
;;; --------------------------------------------------------------------------
;;; The vendor version pops an alert box and calls (exit); both are fatal to
;;; the bridge. Referencing an undefined symbol in AutoLISP is safe (nil), so
;;; (type <sym>) is a clean existence probe.
;;; Everything the wrappers actually call is checked, so a half-loaded install
;;; fails up front instead of part-way through a run.

(setq *MPC-REQUIRED*
  '("tragcf_a" "trapcf_a" "trwrtcf_a" "pitron" "trfulp_a"
    "tra_ddt_ss" "tr_selviz" "TRsetERROR" "TRunsetERROR" "TRsetCONSTANTS"))

;;; Returns nil when everything needed is present, else an "ERROR: ..." string.
(defun mpc:arx-check ( / missing sym)
  (setq missing nil)
  (foreach nm *MPC-REQUIRED*
    (setq sym (read nm))
    (if (not (and (= (type sym) 'SYM) (type (eval sym))))
      (setq missing (cons nm missing))))
  (if missing
    (strcat "ERROR: MapPit is not fully loaded in this drawing (missing: "
            (mpc:join (reverse missing) ", ")
            "). Open a drawing with the MapPit startup chain loaded, or "
            "APPLOAD pit2013_x64.arx then TRA_ARX.LSP and TRA_LSP.LSP.")
    nil))

;;; --------------------------------------------------------------------------
;;; Safe calling
;;; --------------------------------------------------------------------------

;;; Apply fn to args, trapping any LISP error. Returns (T . value) or
;;; (nil . "message"). Used for every call into vendor/ARX code so a
;;; vendor-side error surfaces as text instead of unwinding.
(defun mpc:call (fn args / r)
  (setq r (vl-catch-all-apply fn args))
  (if (vl-catch-all-error-p r)
    (cons nil (mpc:safe (vl-catch-all-error-message r)))
    (cons t r)))

(defun mpc:ok  (r) (car r))
(defun mpc:val (r) (cdr r))

;;; Trapped (command ...) call.
;;;
;;; `command` is a SPECIAL FORM, not a function, so it cannot be applied:
;;; (vl-catch-all-apply 'command '(...)) fails with "bad order function: COMMAND".
;;; The only way to trap one is to wrap the literal call in a lambda and apply
;;; THAT. Callers pass such a lambda, e.g.
;;;   (mpc:cmd (function (lambda () (command "_.erase" ss ""))))
;;; AutoLISP's dynamic scoping means the lambda sees the caller's locals.
(defun mpc:cmd (thunk) (mpc:call thunk nil))

;;; Resolve a caller-supplied name to a callable symbol. Refuses anything that
;;; is not a bare symbol: (read "(trapt)") yields a LIST, and evaluating that
;;; would CALL the command -- opening a dialog and hanging the bridge. This is
;;; the difference between probing a name and executing arbitrary code.
(defun mpc:as-fn (name / sym)
  (if (/= (type name) 'STR)
    nil
    (progn
      (setq sym (read name))
      (if (and (= (type sym) 'SYM) (type (eval sym))) sym nil))))

;;; --------------------------------------------------------------------------
;;; File helpers
;;; --------------------------------------------------------------------------

;;; --- Base-directory safety -------------------------------------------------
;;; trfulp_a is not purely a path resolver. If this drawing has no MapPit
;;; project directory configured, the ARX pops a modal "Choose Base Directory"
;;; folder picker to ask for one -- which would hang the bridge on the very
;;; first call, since every wrapper reads tr_nts.trs through this path.
;;;
;;; So we do not call trfulp_a until we have independent evidence that a
;;; project directory already exists. MapPit's convention is a folder named
;;; <drawing-name-lowercased>_bdir beside the drawing (e.g. MAP_DEMO.dwg ->
;;; map_demo_bdir). If that folder is there, resolving is safe.
;;;
;;; If your project directory is somewhere else, that check cannot see it --
;;; call (tr-cli-allow-basedir-probe) once to lift the guard for the session.
;;; Only do that if you know a base directory IS set, otherwise you are opting
;;; back into the folder picker.

(setq *MPC-BDIR-OK* nil)

(defun mpc:bdir-guess ( / dwg)
  (setq dwg (getvar "DWGNAME"))
  (if (and dwg (/= dwg ""))
    (strcat (getvar "DWGPREFIX")
            (strcase (vl-filename-base dwg) t)
            "_bdir")
    nil))

;;; The folder existing is not enough. An EMPTY <dwgname>_bdir means the project
;;; was never initialised -- and calling trfulp_a in that state has been observed
;;; to raise an unhandled ARX exception ("Exception in TRFULP_A ARX Command",
;;; C0000027), which pops its own modal dialog. That dialog cannot be trapped:
;;; vl-catch-all-apply catches LISP errors, not faults raised inside the ARX, so
;;; the bridge blocks until a human dismisses it -- once per queued call.
;;; Requiring at least one file in the folder is what distinguishes a real
;;; project from a directory something happened to create.
(defun mpc:bdir-ok ( / g)
  (cond
    (*MPC-BDIR-OK* t)
    ((and (setq g (mpc:bdir-guess))
          (vl-file-directory-p g)
          (vl-directory-files g nil 1))
     (setq *MPC-BDIR-OK* t))
    (t nil)))

;;; Lift the guard for this session. See the note above before using it.
(defun tr-cli-allow-basedir-probe ()
  (setq *MPC-BDIR-OK* t)
  "OK base-directory probing enabled for this session. If no base directory is actually set, the next call may open the ARX folder picker and block until someone dismisses it.")

;;; Resolve a MapPit project file to a full path through the ARX
;;; (trfulp_a bdir name mode), the same resolver tra_open uses in TRA_TOOL.LSP.
;;; "r" locates an existing file; "w" gives the path it would be written to.
(defun mpc:proj-path (fname mode / r)
  (if (or (not (type trfulp_a)) (not (mpc:bdir-ok)))
    nil
    (progn
      (setq r (mpc:call 'trfulp_a (list 0 fname mode)))
      (if (and (mpc:ok r) (= (type (mpc:val r)) 'STR)) (mpc:val r) nil))))

(defun mpc:trs-path (fname / p)
  (setq p (mpc:proj-path fname "r"))
  (if p p (mpc:proj-path fname "w")))

;;; Read a text file as one safe single-line string, capped at maxlen.
(defun mpc:read-file (path maxlen / fp line parts total done)
  (setq parts nil total 0 done nil)
  (if (and path (findfile path) (setq fp (open path "r")))
    (progn
      (while (and (not done) (setq line (read-line fp)))
        (setq line  (mpc:safe-n line *MPC-MAX-LINE*))
        (if (>= (+ total (strlen line)) maxlen)
          (setq done t parts (cons "...[truncated]" parts))
          (setq total (+ total (strlen line) 3)
                parts (cons line parts))))
      (close fp)))
  (mpc:join (reverse parts) " | "))

(defun mpc:copy-file (from to / fp1 fp2 line)
  (if (and from to (findfile from) (setq fp1 (open from "r")))
    (progn
      (if (setq fp2 (open to "w"))
        (progn (while (setq line (read-line fp1)) (write-line line fp2))
               (close fp2)))
      (close fp1)
      t)
    nil))

(defun mpc:truncate (path / fp)
  (if (and path (setq fp (open path "w")))
    (progn (close fp) t)
    nil))

;;; --- Surviving the bridge timeout ------------------------------------------
;;; The Python side gives up after AUTOCAD_MCP_IPC_TIMEOUT seconds (10 by
;;; default). Real MapPit passes -- topology, correlation, parcel definition on
;;; a full drawing -- routinely take longer. The operation still COMPLETES; only
;;; the answer is lost, which reads to the caller as a failure and tempts a
;;; re-run of something that already modified the drawing.
;;;
;;; So every guarded call also writes its result to a file. After a timeout,
;;; (tr-cli-last) retrieves it in a call that always returns instantly.

;;; Written to the user's TEMP so the library needs no fixed drive path.
;;;
;;; The separator is built with (chr 92), never a backslash literal: AutoLISP
;;; reads backslash-t inside a string as a TAB, so the obvious spelling
;;; silently produced ...\Temp<TAB>r_cli_last.txt -- and a raw tab in a
;;; returned string is invalid JSON, which kills the bridge with a timeout
;;; that looks exactly like AutoCAD hanging. (chr 92) cannot be misread.
(setq *MPC-LAST-FILE*
      (strcat (cond ((getenv "TEMP")) ((getenv "TMP")) ("C:"))
              (chr 92) "tr_cli_last.txt"))

(defun mpc:write-last (s / fp)
  (if (setq fp (open *MPC-LAST-FILE* "w"))
    (progn (write-line (if (= (type s) 'STR) s (vl-princ-to-string s)) fp)
           (close fp) t)
    nil))

;;; The result of the most recent guarded call, whether or not the bridge was
;;; still listening when it finished.
(defun tr-cli-last ( / fp s)
  (if (setq fp (open *MPC-LAST-FILE* "r"))
    (progn (setq s (read-line fp)) (close fp)
           (if s (mpc:safe-n s 3000) "OK (no result recorded yet)"))
    "OK (no result recorded yet)"))

;;; Size in bytes, or -1 when the file is not there. Used to report what a
;;; writer actually produced rather than what path it would have used.
(defun mpc:file-size (path / n)
  (if (and path (findfile path))
    (progn
      (setq n (mpc:call 'vl-file-size (list path)))
      (if (and (mpc:ok n) (numberp (mpc:val n))) (mpc:val n) -1))
    -1))

;;; --------------------------------------------------------------------------
;;; Reading the MapPit code system
;;; --------------------------------------------------------------------------
;;; A survey point's "code" is not stored on the entity anywhere. It is derived
;;; from the BLOCK NAME, which the ARX reverse-looks-up in the active point-code
;;; table -- see its own error string, "Can't find code for block name %s".
;;; So to work with codes at all we have to read that table.
;;;
;;; The chain, resolved rather than hardcoded so this still works if the user
;;; switches code systems (HANIT / 827-TA / MED are all installed):
;;;
;;;   TR_CFG.INI  [GENERAL] SYSTEM = ...\HANIT\MAPI_HANIT.INI
;;;     -> Mapi_Hanit.ini  [INI] PCOD = HANIT\INI\Hanit_Pcod.INI
;;;          -> Hanit_Pcod.INI  [2801] SYMB_BLOCK = M2801_E
;;;                                    LAYER_NAME = M2801
;;;
;;; Note the vendor ARX has its own INI reader, trinipar_a (used at
;;; TRA_TOOL.LSP:364 as (trinipar_a "GENERAL" "EDITOR")), but it takes only
;;; section+key -- there is no way to point it at an arbitrary file, so it
;;; cannot read the code tables. Hence this reader.

;;; --------------------------------------------------------------------------
;;; Finding the MapPit installation
;;; --------------------------------------------------------------------------
;;; Discovered, never assumed: this library ships in a git repo that has to work
;;; on any machine where MapPit is installed, at whatever path the installer
;;; chose. Three sources, best first:
;;;
;;;   1. (findfile "TR_CFG.INI") -- MapPit's own folder is on AutoCAD's support
;;;      search path (that is how the vendor's own startup chain finds its
;;;      files), so this resolves the real root on any correct installation.
;;;   2. TRUSTEDPATHS -- also lists the MapPit folders; scan it for the entry
;;;      whose TR_CFG.INI exists.
;;;   3. C:\MapPit2025\ -- last-resort default so an odd setup still limps.
;;;
;;; Cached after the first successful lookup. (tr-cli-set-mappit-root) forces
;;; a specific root if a machine ever needs it.

(setq *MPC-MAPPIT-ROOT* nil)

;;; Split on a separator char, dropping empty tokens.
(defun mpc:split (s ch / out cur i c)
  (setq out nil cur "" i 1)
  (while (<= i (strlen s))
    (setq c (substr s i 1))
    (if (= c ch)
      (progn (if (/= cur "") (setq out (cons cur out))) (setq cur ""))
      (setq cur (strcat cur c)))
    (setq i (1+ i)))
  (if (/= cur "") (setq out (cons cur out)))
  (reverse out))

;;; Directory part of a full path, trailing backslash kept.
(defun mpc:dir-of (p / i last)
  (if (not p)
    nil
    (progn
      (setq i 1 last 0)
      (while (<= i (strlen p))
        (if (member (substr p i 1) '("\\" "/")) (setq last i))
        (setq i (1+ i)))
      (if (> last 0) (substr p 1 last) nil))))

(defun mpc:mappit-root ( / p found)
  (cond
    (*MPC-MAPPIT-ROOT*)
    ;; 1. support search path
    ((setq p (findfile "TR_CFG.INI"))
     (setq *MPC-MAPPIT-ROOT* (mpc:dir-of p)))
    ;; 2. TRUSTEDPATHS
    ((progn
       (foreach d (mpc:split (cond ((getvar "TRUSTEDPATHS")) ("")) ";")
         (if (and (not found) (findfile (strcat (mpc:trim d) "\\TR_CFG.INI")))
           (setq found (strcat (mpc:trim d) "\\"))))
       found)
     (setq *MPC-MAPPIT-ROOT* found))
    ;; 3. default
    (t (setq *MPC-MAPPIT-ROOT* "C:\\MapPit2025\\"))))

;;; Pin the root explicitly (returns it).
(defun tr-cli-set-mappit-root (dir)
  (setq *MPC-MAPPIT-ROOT*
        (if (member (substr dir (strlen dir) 1) '("\\" "/")) dir (strcat dir "\\")))
  (strcat "OK mappit-root=" (mpc:safe *MPC-MAPPIT-ROOT*)))

;;; Strip leading/trailing blanks and CR.
(defun mpc:trim (s / i n)
  (if (not s)
    ""
    (progn
      (setq n (strlen s))
      (while (and (> n 0) (member (substr s n 1) '(" " "\t" "\r"))) (setq n (1- n)))
      (setq s (substr s 1 n) i 1 n (strlen s))
      (while (and (<= i n) (member (substr s i 1) '(" " "\t"))) (setq i (1+ i)))
      (substr s i))))

;;; Read one key from one [section] of an INI file. Case-insensitive on both.
;;; Returns the trimmed value string, or nil.
(defun mpc:ini-value (path section key / fp line cur want wantk found val)
  (setq want  (strcat "[" (strcase section) "]")
        wantk (strcase key)
        cur   ""
        found nil)
  (if (and path (findfile path) (setq fp (open path "r")))
    (progn
      (while (and (not found) (setq line (read-line fp)))
        (setq line (mpc:trim line))
        (cond
          ;; a section header
          ((and (> (strlen line) 1) (= (substr line 1 1) "["))
           (setq cur (strcase line)))
          ;; a key inside the section we want
          ((and (= cur want) (vl-string-search "=" line))
           (setq val (vl-string-search "=" line))
           (if (= (strcase (mpc:trim (substr line 1 val))) wantk)
             (setq found (mpc:trim (substr line (+ val 2))))))))
      (close fp)))
  found)

;;; Absolute path for an entry that may be written relative to the MapPit root.
(defun mpc:abs-path (p)
  (cond
    ((not p) nil)
    ((or (vl-string-search ":" p) (= (substr p 1 1) "\\") (= (substr p 1 1) "/")) p)
    (t (strcat (mpc:mappit-root) p))))

;;; The active system manifest, e.g. C:\MAPPIT2025\HANIT\MAPI_HANIT.INI
(defun mpc:system-ini ()
  (mpc:abs-path (mpc:ini-value (strcat (mpc:mappit-root) "TR_CFG.INI") "GENERAL" "SYSTEM")))

;;; A table from the active system: "PCOD" points, "LCOD" lines, "ANOT"
;;; annotations, "PROTO" layer prototypes.
(defun mpc:sys-table (which / sys)
  (if (setq sys (mpc:system-ini))
    (mpc:abs-path (mpc:ini-value sys "INI" which))
    nil))

(defun mpc:pcod-path ()  (mpc:sys-table "PCOD"))
(defun mpc:proto-path () (mpc:sys-table "PROTO"))

;;; Everything we need about a point code: (block layer description).
;;; code may be a number or a string. Returns nil if the code is not in the table.
(defun mpc:code-info (code / p sec blk lay desc)
  (setq sec (if (= (type code) 'STR) code (itoa (fix code))))
  (if (setq p (mpc:pcod-path))
    (progn
      (setq blk  (mpc:ini-value p sec "SYMB_BLOCK")
            lay  (mpc:ini-value p sec "LAYER_NAME")
            desc (mpc:ini-value p sec "SYMB_DESC"))
      (if blk (list blk lay desc) nil))
    nil))

;;; Colour / linetype for a layer, from the prototype table.
(defun mpc:layer-proto (layer / p)
  (if (and layer (setq p (mpc:proto-path)))
    (list (mpc:ini-value p layer "COLOR") (mpc:ini-value p layer "LTYPE"))
    nil))

;;; Clear the result files for a fresh run -- but archive them first, exactly
;;; as the vendor's Errors & Notes dialog does (TRA_DDT.LSP:712-718), so a run
;;; driven from here leaves the same tr_olnts/tr_olerr state a manual run
;;; would. Without this, automation would silently destroy notes the user had
;;; not read yet.
(defun mpc:archive-trs ( / n e)
  (setq n (mpc:trs-path "tr_nts.trs")
        e (mpc:trs-path "tr_errs.trs"))
  (mpc:copy-file n (mpc:proj-path "tr_olnts.trs" "w"))
  (mpc:copy-file e (mpc:proj-path "tr_olerr.trs" "w"))
  (mpc:truncate n)
  (mpc:truncate e))

;;; --------------------------------------------------------------------------
;;; PUBLIC: results readback -- the replacement for tr_ne_dialog
;;; --------------------------------------------------------------------------

(defun mpc:trs-notes ()  (mpc:read-file (mpc:trs-path "tr_nts.trs")  *MPC-MAX-FIELD*))
(defun mpc:trs-errors () (mpc:read-file (mpc:trs-path "tr_errs.trs") *MPC-MAX-FIELD*))

(defun tr-cli-get-errors ( / n e)
  (setq n (mpc:trs-notes) e (mpc:trs-errors))
  (strcat "NOTES[" (if (= n "") "empty" n) "] "
          "ERRORS[" (if (= e "") "empty" e) "]"))

;;; Did the last pass report anything at all? Used for doins = "auto".
(defun mpc:reported-anything ()
  (or (/= (mpc:trs-notes) "") (/= (mpc:trs-errors) "")))

;;; Where MapPit reads/writes this project's data files.
(defun tr-cli-basedir ( / p i lastpos)
  (setq p (mpc:trs-path "tr_nts.trs"))
  (if (not p)
    (strcat "ERROR: no MapPit project directory found for this drawing. Expected "
            (mpc:safe (if (mpc:bdir-guess) (mpc:bdir-guess) "<unsaved drawing>"))
            ". Resolving is refused because the ARX would open a modal \"Choose Base Directory\" picker and hang the connection. Fix: run TRBASEDIR once, by hand, in AutoCAD. If a base directory IS already set somewhere non-standard, call (tr-cli-allow-basedir-probe) to lift this guard for the session.")
    (progn
      (setq i 1 lastpos 0)
      (while (<= i (strlen p))
        (if (member (substr p i 1) '("\\" "/")) (setq lastpos i))
        (setq i (1+ i)))
      (if (> lastpos 1)
        (strcat "OK basedir=" (mpc:safe (substr p 1 (1- lastpos))))
        "ERROR: base dir unresolved -- trfulp_a returned a bare filename, which means no project directory is configured. Run TRBASEDIR once, by hand, in AutoCAD."))))

;;; Quick environment report -- run this first in any session.
(defun tr-cli-status ( / bad)
  (setq bad (mpc:arx-check))
  (if bad
    bad
    (strcat "OK tr-cli=" *TR-CLI-VERSION*
            " dwg=" (mpc:safe (getvar "DWGNAME"))
            " acadver=" (mpc:safe (getvar "ACADVER"))
            " cmdactive=" (mpc:num (getvar "CMDACTIVE"))
            " " (tr-cli-basedir)
            " ddt-wrappers=" (if (type tr-cli-points) "loaded" "NOT-loaded"))))

;;; --------------------------------------------------------------------------
;;; ARX configuration: snapshot / apply / restore
;;; --------------------------------------------------------------------------
;;; The dialogs persist their settings into the shared MapPit configuration via
;;; (trapcf_a type idx value) + (trwrtcf_a), which writes TR_CFG.INI in the
;;; install folder. That config belongs to the user, so every call restores it.
;;;
;;; Indices used by the dialogs (see TRA_DDT.LSP tra_mod_vars):
;;;   STR 1  parcelation layers code      STR 3  new-lot name suffix
;;;   SPC 12 break long lines             SPC 13 check for missing points
;;;   SPC 14 correlation steps            SPC 23 new lots start number

(setq *MPC-CFG-KEYS*
  '(("STR" 1) ("STR" 3) ("SPC" 12) ("SPC" 13) ("SPC" 14) ("SPC" 23)))

(defun mpc:cfg-get (typ idx / r)
  (setq r (mpc:call 'tragcf_a (list typ idx)))
  (if (mpc:ok r) (mpc:val r) nil))

;;; Coercion happens BEFORE the trapped call, so it must not be able to raise:
;;; a caller passing T for a numeric slot would otherwise blow up outside the
;;; catch and skip the whole restore path.
(defun mpc:cfg-coerce (typ val)
  (if (= typ "SPC")
    (cond ((= (type val) 'STR) (atoi val))
          ((numberp val)       val)
          (val                 1)
          (t                   0))
    (if (= (type val) 'STR) val (vl-princ-to-string val))))

(defun mpc:cfg-put (typ idx val / r)
  (if (null val)
    nil
    (progn
      (setq r (mpc:call 'trapcf_a (list typ idx (mpc:cfg-coerce typ val))))
      (mpc:ok r))))

(defun mpc:cfg-write () (mpc:ok (mpc:call 'trwrtcf_a nil)))

(defun mpc:cfg-snapshot ( / lst)
  (foreach k *MPC-CFG-KEYS*
    (setq lst (cons (list (car k) (cadr k) (mpc:cfg-get (car k) (cadr k))) lst)))
  (reverse lst))

;;; Restore must write EVERY slot back, including ones that read as nil.
;;; Skipping nil slots would leave the automation's value persisted in
;;; TR_CFG.INI forever -- the user would find a dialog silently pre-filled
;;; with settings they never chose.
(defun mpc:cfg-restore (snap / changed)
  (setq changed nil)
  (foreach e snap
    (if (mpc:cfg-put (car e) (cadr e)
                     (cond ((caddr e) (caddr e))
                           ((= (car e) "STR") "")
                           (t 0)))
      (setq changed t)))
  (if changed (mpc:cfg-write))
  changed)

;;; Apply a list of (type idx value); a nil value means "leave as-is".
(defun mpc:cfg-apply (pairs / any)
  (setq any nil)
  (foreach p pairs
    (if (caddr p)
      (if (mpc:cfg-put (car p) (cadr p) (caddr p)) (setq any t))))
  (if any (mpc:cfg-write))
  any)

;;; --------------------------------------------------------------------------
;;; Validation
;;; --------------------------------------------------------------------------

;;; The dialogs physically refuse an invalid layer code: tra_accept only closes
;;; when tr_chk_lcode passes, and that allows A-Z and 0-9 only
;;; (TRA_DDT.LSP:505-533). Reproduce it, or automation could persist a code
;;; into TR_CFG.INI that the UI can never produce.
(defun mpc:chk-lcode (lcode / s c ok)
  (cond
    ((null lcode) t)
    ((/= (type lcode) 'STR) nil)
    (t (setq s (strcase lcode) ok t)
       (while (and ok (/= s ""))
         (setq c (substr s 1 1) s (substr s 2))
         (if (not (or (and (>= "Z" c) (>= c "A")) (and (>= "9" c) (>= c "0"))))
           (setq ok nil)))
       ok)))

;;; --------------------------------------------------------------------------
;;; Selection sets
;;; --------------------------------------------------------------------------
;;; The dialogs' "Work with Entities..." radio (key SELECT in TRA_BASE.DCL)
;;; drives the global TRsel_T, which tra_ddt_ss reads:
;;;   1 All     -> returns nil; the ARX then processes the whole drawing
;;;   2 Visible -> tr_selviz, entities on currently visible layers
;;;   3 Select  -> (ssget) => waits for a human. FORBIDDEN here.

(defun mpc:seltype-fix (seltype)
  (cond ((= (type seltype) 'STR) (atoi seltype))
        ((numberp seltype) (fix seltype))
        (t -1)))

(defun mpc:seltype-ok (seltype) (member (mpc:seltype-fix seltype) '(1 2)))

(defun mpc:seltype-err (seltype)
  (strcat "ERROR: seltype " (mpc:num seltype)
          " is not usable without a user. Use 1 (All entities) or "
          "2 (entities on visible layers). seltype 3 is an interactive pick "
          "and would hang the connection."))

(defun mpc:make-ss (seltype)
  (setq TRsel_T (mpc:seltype-fix seltype))
  (mpc:call 'tra_ddt_ss nil))

(defun mpc:ss-desc (ss seltype)
  (cond ((and (null ss) (= (mpc:seltype-fix seltype) 1)) "entities=ALL")
        ((null ss) "entities=0")
        (t (strcat "entities=" (mpc:num (sslength ss))))))

;;; --------------------------------------------------------------------------
;;; The safety bracket
;;; --------------------------------------------------------------------------
;;; Runs `worker` (a zero-argument function returning a string) with every
;;; piece of global state saved and restored, whatever happens inside.
;;;
;;; Why each piece:
;;;   CMDACTIVE on entry  -- refuse rather than typing into someone else's
;;;                          half-finished command.
;;;   CMDECHO/BLIPMODE/LIMCHECK -- TRsetERROR clobbers these and the vendor's
;;;                          TRunsetERROR only restores them if *error* was
;;;                          non-nil on entry, which it never is here.
;;;   tr_old_err          -- the vendor's re-entry sentinel; leaving it set
;;;                          makes every later MapPit command skip its own save.
;;;   cancel pending      -- (command) with no args is the AutoLISP cancel; if
;;;                          a (command ...) inside the worker died between
;;;                          tokens, the prompt would otherwise stay open and
;;;                          every subsequent bridge call would time out.

;;; --- Undo grouping without the command line --------------------------------
;;; The vendor's TRsetERROR opens its undo mark with (command "_.undo" "_mark").
;;; That is fine when a MapPit command is the running command, but here our code
;;; runs nested inside (c:mcp-dispatch), and a nested _.undo STALLS: the call
;;; never returns, the dispatcher never writes its result, and the bridge reports
;;; a timeout. Verified empirically -- (command "_.undo" "_mark") alone hangs,
;;; while the ActiveX equivalent below returns instantly and still groups the
;;; operation into one undo step.

(defun mpc:undo-begin ()
  (mpc:call 'vla-StartUndoMark (list (vla-get-ActiveDocument (vlax-get-acad-object)))))

(defun mpc:undo-end ()
  (mpc:call 'vla-EndUndoMark (list (vla-get-ActiveDocument (vlax-get-acad-object)))))

;;; The sysvar half of TRsetERROR, without the undo command.
(defun mpc:vendor-quiet ()
  (setvar "CMDECHO"  0)
  (setvar "BLIPMODE" 0)
  (setvar "LIMCHECK" 0))

;;; TRsetERROR is not only called by us -- vendor commands call it internally
;;; (c:trgerr does, for one). So for the duration of a guarded call we replace
;;; the whole family with command-line-free equivalents, then put the originals
;;; back. That makes every vendor code path safe here, not just our own.
;;; The vendor's *error* handler is not reinstated because everything runs
;;; under vl-catch-all-apply, which bypasses *error* anyway.

(defun mpc:shim-on ( / )
  (setq *MPC-SV-SET*      TRsetERROR
        *MPC-SV-UNSET*    TRunsetERROR
        *MPC-SV-SETSNP*   TRsetERRORsnp
        *MPC-SV-UNSETSNP* TRunsetERRORsnp)
  (setq TRsetERROR      (lambda ( ) (mpc:vendor-quiet))
        TRsetERRORsnp   (lambda (f) (mpc:vendor-quiet))
        TRunsetERROR    (lambda ( ) nil)
        TRunsetERRORsnp (lambda (f) nil)))

(defun mpc:shim-off ( / )
  (setq TRsetERROR      *MPC-SV-SET*
        TRunsetERROR    *MPC-SV-UNSET*
        TRsetERRORsnp   *MPC-SV-SETSNP*
        TRunsetERRORsnp *MPC-SV-UNSETSNP*))

(defun mpc:with-guard (worker / snap oecho oblip olimc oerr oold osel res n)
  (if (/= 0 (getvar "CMDACTIVE"))
    "ERROR: an AutoCAD command is already active. Press ESC in AutoCAD, then retry."
    (progn
      (setq snap  (mpc:cfg-snapshot)
            oecho (getvar "CMDECHO")
            oblip (getvar "BLIPMODE")
            olimc (getvar "LIMCHECK")
            oerr  *error*
            oold  tr_old_err
            osel  TRsel_T)
      (mpc:shim-on)
      (mpc:undo-begin)
      (mpc:vendor-quiet)
      (setq res (mpc:call worker nil))
      (setq n 0)
      (while (and (> (getvar "CMDACTIVE") 0) (< n 8))
        (command)
        (setq n (1+ n)))
      (mpc:undo-end)
      (mpc:shim-off)
      (setvar "CMDECHO"  oecho)
      (setvar "BLIPMODE" oblip)
      (setvar "LIMCHECK" olimc)
      (mpc:cfg-restore snap)
      (setq *error*    oerr
            tr_old_err oold
            TRsel_T    osel
            tra_ss     nil)
      (setq res (if (mpc:ok res)
                  (mpc:val res)
                  (strcat "ERROR: run aborted: " (mpc:val res) " " (tr-cli-get-errors))))
      ;; Record it before returning, so a bridge timeout cannot lose the answer.
      (mpc:write-last res)
      res)))

;;; --------------------------------------------------------------------------
;;; Answering a file dialog without a file dialog
;;; --------------------------------------------------------------------------
;;; Several vendor commands are headless apart from one line: they call
;;; (getfiled ...) to ask which file to read, e.g. c:TRinsGUSH, c:TRinsTZR.
;;; That is a modal dialog, so the whole command is unusable over the bridge.
;;;
;;; Rather than reimplement each command's body -- they set up a dozen table
;;; parameters before the call and reimplementing them would silently drift from
;;; the vendor's -- we shim `getfiled` for the duration of the call so it returns
;;; the path the caller supplied. Same trick as the TRsetERROR shim: replace,
;;; run, restore. It works for any command that picks a file, not just the seven
;;; we know about.
;;;
;;; Pass one path, or a list of paths if the command asks more than once; they
;;; are handed out in order and nil is returned once they run out (which is what
;;; getfiled returns when a user cancels, so the vendor's own cancel handling
;;; takes over rather than something undefined).

(defun tr-cli-with-file (cmdname paths / bad old res queue)
  (setq bad (mpc:arx-check))
  (cond
    (bad bad)
    ((not (mpc:as-fn cmdname))
     (strcat "ERROR: " (mpc:safe cmdname) " is not a defined command name."))
    ((not paths) "ERROR: no file path supplied.")
    (t
     (setq queue (if (listp paths) paths (list paths)))
     ;; every supplied path must exist, or the vendor command fails deep inside
     ;; with a much less obvious message
     (setq res nil)
     (foreach p queue
       (if (not (findfile p))
         (setq res (strcat "ERROR: file not found: " (mpc:safe p)))))
     (if res
       res
       (progn
         (setq old getfiled)
         (setq getfiled
               (lambda (msg deflt ext flags / p)
                 (setq p (car queue) queue (cdr queue))
                 p))
         (setq res (tr-cli-run cmdname))
         (setq getfiled old)
         (strcat res " [files=" (mpc:safe-n (vl-princ-to-string paths) 200) "]"))))))

;;; --------------------------------------------------------------------------
;;; Answering command-line prompts without a user
;;; --------------------------------------------------------------------------
;;; Two distinct mechanisms, because prompts come from two distinct layers:
;;;
;;; 1. ARX-side prompts (acedGetPoint/acedGetString inside pit2013_x64.ARX --
;;;    the "PROMPTS" rows in MAPPIT_COMMANDS.md whose c: wrapper is a thin
;;;    (tra_runfun NAME_a nil)): these READ THE COMMAND INPUT STREAM, so they
;;;    are fed by extra (command ...) tokens. tr-cli-command below runs any
;;;    command with a scripted token list, inside the full safety bracket; if
;;;    the command asks for more than was supplied, the bracket's CMDACTIVE
;;;    cancel loop closes it instead of leaving the bridge hung.
;;;
;;; 2. LISP-side prompts ((getpoint)/(getstring)/... inside vendor .lsp
;;;    files): these CANNOT be fed from (command ...) -- AutoCAD rejects it --
;;;    but the functions themselves can be shimmed for the duration of one
;;;    call, exactly like getfiled above. tr-cli-with-inputs runs a command
;;;    with a single scripted answer queue shared by the whole get* family,
;;;    the way one user would type answers in order.

;;; Run one command with scripted input tokens.
;;;   (tr-cli-command '("_trqdist" (-5.5 3.6) (0.7 5.7)))
;;; Tokens: strings, numbers, or 2/3-element point lists. `command` is a
;;; special form, so the call is built as an expression and eval'd inside the
;;; trap -- each token quoted so point lists are not mistaken for calls.
(defun tr-cli-command (tokens / bad)
  (setq bad (mpc:arx-check))
  (cond
    (bad bad)
    ((or (not (listp tokens)) (not tokens) (/= (type (car tokens)) 'STR))
     "ERROR: pass a token list whose first element is the command name, e.g. '(\"_trqdist\" (1.0 2.0) (5.0 6.0)).")
    (t
     (mpc:with-guard
       (function
         (lambda ( / r expr)
           (mpc:archive-trs)
           (setq expr (cons 'command
                            (mapcar '(lambda (x) (list 'quote x)) tokens)))
           (setq r (mpc:call 'eval (list expr)))
           (strcat (if (mpc:ok r)
                     "OK command "
                     (strcat "ERROR: command failed: " (mpc:val r) " "))
                   (mpc:safe-n (vl-princ-to-string tokens) 150)
                   ;; The command asking for MORE than was supplied is not an
                   ;; error here -- the guard cancels it -- but the caller must
                   ;; know the flow did not run to completion.
                   (if (> (getvar "CMDACTIVE") 0)
                     " INCOMPLETE(ran out of input; remainder cancelled)"
                     "")
                   " " (tr-cli-get-errors))))))))

;;; Run a LISP-layer command with the interactive get* family scripted.
;;;   (tr-cli-with-inputs "c:epol" '((1.0 2.0) "In"))
;;; One queue feeds whichever input call happens next -- points for
;;; getpoint/getcorner, numbers for getreal/getdist/getangle/getint, strings
;;; for getstring/getkword, an entity HANDLE string like "H:1F4" for entsel.
;;; When the queue runs out every shim returns nil -- exactly what the real
;;; functions return on Enter/Esc -- so the vendor's own default/cancel
;;; handling takes over. All nine shims are restored no matter what happens
;;; inside (tr-cli-run traps errors; restore runs after it returns).
;;;
;;; ARITY: AutoLISP lambdas are fixed-arity and the real get* accept optional
;;; arguments. The shims use the arity a census of the vendor LISP shows to
;;; dominate -- one argument (24 of 28 getpoint sites, 9 of 13 entsel sites,
;;; every getint/getreal/getkword site). A code path that calls with another
;;; arity (the raster-image transform's 2-arg getpoint, four 0-arg entsels)
;;; fails INSIDE the trap and comes back as an ERROR string -- never a hang.
;;; Give such a command a dedicated wrapper if it is ever actually needed.
(defun tr-cli-with-inputs (cmdname answers
                           / bad queue pop o-gp o-gc o-gd o-ga o-gr o-gi
                             o-gs o-gk o-es res)
  (setq bad (mpc:arx-check))
  (cond
    (bad bad)
    ((not (mpc:as-fn cmdname))
     (strcat "ERROR: " (mpc:safe cmdname) " is not a defined command name."))
    ((not (listp answers))
     "ERROR: answers must be a list of scripted replies (points, numbers, strings).")
    (t
     ;; Plain (lambda ...), NOT (function (lambda ...)): the function wrapper
     ;; stored in a variable evaluates to (quote #<SUBR>), which is not
     ;; callable through (pop) -- observed as "bad function: (quote #<SUBR ...".
     (setq queue answers
           pop   (lambda ( / a) (setq a (car queue) queue (cdr queue)) a))
     (setq o-gp getpoint  o-gc getcorner o-gd getdist  o-ga getangle
           o-gr getreal   o-gi getint    o-gs getstring o-gk getkword
           o-es entsel)
     (setq getpoint  (lambda (a / v) (setq v (pop)) v)
           getcorner (lambda (a b / v) (setq v (pop)) v)
           getdist   (lambda (a / v) (setq v (pop)) (if v (float v) nil))
           getangle  (lambda (a / v) (setq v (pop)) (if v (float v) nil))
           getreal   (lambda (a / v) (setq v (pop)) (if v (float v) nil))
           getint    (lambda (a / v) (setq v (pop)) (if v (fix v) nil))
           getstring (lambda (a / v) (setq v (pop)) v)
           getkword  (lambda (a / v) (setq v (pop)) v)
           entsel    (lambda (a / v e)
                       (setq v (pop))
                       (cond
                         ((and (= (type v) 'STR) (= (strcase (substr v 1 2)) "H:")
                               (setq e (handent (substr v 3))))
                          (list e (cond ((cdr (assoc 10 (entget e)))) ('(0.0 0.0 0.0)))))
                         (t nil))))
     (setq res (tr-cli-run cmdname))
     (setq getpoint o-gp getcorner o-gc getdist o-gd getangle o-ga
           getreal o-gr getint o-gi getstring o-gs getkword o-gk
           entsel o-es)
     (strcat res " [answers=" (mpc:safe-n (vl-princ-to-string answers) 150) "]"))))

;;; --------------------------------------------------------------------------
;;; The engine
;;; --------------------------------------------------------------------------
;;; Runs one (pitron <n> <ss>) operation with the dialogs removed.
;;;
;;; `post` stands in for the vendor's "user clicked OK on the Errors & Notes
;;; dialog, now draw the results" step. `doins` decides whether it runs:
;;;   T        always run it
;;;   nil      never run it (compute only, inspect errors, draw later)
;;;   "auto"   run it only if the pass reported notes or errors -- which is
;;;            what the vendor actually does, since its gate is
;;;            (if (= (tr_ne_dialog) 1) ...) and tr_ne_dialog returns nil when
;;;            there is nothing to show.

(defun mpc:should-insert (doins)
  (cond ((null doins) nil)
        ((and (= (type doins) 'STR) (= (strcase doins) "AUTO"))
         (mpc:reported-anything))
        (t t)))

(defun mpc:run (label pitn seltype cfgpairs post doins / bad)
  (setq bad (mpc:arx-check))
  (cond
    (bad bad)
    ((not (mpc:seltype-ok seltype)) (mpc:seltype-err seltype))
    (t
     (mpc:with-guard
       (function
         (lambda ( / r ss out pr)
           (mpc:cfg-apply cfgpairs)
           (mpc:archive-trs)
           (setq r (mpc:make-ss seltype))
           (if (not (mpc:ok r))
             (strcat "ERROR: " label " could not build a selection set: " (mpc:val r))
             (progn
               (setq ss     (mpc:val r)
                     tra_ss ss)          ; vendor global, read by some ARX calls
               (if (and (null ss) (/= (mpc:seltype-fix seltype) 1))
                 (strcat "OK " label " nothing to do (" (mpc:ss-desc ss seltype) ") "
                         (tr-cli-get-errors))
                 (progn
                   (setq r (mpc:call 'pitron (list pitn ss)))
                   (if (not (mpc:ok r))
                     (strcat "ERROR: " label " failed inside pitron "
                             (mpc:num pitn) ": " (mpc:val r) " " (tr-cli-get-errors))
                     (progn
                       (setq out (strcat "OK " label " pitron=" (mpc:num pitn)
                                         " " (mpc:ss-desc ss seltype)))
                       (if (and post (mpc:should-insert doins))
                         (progn
                           (setq pr (mpc:call post nil))
                           (setq out (strcat out
                                             (if (mpc:ok pr)
                                               " post=done"
                                               (strcat " post=FAILED(" (mpc:val pr) ")")))))
                         (setq out (strcat out " post=skipped")))
                       (strcat out " " (tr-cli-get-errors))))))))))))))

;;; --------------------------------------------------------------------------
;;; Running a bare vendor routine
;;; --------------------------------------------------------------------------
;;; For the many routines that are already headless. Name must be a plain
;;; function name -- an expression is refused, see mpc:as-fn.

(defun tr-cli-run-args (fname args / bad f)
  (setq bad (mpc:arx-check))
  (cond
    (bad bad)
    ((not (setq f (mpc:as-fn fname)))
     (strcat "ERROR: " (mpc:safe fname)
             " is not a defined function name here. Pass a bare name such as "
             "\"trbldpts_a\", not an expression."))
    (t
     (mpc:with-guard
       (function
         (lambda ( / r)
           (mpc:archive-trs)
           (setq r (mpc:call f args))
           (strcat (if (mpc:ok r)
                     (strcat "OK ran " (mpc:safe fname))
                     (strcat "ERROR: " (mpc:safe fname) " failed: " (mpc:val r)))
                   " " (tr-cli-get-errors))))))))

(defun tr-cli-run (fname) (tr-cli-run-args fname nil))

(princ)
"tr_cli_core 1.1 loaded"
