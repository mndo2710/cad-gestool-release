;;; ============================================================================
;;; MainLoader.lsp - Centralized AutoLISP Demand-Loader for STools
;;; ============================================================================
(vl-load-com)

(setq *mst-scripts-dir* (vl-filename-directory (findfile "MainLoader.lsp")))

(defun mst:register-autoload (filename cmd-list / full-path)
  (setq full-path (strcat *mst-scripts-dir* "\\" filename))
  (if (findfile full-path)
    (autoload full-path cmd-list)
    (princ (strcat "\n[STools] Warning: Missing module " filename))
  )
)

;; Register command modules
(mst:register-autoload "Framing.lsp" '("TESTFRAME" "FRAME" "STICK" "SHEARWALL" "ALIGNBEAM"))
(mst:register-autoload "Foundation.lsp" '("REBAR1" "REBAR2" "FOOTING" "PTSLAB"))
(mst:register-autoload "Layout.lsp" '("NOTEELEV" "NOTEOPT" "NOTETEXT" "MATCHLINE" "CAA"))

(princ "\n[STools] Ribbon & LISP toolset initialized successfully.\n")
(princ)
