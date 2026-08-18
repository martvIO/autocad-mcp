;;; ==========================================================================
;;; tr_cli_probe.lsp -- Discover which MapPit routines are safe to automate
;;; ==========================================================================
;;;
;;; Requires tr_cli_core.lsp.
;;;
;;; Several MapPit commands open dialogs that live inside the compiled ARX
;;; (trapt "Insert Points...", trupdapt, trsect, pitconf, ...). Those cannot be
;;; stripped from LISP. But many of them are thin wrappers around an internal
;;; routine with an `_a` suffix that takes its settings as arguments and shows
;;; nothing -- pit_sub.mnu calls (trapt_a 1) directly for exactly that reason.
;;;
;;; This file finds which of those exist and which are actually headless.
;;;
;;; SAFETY MODEL -- read before invoking anything
;;;   tr-cli-probe-exists  never calls anything. It resolves each name to a
;;;                        SYMBOL and refuses anything else: (read "(trapt)")
;;;                        yields a LIST, and evaluating a list CALLS it --
;;;                        which would open the dialog the probe exists to
;;;                        avoid. Passing an expression here is an error, not
;;;                        an execution.
;;;   tr-cli-probe-try     calls ONE routine. If that routine opens a dialog
;;;                        the bridge blocks until timeout, and AutoCAD is left
;;;                        with a dialog on screen that a human must dismiss.
;;;                        So: run it with a SHORT IPC timeout, one at a time,
;;;                        with someone watching the screen, on scrap data.
;;; ==========================================================================

(if (not (type mpc:safe))
  (princ "\ntr_cli_probe: tr_cli_core.lsp must be loaded first!"))

;;; --------------------------------------------------------------------------
;;; Existence / type probe -- invokes nothing
;;; --------------------------------------------------------------------------
;;; AutoLISP type codes seen here:
;;;   EXRXSUBR = defined by the ARX (the interesting case)
;;;   SUBR     = built-in        USUBR = defined in LISP        nil = absent

(defun mpc:probe-type (n / sym)
  (if (/= (type n) 'STR)
    "BAD-NAME"
    (progn
      (setq sym (read n))
      (cond
        ((/= (type sym) 'SYM) "NOT-A-NAME")
        ((type (eval sym)) (vl-princ-to-string (type (eval sym))))
        (t "ABSENT")))))

(defun tr-cli-probe-exists (names / out)
  (foreach n names
    (setq out (cons (strcat (mpc:safe (vl-princ-to-string n)) "=" (mpc:probe-type n)) out)))
  (strcat "OK probe " (mpc:join (reverse out) " ")))

;;; Just the ones that exist, for a compact answer.
(defun tr-cli-probe-present (names / out ty)
  (foreach n names
    (setq ty (mpc:probe-type n))
    (if (not (member ty '("ABSENT" "BAD-NAME" "NOT-A-NAME")))
      (setq out (cons (mpc:safe (vl-princ-to-string n)) out))))
  (strcat "OK present " (mpc:num (length out)) " of " (mpc:num (length names))
          ": " (mpc:join (reverse out) " ")))

;;; --------------------------------------------------------------------------
;;; Supervised single invocation
;;; --------------------------------------------------------------------------
;;; (tr-cli-probe-try "trapt_a" '(1))
;;; Runs inside the same safety bracket as the real wrappers, so a probe that
;;; errors cannot leave CMDECHO off or the config modified.

(defun tr-cli-probe-try (name args / f)
  (if (not (setq f (mpc:as-fn name)))
    (strcat "ERROR: " (mpc:safe (vl-princ-to-string name))
            " is not a defined function name. Pass a bare name, e.g. \"trapt_a\".")
    (mpc:with-guard
      (function
        (lambda ( / r)
          (mpc:archive-trs)
          (setq r (mpc:call f args))
          (strcat (if (mpc:ok r)
                    (strcat "OK " (mpc:safe name) " returned "
                            (mpc:safe-n (vl-princ-to-string (mpc:val r)) 200))
                    (strcat "ERROR: " (mpc:safe name) " raised: " (mpc:val r)))
                  " " (tr-cli-get-errors)))))))

;;; --------------------------------------------------------------------------
;;; Candidate lists (harvested from pit_sub.mnu and TRA_LSP\*.lsp)
;;; --------------------------------------------------------------------------

;;; Tier A -- the menus already invoke these directly with arguments, so they
;;; are known to run without a dialog of their own.
(setq *MPC-TIER-A*
  '("trapt_a" "trdimdif_a" "trusrcnv" "trgblkcnv" "trml2i" "TRusrPntOut"
    "trdwgch" "trtmp2fnl" "trhtxtd_a"))

;;; Tier B -- reached argument-less through (tra_runfun <fn> nil), which adds
;;; no dialog of its own, or with (nil nil) through tr_select_dlg's "All"
;;; answer. Headless by construction.
(setq *MPC-TIER-B*
  '("trgpnt_a" "trgfro_a" "trglot_a" "trgare_a" "trgarc_a" "trgbrd_a"
    "trgobj_a" "trbldpts_a" "trchgblk_a" "trgushon_a" "trgushof_a"
    "trhpoly_a" "trhatch_a" "trhlgnd_a" "trhupdt_a" "trh_l_on" "trh_l_off"
    "trhdon_a" "trhdoff_a" "trhcola_a"))

;;; Tier C -- suspected headless twins of ARX dialog commands, plus routines
;;; whose names suggest they put something on screen. EXISTENCE CHECK ONLY
;;; unless a human is watching the AutoCAD window.
(setq *MPC-TIER-C*
  '("traupdpt_a" "trupdapt_a" "trsect_a" "trlcod_a" "trecod_a"
    "trchbd_a" "trbasedir_a" "pitconf_a" "trsnp_a" "trmapview_a"
    "TREDITGROUP_A" "trlcods_a" "trecods_a"
    "TRraznizav_A" "TRRNZRESTORE_A" "TR_SHOWLOTTREE_A" "TR_SHOWTAZARUI_A"
    "TRRUNDTM_A" "TRCREATEPROFILE_A"))

;;; Names the catalog claims do NOT exist in the ARX -- confirm that here so a
;;; wrong assumption shows up as data rather than a dead entry point.
(setq *MPC-EXPECTED-ABSENT* '("trgall_a" "trgerr_a"))

(defun tr-cli-probe-all ()
  (tr-cli-probe-exists
    (append *MPC-TIER-A* *MPC-TIER-B* *MPC-TIER-C* *MPC-EXPECTED-ABSENT*)))

(princ)
"tr_cli_probe 1.1 loaded"
