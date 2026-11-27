;;; ============================================================================
;;; zwcaddoc.lsp - Auto-load SToolsLoader (with auto-update) for ZWCAD 2026
;;; Copy entire STools_ZWCAD folder to C:\STools_ZWCAD\
;;; ============================================================================
(vl-load-com)

(defun STools:Load (/ baseDir loaderPath pendingPath oldCmdEcho alreadyLoaded)
  (setq baseDir "C:\\STools_ZWCAD\\")
  (setq loaderPath (strcat baseDir "SToolsLoader.dll"))
  (setq pendingPath (strcat baseDir "SToolsLoader.dll.pending"))
  (setq alreadyLoaded
    (or
      STools_IsLoaded
      (and vl-bb-ref (vl-bb-ref 'STools_Loaded))
    )
  )
  (if (not alreadyLoaded)
    (progn
      (if (findfile pendingPath)
        (progn
          (if (findfile loaderPath) (vl-file-delete loaderPath))
          (vl-file-rename pendingPath loaderPath)
        )
      )
      (if (findfile loaderPath)
        (progn
          (setq oldCmdEcho (getvar "CMDECHO"))
          (setvar "CMDECHO" 0)
          (command "_.NETLOAD" loaderPath)
          (if vl-bb-set (vl-bb-set 'STools_Loaded T))
          (setvar "CMDECHO" oldCmdEcho)
        )
      )
    )
  )
  (princ)
)

(if (not *STools_StartupHooked*)
  (progn
    (if (boundp 'S::Startup)
      (setq *STools_PrevStartup* S::Startup)
    )
    (setq *STools_StartupHooked* T)
  )
)

(defun S::Startup ()
  (if *STools_PrevStartup*
    (apply *STools_PrevStartup* nil)
  )
  (STools:Load)
  (princ)
)
