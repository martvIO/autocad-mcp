;;; ==========================================================================
;;; tr_cli_layers.lsp -- Layer tools, lookups and annotation, dialog-free
;;; ==========================================================================
;;;
;;; Requires tr_cli_core.lsp.
;;;
;;; These MapPit commands are not blocked by a dialog at all -- they are blocked
;;; by a VALUE COLLECTOR. Nearly every one of them is shaped like:
;;;
;;;     (setq lay (tr_getlayer ...))     ; ARX: prompts, or lets you pick
;;;     ...do the actual work with lay...
;;;
;;; tr_getlayer is an ARX routine that prompts on the command line, which
;;; AutoLISP cannot answer -- so the stock command hangs the bridge even though
;;; the work itself is perfectly headless. Pass the value in and the blocker is
;;; gone. That is all these wrappers do.
;;;
;;; Vendor helpers reused here (all verified alert-free and prompt-free):
;;;   tr_setcurr   create-if-missing + thaw + set current   TRA_SHRT.LSP
;;;   tr_veriflay  create-if-missing, returns the name      TRA_SHRT.LSP
;;;   TR_matchar   does the string contain any of these characters
;;;   trsnap_a     ARX layer-state snapshot (what "Restore layers" restores)
;;;   trfblk_a     ARX block lookup by attribute value
;;;
;;; The layer-visibility commands take a snapshot first, exactly as the stock
;;; commands do, so the stock "Restore layers" (TRRESTL) still undoes them.
;;; ==========================================================================

(if (not (type mpc:with-guard))
  (princ "\ntr_cli_layers: tr_cli_core.lsp must be loaded first!"))

(defun mpc:need-str (v name)
  (if (and v (= (type v) 'STR) (/= v ""))
    nil
    (strcat "ERROR: " name " must be a non-empty layer/name string.")))

;;; Issue a (command ...) only when the command line is idle. Inside
;;; mpc:with-guard a pending prompt is drained afterwards, but firing arguments
;;; into someone else's half-finished command would corrupt it first.
(defun mpc:idle () (= 0 (getvar "CMDACTIVE")))

;;; Take the layer-state snapshot the stock visibility commands take, so
;;; TRRESTL ("Restore layers") can put things back.
(defun mpc:snap-layers ()
  (if (mpc:call 'trsnap_a (list 5 TR_prev_snaps))
    (mpc:call 'trsnap_a (list 1 TR_prev_snaps)))
  (mpc:call 'trsnap_a (list 2 TR_prev_snaps)))

;;; --------------------------------------------------------------------------
;;; Layer tools  (MapPit menu -> Tools -> Layer Tools)
;;; --------------------------------------------------------------------------

;;; Delete layer -- erases every entity on a layer. Does NOT purge the layer
;;; itself, which matches the stock command (c:trdle).
;;; Wildcards work: "TR_POLY*" is a legal ssget filter value.
(defun tr-cli-layer-delete (layer / bad)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str layer "layer"))))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / ss n)
          (setq ss (ssget "x" (list (cons 8 layer)))
                n  (if ss (sslength ss) 0))
          (if (and ss (mpc:idle)) (command "_.erase" ss ""))
          (strcat "OK layer-delete " (mpc:safe layer) " erased=" (mpc:num n)))))))

;;; Set current layer -- creates it if missing and thaws it first (c:trsle).
(defun tr-cli-layer-set-current (layer / bad)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str layer "layer"))))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / r)
          (setq r (mpc:call 'tr_setcurr (list layer)))
          (if (mpc:ok r)
            (strcat "OK layer-set-current " (mpc:safe (getvar "CLAYER")))
            (strcat "ERROR: tr_setcurr failed: " (mpc:val r))))))))

;;; Freeze layer (c:trfle). If it is the current layer, layer 0 is made
;;; current first -- AutoCAD cannot freeze the current layer.
(defun tr-cli-layer-freeze (layer / bad)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str layer "layer"))))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ()
          (mpc:snap-layers)
          (if (and (= (strcase (getvar "CLAYER")) (strcase layer)) (mpc:idle))
            (command "_.layer" "thaw" "0" "set" "0" ""))
          (if (mpc:idle) (command "_.layer" "f" layer ""))
          (strcat "OK layer-freeze " (mpc:safe layer)))))))

;;; Show 1 layer (c:trshl1) -- freeze everything, thaw just this one.
;;; An xref layer ("BASE|ROADS") cannot be made current, so layer 0 is kept
;;; current in that case -- the same branch the stock command takes.
(defun tr-cli-layer-show-one (layer / bad)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str layer "layer"))))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / xref)
          (mpc:snap-layers)
          (setq xref (mpc:val (mpc:call 'TR_matchar (list layer (list "|")))))
          (if (mpc:idle)
            (if xref
              (command "_.layer" "thaw" "0" "set" "0" "f" "*" "thaw" layer "")
              (command "_.layer" "thaw" layer "set" layer "f" "*" "thaw" "0" "")))
          (strcat "OK layer-show-one " (mpc:safe layer)))))))

;;; Show few layers (c:trshls). The FIRST layer in the list becomes current.
;;; (Interactively the stock command conses its answers, so the last one typed
;;; ends up first -- supply the list in the order you actually want.)
(defun tr-cli-layer-show-few (layers / bad)
  (setq bad (mpc:arx-check))
  (cond
    (bad bad)
    ((or (not layers) (/= (type layers) 'LIST))
     "ERROR: pass a list of layer names, e.g. '(\"BASIS_0-\" \"NUMLOT_0-\").")
    (t
     (mpc:with-guard
       (function
         (lambda ( / first cur rest)
           (setq first (car layers)
                 rest  (cdr layers)
                 cur   (if (tblsearch "layer" first) first "0")
                 cur   (if (mpc:val (mpc:call 'TR_matchar (list cur (list "|")))) "0" cur))
           (mpc:snap-layers)
           (if (mpc:idle)
             (command "_.layer" "thaw" first "set" cur "f" "*" "thaw" "0" "thaw" first ""))
           (foreach x rest
             (if (mpc:idle) (command "_.layer" "thaw" x "")))
           (strcat "OK layer-show-few " (mpc:num (length layers))
                   " layers, current=" (mpc:safe (getvar "CLAYER")))))))))

;;; Set to lay (c:trstol) -- move the entities matching an ssget filter onto a
;;; layer. The stock command uses a bare (ssget), which is the part that hangs;
;;; here you supply the filter instead.
;;;   (tr-cli-layer-set-to "NEWLAYER" '((8 . "OLDLAYER")))
(defun tr-cli-layer-set-to (layer filter / bad)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str layer "layer"))))
  (cond
    (bad bad)
    ((not filter)
     "ERROR: an ssget filter is required, e.g. '((8 . \"OLDLAYER\")) or '((0 . \"INSERT\") (2 . \"TR_PNAME\")).")
    (t
     (mpc:with-guard
       (function
         (lambda ( / dest ss n)
           (setq dest (mpc:val (mpc:call 'tr_veriflay (list layer)))
                 ss   (ssget "x" filter)
                 n    (if ss (sslength ss) 0))
           (if (and ss (mpc:idle))
             (command "_.chprop" ss "" "layer" (if dest dest layer) ""))
           (strcat "OK layer-set-to " (mpc:safe layer) " moved=" (mpc:num n))))))))

;;; Lay to lay (c:trl2l) -- move everything from one layer to another.
;;; The source layer is NOT created if missing (matching the stock command);
;;; the destination is.
(defun tr-cli-layer-to-layer (fromlayer tolayer / bad)
  (setq bad (cond ((mpc:arx-check))
                  ((mpc:need-str fromlayer "fromlayer"))
                  ((mpc:need-str tolayer "tolayer"))))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / dest ss n)
          (setq dest (mpc:val (mpc:call 'tr_veriflay (list tolayer)))
                ss   (ssget "x" (list (cons 8 fromlayer)))
                n    (if ss (sslength ss) 0))
          (if (and ss (mpc:idle))
            (command "_.change" ss "" "p" "la" (if dest dest tolayer) ""))
          (strcat "OK layer-to-layer " (mpc:safe fromlayer) "->" (mpc:safe tolayer)
                  " moved=" (mpc:num n)))))))

;;; --------------------------------------------------------------------------
;;; Lookups
;;; --------------------------------------------------------------------------
;;; trfblk_a is the ARX block-lookup: (trfblk_a <mode> <blockname> <value>).
;;; Mode 2 looks a name up and returns its point; mode 1 frees the cached list
;;; and must be called afterwards, which is what the stock commands do.
;;; The mode argument must be a small integer -- the handler type-checks it.
;;;
;;; These only REPORT the location. The stock commands also pan the view there;
;;; that is left out deliberately, since an automation client almost always
;;; wants the coordinates rather than a moved viewport. Pan with the returned
;;; point if you want the stock behaviour.

;;; blockname is optional: pass nil for the default "TR_PNAME".
;;;
;;; Be aware what that default means. TR_PNAME is the legacy PITRON *cadastral*
;;; point block (TRA_INIT.LSP:30). It does not exist anywhere in the HANIT code
;;; system, where points are per-code blocks -- M1502_P, M2801_E, and so on. So
;;; on a HANIT drawing this lookup finds nothing whatever name you give it, and
;;; the honest answer is NOT-FOUND-with-a-reason rather than a bare NOT-FOUND.
;;; For those drawings use (tr-cli-point-info name), which identifies points by
;;; their PIT_PNT xdata instead of by one hardcoded block name.
(defun tr-cli-find-point (name blockname / bad bn)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str name "point name")))
        bn  (if (and blockname (= (type blockname) 'STR) (/= blockname ""))
              blockname "TR_PNAME"))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / r pt)
          (setq r (mpc:call 'trfblk_a (list 2 bn name)))
          (mpc:call 'trfblk_a (list 1 "" ""))
          (setq pt (if (mpc:ok r) (mpc:val r) nil))
          (if (and pt (= (type pt) 'LIST))
            (strcat "OK point " (mpc:safe name) " block=" (mpc:safe bn)
                    " at " (rtos (car pt) 2 4) "," (rtos (cadr pt) 2 4))
            (strcat "OK point " (mpc:safe name) " NOT-FOUND (block "
                    (mpc:safe bn) ")"
                    (if (not (tblsearch "BLOCK" bn))
                      (strcat " -- block " (mpc:safe bn)
                              " is not defined in this drawing; for HANIT-coded"
                              " drawings use (tr-cli-point-info \"" (mpc:safe name) "\")")
                      ""))))))))

;;; blockname: "TR_LOT" for the classic system, "C1603" for the HANIT coded one.
(defun tr-cli-find-lot (name blockname / bad bn)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str name "lot name")))
        bn  (if (and blockname (= (type blockname) 'STR) (/= blockname ""))
              blockname "TR_LOT"))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / r pt)
          (setq r (mpc:call 'tra_findp (list bn name)))
          (mpc:call 'trfblk_a (list 1 "" ""))
          (setq pt (if (mpc:ok r) (mpc:val r) nil))
          (if (and pt (= (type pt) 'LIST))
            (strcat "OK lot " (mpc:safe name) " block=" (mpc:safe bn)
                    " at " (rtos (car pt) 2 3) "," (rtos (cadr pt) 2 3))
            (strcat "OK lot " (mpc:safe name) " NOT-FOUND (block " (mpc:safe bn) ")")))))))

;;; --------------------------------------------------------------------------
;;; Survey points: reading and recoding
;;; --------------------------------------------------------------------------
;;; A MapPit point is an INSERT carrying xdata under regapp PIT_PNT. Its "code"
;;; is not a stored value -- the ARX derives it by reverse-looking-up the block
;;; name in the active point-code table (its own error text is "Can't find code
;;; for block name %s"). Identify points by that xdata, not by block name: block
;;; names differ per code, and TR_PNAME exists only in the legacy system.

;;; All PIT_PNT inserts in the drawing.
(defun mpc:point-ss () (ssget "x" (list (list -3 (list "PIT_PNT")))))

;;; Attributes of an insert as an assoc list (("NAME" . "34") ("HEIGHT" . "87.83")).
(defun mpc:atts (en / e d out)
  (setq e (entnext en) out nil)
  (while (and e (/= (cdr (assoc 0 (setq d (entget e)))) "SEQEND"))
    (if (= (cdr (assoc 0 d)) "ATTRIB")
      (setq out (cons (cons (cdr (assoc 2 d)) (cdr (assoc 1 d))) out)))
    (setq e (entnext e)))
  (reverse out))

;;; The entity name of the point whose NAME attribute equals `name`.
;;; Returns (ename . count-of-matches) so a caller can refuse to act on
;;; duplicates rather than silently editing whichever came first.
(defun mpc:find-point (name / ss i n en hit cnt)
  (setq ss (mpc:point-ss) n (if ss (sslength ss) 0) i 0 cnt 0 hit nil)
  (while (< i n)
    (setq en (ssname ss i))
    (if (= (cdr (assoc "NAME" (mpc:atts en))) name)
      (progn (setq cnt (1+ cnt)) (if (not hit) (setq hit en))))
    (setq i (1+ i)))
  (cons hit cnt))

;;; Attribute tags defined by a block, in definition order.
(defun mpc:block-tags (bn / e d out)
  (setq e (tblobjname "BLOCK" bn) out nil)
  (if e
    (progn
      (setq e (cdr (assoc -2 (entget e))))
      (while e
        (setq d (entget e))
        (if (= (cdr (assoc 0 d)) "ATTDEF") (setq out (cons (cdr (assoc 2 d)) out)))
        (setq e (entnext e)))))
  (reverse out))

(defun mpc:atts-str (al / out)
  (setq out "")
  (foreach a al
    (setq out (strcat out (car a) "=" (if (= (cdr a) "") "<empty>" (cdr a)) " ")))
  (mpc:safe-n out 300))

;;; --------------------------------------------------------------------------
;;; PUBLIC: what is this point?
;;; --------------------------------------------------------------------------
;;; Read-only. Reports block, layer, the code that block maps back to, and the
;;; attribute values.

(defun tr-cli-point-info (name / bad found en cnt d blk code info)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str name "point name"))))
  (if bad
    bad
    (progn
      (setq found (mpc:find-point name)
            en    (car found)
            cnt   (cdr found))
      (cond
        ((not en) (strcat "OK point " (mpc:safe name)
                          " NOT-FOUND among " (mpc:num (sslength (mpc:point-ss)))
                          " MapPit points"))
        (t
         (setq d    (entget en)
               blk  (cdr (assoc 2 d))
               ;; xdata 1070 is authoritative; the block name is only a fallback
               ;; for a block that somehow carries no code.
               code (if (mpc:xd-code en) (itoa (mpc:xd-code en)) (mpc:block-code blk))
               info (if code (mpc:code-info code) nil))
         (strcat "OK point " (mpc:safe name)
                 " block=" (mpc:safe blk)
                 " layer=" (mpc:safe (cdr (assoc 8 d)))
                 " at " (rtos (car (cdr (assoc 10 d))) 2 3)
                 "," (rtos (cadr (cdr (assoc 10 d))) 2 3)
                 " code=" (if code (mpc:safe code) "UNKNOWN")
                 " (xdata=" (if (mpc:xd-code en) (mpc:num (mpc:xd-code en)) "none")
                 ;; NB: (or a "?") returns T in AutoLISP, not a -- use cond.
                 " blockimplies=" (mpc:safe (cond ((mpc:block-code blk)) ("?"))) ")"
                 (if (caddr info) (strcat " desc=" (mpc:safe (caddr info))) "")
                 " map=" (if (mpc:xd-get en 1000)
                           (strcat "[" (mpc:safe (mpc:xd-get en 1000)) "]")
                           "none")
                 " markcode=" (if (mpc:xd-get en 1071) (mpc:num (mpc:xd-get en 1071)) "?")
                 " scale=" (if (mpc:xd-get en 1040) (mpc:num (mpc:xd-get en 1040)) "?")
                 ;; MARK reported as bytes: the value is visual-order legacy
                 ;; Hebrew, which cannot survive the JSON transport as text.
                 " mark[tag=" (mpc:safe (mpc:mark-tag en))
                 " bytes=" (mpc:bytes (cdr (assoc (mpc:mark-tag en) (mpc:atts en))))
                 " flag70=" (if (mpc:att-flags en (mpc:mark-tag en))
                              (mpc:num (mpc:att-flags en (mpc:mark-tag en)))
                              "absent")
                 " vis=" (cond
                           ((not (mpc:att-flags en (mpc:mark-tag en))) "n/a")
                           ((= 0 (logand (mpc:att-flags en (mpc:mark-tag en)) 1)) "yes")
                           (t "no"))
                 "]"
                 " attribs[" (mpc:atts-str (mpc:atts en)) "]"
                 (if (> cnt 1)
                   (strcat " WARNING: " (mpc:num cnt) " points share this name")
                   "")))))))

;;; --------------------------------------------------------------------------
;;; Where a point's code REALLY lives
;;; --------------------------------------------------------------------------
;;; In the PIT_PNT xdata, group 1070:
;;;   M4804_E -> (1070 . 4804)   M5145_E -> (1070 . 5145)
;;;   M1502_P -> (1070 . 0)      <- 0 is the DEFAULT code, whose block is
;;;                                 M1502_P; that is what the [0] section at the
;;;                                 top of Hanit_Pcod.INI is for.
;;;
;;; This is authoritative, and the block name is downstream of it. Rebuilding
;;; the points database, or answering OK to "Update blocks to fit current codes
;;; system?", makes MapPit resync the BLOCK FROM THIS VALUE -- so changing the
;;; block alone does not stick: the next database operation silently undoes it.
;;; Observed directly: point 34 reverted M2801_E -> M1502_P twice before the
;;; xdata was being written.

(defun mpc:xd-code (en / d xd app p)
  (setq d (entget en (list "PIT_PNT"))
        xd (cdr (assoc -3 d)))
  (if xd
    (progn
      (setq app (car xd) p (assoc 1070 (cdr app)))
      (if p (cdr p) nil))
    nil))

;;; One PIT_PNT xdata group's value, or nil. The full record is
;;;   ((PIT_PNT (1070 . code) (1071 . markcode) (1000 . "mapping") (1040 . scale)))
;;; 1070 = point code (int16!), 1071 = monument mark code from the [MARKS]
;;; table (0 = unknown), 1000 = the attribute-mapping string the ARX matches
;;; against the block, 1040 = symbol scale.
(defun mpc:xd-get (en grp / d xd p)
  (setq d (entget en (list "PIT_PNT"))
        xd (cdr (assoc -3 d)))
  (if xd
    (progn (setq p (assoc grp (cdr (car xd)))) (if p (cdr p) nil))
    nil))

;;; Write PIT_PNT xdata groups. pairs = list of (grp . val). Values are coerced
;;; to the group's DXF type -- 1000 string, 1070/1071 integer, 1040 real --
;;; because entmod rejects a record whose value type does not match its group.
;;; 1070 is a SIGNED 16-BIT slot: a code above 32767 cannot be stored and is
;;; refused here rather than silently truncated. Returns T on success.
(defun mpc:xd-put (en pairs / d xd app body p v ok)
  (setq d  (entget en (list "PIT_PNT"))
        xd (cdr (assoc -3 d))
        ok t)
  (if (not xd)
    nil
    (progn
      (setq app  (car xd)
            body (cdr app))
      (foreach pr pairs
        (setq v (cond
                  ((= (car pr) 1000) (vl-princ-to-string (cdr pr)))
                  ((member (car pr) '(1070 1071)) (fix (cdr pr)))
                  ((= (car pr) 1040) (float (cdr pr)))
                  (t (cdr pr))))
        (if (and (= (car pr) 1070) (> v 32767))
          (setq ok nil)
          (setq body (if (assoc (car pr) body)
                       (subst (cons (car pr) v) (assoc (car pr) body) body)
                       (append body (list (cons (car pr) v)))))))
      (if ok
        (progn
          (entmod (subst (list -3 (cons (car app) body)) (assoc -3 d) d))
          (entupd en)
          t)
        nil))))

;;; Write the code into the xdata. Returns T on success.
(defun mpc:xd-set-code (en code)
  (mpc:xd-put en (list (cons 1070 code))))

;;; Reverse lookup: block name -> code. The table is keyed by code, so scan the
;;; sections. Cheap enough (one pass) and avoids assuming the M<code>_E naming
;;; convention, which does not hold for every code.
;;;
;;; Section [0] is skipped. It sits at the top of Hanit_Pcod.INI and is a
;;; verbatim copy of [1502] -- the table's DEFAULT entry, not a real code. Taking
;;; the first match blindly would report every M1502_P point as code 0.
(defun mpc:block-code (blk / p fp line cur found v)
  (setq p (mpc:pcod-path) cur nil found nil)
  (if (and blk p (setq fp (open p "r")))
    (progn
      (while (and (not found) (setq line (read-line fp)))
        (setq line (mpc:trim line))
        (cond
          ((and (> (strlen line) 1) (= (substr line 1 1) "["))
           (setq cur (substr line 2 (- (strlen line) 2))))
          ((and cur (/= cur "0") (vl-string-search "=" line))
           (setq v (vl-string-search "=" line))
           (if (and (= (strcase (mpc:trim (substr line 1 v))) "SYMB_BLOCK")
                    (= (strcase (mpc:trim (substr line (+ v 2)))) (strcase blk)))
             (setq found cur)))))
      (close fp)))
  found)

;;; --------------------------------------------------------------------------
;;; PUBLIC: change a point's code
;;; --------------------------------------------------------------------------
;;; This is what "Update Points..." would do for the Symb Code field, minus the
;;; dialog. There is no ARX entry point for it -- c:trupdapt is
;;; (tra_runfun traupdpt_a nil), a zero-argument call, so traupdpt_a IS the
;;; dialog rather than a headless twin of it, and the ARX exports nothing like
;;; trsetpcod_a. So we retarget the block ourselves.
;;;
;;; The insert is modified IN PLACE, never erased and re-inserted: it carries the
;;; PIT_PNT xdata that makes it a MapPit point at all, and entmod preserves that
;;; where re-inserting would drop it and leave an orphan block.
;;;
;;; Blocks for different codes rarely declare the same attributes -- a tree
;;; (2801) has DIAMETER, TYPE and TOP_DIAMETER that a height point (1502) does
;;; not -- so after the swap the insert must be reconciled with its new
;;; definition, or it is left malformed. -ATTSYNC does that: it keeps the values
;;; of tags present in both, adds the new ones with their defaults, and applies
;;; the new block's attribute positions and visibility flags.

;;; Shared validation for anything that recodes: nil when code is usable, else
;;; an ERROR string. Returns via mpc:code-info's result being stashed by the
;;; caller -- call (mpc:code-info code) again after this passes.
(defun mpc:recode-check (code / info)
  (cond
    ((not (or (numberp code) (= (type code) 'STR)))
     "ERROR: code must be a number or a numeric string, e.g. 2801.")
    ((and (numberp code) (> (fix code) 32767))
     (strcat "ERROR: code " (mpc:num code) " exceeds 32767 -- xdata group 1070"
             " is a signed 16-bit slot and cannot store it."))
    ((not (mpc:pcod-path))
     "ERROR: cannot locate the active point-code table. Check TR_CFG.INI [GENERAL] SYSTEM and the system manifest's [INI] PCOD entry.")
    ((not (setq info (mpc:code-info code)))
     (strcat "ERROR: point code " (mpc:num code) " is not defined in "
             (mpc:safe (mpc:pcod-path))))
    ((not (mpc:ensure-block (car info)))
     (strcat "ERROR: code " (mpc:num code) " needs block " (mpc:safe (car info))
             ", which is not defined in this drawing and could not be loaded from"
             " the code system's symbol folder. Insert it by hand once and retry."))
    (t nil)))

;;; The recode itself, guard-free: callers run it inside their OWN mpc:with-guard
;;; (the guard is not reentrant -- mpc:shim-on inside an active shim would save
;;; the shims as "originals" and restore them permanently -- so public functions
;;; must never call each other's guarded paths).
;;;
;;; en must already be validated. Performs: target layer creation, block
;;; retarget (in place when the attribute sets match, else reinsert -- see the
;;; comments below at mpc:reinsert-point), xdata 1070 write, and the mapping
;;; (xdata 1000) fix. Returns (list new-en how mapstr-or-nil).
(defun mpc:recode-core (en code info / newblk newlay d how mapstr)
  (setq newblk (car info)
        newlay (cadr info))
  (mpc:ensure-layer newlay)
  (if (mpc:same-tags en newblk)
    ;; Fast path: same attribute set -- retarget in place, keeping the entity
    ;; handle and the PIT_PNT xdata untouched.
    (progn
      (setq how "in-place" d (entget en))
      (setq d (subst (cons 2 newblk) (assoc 2 d) d))
      (if newlay (setq d (subst (cons 8 newlay) (assoc 8 d) d)))
      (entmod d)
      (entupd en))
    ;; Rebuild path: different attribute sets. Retargeting alone would leave an
    ;; insert with fewer ATTRIBs than its definition declares (-ATTSYNC does NOT
    ;; add the missing ones -- observed), so the insert is replaced and its
    ;; xdata carried across by hand.
    (progn
      (setq how "rebuild")
      (setq en (mpc:reinsert-point en newblk newlay))))
  ;; The block is only the visible half: the next database operation resyncs
  ;; the block FROM the xdata code, so 1070 must be written or everything
  ;; above is silently undone.
  (mpc:xd-set-code en code)
  ;; And the mapping string is looked up by block name, so a recoded point
  ;; needs one consistent with its NEW block.
  (setq mapstr (mpc:map-for-block en newblk code))
  (if mapstr (mpc:xd-put en (list (cons 1000 mapstr))))
  (list en how mapstr))

(defun tr-cli-set-point-code (name code / bad info)
  (setq bad (cond ((mpc:arx-check))
                  ((mpc:need-str name "point name"))
                  ((mpc:recode-check code))))
  (if bad
    bad
    (progn
      (setq info (mpc:code-info code))
      (mpc:with-guard
        (function
          (lambda ( / found en cnt oldblk oldcode before after rc)
            (setq found (mpc:find-point name)
                  en    (car found)
                  cnt   (cdr found))
            (cond
              ((not en)
               (strcat "ERROR: point " (mpc:safe name) " not found among "
                       (mpc:num (sslength (mpc:point-ss))) " MapPit points"))
              ((> cnt 1)
               (strcat "ERROR: " (mpc:num cnt) " points are named "
                       (mpc:safe name) "; refusing to guess which one to change"))
              (t
               (setq oldblk  (cdr (assoc 2 (entget en)))
                     oldcode (mpc:block-code oldblk)
                     before  (mpc:atts-str (mpc:atts en))
                     rc      (mpc:recode-core en code info)
                     en      (car rc)
                     after   (mpc:atts-str (mpc:atts en)))
               (strcat "OK set-point-code " (mpc:safe name) " "
                       (if oldcode (mpc:safe oldcode) "?") "->" (mpc:num code)
                       " block=" (mpc:safe oldblk) "->" (mpc:safe (car info))
                       " layer=" (mpc:safe (cadr info))
                       (if (caddr info) (strcat " desc=" (mpc:safe (caddr info))) "")
                       " method=" (cadr rc)
                       " map=" (if (caddr rc)
                                 (strcat "[" (mpc:safe (caddr rc)) "]")
                                 "UNCHANGED(no-template,underived)")
                       " attribs=" (mpc:num (length (mpc:atts en)))
                       "/" (mpc:num (length (mpc:block-tags (car info))))
                       " xdata=" (if (mpc:has-pit-xdata en) "kept" "LOST")
                       " xdcode=" (if (mpc:xd-code en) (mpc:num (mpc:xd-code en)) "NOT-SET")
                       " before[" before "] after[" after "]"
                       " -- run (tr-cli-run \"trbldpts_a\") to re-register the database")))))))))

;;; --------------------------------------------------------------------------
;;; PUBLIC: a point's MARK -- value and visibility
;;; --------------------------------------------------------------------------
;;; The MARK attribute holds the per-code fixed Hebrew abbreviation on coded
;;; symbols (FIXED_MARK = ON). Its value is legacy-encoded Hebrew in VISUAL
;;; order -- bytes, not text, as far as automation is concerned. Values
;;; therefore travel as LISTS OF BYTE CODES, e.g. '(234 229 235), and reports
;;; show byte lists; raw Hebrew would break the JSON transport.
;;;
;;;   value: string (ASCII only), list of byte codes, or nil = leave unchanged.
;;;   show:  nil = leave, 0 = hide, anything else = show.

(defun tr-cli-set-point-mark (name value show / bad found en cnt tag val)
  (setq bad (cond ((mpc:arx-check)) ((mpc:need-str name "point name"))))
  (cond
    (bad bad)
    ((not (member (type value) '(STR LIST nil)))
     "ERROR: value must be a string, a list of byte codes like (234 229 235), or nil to leave it.")
    (t
     (setq found (mpc:find-point name)
           en    (car found)
           cnt   (cdr found))
     (cond
       ((not en)
        (strcat "ERROR: point " (mpc:safe name) " not found among "
                (mpc:num (sslength (mpc:point-ss))) " MapPit points"))
       ((> cnt 1)
        (strcat "ERROR: " (mpc:num cnt) " points are named " (mpc:safe name)
                "; refusing to guess which one to change"))
       (t
        (setq tag (mpc:mark-tag en))
        (if (not (mpc:att-ent en tag))
          (strcat "ERROR: point " (mpc:safe name) " has no " (mpc:safe tag)
                  " attribute (block " (mpc:safe (cdr (assoc 2 (entget en)))) ")")
          (mpc:with-guard
            (function
              (lambda ( / fl)
                ;; A byte-code list becomes the string inside LISP, so the
                ;; Hebrew bytes never touch the transport.
                (setq val (cond
                            ((= (type value) 'LIST)
                             (apply 'strcat (mapcar 'chr value)))
                            (value)
                            (t nil)))
                (if val (mpc:set-att en tag val))
                (if show
                  (setq fl (mpc:att-set-vis en tag (/= show 0)))
                  (setq fl (mpc:att-flags en tag)))
                (strcat "OK set-point-mark " (mpc:safe name)
                        " tag=" (mpc:safe tag)
                        " bytes=" (mpc:bytes (cdr (assoc tag (mpc:atts en))))
                        " flag70=" (mpc:num fl)
                        " vis=" (if (= 0 (logand fl 1)) "yes" "no")))))))))))

;;; --------------------------------------------------------------------------
;;; PUBLIC: apply a learned template to a point
;;; --------------------------------------------------------------------------
;;; Same operation as tr-cli-match-point, except the template comes from the
;;; knowledge base instead of a sibling point in this drawing. That is the
;;; whole point of learning from old drawings: "turn point 1 into a כוך" works
;;; even in a drawing that contains no כוך to copy from.
;;;
;;;   name      the point's NAME attribute
;;;   code      target point code (int)
;;;   mapstr    xdata 1000 mapping string, or nil to derive/keep
;;;   markbytes list of byte codes for the MARK value, or nil to leave it
;;;   markvis   T show / 0 hide / nil leave
;;;
;;; The block and layer are NOT passed in: they are looked up from the code
;;; table by mpc:code-info, so a stale KB can never point a code at the wrong
;;; block. The KB supplies the things the INI does not know -- the exact
;;; mapping string and the MARK as this office really writes it.

(defun tr-cli-apply-template (name code mapstr markbytes markvis / bad info)
  (setq bad (cond ((mpc:arx-check))
                  ((mpc:need-str name "point name"))
                  ((mpc:recode-check code))))
  (if bad
    bad
    (progn
      (setq info (mpc:code-info code))
      (mpc:with-guard
        (function
          (lambda ( / found en cnt oldblk oldcode rc mtag fl val)
            (setq found (mpc:find-point name)
                  en    (car found)
                  cnt   (cdr found))
            (cond
              ((not en)
               (strcat "ERROR: point " (mpc:safe name) " not found among "
                       (mpc:num (sslength (mpc:point-ss))) " MapPit points"))
              ((> cnt 1)
               (strcat "ERROR: " (mpc:num cnt) " points are named " (mpc:safe name)
                       "; refusing to guess which one to change"))
              (t
               (setq oldblk  (cdr (assoc 2 (entget en)))
                     oldcode (cond ((mpc:xd-code en)) ((mpc:block-code oldblk)) (0)))
               (setq rc (mpc:recode-core en code info)
                     en (car rc))
               ;; The KB's mapping wins when supplied -- it was observed on a
               ;; real point of this code rather than derived.
               (if (and mapstr (= (type mapstr) 'STR) (/= mapstr ""))
                 (mpc:xd-put en (list (cons 1000 mapstr))))
               (setq mtag (mpc:mark-tag en))
               (if (and markbytes (mpc:att-ent en mtag))
                 (progn
                   (setq val (apply 'strcat (mapcar 'chr markbytes)))
                   (mpc:set-att en mtag val)))
               (if (and markvis (mpc:att-ent en mtag))
                 (setq fl (mpc:att-set-vis en mtag (/= markvis 0)))
                 (setq fl (mpc:att-flags en mtag)))
               (strcat "OK apply-template " (mpc:safe name)
                       " code=" (mpc:num oldcode) "->" (mpc:num code)
                       " block=" (mpc:safe oldblk) "->" (mpc:safe (car info))
                       (if (caddr info) (strcat " desc=" (mpc:safe (caddr info))) "")
                       " method=" (cadr rc)
                       " map=" (if (mpc:xd-get en 1000)
                                 (strcat "[" (mpc:safe (mpc:xd-get en 1000)) "]")
                                 "none")
                       " mark=" (mpc:safe mtag)
                       " bytes=" (mpc:bytes (cdr (assoc mtag (mpc:atts en))))
                       " flag70=" (if fl (mpc:num fl) "?")
                       " vis=" (if (and fl (= 0 (logand fl 1))) "yes" "no")
                       " xdcode=" (if (mpc:xd-code en) (mpc:num (mpc:xd-code en)) "NOT-SET")
                       " -- run (tr-cli-run \"trbldpts_a\") to re-register the database")))))))))

;;; --------------------------------------------------------------------------
;;; PUBLIC: make one point match another
;;; --------------------------------------------------------------------------
;;; The whole "make point 1 like point 3" operation in one guarded pass:
;;; recode to the template's code, copy the template's mapping string verbatim,
;;; copy its MARK value byte-for-byte (inside LISP -- nothing crosses the
;;; transport), and match its MARK visibility. NAME, HEIGHT, position, rotation
;;; and scale of the point being changed are preserved.

(defun tr-cli-match-point (name templatename / bad f1 f2 en tpl c1 c2 tcode info bad2)
  (setq bad (cond ((mpc:arx-check))
                  ((mpc:need-str name "point name"))
                  ((mpc:need-str templatename "template point name"))))
  (cond
    (bad bad)
    ((= name templatename) "ERROR: a point cannot be its own template.")
    (t
     (setq f1 (mpc:find-point name)        en  (car f1) c1 (cdr f1)
           f2 (mpc:find-point templatename) tpl (car f2) c2 (cdr f2))
     (cond
       ((not en)
        (strcat "ERROR: point " (mpc:safe name) " not found among "
                (mpc:num (sslength (mpc:point-ss))) " MapPit points"))
       ((not tpl)
        (strcat "ERROR: template point " (mpc:safe templatename) " not found"))
       ((> c1 1)
        (strcat "ERROR: " (mpc:num c1) " points are named " (mpc:safe name)))
       ((> c2 1)
        (strcat "ERROR: " (mpc:num c2) " points are named " (mpc:safe templatename)))
       ((eq en tpl) "ERROR: those are the same entity.")
       ((not (setq tcode (mpc:xd-code tpl)))
        (strcat "ERROR: template point " (mpc:safe templatename)
                " carries no xdata code -- not usable as a template"))
       ((setq bad2 (mpc:recode-check tcode)) bad2)
       (t
        (setq info (mpc:code-info tcode))
        (mpc:with-guard
          (function
            (lambda ( / oldblk oldcode tmap ttag tval tflags rc mtag fl)
              (setq oldblk  (cdr (assoc 2 (entget en)))
                    oldcode (cond ((mpc:xd-code en)) ((mpc:block-code oldblk)) (0))
                    tmap    (mpc:xd-get tpl 1000)
                    ttag    (mpc:mark-tag tpl)
                    tval    (cdr (assoc ttag (mpc:atts tpl)))
                    tflags  (mpc:att-flags tpl ttag))
              ;; Recode to the template's code (block, layer, 1070, mapping).
              (setq rc (mpc:recode-core en tcode info)
                    en (car rc))
              ;; The template's own mapping beats a derived one -- verbatim.
              (if tmap (mpc:xd-put en (list (cons 1000 tmap))))
              ;; MARK: copy the template's value byte-for-byte and match its
              ;; visibility (bit 1 of flags 70).
              (setq mtag (mpc:mark-tag en))
              (if (and tval (mpc:att-ent en mtag))
                (mpc:set-att en mtag tval))
              (if (and tflags (mpc:att-ent en mtag))
                (setq fl (mpc:att-set-vis en mtag (= 0 (logand tflags 1))))
                (setq fl (mpc:att-flags en mtag)))
              (strcat "OK match-point " (mpc:safe name) " -> like " (mpc:safe templatename)
                      " code=" (mpc:num oldcode) "->" (mpc:num tcode)
                      " block=" (mpc:safe oldblk) "->" (mpc:safe (car info))
                      (if (caddr info) (strcat " desc=" (mpc:safe (caddr info))) "")
                      " method=" (cadr rc)
                      " map=" (if (cond (tmap) ((caddr rc)))
                                (strcat "[" (mpc:safe (cond (tmap) ((caddr rc)))) "]")
                                "UNCHANGED")
                      " mark=" (mpc:safe mtag)
                      " bytes=" (mpc:bytes (cdr (assoc mtag (mpc:atts en))))
                      " flag70=" (if fl (mpc:num fl) "?")
                      " vis=" (if (and fl (= 0 (logand fl 1))) "yes" "no")
                      " xdcode=" (if (mpc:xd-code en) (mpc:num (mpc:xd-code en)) "NOT-SET")
                      " -- run (tr-cli-run \"trbldpts_a\") to re-register the database")))))))))

;;; Does this insert already carry exactly the attributes its target block wants?
(defun mpc:same-tags (en blk / have want ok)
  (setq have (mapcar 'car (mpc:atts en))
        want (mpc:block-tags blk)
        ok   (= (length have) (length want)))
  (if ok (foreach tg want (if (not (member tg have)) (setq ok nil))))
  ok)

(defun mpc:has-pit-xdata (en / d)
  (setq d (entget en (list "PIT_PNT")))
  (and (assoc -3 d) t))

;;; Set one attribute value on an insert; nil if the tag is not there.
(defun mpc:set-att (en tag val / e d done)
  (setq e (entnext en) done nil)
  (while (and e (not done) (/= (cdr (assoc 0 (setq d (entget e)))) "SEQEND"))
    (if (and (= (cdr (assoc 0 d)) "ATTRIB") (= (cdr (assoc 2 d)) tag))
      (progn (entmod (subst (cons 1 val) (assoc 1 d) d)) (entupd e) (setq done t)))
    (setq e (entnext e)))
  done)

;;; --------------------------------------------------------------------------
;;; ATTRIB visibility and value plumbing
;;; --------------------------------------------------------------------------
;;; Attribute visibility is per-ATTRIB: DXF group 70 bit 1 set = invisible.
;;; That is the only mechanism -- the vendor never touches ATTMODE (verified:
;;; zero hits in all vendor LISP and in the ARX strings), so the sysvar stays
;;; untouched here too. entupd on the ATTRIB alone does not always repaint;
;;; update the parent INSERT as well.

;;; Split on a separator char, dropping empty tokens.
;;; (mpc:split moved to tr_cli_core.lsp -- generic helper needed at core load time.)

;;; A string as its ASCII byte codes: "(234 229 235)". The ONLY safe way to
;;; report Hebrew attribute values -- raw bytes >126 through the JSON bridge
;;; produce invalid JSON and the call dies as a timeout; mpc:safe would turn
;;; them into indistinguishable '?'. Byte lists are lossless AND transportable.
(defun mpc:bytes (s / i out)
  (setq out "(" i 1)
  (if (= (type s) 'STR)
    (while (<= i (strlen s))
      (setq out (strcat out (if (> i 1) " " "") (itoa (ascii (substr s i 1))))
            i   (1+ i))))
  (strcat out ")"))

;;; The ATTRIB entity carrying `tag` on insert `en`, or nil.
(defun mpc:att-ent (en tag / e d hit)
  (setq e (entnext en) hit nil)
  (while (and e (not hit) (/= (cdr (assoc 0 (setq d (entget e)))) "SEQEND"))
    (if (and (= (cdr (assoc 0 d)) "ATTRIB") (= (cdr (assoc 2 d)) tag))
      (setq hit e))
    (setq e (entnext e)))
  hit)

;;; The ATTRIB's group-70 flags, or nil when the tag is absent.
(defun mpc:att-flags (en tag / ae)
  (setq ae (mpc:att-ent en tag))
  (if ae (cdr (assoc 70 (entget ae))) nil))

;;; Show (T) or hide (nil) one attribute: clear/set bit 1 of its group 70.
;;; Returns the new flags, or nil when the tag is absent.
(defun mpc:att-set-vis (en tag show / ae d fl new)
  (setq ae (mpc:att-ent en tag))
  (if (not ae)
    nil
    (progn
      (setq d  (entget ae)
            fl (cdr (assoc 70 d))
            new (if show (logand fl -2) (logior fl 1)))
      (if (/= new fl)
        (progn (entmod (subst (cons 70 new) (assoc 70 d) d)) (entupd ae)))
      (entupd en)
      new)))

;;; A block definition's ATTDEF for `tag`: (default-value flags70), or nil.
;;; The fixed Hebrew MARK abbreviations are not in the HANIT INI (MARK_TEXT is
;;; a legacy-system key) -- when they are anywhere static, it is here, as the
;;; ATTDEF default the block was drawn with.
(defun mpc:attdef-info (bn tag / e d out)
  (setq e (tblobjname "BLOCK" bn) out nil)
  (if e
    (progn
      (setq e (cdr (assoc -2 (entget e))))
      (while (and e (not out))
        (setq d (entget e))
        (if (and (= (cdr (assoc 0 d)) "ATTDEF") (= (cdr (assoc 2 d)) tag))
          (setq out (list (cdr (assoc 1 d)) (cdr (assoc 70 d)))))
        (setq e (entnext e)))))
  out)

;;; --------------------------------------------------------------------------
;;; The attribute-mapping string (xdata group 1000)
;;; --------------------------------------------------------------------------
;;; Format (recovered from the ARX format string '%s %s %s %s %s %d'):
;;;   "<NAME_ATT> <MARK_ATT> <heightM> <heightC> <height> <digit>"
;;; In HANIT every code has HEIGHTC_ATT = NONE, so the metre/centimetre split
;;; collapses to "* *" and the single height tag sits in slot 5:
;;;   "NAME MARK * * HEIGHT 1"
;;; The trailing digit tracks FIXED_MARK (ON = 1). The ARX looks this mapping
;;; up BY BLOCK NAME ("Can't find att mapping for block name %s"), so a point
;;; whose block changed MUST get a mapping consistent with the new block --
;;; carrying the old one leaves the point half-recoded.

;;; Derive the mapping for a code from the INI. Only the verified
;;; HEIGHTC_ATT = NONE form is derivable; anything else returns nil rather
;;; than guessing at a format never observed.
(defun mpc:map-string (code / p sec nm mk hm hc fm)
  (setq p (mpc:pcod-path))
  (if (not p)
    nil
    (progn
      (setq sec (if (= (type code) 'STR) code (itoa (fix code)))
            nm  (cond ((mpc:ini-value p sec "NAME_ATT")) ("NAME"))
            mk  (cond ((mpc:ini-value p sec "MARK_ATT")) ("MARK"))
            hm  (cond ((mpc:ini-value p sec "HEIGHTM_ATT")) ("HEIGHT"))
            hc  (cond ((mpc:ini-value p sec "HEIGHTC_ATT")) ("NONE"))
            fm  (mpc:ini-value p sec "FIXED_MARK"))
      (if (= (strcase hc) "NONE")
        (strcat nm " " mk " * * " hm " "
                (if (and fm (= (strcase fm) "ON")) "1" "0"))
        nil))))

;;; Another PIT_PNT insert with block `blk`, other than `exclude`. The best
;;; source of truth for mapping and MARK: a point MapPit itself inserted.
(defun mpc:find-template (blk exclude / ss i n en hit)
  (setq ss (mpc:point-ss) n (if ss (sslength ss) 0) i 0 hit nil)
  (while (and (< i n) (not hit))
    (setq en (ssname ss i))
    (if (and (not (eq en exclude))
             (= (strcase (cdr (assoc 2 (entget en)))) (strcase blk)))
      (setq hit en))
    (setq i (1+ i)))
  hit)

;;; Mapping for a point that now carries block `blk` / code `code`: copied from
;;; a sibling of that block when one exists (exact truth), else derived from
;;; the INI, else nil.
(defun mpc:map-for-block (en blk code / tpl m)
  (setq tpl (mpc:find-template blk en))
  (cond
    ((and tpl (setq m (mpc:xd-get tpl 1000))) m)
    ((mpc:map-string code))
    (t nil)))

;;; Which attribute tag holds the mark, per the mapping (token 2). "*" or a
;;; missing mapping falls back to the conventional "MARK".
(defun mpc:mark-tag (en / m toks tag)
  (setq m (mpc:xd-get en 1000))
  (if (= (type m) 'STR)
    (progn
      (setq toks (mpc:split m " ")
            tag  (cadr toks))
      (if (and tag (/= tag "*")) tag "MARK"))
    "MARK"))

;;; Replace a point insert with a fresh one of `blk`, reproducing its position,
;;; scale, rotation and normal, restoring the attribute values it had, and
;;; re-attaching its MapPit xdata. Returns the new entity name.
;;;
;;; ATTREQ is forced to 0 for the insert: these symbol blocks carry attributes,
;;; and with it on AutoCAD prompts for every value and hangs the bridge.
(defun mpc:reinsert-point (en blk lay / d pt xs ys zs rot nrm xd atts oatt new nd)
  (setq d    (entget en (list "*"))
        pt   (cdr (assoc 10 d))
        xs   (cdr (assoc 41 d))
        ys   (cdr (assoc 42 d))
        zs   (cdr (assoc 43 d))
        rot  (cdr (assoc 50 d))
        nrm  (assoc 210 d)
        xd   (assoc -3 d)
        atts (mpc:atts en))
  (if (not xs) (setq xs 1.0))
  (if (not ys) (setq ys xs))
  (if (not zs) (setq zs xs))
  (if (not rot) (setq rot 0.0))
  (entdel en)
  (setq oatt (getvar "ATTREQ"))
  (setvar "ATTREQ" 0)
  ;; Rotation is stored in radians but the command prompt reads degrees.
  (mpc:cmd (function
             (lambda ()
               (command "_.-insert" blk pt xs ys (* rot (/ 180.0 pi))))))
  (setvar "ATTREQ" oatt)
  (setq new (entlast) nd (entget new))
  ;; Layer, exact Z scale and normal, none of which -INSERT took.
  (if lay (setq nd (subst (cons 8 lay) (assoc 8 nd) nd)))
  (if (assoc 43 nd) (setq nd (subst (cons 43 zs) (assoc 43 nd) nd)))
  (if (and nrm (assoc 210 nd)) (setq nd (subst nrm (assoc 210 nd) nd)))
  (entmod nd)
  ;; Restore the survey values; tags only in the new block keep their defaults.
  (foreach a atts (mpc:set-att new (car a) (cdr a)))
  ;; Re-attach the MapPit xdata -- this is what makes it a point rather than
  ;; just a block that looks like one.
  (if xd (entmod (append (entget new) (list xd))))
  (entupd new)
  new)

;;; Define a block in the drawing if it is not already there, by pulling its DWG
;;; out of the code system's symbol folder ([GENERAL] DWG_PATH in the system
;;; manifest, e.g. HANIT\dwg\M2801_E.dwg).
;;;
;;; -INSERT with "name=path" is the standard way to define a block from a file,
;;; but it also places one. So we place it, then erase it: the definition stays
;;; in the block table, which is all we want. ATTREQ is forced to 0 first --
;;; these symbol blocks carry attributes, and with ATTREQ on, AutoCAD would
;;; prompt for each value and hang the bridge.
(defun mpc:ensure-block (bn / dir path oatt r)
  (cond
    ((tblsearch "BLOCK" bn) t)
    ((not (setq dir (mpc:ini-value (mpc:system-ini) "GENERAL" "DWG_PATH"))) nil)
    ((not (findfile (setq path (strcat (mpc:abs-path dir) "\\" bn ".dwg")))) nil)
    ((/= 0 (getvar "CMDACTIVE")) nil)
    (t
     (setq oatt (getvar "ATTREQ"))
     (setvar "ATTREQ" 0)
     (setq r (mpc:cmd (function
                        (lambda ()
                          (command "_.-insert" (strcat bn "=" path)
                                   "0,0" "1" "1" "0")))))
     (setvar "ATTREQ" oatt)
     ;; Drop the placement; keep the definition.
     (if (and (mpc:ok r) (entlast) (= 0 (getvar "CMDACTIVE")))
       (mpc:call 'entdel (list (entlast))))
     (and (tblsearch "BLOCK" bn) t))))

;;; Create a layer if absent, taking colour and linetype from the prototype
;;; table so it matches what MapPit itself would create.
(defun mpc:ensure-layer (lay / proto col lt)
  (if (and lay (/= lay "") (not (tblsearch "LAYER" lay)))
    (progn
      (setq proto (mpc:layer-proto lay)
            col   (car proto)
            lt    (cadr proto))
      (mpc:call 'entmake
                (list (list '(0 . "LAYER") '(100 . "AcDbSymbolTableRecord")
                            '(100 . "AcDbLayerTableRecord") (cons 2 lay) '(70 . 0)
                            (cons 62 (if (and col (> (atoi col) 0)) (atoi col) 7)))))
      (if (and lt (/= lt "") (tblsearch "LTYPE" lt))
        (mpc:cmd (function (lambda () (command "_.-layer" "_lt" lt lay "")))))
      t)
    nil))

;;; Quick Measure (c:ddd) -- plan distance between two points, Z ignored.
;;; Pure arithmetic: no drawing change, no ARX, nothing to guard.
(defun tr-cli-measure (p1 p2)
  (if (not (and p1 p2 (= (type p1) 'LIST) (= (type p2) 'LIST)))
    "ERROR: pass two point lists, e.g. (tr-cli-measure '(100.0 200.0) '(150.0 240.0))."
    (strcat "OK distance="
            (rtos (distance (list (car p1) (cadr p1) 0.0)
                            (list (car p2) (cadr p2) 0.0)) 2 4))))

;;; --------------------------------------------------------------------------
;;; Annotation
;;; --------------------------------------------------------------------------
;;; Annotate single (c:tranots). The ARX takes everything as arguments:
;;;   (TRINSANOTBYLSP_A <code> <point> <height> <rotation-RADIANS> <text>)
;;;
;;; <code> must exist as a [section] in the ACTIVE annotation ini, which
;;; depends on the configured code system -- with the HANIT system that is
;;; HANIT\INI\Hanit_ANOT.INI, with the legacy system TRA_SYS\INI\TR_ANOT.INI.
;;; A code valid in one is not necessarily valid in the other. If nothing
;;; appears, that is the first thing to check.
;;;
;;; Rotation is in RADIANS, not degrees.

(defun tr-cli-annotate (code pt height rot text / bad)
  (setq bad (mpc:arx-check))
  (cond
    (bad bad)
    ((not (and pt (= (type pt) 'LIST)))
     "ERROR: pt must be a point list, e.g. '(1000.0 2000.0 0.0).")
    ((null code) "ERROR: an annotation code is required (an integer section in the active anot ini).")
    (t
     (mpc:with-guard
       (function
         (lambda ( / r)
           (setq r (mpc:call 'TRINSANOTBYLSP_A
                             (list code pt
                                   (if height height 0.0)
                                   (if rot rot 0.0)
                                   (if text text ""))))
           (if (mpc:ok r)
             (strcat "OK annotate code=" (mpc:num code)
                     " at " (rtos (car pt) 2 3) "," (rtos (cadr pt) 2 3))
             (strcat "ERROR: TRINSANOTBYLSP_A failed: " (mpc:val r)
                     " -- check the code exists in the active annotation ini"))))))))

(princ)
"tr_cli_layers 1.0 loaded"
