(defun c:NOTEELEV ()
  (princ "\n[STools] NOTEELEV command ready.\n")
  (princ)
)

;;; ============================================================================
;;; CAA - Copy + Align (behaves like ALIGN while preserving original objects)
;;; ============================================================================
(defun c:CAA (/ *error* old-cmdecho doc ss p1s p1d p2s p2d p3s p3d scl last-ent copy-ss)
  (vl-load-com)
  (setq old-cmdecho (getvar "CMDECHO"))

  (defun *error* (msg)
    (if (and doc (= (type doc) 'VLA-OBJECT))
      (vl-catch-all-apply 'vla-EndUndoMark (list doc))
    )
    (if old-cmdecho (setvar "CMDECHO" old-cmdecho))
    (if (and msg (not (wcmatch (strcase msg) "*BREAK*,*CANCEL*,*EXIT*")))
      (princ (strcat "\n[STools] CAA Error: " msg))
    )
    (princ)
  )

  (princ "\nSelect objects to Copy & Align: ")
  (if (setq ss (ssget))
    (if (setq p1s (getpoint "\nSpecify first source point: "))
      (if (setq p1d (getpoint p1s "\nSpecify first destination point: "))
        (progn
          (setq p2s (getpoint "\nSpecify second source point: "))
          (cond
            ;; 1-point align (copy + move)
            ((null p2s)
              (setq scl nil p3s nil p3d nil)
            )
            ;; 2-point or 3-point align
            ((setq p2d (getpoint p2s "\nSpecify second destination point: "))
              (setq p3s (getpoint "\nSpecify third source point or <continue>: "))
              (if p3s
                (if (null (setq p3d (getpoint p3s "\nSpecify third destination point: ")))
                  (setq ss nil)
                )
                (progn
                  (initget "Yes No")
                  (setq scl (cond ((getkword "\nScale objects based on alignment points? [Yes/No] <N>: ")) ("No")))
                )
              )
            )
            (t (setq ss nil))
          )

          (if ss
            (progn
              (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
              (vla-StartUndoMark doc)
              (setvar "CMDECHO" 0)

              (setq last-ent (entlast))
              (command "_.COPY" ss "" "_non" '(0.0 0.0 0.0) "_non" '(0.0 0.0 0.0))

              (setq copy-ss (ssadd))
              (while (setq last-ent (entnext last-ent))
                (ssadd last-ent copy-ss)
              )

              (if (> (sslength copy-ss) 0)
                (cond
                  ((null p2s)
                    (command "_.ALIGN" copy-ss "" "_non" p1s "_non" p1d "")
                  )
                  ((null p3s)
                    (command "_.ALIGN" copy-ss "" "_non" p1s "_non" p1d "_non" p2s "_non" p2d "" scl)
                  )
                  (t
                    (command "_.ALIGN" copy-ss "" "_non" p1s "_non" p1d "_non" p2s "_non" p2d "_non" p3s "_non" p3d)
                  )
                )
              )

              (vla-EndUndoMark doc)
              (setvar "CMDECHO" old-cmdecho)
            )
          )
        )
      )
    )
  )
  (princ)
)
