;;; ==========================================================================
;;; tr_cli_more.lsp -- Extended dialog-free coverage for MapPit / Pitron
;;; ==========================================================================
;;;
;;; Requires tr_cli_core.lsp.
;;;
;;; tr_cli_ddt.lsp covers the 11 commands whose dialog is one of the big
;;; option boxes in tra_ddt.dcl. This file covers the OTHER two families of
;;; blocked command, which together account for most of the rest of the menus:
;;;
;;;   A. The tr_select_dlg family. ~30 commands call
;;;         (tra_runsel 'FUNC f1 f2 flag)  -- TRA_LSP\TRA_UTL.LSP:209
;;;      which calls tr_select_dlg (TRA_LSP\TRA_SELD.LSP), a DCL dialog whose
;;;      only job is to ask "All / Visible / Select". Its "All" answer is
;;;      literally (eval (list fun nil nil)) -- see TRA_SELD.LSP:22 and :40.
;;;      So the headless equivalent of ANY of those commands is
;;;         (FUNC nil nil)
;;;      That one fact unlocks the whole family; tr-cli-select-run is it.
;;;
;;;   B. The file-import family. tra_lot_imprt (TRA_UTL.LSP:154) is just
;;;         (getfiled ...) -> (pitron <code> <fullpath>)
;;;      so supplying the path directly removes the file picker entirely.
;;;
;;; Everything here runs inside mpc:with-guard, so the same restore guarantees
;;; apply as for the tr-cli-* wrappers in tr_cli_ddt.lsp.
;;; ==========================================================================

(if (not (type mpc:with-guard))
  (princ "\ntr_cli_more: tr_cli_core.lsp must be loaded first!"))

;;; --------------------------------------------------------------------------
;;; A. The tr_select_dlg family
;;; --------------------------------------------------------------------------

;;; Generic: run a routine the way tr_select_dlg's "All entities" answer would.
;;;   (tr-cli-select-run "trtcnv_a")
;;; Name must be a bare function name; an expression is refused (mpc:as-fn).
(defun tr-cli-select-run (fname) (tr-cli-run-args fname '(nil nil)))

;;; Some of these routines are ARX-only and some are LISP; either way the call
;;; shape is the same. Named wrappers for the ones the menus expose, so a
;;; caller does not have to know the internal routine name.
;;;
;;; Each corresponds to one menu item -- see MAPPIT_COMMANDS.md.

;;; --- Point / text conversion (MapPit menu, "Conv pts") ---
(defun tr-cli-conv-txt ()        (tr-cli-select-run "trtcnv_a"))     ; Conv TXT
(defun tr-cli-conv-pit ()        (tr-cli-select-run "trpitcnv_a"))   ; Conv PIT
(defun tr-cli-conv-med ()        (tr-cli-select-run "trmcnv_a"))     ; Conv MED
(defun tr-cli-conv-esd ()        (tr-cli-select-run "tresdcnv_a"))   ; Conv ESD
(defun tr-cli-points-to-blocks ()(tr-cli-select-run "trp2blk_a"))    ; points -> blocks

;;; --- Drawing-data inserts (Pitron menu, "Ins draw data") ---
;;; (the main ones live in tr_cli_ddt.lsp; these are the remainder)
(defun tr-cli-lot-number-text () (tr-cli-select-run "trlcnv_a"))     ; Numlot text

;;; NOT PROVIDED: "Insert heights" (c:trghigh, TRA_UTL.LSP:468). It calls
;;; trghigh_a, and there is no TRGHIGH symbol anywhere in pit2013_x64.ARX or in
;;; the LISP sources -- the stock command is itself dead code. (TRPHIGH does
;;; exist; that is a different routine, exposed below as tr-cli-points-heights.)

;;; --- Purges (Pitron menu, "Tools") ---
(defun tr-cli-purge-areas ()     (tr-cli-select-run "trpare_a"))     ; Purge areas
(defun tr-cli-purge-fronts ()    (tr-cli-select-run "trpfro_a"))     ; Purge fronts
(defun tr-cli-purge-arcd ()      (tr-cli-select-run "trparc_a"))     ; Purge arcd

;;; --- Height utilities ---
(defun tr-cli-points-heights ()  (tr-cli-select-run "trphigh_a"))
(defun tr-cli-point-names ()     (tr-cli-select-run "trdpnm_a"))

;;; Draw each parcel as a closed polyline, then colour those layers red.
;;; Reproduces c:trdrawpoly (TRA_UTL.LSP:501-511) without its selection dialog.
(defun tr-cli-draw-polylines ( / bad)
  (setq bad (mpc:arx-check))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / r)
          (mpc:archive-trs)
          (setq r (mpc:call 'trdpoly '(nil nil)))
          (if (= 0 (getvar "CMDACTIVE"))
            (command "_.layer" "color" "red" "tr_poly*" ""))
          (strcat (if (mpc:ok r)
                    "OK draw-polylines"
                    (strcat "ERROR: trdpoly failed: " (mpc:val r)))
                  " " (tr-cli-get-errors)))))))

;;; --------------------------------------------------------------------------
;;; Lot-block conversion from rival packages (Pitron menu, "Conv lots")
;;; --------------------------------------------------------------------------
;;; c:medlot2tr / c:esdlot2tr (TRA_UTL.LSP:273-301) each ask for a block name
;;; with getstring, then go through tr_select_dlg. Both blockers removed: the
;;; block name is an argument, and the "All" path builds ss1 exactly as the
;;; vendor's local helper does -- (if (not ss1) (setq ss1 (ssget "x" f1))).
;;;
;;;   kind    "MED" or "ESD"
;;;   bname   block name; nil uses the vendor default ("ARE*" / "LOT_3")

(defun tr-cli-lot2tr (kind bname / bad k)
  (setq bad (mpc:arx-check)
        k   (if (= (type kind) 'STR) (strcase kind) ""))
  (cond
    (bad bad)
    ((not (member k '("MED" "ESD")))
     "ERROR: kind must be \"MED\" or \"ESD\".")
    (t
     (if (or (null bname) (= bname ""))
       (setq bname (if (= k "MED") "ARE*" "LOT_3")))
     (mpc:with-guard
       (function
         (lambda ( / f1 ss r)
           (mpc:archive-trs)
           (mpc:call 'TRsetCONSTANTS nil)
           (setq f1 (append (list <a '(0 . "INSERT") (cons 2 bname) a>)
                            (if TRfilt0 TRfilt0 nil))
                 ss (ssget "x" f1))
           (if (not ss)
             (strcat "OK lot2tr " k " nothing matched block name "
                     (mpc:safe bname) " " (tr-cli-get-errors))
             (progn
               (setq r (mpc:call 'trglcnv (list ss k 1)))
               (strcat (if (mpc:ok r)
                         (strcat "OK lot2tr " k " entities=" (mpc:num (sslength ss))
                                 " block=" (mpc:safe bname))
                         (strcat "ERROR: trglcnv failed: " (mpc:val r)))
                       " " (tr-cli-get-errors))))))))))

;;; --------------------------------------------------------------------------
;;; Temporary <-> final lot numbers (Pitron menu, "Conv lots")
;;; --------------------------------------------------------------------------
;;; trtmp2fnl (TRA_UTL.LSP:304-312). Temporary lot numbers are the ones drawn
;;; in square brackets, e.g. [12].
;;;   totmp  1 = final -> temporary,  0 = temporary -> final

(defun tr-cli-tmp2fnl (totmp / bad t2)
  (setq bad (mpc:arx-check)
        t2  (cond ((= (type totmp) 'STR) (atoi totmp))
                  ((numberp totmp) (fix totmp))
                  (totmp 1)
                  (t 0)))
  (cond
    (bad bad)
    ((not (member t2 '(0 1)))
     "ERROR: totmp must be 1 (final -> temporary) or 0 (temporary -> final).")
    (t
     (mpc:with-guard
       (function
         (lambda ( / f1 ss r)
           (mpc:archive-trs)
           (mpc:call 'TRsetCONSTANTS nil)
           (setq f1 (append (list (cons 0 "INSERT")) (if TRfilt0 TRfilt0 nil))
                 ss (ssget "x" f1))
           (if (not ss)
             (strcat "OK tmp2fnl nothing to convert " (tr-cli-get-errors))
             (progn
               (setq r (mpc:call 'trtmp2l_a (list ss t2)))
               (strcat (if (mpc:ok r)
                         (strcat "OK tmp2fnl dir="
                                 (if (= t2 1) "final-to-temp" "temp-to-final")
                                 " entities=" (mpc:num (sslength ss)))
                         (strcat "ERROR: trtmp2l_a failed: " (mpc:val r)))
                       " " (tr-cli-get-errors))))))))))

;;; --------------------------------------------------------------------------
;;; B. File imports (Pitron menu, "Read L&A file")
;;; --------------------------------------------------------------------------
;;; tra_lot_imprt (TRA_UTL.LSP:154-165) is (getfiled ...) then
;;; (pitron <code> <fullpath>). Passing the path removes the picker.
;;;
;;;   (tr-cli-import "ARE" "C:/jobs/1234/areas.are")
;;;
;;; Codes verified at TRA_UTL.LSP:167-170.

;;; NOT LISTED: "LOT" (pitron 9, the Idan format parcel file).
;;; Supplying the path does remove its file picker, but the importer itself
;;; then asks "Working clockwize.. ? y/n <y>:" through acedGetString -- an ARX
;;; command-line prompt that AutoLISP cannot answer. It fires unconditionally,
;;; before the file is even opened, so it would hang the bridge even for a bad
;;; path. Read LOT has to be run by hand from the menu.
(setq *MPC-IMPORT*
  '(("DEF"   7 "Regev format point/line definitions")
    ("ARE"   8 "registered parcel areas from the Survey of Israel")
    ("DIGI" 51 "digitised points from a scanned or old plan")))

(defun tr-cli-import (kind path / bad k spec full)
  (setq bad  (mpc:arx-check)
        k    (if (= (type kind) 'STR) (strcase kind) "")
        spec (assoc k *MPC-IMPORT*))
  (cond
    (bad bad)
    ((= k "LOT")
     "ERROR: LOT import cannot be automated. Removing the file picker is not enough -- pitron 9 then asks \"Working clockwize.. ? y/n <y>:\" via acedGetString, an ARX command-line prompt AutoLISP cannot answer, and it fires before the file is even opened. Run Read LOT from the menu by hand.")
    ((not spec)
     (strcat "ERROR: unknown import kind " (mpc:safe (vl-princ-to-string kind))
             ". Valid: DEF ARE DIGI."))
    ((or (null path) (/= (type path) 'STR) (= path ""))
     "ERROR: a full file path is required, e.g. \"C:/jobs/1234/areas.are\".")
    ((not (setq full (findfile path)))
     (strcat "ERROR: file not found: " (mpc:safe path)))
    (t
     (mpc:with-guard
       (function
         (lambda ( / r)
           (mpc:archive-trs)
           (setq r (mpc:call 'pitron (list (cadr spec) full)))
           (strcat (if (mpc:ok r)
                     (strcat "OK import " k " pitron=" (mpc:num (cadr spec))
                             " file=" (mpc:safe full))
                     (strcat "ERROR: import " k " failed: " (mpc:val r)))
                   " " (tr-cli-get-errors))))))))

;;; Read SRV. Unlike the others this one takes no path -- the vendor's
;;; tra_imprtf (TRA_UTL.LSP:145-151) is just (pitron 3 (ssadd)), reading the
;;; formatted files already sitting in the project directory. Its only blocker
;;; was the Errors & Notes dialog.
(defun tr-cli-import-srv ( / bad)
  (setq bad (mpc:arx-check))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / r)
          (mpc:archive-trs)
          (setq r (mpc:call 'pitron (list 3 (ssadd))))
          (strcat (if (mpc:ok r) "OK import-srv pitron=3"
                    (strcat "ERROR: import-srv failed: " (mpc:val r)))
                  " " (tr-cli-get-errors)))))))

;;; --------------------------------------------------------------------------
;;; Correlation calculation only (Pitron menu, "Areas Correlation")
;;; --------------------------------------------------------------------------
;;; c:tr_Cor_Calc (TRA_UTL.LSP:762-768) re-runs the correlation over the
;;; database already built by tr-cli-corbuild, without rebuilding it. Its only
;;; blocker was the Errors & Notes dialog.

(defun tr-cli-corcalc ( / bad)
  (setq bad (mpc:arx-check))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / r)
          (mpc:archive-trs)
          (setq r (mpc:call 'pitron (list 32 (ssadd))))
          (strcat (if (mpc:ok r) "OK correlation-calc pitron=32"
                    (strcat "ERROR: correlation-calc failed: " (mpc:val r)))
                  " " (tr-cli-get-errors)))))))

;;; --------------------------------------------------------------------------
;;; Change drawing by a points file (MapPit menu, "Change DWG by pts")
;;; --------------------------------------------------------------------------
;;; c:trdwgch / trdwgch (TRA_UTL.LSP:315-316) is (tra_runfunl (list 'trdwgch_a
;;; fmt) nil) -- already headless apart from whatever trdwgch_a itself does.
;;;   fmt  "PNT" "YXZ" "REG" "USR1" "USR2" "USR3", or nil for the general form

(defun tr-cli-dwg-change (fmt / bad)
  (setq bad (mpc:arx-check))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / r)
          (mpc:archive-trs)
          (setq r (mpc:call 'trdwgch_a (list fmt)))
          (strcat (if (mpc:ok r)
                    (strcat "OK dwg-change fmt="
                            (if fmt (mpc:safe (vl-princ-to-string fmt)) "general"))
                    (strcat "ERROR: dwg-change failed: " (mpc:val r)))
                  " " (tr-cli-get-errors)))))))

;;; --------------------------------------------------------------------------
;;; The last of the tra_runsel commands
;;; --------------------------------------------------------------------------
;;; These reach their work through (tra_runsel 'FUNC f1 f2 flag), and tra_runsel
;;; goes through tr_select_dlg -- a dialog. Its "All entities" answer is
;;; literally (FUNC nil nil) (TRA_SELD.LSP), so calling the routine that way is
;;; the same operation with the dialog removed. Same bypass as the
;;; tr-cli-insert-* family.
;;;
;;; c:medlot2tr and c:esdlot2tr are also tra_runsel commands but additionally
;;; prompt for a block name; they already have tr-cli-lot2tr above.

;; Write the cadastric-format SRV files over the whole drawing.
(defun tr-cli-prsrv ()   (tr-cli-select-run "trprsrv_a"))    ; c:prsrv
;; Write the points file (tr_pnt.pnt).
(defun tr-cli-prpnt ()   (tr-cli-select-run "trprpnt_a"))    ; c:prpnt
;; Write the Regev file (tr_def.def).
(defun tr-cli-prrgv ()   (tr-cli-select-run "trprrgv_a"))    ; c:prrgv
;;; NOT WRAPPED -- c:trghigh ("Insert heights") calls trghigh_a, which does not
;;; exist in the ARX. Confirmed by runtime probe: trghigh_a=ABSENT. The stock
;;; command is dead; there is nothing to wrap. Same situation as c:trgall
;;; (trgall_a), c:trgerr (trgerr_a) and c:trdrawpoly_cdcd (trdpoly_cdcd) --
;;; four vendor commands that reference ARX exports the shipped module lacks.

;;; c:trdrawpoly does one thing after the selection step: it colours the
;;; generated tr_poly* layers red. Reproduced here so the wrapper leaves the
;;; drawing in the same state the stock command would.
(defun mpc:drawpoly (fname / bad)
  (setq bad (mpc:arx-check))
  (if bad
    bad
    (mpc:with-guard
      (function
        (lambda ( / r)
          (mpc:archive-trs)
          (setq r (mpc:call (read fname) '(nil nil)))
          (if (= 0 (getvar "CMDACTIVE"))
            (mpc:cmd (function
                       (lambda () (command "_.layer" "color" "red" "tr_poly*" "")))))
          (strcat (if (mpc:ok r)
                    (strcat "OK ran " (mpc:safe fname) " + coloured tr_poly* red")
                    (strcat "ERROR: " (mpc:safe fname) " failed: " (mpc:val r)))
                  " " (tr-cli-get-errors)))))))

;; Draw polylines through the connected survey points.
(defun tr-cli-trdrawpoly () (mpc:drawpoly "trdpoly"))            ; c:trdrawpoly
;;; c:trdrawpoly_cdcd is NOT wrapped: trdpoly_cdcd=ABSENT in the ARX (probed).

(princ)
"tr_cli_more 1.1 loaded"
