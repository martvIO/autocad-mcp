;;; ==========================================================================
;;; tr_cli_ddt.lsp -- Dialog-free equivalents of the MapPit/Pitron DCL commands
;;; ==========================================================================
;;;
;;; Requires tr_cli_core.lsp to be loaded first.
;;;
;;; Each function below replaces one stock command that would otherwise open a
;;; modal dialog. The arguments ARE the dialog fields: instead of a human
;;; ticking boxes, the caller passes the values. Everything else -- config
;;; write, selection set, ARX call, post-processing -- follows the vendor code
;;; in TRA_LSP\TRA_DDT.LSP and TRA_LSP\tr_taba.lsp step for step.
;;;
;;; SHARED ARGUMENTS
;;;   lcode    string, the layers code. "" = no code filter (what the vendor
;;;            stores when the "Only with code" toggle is off). nil = leave
;;;            whatever is currently configured. Only A-Z and 0-9 are legal --
;;;            the dialogs refuse anything else and so does this.
;;;   seltype  1 = All entities (the ARX walks the whole drawing)
;;;            2 = entities on visible layers only
;;;            (3 = interactive pick: rejected, it would hang the bridge)
;;;   chkpts   1 = "check for missing points", 0 = off, nil = leave as-is
;;;   doins    whether to run the drawing-insert step that the stock UI runs
;;;            after you click OK on the Errors & Notes dialog:
;;;              T       always
;;;              nil     never -- compute, read the errors, draw later with
;;;                      the tr-cli-insert-* functions
;;;              "auto"  only if the pass reported notes or errors. This is
;;;                      what the vendor actually does: its gate is
;;;                      (if (= (tr_ne_dialog) 1) ...) and tr_ne_dialog
;;;                      returns nil on a silent pass, so nothing is drawn.
;;;
;;; RETURN: a single-line string, "OK ..." or "ERROR: ...", always ending with
;;;         NOTES[...] ERRORS[...] read back from tr_nts.trs / tr_errs.trs.
;;; ==========================================================================

(if (not (type mpc:run))
  (princ "\ntr_cli_ddt: tr_cli_core.lsp must be loaded first!"))

;;; Accept 1 / "1" / T as on, 0 / "0" / nil as off.
(defun mpc:truthy (v)
  (cond ((null v) nil)
        ((numberp v) (/= v 0))
        ((= (type v) 'STR) (/= (atoi v) 0))
        (t t)))

(defun mpc:lcode-err (lcode)
  (strcat "ERROR: invalid layer code " (mpc:safe (vl-princ-to-string lcode))
          " -- the dialogs accept A-Z and 0-9 only. Use \"\" for no code filter."))

;;; --------------------------------------------------------------------------
;;; Add points -- replaces c:tr_points  (dialog "Add POINTS")
;;; --------------------------------------------------------------------------
;;; Scans the selection for line/arc endpoints that have no MapPit point block
;;; and registers the missing ones. doins then draws them (trgpnt_a).
;;; The vendor forces "check for missing points" off for this dialog.

(defun tr-cli-points (lcode seltype doins)
  (if (not (mpc:chk-lcode lcode))
    (mpc:lcode-err lcode)
    (mpc:run "add-points" 4 seltype
             (list (list "STR" 1 lcode)
                   (list "SPC" 13 0))
             'trgpnt_a
             doins)))

;;; --------------------------------------------------------------------------
;;; Modify lines & arcs -- replaces c:tr_linarc  (dialog "Modify LINES and ARCS")
;;; --------------------------------------------------------------------------
;;; WARNING: `chkpts` does NOT mean "check for missing points" here. This dialog
;;; overrides the shared tr_chkpt cluster with its own toggle on the same key
;;; chkpts_t, labelled "Erase lines & arcs without points" (TRA_DDT.DCL:28-31).
;;; Same config slot (SPC 13), completely different -- and destructive --
;;; meaning. Pass 0 unless you specifically want that deletion.
;;;
;;;   breakl  1 = "Break long lines", 0 = off, nil = leave as-is   (SPC 12)
;;;   replace 1 = convert in place: after the MapPit objects are drawn, erase
;;;               the original raw lines/arcs
;;;           0 = keep the originals and draw the MapPit copies on NEW_ layers
;;;
;;; REFUSED COMBINATION: replace with seltype 1.
;;; The vendor reaches the erase through (tra_filt_ss tra_ss filtlst), which is
;;; (command "_.select" tra_ss "") + (ssget "p" ...). With seltype 1 tra_ss is
;;; nil, so the vendor feeds nil into a live SELECT command: it erases nothing
;;; and can leave the command line wedged. There is no safe way to guess what
;;; it "meant" -- substituting (ssget "x" ...) would erase every line and arc
;;; in the drawing, across frozen layers and all layouts. So this combination
;;; is rejected and the caller is told to use seltype 2.

(defun mpc:linarc-filter ()
  (mpc:call 'TRsetCONSTANTS nil)
  (list <o '(0 . "LINE") '(0 . "ARC") '(0 . "POLYLINE") '(0 . "LWPOLYLINE") o>
        <n '(8 . "TR_ERROR*")   n>
        <n '(8 . "TR_BORDERS*") n>
        <n '(8 . "TR_ARC_DAT*") n>))

(defun tr-cli-linarc (lcode seltype chkpts breakl replace doins / rep)
  (setq rep (mpc:truthy replace))
  (cond
    ((not (mpc:chk-lcode lcode)) (mpc:lcode-err lcode))
    ((and rep (= (mpc:seltype-fix seltype) 1))
     "ERROR: replace mode needs seltype 2 (visible layers). With seltype 1 the stock command has no selection set to erase from -- it erases nothing and can wedge the command line. Use (tr-cli-linarc lcode 2 chkpts breakl 1 doins), or pass replace 0 to keep the originals and draw onto NEW_ layers.")
    (t
     (mpc:run "modify-lines-arcs" 4 seltype
              (list (list "STR" 1  lcode)
                    (list "SPC" 13 chkpts)
                    (list "SPC" 12 breakl))
              (if rep
                (function
                  (lambda ( / filt old)
                    (setq filt (mpc:linarc-filter)
                          old  (if tra_ss (tra_filt_ss tra_ss filt) nil))
                    (trgobj_a)
                    (if (and old (= 0 (getvar "CMDACTIVE")))
                      (command "_.erase" old ""))
                    (if (= 0 (getvar "CMDACTIVE")) (command "_.redraw"))
                    (setq old nil)))
                (function
                  (lambda () (trgobj_a "NEW_"))))
              doins))))

;;; --------------------------------------------------------------------------
;;; Parcel definition -- replaces c:tr_parc  (dialog "PARCELS DEFINITION")
;;; --------------------------------------------------------------------------
;;; Builds parcel (lot) topology from the coded boundary lines: works out which
;;; closed rings form parcels and registers them in the MapPit database.

(defun tr-cli-parc (lcode seltype chkpts)
  (if (not (mpc:chk-lcode lcode))
    (mpc:lcode-err lcode)
    (mpc:run "parcel-definition" 5 seltype
             (list (list "STR" 1  lcode)
                   (list "SPC" 13 chkpts))
             nil nil)))

;;; --------------------------------------------------------------------------
;;; Auto topology -- replaces c:tr_topo  (dialog "Auto Topology")
;;; --------------------------------------------------------------------------
;;;   lotstart  first number for newly created lots            (SPC 23)
;;;   lotsuffix text appended to generated lot names           (STR 3)
;;;
;;; The vendor's c:tr_topo opens the base-directory dialog first ("zeev - added
;;; to solve bug that crashed autocad"). We cannot do that headlessly, so
;;; instead we require that a base directory ALREADY resolves for reading --
;;; note the "r" mode: the write-mode fallback would resolve almost anywhere
;;; and the guard would never fire.

(defun tr-cli-topo (lcode seltype chkpts lotstart lotsuffix)
  (cond
    ((not (mpc:chk-lcode lcode)) (mpc:lcode-err lcode))
    ((not (mpc:proj-path "tr_nts.trs" "r"))
     "ERROR: no MapPit project directory resolves for this drawing. Auto Topology is known to crash AutoCAD without one -- the stock command opens the base-directory dialog first for exactly this reason. Run TRBASEDIR once, by hand, in AutoCAD, then retry.")
    (t
     (mpc:run "auto-topology" 44 seltype
              (list (list "STR" 1  lcode)
                    (list "SPC" 13 chkpts)
                    (list "SPC" 23 lotstart)
                    (list "STR" 3  lotsuffix))
              nil nil))))

;;; --------------------------------------------------------------------------
;;; Areas correlation -- replaces c:tr_cor_build  (dialog "AREAS CORRELATION")
;;; --------------------------------------------------------------------------
;;;   steps  number of correlation steps (SPC 14); the vendor default is 3.
;;; Builds the correlation database reconciling computed parcel areas against
;;; the officially registered areas. Writes tr_final.cor / tr_tabls.cor.

(defun tr-cli-corbuild (steps seltype chkpts)
  (mpc:run "areas-correlation-build" 6 seltype
           (list (list "SPC" 14 steps)
                 (list "SPC" 13 chkpts))
           nil nil))

;;; --------------------------------------------------------------------------
;;; Set gush to lots -- replaces c:tr_set_gush  (dialog "SET BLOCK(GUSH) TO LOTS")
;;; --------------------------------------------------------------------------
;;;   gushcode  the gush (cadastral block) layers code -- this dialog reads the
;;;             code box directly, with no "only with code" toggle.
;;; Assigns each parcel its gush number automatically.

(defun tr-cli-setgush (gushcode seltype chkpts)
  (if (not (mpc:chk-lcode gushcode))
    (mpc:lcode-err gushcode)
    (mpc:run "set-gush" 46 seltype
             (list (list "STR" 1  gushcode)
                   (list "SPC" 13 chkpts))
             nil nil)))

;;; --------------------------------------------------------------------------
;;; Parcels x Taba lots -- replaces c:tr_parts  (dialog "PARCELS X TABA LOTS")
;;; --------------------------------------------------------------------------
;;;   tabacode  "Taba Lots code (Last corr' step)" -- stored in SPC 14.
;;; Cross-references cadastral parcels against town-planning-scheme lots.

(defun tr-cli-parts (tabacode seltype chkpts)
  (mpc:run "parcels-x-taba-lots" 45 seltype
           (list (list "SPC" 14 tabacode)
                 (list "SPC" 13 chkpts))
           nil nil))

;;; --------------------------------------------------------------------------
;;; Single plan analysis -- replaces c:tr_plan  (dialog "SINGLE PLAN ANALYSIS")
;;; --------------------------------------------------------------------------

(defun tr-cli-plan (plancode seltype chkpts)
  (if (not (mpc:chk-lcode plancode))
    (mpc:lcode-err plancode)
    (mpc:run "single-plan-analysis" 47 seltype
             (list (list "STR" 1  plancode)
                   (list "SPC" 13 chkpts))
             nil nil)))

;;; --------------------------------------------------------------------------
;;; Multi plan analysis -- replaces c:tr_plans  (dialog "MULTY PLANS ANALYSIS")
;;; --------------------------------------------------------------------------

(defun tr-cli-plans (lastplancode seltype chkpts)
  (if (not (mpc:chk-lcode lastplancode))
    (mpc:lcode-err lastplancode)
    (mpc:run "multi-plan-analysis" 48 seltype
             (list (list "STR" 1  lastplancode)
                   (list "SPC" 13 chkpts))
             nil nil)))

;;; --------------------------------------------------------------------------
;;; Output ASCII files -- replaces c:TRoutFILES  (dialog "OUTPUT ASCII FILES")
;;; --------------------------------------------------------------------------
;;; Not a pitron call: each dialog toggle maps to one writer function run over
;;; the selection. Pass a list of format keys; they always run in the vendor's
;;; own order and duplicates are ignored.
;;;
;;;   "SRV"  cadastric-format files  -> tr_rsult.res, tr_area.tbl, *.srv
;;;   "PNT"  points file             -> tr_pnt.pnt
;;;   "YXZ"  points YXZ file         -> tr_pnt.yxz
;;;   "HEB"  lots file in hebrew     -> tr_rsult.heb
;;;   "LOT"  Idan file               -> tr_lot.lot
;;;   "DEF"  Regev file              -> tr_def.def
;;;   "ARE"  ARE file                -> tr_are.are
;;;
;;;   (tr-cli-outfiles '("PNT" "YXZ") 1)

(setq *MPC-OUTF*
  '(("SRV" trprsrv_a    "tr_rsult.res")
    ("PNT" trptprpnt_a  "tr_pnt.pnt")
    ("YXZ" trptpryxz_a  "tr_pnt.yxz")
    ("HEB" trprheb_a    "tr_rsult.heb")
    ("LOT" trprlot_a    "tr_lot.lot")
    ("DEF" trprrgv_a    "tr_def.def")
    ("ARE" trprare_a    "tr_are.are")))

;;; Normalise the caller's list to upper-case strings, reporting unknown keys.
(defun mpc:outf-wanted (formats / want bad k)
  (foreach f formats
    (setq k (if (= (type f) 'STR) (strcase f) (strcase (vl-princ-to-string f))))
    (if (assoc k *MPC-OUTF*)
      (if (not (member k want)) (setq want (cons k want)))
      (if (not (member k bad)) (setq bad (cons k bad)))))
  (list want bad))

(defun tr-cli-outfiles (formats seltype / bad wanted unknown)
  (setq bad     (mpc:arx-check)
        wanted  (mpc:outf-wanted formats)
        unknown (cadr wanted)
        wanted  (car wanted))
  (cond
    (bad bad)
    ((not (mpc:seltype-ok seltype)) (mpc:seltype-err seltype))
    ((not formats) "ERROR: no formats requested. Pass a list, e.g. '(\"PNT\" \"YXZ\").")
    ((not wanted)
     (strcat "ERROR: no recognised formats in " (mpc:safe (vl-princ-to-string formats))
             ". Valid keys: SRV PNT YXZ HEB LOT DEF ARE."))
    (t
     (mpc:with-guard
       (function
         (lambda ( / r ss done p)
           (mpc:archive-trs)
           (setq r (mpc:make-ss seltype))
           (if (not (mpc:ok r))
             (strcat "ERROR: out-files could not build a selection set: " (mpc:val r))
             (progn
               (setq ss (mpc:val r) tra_ss ss)
               (if (and (null ss) (/= (mpc:seltype-fix seltype) 1))
                 (strcat "OK out-files nothing to do (" (mpc:ss-desc ss seltype) ") "
                         (tr-cli-get-errors))
                 (progn
                   ;; vendor order, not caller order (TRA_DDT.LSP:765-771)
                   ;;
                   ;; Report what actually landed on disk, not just the path.
                   ;; trfulp_a in "r" mode hands back the path a file WOULD
                   ;; have, whether or not it exists -- reporting that as a
                   ;; success claims more than we know. A writer can legitimately
                   ;; produce nothing (no matching entities), and the caller
                   ;; needs to be able to tell that apart from a real export.
                   (foreach spec *MPC-OUTF*
                     (if (member (car spec) wanted)
                       (progn
                         (setq r (mpc:call (cadr spec) (list ss))
                               p (mpc:proj-path (caddr spec) "r"))
                         (setq done
                               (cons (strcat (car spec) "="
                                             (cond ((not (mpc:ok r))
                                                    (strcat "FAILED(" (mpc:val r) ")"))
                                                   ((and p (findfile p))
                                                    (strcat (mpc:safe p) ":"
                                                            (mpc:num (mpc:file-size p)) "b"))
                                                   (t "NO-FILE")))
                                     done)))))
                   (strcat "OK out-files " (mpc:ss-desc ss seltype)
                           " [" (mpc:join (reverse done) ", ") "]"
                           (if unknown
                             (strcat " ignored=" (mpc:join unknown ","))
                             "")
                           " " (tr-cli-get-errors))))))))))))

;;; --------------------------------------------------------------------------
;;; Standalone drawing-insert steps
;;; --------------------------------------------------------------------------
;;; The "draw the computed results" routines. In the stock UI most of these are
;;; reached through tra_runsel -> tr_select_dlg, which IS a dialog; calling the
;;; underlying ARX routine with (nil nil) is that dialog's "All entities"
;;; answer (TRA_SELD.LSP), so these are the headless equivalents.

(defun tr-cli-insert-points ()  (tr-cli-run-args "trgpnt_a" '(nil nil)))
(defun tr-cli-insert-fronts ()  (tr-cli-run-args "trgfro_a" '(nil nil)))
(defun tr-cli-insert-lots ()    (tr-cli-run-args "trglot_a" '(nil nil)))
(defun tr-cli-insert-areas ()   (tr-cli-run-args "trgare_a" '(nil nil)))
(defun tr-cli-insert-arcd ()    (tr-cli-run-args "trgarc_a" '(nil nil)))
(defun tr-cli-insert-borders () (tr-cli-run-args "trgbrd_a" '(nil nil)))

;;; c:trgerr is plain LISP with no dialog (TRA_UTL.LSP:609-624): it reads
;;; tr_error.dxf and colours the tr_errors* layers red. There is no trgerr_a
;;; in the ARX, so call the command function itself.
(defun tr-cli-insert-errors () (tr-cli-run "c:trgerr"))

;;; c:trgall's my_all_func, run headlessly in the vendor's order
;;; (TRA_UTL.LSP:442-449). There is no trgall_a in the ARX.
(defun tr-cli-insert-all ( / bad)
  (setq bad (mpc:arx-check))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / done r)
          (mpc:archive-trs)
          (foreach nm '("trgpnt_a" "trgfro_a" "trgare_a" "trgarc_a" "trglot_a")
            (setq r (mpc:call (read nm) '(nil nil))
                  done (cons (strcat nm "=" (if (mpc:ok r) "ok"
                                              (strcat "FAILED(" (mpc:val r) ")")))
                             done)))
          (strcat "OK insert-all [" (mpc:join (reverse done) ", ") "] "
                  (tr-cli-get-errors)))))))

(princ)
"tr_cli_ddt 1.1 loaded"
