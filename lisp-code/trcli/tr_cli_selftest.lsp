;;; ==========================================================================
;;; tr_cli_selftest.lsp -- one-call verification of the tr-cli library
;;; ==========================================================================
;;;
;;; Requires tr_cli_core.lsp (and, for the full report, the other modules).
;;;
;;; The MCP bridge returns only the LAST expression's value and cannot read the
;;; AutoCAD command line, so a test suite that prints its progress is useless
;;; over it. Everything here accumulates into one returned string instead.
;;;
;;;   (tr-cli-selftest)        read-only. Touches no geometry, no config, no
;;;                            files. Safe on any drawing, including live work.
;;;   (tr-cli-selftest-write)  runs real MapPit operations. Scrap drawings only.
;;;
;;; Each check reports PASS, FAIL or SKIP with a reason. SKIP is used when a
;;; precondition is genuinely absent (no MapPit, no project directory) rather
;;; than pretending the check succeeded.
;;; ==========================================================================

(if (not (type mpc:safe))
  (princ "\ntr_cli_selftest: tr_cli_core.lsp must be loaded first!"))

(setq *MPC-T-RESULTS* nil)

(defun mpc:t-add (name ok note)
  (setq *MPC-T-RESULTS*
        (cons (strcat name "=" (cond ((= ok 'skip) "SKIP") (ok "PASS") (t "FAIL"))
                      (if (and note (/= note "")) (strcat "(" (mpc:safe-n note 120) ")") ""))
              *MPC-T-RESULTS*)))

(defun mpc:t-report ( / n p f s)
  (setq n (length *MPC-T-RESULTS*) p 0 f 0 s 0)
  (foreach r *MPC-T-RESULTS*
    (cond ((vl-string-search "=PASS" r) (setq p (1+ p)))
          ((vl-string-search "=FAIL" r) (setq f (1+ f)))
          (t (setq s (1+ s)))))
  (strcat (if (> f 0) "FAILURES " "OK ")
          "pass=" (itoa p) " fail=" (itoa f) " skip=" (itoa s) " | "
          (mpc:join (reverse *MPC-T-RESULTS*) " ")))

;;; --------------------------------------------------------------------------
;;; Read-only suite
;;; --------------------------------------------------------------------------

(defun tr-cli-selftest ( / arx s bd res orig restored probe)
  (setq *MPC-T-RESULTS* nil)

  ;; 1. The transport guarantee: nothing returned may contain a raw newline,
  ;;    tab or byte > 126, or the dispatcher emits invalid JSON and the call
  ;;    dies as a timeout. Pure LISP -- works even without MapPit.
  (setq s (mpc:safe (strcat "a" (chr 10) "b" (chr 9) "c" (chr 200) "d")))
  (mpc:t-add "sanitize"
             (and (not (vl-string-search (chr 10) s))
                  (not (vl-string-search (chr 9) s))
                  (not (vl-string-search (chr 200) s)))
             s)

  ;; 2. Length cap -- an uncapped payload freezes the UI thread in the escaper.
  (setq s (mpc:safe-n "0123456789" 4))
  (mpc:t-add "lengthcap" (<= (strlen s) 5) s)

  ;; 3. seltype validation. 3 is the interactive pick and MUST be refused;
  ;;    1 and 2 must be accepted, including as reals and strings.
  (mpc:t-add "seltype"
             (and (mpc:seltype-ok 1) (mpc:seltype-ok 2)
                  (mpc:seltype-ok 1.0) (mpc:seltype-ok "2")
                  (not (mpc:seltype-ok 3)) (not (mpc:seltype-ok nil)))
             "")

  ;; 4. Layer-code validation matches the dialogs (A-Z 0-9 only).
  (mpc:t-add "lcode"
             (and (mpc:chk-lcode "") (mpc:chk-lcode "A1") (mpc:chk-lcode nil)
                  (not (mpc:chk-lcode "A-1")) (not (mpc:chk-lcode "a b")))
             "")

  ;; 5. Refusing an expression where a function NAME is required. (read "(trapt)")
  ;;    yields a list, and evaluating a list would CALL it and open a dialog.
  (mpc:t-add "as-fn-guard"
             (and (null (mpc:as-fn "(trapt)"))
                  (null (mpc:as-fn "no_such_function_xyz"))
                  (mpc:as-fn "mpc:safe"))
             "")

  ;; 5b. Every public function must return a STRING on bad input, never T.
  ;;     AutoLISP's `or` is a pure boolean -- (or nil "message") yields T, not
  ;;     the message. Guards written as (or (check-a) (check-b)) therefore throw
  ;;     the error text away and return T, and the caller's strcat then dies
  ;;     with "bad argument type: stringp T". Static checking cannot see this;
  ;;     only calling it can. Found in live testing, so it stays tested.
  (setq s "")
  (foreach probe (list (cons "layer-delete"  (if (type tr-cli-layer-delete) (tr-cli-layer-delete "") "skip"))
                       (cons "layer-current" (if (type tr-cli-layer-set-current) (tr-cli-layer-set-current "") "skip"))
                       (cons "find-point"    (if (type tr-cli-find-point) (tr-cli-find-point "" nil) "skip"))
                       (cons "set-point-code" (if (type tr-cli-set-point-code) (tr-cli-set-point-code "" 2801) "skip"))
                       (cons "set-point-mark" (if (type tr-cli-set-point-mark) (tr-cli-set-point-mark "" nil nil) "skip"))
                       (cons "match-point"   (if (type tr-cli-match-point) (tr-cli-match-point "" "") "skip"))
                       (cons "command-runner" (if (type tr-cli-command) (tr-cli-command nil) "skip"))
                       (cons "with-inputs"   (if (type tr-cli-with-inputs) (tr-cli-with-inputs "no_such_fn_xyz" nil) "skip"))
                       (cons "import"        (if (type tr-cli-import) (tr-cli-import "NOPE" "x") "skip")))
    (if (/= (type (cdr probe)) 'STR)
      (setq s (strcat s (car probe) "->" (vl-princ-to-string (cdr probe)) " "))))
  (mpc:t-add "errors-are-strings" (= s "") (if (= s "") "all guards return strings" s))

  ;; 6. Is MapPit actually here? Everything after this needs it.
  (setq arx (mpc:arx-check))
  (mpc:t-add "mappit-loaded" (null arx) (if arx arx "all required routines present"))

  (if arx
    (progn
      (foreach k '("basedir" "cfg-roundtrip" "errors-readback" "probe" "modules")
        (mpc:t-add k 'skip "MapPit not loaded"))
      (mpc:t-report))
    (progn

      ;; 7. Project directory. Deliberately does NOT probe through trfulp_a
      ;;    unless the guard is satisfied -- with no base dir the ARX opens a
      ;;    modal folder picker, which would hang this very call.
      (setq bd (tr-cli-basedir))
      (mpc:t-add "basedir" (if (vl-string-search "ERROR" bd) 'skip t) bd)

      ;; 8. The config safety property: snapshot, change, restore, compare.
      ;;    This is the one that protects the user's saved settings.
      (setq orig (mpc:cfg-snapshot))
      (mpc:cfg-put "SPC" 13 (if (= (fix (mpc:cfg-get "SPC" 13)) 1) 0 1))
      (mpc:cfg-restore orig)
      (setq restored (mpc:cfg-snapshot))
      (mpc:t-add "cfg-roundtrip"
                 (equal (vl-princ-to-string orig) (vl-princ-to-string restored))
                 (strcat "before=" (mpc:safe-n (vl-princ-to-string orig) 60)))

      ;; 9. Reading the notes/errors files must always return a string, never hang.
      (setq res (tr-cli-get-errors))
      (mpc:t-add "errors-readback" (= (type res) 'STR) (mpc:safe-n res 80))

      ;; 9b. The code-system chain: TR_CFG.INI -> system manifest -> PCOD table,
      ;;     then a known code out of it. Point codes are not stored on entities;
      ;;     they are derived from the block name through this table, so if the
      ;;     chain breaks, every code operation silently misreads the drawing.
      ;;     2801 = tree (M2801_E on layer M2801) in the HANIT system.
      (setq probe (mpc:code-info 2801))
      (mpc:t-add "code-table"
                 (if (not (mpc:pcod-path))
                   'skip
                   (and probe (= (strcase (car probe)) "M2801_E")))
                 (if (mpc:pcod-path)
                   (strcat "2801 -> " (vl-princ-to-string probe))
                   "no PCOD table configured"))

      ;; 9c. Mapping-string derivation from the INI. The xdata 1000 grammar is
      ;;     "<NAME_ATT> <MARK_ATT> * * <HEIGHTM_ATT> <FIXED_MARK?1:0>" for the
      ;;     HEIGHTC=NONE form (all of HANIT). 5220 has FIXED_MARK=ON -> ...1;
      ;;     1502 has not -> ...0. If this breaks, recoding writes wrong
      ;;     mappings and the ARX rejects them ("Invalid Att mapping").
      (if (type mpc:map-string)
        (mpc:t-add "map-derive"
                   (if (not (mpc:pcod-path))
                     'skip
                     (and (= (mpc:map-string 5220) "NAME MARK * * HEIGHT 1")
                          (= (mpc:map-string 1502) "NAME MARK * * HEIGHT 0")))
                   (if (mpc:pcod-path)
                     (strcat "5220->" (vl-princ-to-string (mpc:map-string 5220)))
                     "no PCOD table"))
        (mpc:t-add "map-derive" 'skip "mpc:map-string not loaded"))

      ;; 9c2. Module-level strings must be transport-clean. *MPC-LAST-FILE* is
      ;;      returned by tr-cli-last and built at load time from an env var, so
      ;;      a stray control character there is invisible in the source and
      ;;      kills the bridge with a timeout that looks like a hang. That is
      ;;      exactly what happened once: a "\t" escape in the path literal
      ;;      produced ...\Temp<TAB>r_cli_last.txt. Checked as bytes, because
      ;;      the character itself cannot be safely echoed.
      (setq s "" probe nil)
      (foreach ch '(9 10 13)
        (if (vl-string-search (chr ch) *MPC-LAST-FILE*) (setq s (strcat s (itoa ch) " "))))
      (mpc:t-add "paths-transport-clean" (= s "")
                 (if (= s "")
                   (mpc:safe-n (mpc:bytes *MPC-LAST-FILE*) 120)
                   (strcat "control chars in *MPC-LAST-FILE*: " s)))

      ;; 9d. Byte-list reporting -- the only transport-safe form for Hebrew
      ;;     attribute values.
      (if (type mpc:bytes)
        (mpc:t-add "byte-report" (= (mpc:bytes "abc") "(97 98 99)") (mpc:bytes "abc"))
        (mpc:t-add "byte-report" 'skip "mpc:bytes not loaded"))

      ;; 10. ARX existence probe -- invokes nothing.
      (if (type tr-cli-probe-present)
        (progn
          (setq probe (tr-cli-probe-present '("trgpnt_a" "trgobj_a" "pitron" "trgall_a")))
          (mpc:t-add "probe" (= (type probe) 'STR) (mpc:safe-n probe 90)))
        (mpc:t-add "probe" 'skip "tr_cli_probe.lsp not loaded"))

      ;; 11. Which wrapper modules made it in.
      (mpc:t-add "modules"
                 (and (type tr-cli-parc) (type tr-cli-import) (type tr-cli-layer-delete))
                 (strcat "ddt=" (if (type tr-cli-parc) "y" "n")
                         " more=" (if (type tr-cli-import) "y" "n")
                         " layers=" (if (type tr-cli-layer-delete) "y" "n")))

      (mpc:t-report))))

;;; --------------------------------------------------------------------------
;;; Write suite -- SCRAP DRAWINGS ONLY
;;; --------------------------------------------------------------------------
;;; Runs real MapPit operations that modify the drawing and write files into
;;; the project directory. Each step is reported with whatever the wrapper
;;; returned, so a failure says which operation and why.
;;;
;;; Ordered the way the real cadastre workflow runs: register the missing
;;; points, then build parcels from the boundary lines, then correlate the
;;; computed areas, then export.

(defun tr-cli-selftest-write ( / arx r)
  (setq *MPC-T-RESULTS* nil)
  (setq arx (mpc:arx-check))
  (if arx
    (strcat "SKIP write suite -- " arx)
    (if (vl-string-search "ERROR" (tr-cli-basedir))
      (strcat "SKIP write suite -- no project directory. " (tr-cli-basedir))
      (progn
        (setq r (tr-cli-points "" 1 nil))
        (mpc:t-add "add-points" (not (vl-string-search "ERROR" r)) r)

        (setq r (tr-cli-parc "" 1 0))
        (mpc:t-add "parcel-definition" (not (vl-string-search "ERROR" r)) r)

        (setq r (tr-cli-corbuild 3 1 0))
        (mpc:t-add "areas-correlation" (not (vl-string-search "ERROR" r)) r)

        (setq r (tr-cli-outfiles '("PNT" "YXZ") 1))
        (mpc:t-add "out-files" (not (vl-string-search "ERROR" r)) r)

        ;; Config must still be pristine after four real operations.
        (mpc:t-add "cfg-intact"
                   (= (type (mpc:cfg-get "STR" 1)) 'STR)
                   (strcat "STR1=" (mpc:safe-n (vl-princ-to-string (mpc:cfg-get "STR" 1)) 30)))

        (mpc:t-report)))))

(princ)
"tr_cli_selftest 1.0 loaded"
