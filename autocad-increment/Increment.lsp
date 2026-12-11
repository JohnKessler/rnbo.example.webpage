;;; ==========================================================================
;;;  Increment.lsp  -  automatic increment tool for AutoCAD and AutoCAD LT
;;; --------------------------------------------------------------------------
;;;  Works in AutoCAD LT 2024 and later (and full AutoCAD).
;;;  Pure AutoLISP: no ActiveX (vla-/vlax-), no reactors, no Express Tools,
;;;  nothing from the Autodesk App Store.
;;;
;;;  Commands
;;;    INCR     Dialog box: choose the function and all settings, then run it
;;;    INCTXT   Insert incremented TEXT (point-by-point, divide or measure)
;;;    INCATT   Insert a block, writing the incremented value to an attribute
;;;    INCSUF   Pick a starting text (e.g. "Drawing9"), then each text/attribute
;;;             you pick gets the next value: "Drawing10", "Drawing11"...
;;;             (option: each object adds the increment to its own value)
;;;    INCSEL   Replace the value inside selected texts/attributes with the
;;;             running counter, keeping the rest of the text (renumbering)
;;;    INCADD   Add the counter as prefix / suffix to selected texts/attributes,
;;;             or replace them with it
;;;    INCAUTO  Window-select objects, sort them (X/Y) and number them in order
;;;    INCSET   Change settings at the command line (no dialog)
;;;
;;;  Value types: digits, upper-case letters, lower-case letters (combinable,
;;;  e.g. "A9" -> "B0"), hexadecimal, Roman numerals. Leading zeros are kept
;;;  ("007" -> "008"), letters roll over like spreadsheet columns ("Z" -> "AA").
;;;
;;;  The dialog is native DCL (supported by AutoCAD LT 2024+). The .dcl file is
;;;  written to the TEMP folder when needed, so only this one file is required.
;;;  If DCL is not available (or the environment variable IncrementLspNoDialog
;;;  is "1"), every setting is offered at the command line instead.
;;;
;;;  Settings are remembered between sessions (stored with SETENV under the
;;;  name "IncrementLsp"). After a numbering run, the start value moves on to
;;;  the next free value so you can continue where you stopped.
;;; ==========================================================================

;;; --------------------------------------------------------------------------
;;;  Configuration
;;; --------------------------------------------------------------------------

(setq *inc:defaults*
  '(("digit" . "1") ("upper" . "0") ("lower" . "0") ("hex" . "0") ("roman" . "0")
    ("start" . "1") ("step" . "1") ("sep" . "") ("prefix" . "") ("suffix" . "")
    ("func" . "inctxt")
    ("block" . "") ("blockfile" . "") ("scale" . "1") ("brot" . "0") ("tag" . "")
    ("style" . "Standard") ("just" . "Left") ("height" . "2.5") ("trot" . "0")
    ("insmode" . "point")
    ("t_text" . "1") ("t_mtext" . "1") ("t_block" . "1")
    ("selblock" . "") ("seltag" . "") ("copyprops" . "0") ("sufown" . "0")
    ("action" . "a_replace")
    ("order1" . "Top to bottom") ("order2" . "Left to right") ("coords" . "WCS"))
)

(setq *inc:justs*
  '(("Left" 0 0) ("Center" 1 0) ("Right" 2 0) ("Middle" 4 0)
    ("Top left" 0 3) ("Top center" 1 3) ("Top right" 2 3)
    ("Middle left" 0 2) ("Middle center" 1 2) ("Middle right" 2 2)
    ("Bottom left" 0 1) ("Bottom center" 1 1) ("Bottom right" 2 1))
)

(setq *inc:orders* '("Top to bottom" "Left to right" "Bottom to top" "Right to left"))

(setq *inc:funcs* '("inctxt" "incatt" "incsuf" "incsel" "incadd" "incauto"))

(defun inc:get (k / v)
  (setq v (cdr (assoc k *inc:cfg*)))
  (if (= (type v) 'STR) v "")
)

(defun inc:put (k v)
  (if (/= (type v) 'STR) (setq v ""))
  (if (assoc k *inc:cfg*)
    (setq *inc:cfg* (subst (cons k v) (assoc k *inc:cfg*) *inc:cfg*))
    (setq *inc:cfg* (cons (cons k v) *inc:cfg*))
  )
  v
)

(defun inc:on (k) (= (inc:get k) "1"))

(defun inc:loadcfg (/ s r)
  (if (null *inc:cfg*)
    (progn
      (setq *inc:cfg* *inc:defaults*)
      (if (and (setq s (getenv "IncrementLsp"))
               (not (vl-catch-all-error-p (setq r (vl-catch-all-apply 'read (list s)))))
               (= (type r) 'LIST))
        (foreach p r
          (if (and (= (type p) 'LIST)
                   (= (type (car p)) 'STR)
                   (= (type (cdr p)) 'STR)
                   (assoc (car p) *inc:defaults*))
            (inc:put (car p) (cdr p))
          )
        )
      )
    )
  )
  *inc:cfg*
)

(defun inc:savecfg ()
  (vl-catch-all-apply 'setenv (list "IncrementLsp" (vl-prin1-to-string *inc:cfg*)))
)

;;; --------------------------------------------------------------------------
;;;  Small helpers
;;; --------------------------------------------------------------------------

(defun inc:trim (s) (vl-string-trim " \t" s))

(defun inc:isint (s / s2)
  (setq s2 (inc:trim s))
  (and (/= s2 "") (= (itoa (atoi s2)) s2))
)

(defun inc:posreal (s / r) (and (setq r (distof s)) (> r 0.0)))
(defun inc:anyreal (s) (distof s 2))
(defun inc:d2r (a) (* pi (/ a 180.0)))

(defun inc:join (lst sep / r)
  (setq r "")
  (foreach s lst (setq r (if (= r "") s (strcat r sep s))))
  r
)

(defun inc:index (x lst / i r)
  (setq i 0)
  (foreach v lst
    (if (and (null r) (= (strcase v) (strcase x))) (setq r i))
    (setq i (1+ i))
  )
  r
)

(defun inc:basename (f / i c)
  ;; "C:\\dir\\Name.dwg" -> "Name"
  (setq i (strlen f))
  (while (and (> i 0) (not (member (substr f i 1) '("\\" "/" ":")))) (setq i (1- i)))
  (setq f (substr f (1+ i)))
  (setq i (strlen f))
  (while (and (> i 0) (/= (substr f i 1) ".")) (setq i (1- i)))
  (if (> i 1) (substr f 1 (1- i)) f)
)

;;; --------------------------------------------------------------------------
;;;  Increment engine
;;; --------------------------------------------------------------------------

;; Character class of an ascii code under the current value-type settings.
;; D = digit, U = upper, L = lower, H = hexadecimal digit, R = roman, nil = fixed
(defun inc:cls (c)
  (cond
    ((inc:on "roman")
      (if (member c '(73 86 88 76 67 68 77 105 118 120 108 99 100 109)) 'R)
    )
    ((inc:on "hex")
      (if (or (<= 48 c 57) (<= 65 c 70) (<= 97 c 102)) 'H)
    )
    ((and (<= 48 c 57) (inc:on "digit")) 'D)
    ((and (<= 65 c 90) (inc:on "upper")) 'U)
    ((and (<= 97 c 122) (inc:on "lower")) 'L)
  )
)

(defun inc:radix (cls) (cond ((eq cls 'D) 10) ((eq cls 'H) 16) (T 26)))

(defun inc:val (c)
  (cond
    ((<= 48 c 57) (- c 48))
    ((inc:on "hex") (if (<= 97 c 102) (- c 87) (- c 55)))
    ((<= 65 c 90) (- c 65))
    (T (- c 97))
  )
)

(defun inc:chr (v cls low)
  (cond
    ((eq cls 'D) (chr (+ 48 v)))
    ((eq cls 'H) (if (< v 10) (chr (+ 48 v)) (chr (+ v (if low 87 55)))))
    ((eq cls 'U) (chr (+ 65 v)))
    (T (chr (+ 97 v)))
  )
)

;; floor division for a possibly negative dividend (b > 0)
(defun inc:fdiv (a b) (if (>= a 0) (/ a b) (- (/ (- b a 1) b))))

;; Position of the right-most run of incrementable characters: (start . length)
(defun inc:findrun (str / i e)
  (setq i (strlen str))
  (while (and (> i 0) (not (inc:cls (ascii (substr str i 1))))) (setq i (1- i)))
  (if (> i 0)
    (progn
      (setq e i)
      (while (and (> i 1) (inc:cls (ascii (substr str (1- i) 1)))) (setq i (1- i)))
      (cons i (1+ (- e i)))
    )
  )
)

;; Roman numerals
(setq *inc:rom*
  '((1000 . "M") (900 . "CM") (500 . "D") (400 . "CD") (100 . "C") (90 . "XC")
    (50 . "L") (40 . "XL") (10 . "X") (9 . "IX") (5 . "V") (4 . "IV") (1 . "I"))
)

(defun inc:int->rom (n / s)
  (if (and (> n 0) (< n 4000))
    (progn
      (setq s "")
      (foreach p *inc:rom*
        (while (>= n (car p)) (setq s (strcat s (cdr p)) n (- n (car p))))
      )
      s
    )
  )
)

(defun inc:romval (c)
  (cdr (assoc c '(("I" . 1) ("V" . 5) ("X" . 10) ("L" . 50) ("C" . 100) ("D" . 500) ("M" . 1000))))
)

(defun inc:rom->int (s / u i n v nx tot)
  (setq u (strcase s) tot 0 i 1 n (strlen u))
  (while (<= i n)
    (setq v  (inc:romval (substr u i 1))
          nx (if (< i n) (inc:romval (substr u (1+ i) 1)) 0)
    )
    (setq tot (if (< v nx) (- tot v) (+ tot v)) i (1+ i))
  )
  (if (= (inc:int->rom tot) u) tot)   ; only canonical numerals are accepted
)

;; Add n to a run of incrementable characters. Returns the new run, or nil
;; when the value would drop below zero / is not a valid numeral.
(defun inc:addrun (run n / lst carry out cls r v low lastcls k)
  (if (inc:on "roman")
    (if (and (setq v (inc:rom->int run)) (setq out (inc:int->rom (+ v n))))
      (if (= run (strcase run T)) (strcase out T) out)
    )
    (progn
      (setq lst '() k 1)
      (while (<= k (strlen run)) (setq lst (cons (ascii (substr run k 1)) lst) k (1+ k)))
      ;; lst is now right-to-left
      (foreach c lst (if (<= 97 c 102) (setq low T)))
      (setq carry n out "")
      (foreach c lst
        (setq cls   (inc:cls c)
              r     (inc:radix cls)
              v     (+ (inc:val c) carry)
              carry (inc:fdiv v r)
              v     (- v (* carry r))
              out   (strcat (inc:chr v cls low) out)
              lastcls cls
        )
      )
      (cond
        ((< carry 0) nil)
        (T
          (while (> carry 0)
            (if (member lastcls '(U L))
              (setq k (1- carry)
                    out (strcat (inc:chr (rem k 26) lastcls low) out)
                    carry (/ k 26))
              (setq r (inc:radix lastcls)
                    out (strcat (inc:chr (rem carry r) lastcls low) out)
                    carry (/ carry r))
            )
          )
          out
        )
      )
    )
  )
)

;; Add n to the right-most value inside str, keeping the rest of the text.
(defun inc:next (str n / run new)
  (if (and (setq run (inc:findrun str))
           (setq new (inc:addrun (substr str (car run) (cdr run)) n)))
    (strcat (substr str 1 (1- (car run))) new (substr str (+ (car run) (cdr run))))
  )
)

;; Replace the right-most value inside str with val.
(defun inc:replacerun (str val / run)
  (if (setq run (inc:findrun str))
    (strcat (substr str 1 (1- (car run))) val (substr str (+ (car run) (cdr run))))
  )
)

;; Current start value, normalised; nil if it cannot be incremented.
(defun inc:startval (/ s)
  (setq s (inc:trim (inc:get "start")))
  (if (and (inc:on "roman") (inc:isint s) (< 0 (atoi s) 4000))
    (setq s (inc:int->rom (atoi s)))
  )
  (if (and (/= s "") (inc:next s 0)) s)
)

(defun inc:advance (v step / r)
  (if (setq r (inc:next v step))
    r
    (progn (princ "\nThe counter cannot go any further (below zero / out of range).") nil)
  )
)

(defun inc:fmt (v) (strcat (inc:get "prefix") v (inc:get "suffix")))

(defun inc:addtext (old v / a)
  (setq a (inc:get "action"))
  (cond
    ((= a "a_prefix") (strcat v (inc:get "sep") old))
    ((= a "a_suffix") (strcat old (inc:get "sep") v))
    (T v)
  )
)

(defun inc:typestr (/ l)
  (cond
    ((inc:on "roman") "Roman")
    ((inc:on "hex") "Hexadecimal")
    (T
      (if (inc:on "digit") (setq l (cons "Digits" l)))
      (if (inc:on "upper") (setq l (cons "Upper" l)))
      (if (inc:on "lower") (setq l (cons "Lower" l)))
      (if l (inc:join (reverse l) "+") "(none)")
    )
  )
)

(defun inc:q (s) (strcat "\"" s "\""))

;; A sample object text that shows the effect of the current value type
(defun inc:sample (f / d u l)
  (setq d (inc:on "digit") u (inc:on "upper") l (inc:on "lower"))
  (cond
    ((inc:on "roman") "Part IV")
    ((inc:on "hex") "ADDR 0F")
    ((and d (not u) (not l)) (if (= f "incsel") "V-12 PUMP" "DWG-9"))
    (d "ROOM 12")
    ((and l (not u)) "Room b")
    (T "Room B")
  )
)

;; One line: what the user does
(defun inc:howto (f)
  (cdr (assoc (if (and (= f "incsuf") (inc:on "sufown")) "incsufown" f)
    '(("inctxt"    . "How: click points to place new text, or choose Divide/Measure to follow a curve. Enter = done.")
      ("incatt"    . "How: click points to insert the block; the value goes into the chosen attribute. Enter = done.")
      ("incsuf"    . "How: pick a starting text, then pick the texts to fill in, in order. Enter = done.")
      ("incsufown" . "How: pick texts (or Window); the value at the end of each one goes up by the increment.")
      ("incsel"    . "How: pick texts in order (or Window); the value inside each is replaced, the rest is kept.")
      ("incadd"    . "How: pick texts in order (or Window); the value is added as set under Action.")
      ("incauto"   . "How: select objects with a window; they are numbered in the Sorting order.")))
  )
)

;; One line: what the objects will look like, using the current settings
(defun inc:example (f / st s v1 v2)
  (setq st (atoi (inc:get "step")))
  (cond
    ((= f "incsuf")
      (setq s (inc:sample f) v1 (inc:next s st))
      (cond
        ((null v1) "Result: nothing to increment with this value type")
        ((inc:on "sufown")
          (strcat "Result: " (inc:q s) " becomes " (inc:q v1) " (each object counts from its own value)"))
        (T
          (setq v2 (inc:next v1 st))
          (strcat "Result: first pick " (inc:q s) ", the next picks become " (inc:q v1)
                  (if v2 (strcat ", " (inc:q v2)) "") " ...")
        )
      )
    )
    ((not (setq v1 (inc:startval))) "Result: the start value has nothing to increment with this value type")
    (T
      (setq v2 (inc:next v1 st))
      (cond
        ((member f '("inctxt" "incatt"))
          (strcat "Result: new " (if (= f "inctxt") "texts" "attributes") " read " (inc:q (inc:fmt v1))
                  (if v2 (strcat ", " (inc:q (inc:fmt v2))) "") " ..."))
        ((= f "incsel")
          (setq s (inc:sample f))
          (strcat "Result: " (inc:q s) " becomes " (inc:q (inc:replacerun s v1))
                  (if v2 (strcat ", the next one " (inc:q (inc:replacerun s v2))) "") " ..."))
        (T
          (setq s "TEXT")
          (strcat "Result: " (inc:q s) " becomes " (inc:q (inc:addtext s (inc:fmt v1)))
                  (if v2 (strcat ", the next one " (inc:q (inc:addtext s (inc:fmt v2)))) "") " ..."
                  (if (= f "incauto") (strcat "  (" (inc:get "order1") ", then " (inc:get "order2") ")") "")))
      )
    )
  )
)

(defun inc:showcfg (f)
  (princ (strcat "\nValue type: " (inc:typestr) "   Increment: " (inc:get "step")
                 (if (and (= f "incsuf")) ""
                   (strcat "   Start: " (inc:get "start")
                           (if (/= (inc:get "prefix") "") (strcat "   Prefix: " (inc:q (inc:get "prefix"))) "")
                           (if (/= (inc:get "suffix") "") (strcat "   Suffix: " (inc:q (inc:get "suffix"))) "")))))
  (princ (strcat "\n" (inc:howto f)))
  (princ (strcat "\n" (inc:example f) "   (type S to change Settings)"))
  (princ)
)

;;; --------------------------------------------------------------------------
;;;  Drawing access (pure DXF, no ActiveX)
;;; --------------------------------------------------------------------------

(defun inc:gettext (e / d s)
  (setq d (entget e) s "")
  (if (= (cdr (assoc 0 d)) "MTEXT")
    (foreach p d (if (= (car p) 3) (setq s (strcat s (cdr p)))))
  )
  (strcat s (cdr (assoc 1 d)))
)

;; Writes str into a TEXT, MTEXT or ATTRIB. Returns str, or nil on failure.
(defun inc:settext (e str / d typ new done chunks)
  (setq d (entget e) typ (cdr (assoc 0 d)))
  (if (= typ "MTEXT")
    (progn
      (while (> (strlen str) 250)
        (setq chunks (cons (cons 3 (substr str 1 250)) chunks) str (substr str 251))
      )
      (setq chunks (reverse (cons (cons 1 str) chunks)))
      (foreach p d
        (if (member (car p) '(1 3))
          (if (not done) (setq new (append (reverse chunks) new) done T))
          (setq new (cons p new))
        )
      )
      (setq d (reverse new))
    )
    (setq d (subst (cons 1 str) (assoc 1 d) d))
  )
  (if (entmod d)
    (progn
      (if (= typ "ATTRIB") (entupd (cdr (assoc 330 d))) (entupd e))
      str
    )
  )
)

;; ATTRIB of an INSERT with the given tag ("" = first attribute)
(defun inc:getatt (ins tag / e d res)
  (if (= 1 (cdr (assoc 66 (entget ins))))
    (progn
      (setq e (entnext ins))
      (while (and e (not res) (= (cdr (assoc 0 (setq d (entget e)))) "ATTRIB"))
        (if (or (= tag "") (= (strcase tag) (strcase (cdr (assoc 2 d)))))
          (setq res e)
        )
        (setq e (entnext e))
      )
    )
  )
  res
)

;; Block name, resolving dynamic-block anonymous names (*U..) to the real name
(defun inc:effname (ins / n blk rec x h)
  (setq n (cdr (assoc 2 (entget ins))))
  (if (and (wcmatch n "`*U*")
           (setq blk (tblobjname "BLOCK" n))
           (setq rec (cdr (assoc 330 (entget blk))))
           (setq x (cadr (assoc -3 (entget rec '("AcDbBlockRepBTag")))))
           (setq h (cdr (assoc 1005 (cdr x))))
           (setq rec (handent h)))
    (cdr (assoc 2 (entget rec)))
    n
  )
)

(defun inc:blocknames (/ r lst n)
  (while (setq r (tblnext "BLOCK" (null r)))
    (setq n (cdr (assoc 2 r)))
    (if (and (not (wcmatch n "`**,*|*")) (zerop (logand 4 (cdr (assoc 70 r)))))
      (setq lst (cons n lst))
    )
  )
  (vl-sort lst '<)
)

;; Editable attribute tags of a block definition
(defun inc:blocktags (name / e d lst tg)
  (if (and name (/= name "") (setq e (tblobjname "BLOCK" name)))
    (while (setq e (entnext e))
      (setq d (entget e))
      (if (and (= (cdr (assoc 0 d)) "ATTDEF")
               (zerop (logand 2 (cdr (assoc 70 d))))
               (not (member (setq tg (strcase (cdr (assoc 2 d)))) lst)))
        (setq lst (cons tg lst))
      )
    )
  )
  (reverse lst)
)

(defun inc:stylenames (/ r lst n)
  (while (setq r (tblnext "STYLE" (null r)))
    (setq n (cdr (assoc 2 r)))
    (if (and (/= n "") (zerop (logand 1 (cdr (assoc 70 r)))) (not (wcmatch n "*|*")))
      (setq lst (cons n lst))
    )
  )
  (vl-sort lst '<)
)

(defun inc:style (/ s)
  (setq s (inc:get "style"))
  (if (and (/= s "") (tblsearch "STYLE" s)) s (getvar "TEXTSTYLE"))
)

(defun inc:textheight (/ st h)
  (setq st (tblsearch "STYLE" (inc:style)))
  (cond
    ((and st (> (cdr (assoc 40 st)) 0.0)) (cdr (assoc 40 st)))   ; fixed-height style
    ((inc:posreal (inc:get "height")) (distof (inc:get "height")))
    (T (getvar "TEXTSIZE"))
  )
)

;; Create a TEXT at a UCS point
(defun inc:maketext (pt str / nrm p rot j st wf)
  (setq nrm (trans '(0.0 0.0 1.0) 1 0 T)
        p   (trans pt 1 nrm)
        rot (+ (inc:d2r (cond ((inc:anyreal (inc:get "trot"))) (0.0)))
               (angle '(0.0 0.0 0.0) (trans (getvar "UCSXDIR") 0 nrm T)))
        j   (cond ((cdr (assoc (inc:get "just") *inc:justs*))) ('(0 0)))
        st  (inc:style)
        wf  (cond ((cdr (assoc 41 (tblsearch "STYLE" st)))) (1.0))
  )
  (if (entmake (list '(0 . "TEXT") (cons 10 p) (cons 40 (inc:textheight)) (cons 1 str)
                     (cons 50 rot) (cons 41 wf) (cons 7 st) (cons 72 (car j))
                     (cons 11 p) (cons 210 nrm) (cons 73 (cadr j))))
    (progn (entupd (entlast)) (entlast))
  )
)

;; Load a block definition from a drawing file without leaving an insert behind
(defun inc:defineblock (n f / prev ar ce)
  (setq prev (entlast) ar (getvar "ATTREQ") ce (getvar "CMDECHO"))
  (setvar "ATTREQ" 0)
  (setvar "CMDECHO" 0)
  (command "_.-INSERT" (strcat n "=" f) "_Scale" "1" "_Rotate" "0" "_non" '(0.0 0.0 0.0))
  (while (> (getvar "CMDACTIVE") 0) (command ""))
  (if (not (eq prev (entlast))) (entdel (entlast)))
  (setvar "ATTREQ" ar)
  (setvar "CMDECHO" ce)
  (tblsearch "BLOCK" n)
)

(defun inc:useblockfile (f / n)
  (setq n (inc:basename f))
  (if (not (tblsearch "BLOCK" n)) (inc:defineblock n f))
  (if (tblsearch "BLOCK" n)
    (progn (inc:put "block" n) (inc:put "blockfile" f) n)
    (progn (princ (strcat "\nCould not load a block from " f)) nil)
  )
)

;; Insert the configured block at a UCS point; returns the INSERT or nil
(defun inc:insertblock (pt / prev)
  (setq prev (entlast))
  (command "_.-INSERT" (inc:get "block")
           "_Scale" (inc:get "scale") "_Rotate" (inc:get "brot") "_non" pt)
  (while (> (getvar "CMDACTIVE") 0) (command ""))
  (if (not (eq prev (entlast))) (entlast))
)

;;; --------------------------------------------------------------------------
;;;  Object picking / selection
;;; --------------------------------------------------------------------------

;; ATTRIB of an INSERT that matches the Target block/tag settings
(defun inc:insatt (ins / d sb)
  (setq d (entget ins) sb (inc:get "selblock"))
  (if (and (= (cdr (assoc 0 d)) "INSERT")
           (= 1 (cdr (assoc 66 d)))
           (or (= sb "") (= (strcase sb) (strcase (inc:effname ins)))))
    (inc:getatt ins (inc:get "seltag"))
  )
)

;; Turn an nentsel result into a modifiable TEXT/MTEXT/ATTRIB, or nil
(defun inc:resolve (sel / e typ)
  (setq e (car sel) typ (cdr (assoc 0 (entget e))))
  (cond
    ((= typ "ATTRIB") (if (inc:on "t_block") e))
    ((= (length sel) 2)
      (cond
        ((and (= typ "TEXT") (inc:on "t_text")) e)
        ((and (= typ "MTEXT") (inc:on "t_mtext")) e)
      )
    )
    ((and (= (length sel) 4) (inc:on "t_block"))
      (inc:insatt (last (cadddr sel)))
    )
  )
)

;; Pick one object. Returns an ename, a keyword string, or nil (Enter)
(defun inc:pick (msg kw / r e done)
  (while (not done)
    (setvar "ERRNO" 0)
    (if kw (initget kw))
    (setq r (nentsel msg))
    (cond
      ((= (type r) 'STR) (setq done T))
      ((null r)
        (if (= (getvar "ERRNO") 7) (princ "\nMissed, try again.") (setq done T))
      )
      ((setq e (inc:resolve r)) (setq r e done T))
      (T (princ "\nNot a usable text, mtext or attribute (see target objects in Settings)."))
    )
  )
  r
)

;; Window selection -> list of TEXT/MTEXT/ATTRIB enames
(defun inc:ssget (/ typs ss i e res a)
  (setq typs (inc:join (append (if (inc:on "t_text") '("TEXT"))
                               (if (inc:on "t_mtext") '("MTEXT"))
                               (if (inc:on "t_block") '("INSERT"))) ","))
  (if (setq ss (ssget "_:L" (list (cons 0 typs))))
    (progn
      (setq i 0)
      (while (< i (sslength ss))
        (setq e (ssname ss i) i (1+ i))
        (if (= (cdr (assoc 0 (entget e))) "INSERT")
          (if (setq a (inc:insatt e)) (setq res (cons a res)))
          (setq res (cons e res))
        )
      )
    )
  )
  (reverse res)
)

(defun inc:sortpt (e / d p)
  (setq d (entget e) p (cdr (assoc 10 d)))
  (if (/= (cdr (assoc 0 d)) "MTEXT") (setq p (trans p e 0)))
  (if (= (inc:get "coords") "UCS") (trans p 0 1) p)
)

(defun inc:key (p o)
  (cond
    ((member o '("Left to right" "X Ascending")) (car p))
    ((member o '("Right to left" "X Descending")) (- (car p)))
    ((member o '("Bottom to top" "Y Ascending")) (cadr p))
    (T (- (cadr p)))
  )
)

;; Sort objects by the configured order. Objects whose first key differs by
;; less than half the average text height count as being on the same row.
(defun inc:sort (lst / data fuzz o1 o2 h)
  (setq o1 (inc:get "order1") o2 (inc:get "order2") h 0.0)
  (foreach e lst (setq h (+ h (cond ((cdr (assoc 40 (entget e)))) (0.0)))))
  (setq fuzz (if lst (* 0.5 (/ h (length lst))) 0.0))
  (setq data (mapcar '(lambda (e / p) (setq p (inc:sortpt e)) (list e (inc:key p o1) (inc:key p o2))) lst))
  (mapcar 'car
    (vl-sort data
      '(lambda (a b)
         (if (> (abs (- (cadr a) (cadr b))) fuzz)
           (< (cadr a) (cadr b))
           (< (caddr a) (caddr b))
         )
       )
    )
  )
)

;; Points along a curve made with the native DIVIDE / MEASURE commands
(defun inc:curvepoints (mode / sel done n d prev e lst pts)
  (while (not done)
    (setvar "ERRNO" 0)
    (setq sel (entsel (strcat "\nSelect object to " mode ": ")))
    (cond
      ((and (null sel) (= (getvar "ERRNO") 7)) (princ "\nMissed, try again."))
      ((null sel) (setq done T))
      ((wcmatch (cdr (assoc 0 (entget (car sel)))) "LINE,ARC,CIRCLE,ELLIPSE,LWPOLYLINE,POLYLINE,SPLINE")
        (setq done T))
      (T (princ "\nSelect a line, arc, circle, ellipse, polyline or spline."))
    )
  )
  (if sel
    (progn
      (if (= mode "divide")
        (progn
          (while (or (null n) (< n 2))
            (initget 7)
            (setq n (getint "\nNumber of segments (2 or more): "))
          )
        )
        (progn (initget 7) (setq d (getdist "\nSegment length: ")))
      )
      (setq prev (entlast))
      (if (= mode "divide") (command "_.DIVIDE" sel n) (command "_.MEASURE" sel d))
      (setq e prev)
      (while (setq e (entnext e)) (setq lst (cons e lst)))
      (setq *inc:tmp* lst)
      (foreach e (reverse lst)
        (if (= (cdr (assoc 0 (entget e))) "POINT")
          (setq pts (cons (trans (cdr (assoc 10 (entget e))) 0 1) pts))
        )
      )
      (foreach e lst (entdel e))
      (setq *inc:tmp* nil)
      (reverse pts)
    )
  )
)

;;; --------------------------------------------------------------------------
;;;  Block checks for INCATT
;;; --------------------------------------------------------------------------

(defun inc:askblock (/ r s f)
  (setvar "ERRNO" 0)
  (initget "Browse")
  (setq r (entsel "\nSelect a block with an attribute or [Browse] <type a name>: "))
  (cond
    ((= r "Browse")
      (if (setq f (getfiled "Select block drawing" (inc:get "blockfile") "dwg" 0))
        (inc:useblockfile f))
    )
    ((and r (= "INSERT" (cdr (assoc 0 (entget (car r))))))
      (inc:put "block" (inc:effname (car r)))
    )
    (r (princ "\nThat is not a block."))
    (T
      (setq s (getstring T "\nBlock name: "))
      (cond
        ((= s ""))
        ((tblsearch "BLOCK" s) (inc:put "block" s))
        ((setq f (findfile (strcat s ".dwg"))) (inc:useblockfile f))
        (T (princ "\nBlock not found in the drawing or the support path."))
      )
    )
  )
)

(defun inc:needblock (/ b)
  (setq b (inc:get "block"))
  (if (and (/= b "") (not (tblsearch "BLOCK" b))
           (/= (inc:get "blockfile") "") (findfile (inc:get "blockfile")))
    (inc:defineblock b (inc:get "blockfile"))
  )
  (if (or (= b "") (not (tblsearch "BLOCK" b))) (inc:askblock))
  (setq b (inc:get "block"))
  (cond
    ((or (= b "") (not (tblsearch "BLOCK" b))) (princ "\nNo block chosen.") nil)
    ((null (inc:blocktags b))
      (princ (strcat "\nBlock \"" b "\" has no editable attributes.")) nil)
    ((and (/= (inc:get "tag") "") (not (member (strcase (inc:get "tag")) (inc:blocktags b))))
      (princ (strcat "\nTag not found in \"" b "\", the first attribute is used."))
      (inc:put "tag" "")
      T
    )
    (T T)
  )
)

;;; --------------------------------------------------------------------------
;;;  Functions
;;; --------------------------------------------------------------------------

(defun inc:make (func pt str / e a)
  (if (= func "inctxt")
    (inc:maketext pt str)
    (if (setq e (inc:insertblock pt))
      (progn
        (if (setq a (inc:getatt e (inc:get "tag")))
          (inc:settext a str)
          (princ "\nThe inserted block has no matching attribute.")
        )
        e
      )
    )
  )
)

;; INCTXT / INCATT
(defun inc:place (func / val step mode pt hist e)
  (if (and (= func "incatt") (not (inc:needblock))) (exit))
  (if (not (setq val (inc:startval)))
    (progn (princ "\nThe start value has nothing to increment for the chosen value type.") (exit))
  )
  (setq step (atoi (inc:get "step")) mode (inc:get "insmode"))
  (inc:showcfg func)
  (while (and val mode)
    (if (= mode "point")
      (progn
        (initget "Settings Divide Measure Undo")
        (setq pt (getpoint (strcat "\nInsertion point for \"" (inc:fmt val)
                                   "\" [Settings/Divide/Measure/Undo] <exit>: ")))
        (cond
          ((null pt) (setq mode nil))
          ((= pt "Settings")
            (inc:put "start" val)
            (inc:settings func)
            (if (and (= func "incatt") (not (inc:needblock))) (exit))
            (setq step (atoi (inc:get "step")) mode (inc:get "insmode"))
            (if (not (setq val (inc:startval)))
              (progn (princ "\nThe start value has nothing to increment.") (exit))
            )
          )
          ((= pt "Divide") (setq mode "divide"))
          ((= pt "Measure") (setq mode "measure"))
          ((= pt "Undo")
            (if hist
              (progn (entdel (caar hist)) (setq val (cdar hist) hist (cdr hist)))
              (princ "\nNothing to undo.")
            )
          )
          ((setq e (inc:make func pt (inc:fmt val)))
            (setq hist (cons (cons e val) hist) val (inc:advance val step))
          )
          (T (princ "\nThe object could not be created."))
        )
      )
      (progn
        (foreach p (inc:curvepoints mode)
          (if (and val (inc:make func p (inc:fmt val)))
            (setq val (inc:advance val step))
          )
        )
        (setq mode nil)
      )
    )
  )
  (if val (progn (inc:put "start" val) (inc:savecfg)))
)

;; Refresh a TEXT/MTEXT, or the block that owns an ATTRIB
(defun inc:upd (e / d)
  (setq d (entget e))
  (if (= (cdr (assoc 0 d)) "ATTRIB") (entupd (cdr (assoc 330 d))) (entupd e))
)

;; Layer, color, height and style of an object (for "Copy properties")
(defun inc:getprops (d / r)
  (foreach n '(8 62 40 7) (if (assoc n d) (setq r (cons (assoc n d) r))))
  (reverse r)
)

(defun inc:copyprops (e props / d)
  (setq d (entget e))
  (foreach p props
    (setq d (if (assoc (car p) d) (subst p (assoc (car p) d) d) (append d (list p))))
  )
  (if (and (not (assoc 62 props)) (assoc 62 d)) (setq d (subst '(62 . 256) (assoc 62 d) d)))
  (if (entmod d) (inc:upd e))
)

;; INCSUF: ask for the starting text; returns its next value or exits
(defun inc:askseed (/ r v)
  (setq r (inc:pick "\nSelect the starting text/attribute <exit>: " nil))
  (cond
    ((null r) (exit))
    ((not (setq v (inc:next (inc:gettext r) step)))
      (princ "\nThe starting text has nothing to increment for the chosen value type.")
      (exit))
  )
  (if (inc:on "copyprops") (setq props (inc:getprops (entget r))))
  v
)

;; Apply the current function to one TEXT/MTEXT/ATTRIB
;; (uses func, own, val, step, hist, props and counter of inc:select)
(defun inc:do1 (e / d old new)
  (setq d   (entget e)
        old (inc:gettext e)
        new (cond
              (own (inc:next old step))
              ((= func "incsuf") val)
              ((= func "incsel") (inc:replacerun old val))
              (T (inc:addtext old (inc:fmt val)))
            )
  )
  (cond
    ((null new) (princ (strcat "\nNothing to increment in \"" old "\", skipped.")))
    ((not (inc:settext e new)) (princ "\nThe object could not be changed (locked layer?), skipped."))
    (T
      (if (inc:on "copyprops")
        (if props (inc:copyprops e props) (setq props (inc:getprops d)))
      )
      (setq hist (cons (list d val) hist))
      (if counter (setq val (inc:advance val step)))
    )
  )
)

;; INCSUF / INCSEL / INCADD / INCAUTO
(defun inc:select (func / val step own counter done r h hist props)
  (setq step    (atoi (inc:get "step"))
        own     (and (= func "incsuf") (inc:on "sufown"))
        counter (not own))
  (if (not (or (inc:on "t_text") (inc:on "t_mtext") (inc:on "t_block")))
    (progn (princ "\nNo target object type (Text / Mtext / Block) is enabled.") (exit))
  )
  (inc:showcfg func)
  (cond
    (own)
    ((= func "incsuf") (setq val (inc:askseed)))
    ((not (setq val (inc:startval)))
      (princ "\nThe start value has nothing to increment for the chosen value type.") (exit))
  )
  (if (= func "incauto")
    (progn
      (princ "\nSelect the objects to number: ")
      (foreach e (inc:sort (inc:ssget)) (if val (inc:do1 e)))
    )
    (while (not done)
      (setq r (inc:pick
                (strcat "\nSelect object"
                        (cond ((= func "incadd") (strcat " to get \"" (inc:fmt val) "\""))
                              (counter (strcat " to get \"" val "\""))
                              ((= step 1) " to increment")
                              (T (strcat " to increment by " (itoa step))))
                        " [Settings/Window/Undo] <exit>: ")
                "Settings Window Undo"))
      (cond
        ((null r) (setq done T))
        ((= r "Settings")
          (if (and counter (/= func "incsuf")) (inc:put "start" val))
          (inc:settings func)
          (setq step    (atoi (inc:get "step"))
                own     (and (= func "incsuf") (inc:on "sufown"))
                counter (not own))
          (cond
            (own)
            ((= func "incsuf") (if (null val) (setq val (inc:askseed))))
            ((not (setq val (inc:startval)))
              (princ "\nThe start value has nothing to increment.") (exit))
          )
        )
        ((= r "Window")
          (foreach e (if counter (inc:sort (inc:ssget)) (inc:ssget))
            (if (or val own) (inc:do1 e))
          )
        )
        ((= r "Undo")
          (if (setq h (car hist))
            (progn
              (entmod (car h))
              (inc:upd (cdr (assoc -1 (car h))))
              (if counter (setq val (cadr h)))
              (setq hist (cdr hist))
            )
            (princ "\nNothing to undo.")
          )
        )
        (T (inc:do1 r))
      )
      (if (and counter (null val)) (setq done T))
    )
  )
  (if (and counter val (/= func "incsuf")) (progn (inc:put "start" val) (inc:savecfg)))
)

(defun inc:cleanup ()
  (if *inc:tmp*
    (progn (foreach e *inc:tmp* (if (entget e) (entdel e))) (setq *inc:tmp* nil))
  )
  (if vars (mapcar 'setvar vars vals))
  (if (= 1 (logand 1 (getvar "UNDOCTL")))
    (if command-s (command-s "_.UNDO" "_End") (command "_.UNDO" "_End"))
  )
)

(defun inc:run (func / *error* vars vals)
  (inc:loadcfg)
  (setq vars '("CMDECHO" "ATTREQ" "ATTDIA" "AUNITS" "ANGBASE" "ANGDIR")
        vals (mapcar 'getvar vars))
  (defun *error* (msg)
    (inc:cleanup)
    (if (and msg (not (wcmatch (strcase msg) "*CANCEL*,*QUIT*,*EXIT*,*BREAK*")))
      (princ (strcat "\nIncrement error: " msg))
    )
    (princ)
  )
  (mapcar 'setvar vars '(0 0 0 0 0.0 0))
  (if (= 1 (logand 1 (getvar "UNDOCTL"))) (command "_.UNDO" "_Begin"))
  (if (member func '("inctxt" "incatt")) (inc:place func) (inc:select func))
  (inc:cleanup)
  (princ)
)

;;; --------------------------------------------------------------------------
;;;  Settings: command line
;;; --------------------------------------------------------------------------

(defun inc:askstr (msg k allowempty / s)
  (setq s (getstring T (strcat msg " <" (if (= (inc:get k) "") "none" (inc:get k)) ">"
                               (if allowempty " (. = none)" "") ": ")))
  (cond
    ((= s "") nil)
    ((and allowempty (= s ".")) (inc:put k ""))
    (T (inc:put k s))
  )
)

(defun inc:typecode ()
  (strcat (if (inc:on "digit") "D" "") (if (inc:on "upper") "U" "") (if (inc:on "lower") "L" "")
          (if (inc:on "hex") "H" "") (if (inc:on "roman") "R" ""))
)

(defun inc:ord->kw (o)
  (cond ((cdr (assoc o '(("Left to right" . "LR") ("Right to left" . "RL") ("Bottom to top" . "BT") ("Top to bottom" . "TB"))))) ("TB"))
)

(defun inc:kw->ord (k)
  (cdr (assoc k '(("LR" . "Left to right") ("RL" . "Right to left") ("BT" . "Bottom to top") ("TB" . "Top to bottom"))))
)

(defun inc:clisettings (lock / k s r done)
  (while (not done)
    (inc:showcfg (cond (lock) ((inc:get "func"))))
    (initget "Type Start Increment Prefix sUffix sEparator teXt Block Mode Objects Action soRt")
    (setq k (getkword "\nSettings [Type/Start/Increment/Prefix/sUffix/sEparator/teXt/Block/Mode/Objects/Action/soRt] <done>: "))
    (cond
      ((null k) (setq done T))
      ((= k "Type")
        (setq s (strcase (getstring (strcat "\nValue types: D=digits U=upper L=lower H=hex R=roman, combine e.g. DU <" (inc:typecode) ">: "))))
        (cond
          ((= s ""))
          ((wcmatch s "*[~DULHR]*") (princ "\nUse only the letters D, U, L, H and R."))
          (T
            (foreach p '(("D" . "digit") ("U" . "upper") ("L" . "lower") ("H" . "hex") ("R" . "roman"))
              (inc:put (cdr p) (if (wcmatch s (strcat "*" (car p) "*")) "1" "0"))
            )
          )
        )
      )
      ((= k "Start")
        (inc:askstr "\nStart value" "start" nil)
        (if (not (inc:startval)) (princ "\n** Warning: the start value has nothing to increment for the current value type."))
      )
      ((= k "Increment")
        (if (setq r (getint (strcat "\nIncrement (negative counts down) <" (inc:get "step") ">: ")))
          (inc:put "step" (itoa r)))
      )
      ((= k "Prefix") (inc:askstr "\nPrefix" "prefix" T))
      ((= k "sUffix") (inc:askstr "\nSuffix" "suffix" T))
      ((= k "sEparator") (inc:askstr "\nSeparator (between existing text and added value)" "sep" T))
      ((= k "teXt")
        (setq s (getstring T (strcat "\nText style <" (inc:style) ">: ")))
        (if (/= s "") (if (tblsearch "STYLE" s) (inc:put "style" s) (princ "\nStyle not found.")))
        (initget "Left Center Right Middle TL TC TR ML MC MR BL BC BR")
        (if (setq r (getkword (strcat "\nJustification [Left/Center/Right/Middle/TL/TC/TR/ML/MC/MR/BL/BC/BR] <" (inc:get "just") ">: ")))
          (inc:put "just"
            (cdr (assoc r '(("Left" . "Left") ("Center" . "Center") ("Right" . "Right") ("Middle" . "Middle")
                            ("TL" . "Top left") ("TC" . "Top center") ("TR" . "Top right")
                            ("ML" . "Middle left") ("MC" . "Middle center") ("MR" . "Middle right")
                            ("BL" . "Bottom left") ("BC" . "Bottom center") ("BR" . "Bottom right")))))
        )
        (initget 6)
        (if (setq r (getdist (strcat "\nText height <" (inc:get "height") ">: ")))
          (inc:put "height" (rtos r 2 6)))
        (if (setq r (getreal (strcat "\nText rotation in degrees <" (inc:get "trot") ">: ")))
          (inc:put "trot" (rtos r 2 6)))
      )
      ((= k "Block")
        (inc:askblock)
        (initget 6)
        (if (setq r (getreal (strcat "\nBlock scale <" (inc:get "scale") ">: ")))
          (inc:put "scale" (rtos r 2 6)))
        (if (setq r (getreal (strcat "\nBlock rotation in degrees <" (inc:get "brot") ">: ")))
          (inc:put "brot" (rtos r 2 6)))
        (setq s (getstring (strcat "\nAttribute tag, * = first attribute <"
                                   (if (= (inc:get "tag") "") "*" (inc:get "tag")) ">: ")))
        (cond ((= s "")) ((= s "*") (inc:put "tag" "")) (T (inc:put "tag" (strcase s))))
      )
      ((= k "Mode")
        (initget "Point Divide Measure")
        (if (setq r (getkword (strcat "\nInserting [Point/Divide/Measure] <" (inc:get "insmode") ">: ")))
          (inc:put "insmode" (strcase r T)))
      )
      ((= k "Objects")
        (initget "Yes No")
        (if (setq r (getkword (strcat "\nCopy layer/color/height/style of the first object [Yes/No] <"
                                      (if (inc:on "copyprops") "Yes" "No") ">: ")))
          (inc:put "copyprops" (if (= r "Yes") "1" "0")))
        (initget "First Own")
        (if (setq r (getkword (strcat "\nINCSUF continues from [First picked text/Own value of each object] <"
                                      (if (inc:on "sufown") "Own" "First") ">: ")))
          (inc:put "sufown" (if (= r "Own") "1" "0")))
        (setq s (strcase (getstring (strcat "\nTarget objects: T=text M=mtext B=block attributes, e.g. TMB <"
                                            (if (inc:on "t_text") "T" "") (if (inc:on "t_mtext") "M" "")
                                            (if (inc:on "t_block") "B" "") ">: "))))
        (cond
          ((= s ""))
          ((wcmatch s "*[~TMB]*") (princ "\nUse only the letters T, M and B."))
          (T
            (inc:put "t_text" (if (wcmatch s "*T*") "1" "0"))
            (inc:put "t_mtext" (if (wcmatch s "*M*") "1" "0"))
            (inc:put "t_block" (if (wcmatch s "*B*") "1" "0"))
          )
        )
        (if (inc:on "t_block")
          (progn
            (setq s (getstring T (strcat "\nOnly blocks named, * = any block <"
                                         (if (= (inc:get "selblock") "") "*" (inc:get "selblock")) ">: ")))
            (cond ((= s "")) ((= s "*") (inc:put "selblock" "")) (T (inc:put "selblock" s)))
            (setq s (getstring (strcat "\nAttribute tag, * = first attribute <"
                                       (if (= (inc:get "seltag") "") "*" (inc:get "seltag")) ">: ")))
            (cond ((= s "")) ((= s "*") (inc:put "seltag" "")) (T (inc:put "seltag" (strcase s))))
          )
        )
      )
      ((= k "Action")
        (initget "Prefix Suffix Replace")
        (if (setq r (getkword (strcat "\nAdd the value as [Prefix/Suffix/Replace] <" (substr (inc:get "action") 3) ">: ")))
          (inc:put "action" (strcat "a_" (strcase r T))))
      )
      ((= k "soRt")
        (initget "LR RL BT TB")
        (if (setq r (getkword (strcat "\nNumber in order [LR=left to right/RL=right to left/BT=bottom to top/TB=top to bottom] <" (inc:ord->kw (inc:get "order1")) ">: ")))
          (inc:put "order1" (inc:kw->ord r)))
        (initget "LR RL BT TB")
        (if (setq r (getkword (strcat "\nThen by [LR/RL/BT/TB] <" (inc:ord->kw (inc:get "order2")) ">: ")))
          (inc:put "order2" (inc:kw->ord r)))
        (initget "Wcs Ucs")
        (if (setq r (getkword (strcat "\nAccording to [Wcs/Ucs] <" (inc:get "coords") ">: ")))
          (inc:put "coords" (strcase r)))
      )
    )
  )
  (inc:savecfg)
)

;;; --------------------------------------------------------------------------
;;;  Settings: dialog box (DCL)
;;; --------------------------------------------------------------------------

(setq *inc:dcl*
  '("inc_dlg : dialog {"
    "  label = \"Increment\"; initial_focus = \"start\";"
    "  : row {"
    "    : column {"
    "      : boxed_radio_column {"
    "        label = \"Function\"; key = \"func\";"
    "        : radio_button { key = \"inctxt\";  label = \"Insert text (INCTXT)\"; }"
    "        : radio_button { key = \"incatt\";  label = \"Insert block + attribute (INCATT)\"; }"
    "        : radio_button { key = \"incsuf\";  label = \"Increment end of selected (INCSUF)\"; }"
    "        : radio_button { key = \"incsel\";  label = \"Renumber value in selected (INCSEL)\"; }"
    "        : radio_button { key = \"incadd\";  label = \"Add value to selected (INCADD)\"; }"
    "        : radio_button { key = \"incauto\"; label = \"Auto-number a selection (INCAUTO)\"; }"
    "      }"
    "      : boxed_column {"
    "        label = \"Value type\";"
    "        : toggle { key = \"digit\"; label = \"Digits [0-9]\"; }"
    "        : toggle { key = \"upper\"; label = \"Upper chars [A-Z]\"; }"
    "        : toggle { key = \"lower\"; label = \"Lower chars [a-z]\"; }"
    "        : toggle { key = \"hex\";   label = \"Hexadecimal\"; }"
    "        : toggle { key = \"roman\"; label = \"Roman numerals\"; }"
    "      }"
    "      : boxed_column {"
    "        label = \"Parameters\";"
    "        : edit_box { key = \"start\";  label = \"Start value\"; edit_width = 14; allow_accept = true; }"
    "        : edit_box { key = \"step\";   label = \"Increment (+/-)\"; edit_width = 14; allow_accept = true; }"
    "        : edit_box { key = \"sep\";    label = \"Separator\";   edit_width = 14; allow_accept = true; }"
    "        : edit_box { key = \"prefix\"; label = \"Prefix\";      edit_width = 14; allow_accept = true; }"
    "        : edit_box { key = \"suffix\"; label = \"Suffix\";      edit_width = 14; allow_accept = true; }"
    "      }"
    "    }"
    "    : column {"
    "      : boxed_column {"
    "        label = \"Text properties (INCTXT)\";"
    "        : popup_list { key = \"style\";  label = \"Style\";         edit_width = 20; }"
    "        : popup_list { key = \"just\";   label = \"Justification\"; edit_width = 20; }"
    "        : edit_box   { key = \"height\"; label = \"Height\";        edit_width = 10; allow_accept = true; }"
    "        : edit_box   { key = \"trot\";   label = \"Rotation\";      edit_width = 10; allow_accept = true; }"
    "      }"
    "      : boxed_column {"
    "        label = \"Block (INCATT)\";"
    "        : row {"
    "          : button { key = \"pickblk\"; label = \"Pick block <\"; }"
    "          : button { key = \"browse\";  label = \"Browse...\"; }"
    "        }"
    "        : popup_list { key = \"block\"; label = \"Name\";         edit_width = 20; }"
    "        : popup_list { key = \"tag\";   label = \"Tag\";          edit_width = 20; }"
    "        : edit_box   { key = \"scale\"; label = \"Global scale\"; edit_width = 10; allow_accept = true; }"
    "        : edit_box   { key = \"brot\";  label = \"Rotation\";     edit_width = 10; allow_accept = true; }"
    "      }"
    "      : boxed_radio_column {"
    "        label = \"Inserting (INCTXT / INCATT)\"; key = \"insmode\";"
    "        : radio_button { key = \"point\";   label = \"Point-by-point\"; }"
    "        : radio_button { key = \"divide\";  label = \"Divide\"; }"
    "        : radio_button { key = \"measure\"; label = \"Measure\"; }"
    "      }"
    "    }"
    "    : column {"
    "      : boxed_column {"
    "        label = \"Target objects (selection)\";"
    "        : row {"
    "          : toggle { key = \"t_text\";  label = \"Text\"; }"
    "          : toggle { key = \"t_mtext\"; label = \"Mtext\"; }"
    "          : toggle { key = \"t_block\"; label = \"Block\"; }"
    "        }"
    "        : popup_list { key = \"selblock\"; label = \"Block\"; edit_width = 20; }"
    "        : popup_list { key = \"seltag\";   label = \"Tag\";   edit_width = 20; }"
    "        : toggle { key = \"copyprops\"; label = \"Copy properties of first object\"; }"
    "        : toggle { key = \"sufown\"; label = \"INCSUF: add to each object's own value\"; }"
    "      }"
    "      : boxed_radio_column {"
    "        label = \"Action (INCADD / INCAUTO)\"; key = \"action\";"
    "        : radio_button { key = \"a_prefix\";  label = \"Add as prefix\"; }"
    "        : radio_button { key = \"a_suffix\";  label = \"Add as suffix\"; }"
    "        : radio_button { key = \"a_replace\"; label = \"Replace\"; }"
    "      }"
    "      : boxed_column {"
    "        label = \"Sorting (Window / INCAUTO)\";"
    "        : popup_list { key = \"order1\"; label = \"Order by\";     edit_width = 16; }"
    "        : popup_list { key = \"order2\"; label = \"Then by\";      edit_width = 16; }"
    "        : popup_list { key = \"coords\"; label = \"According to\"; edit_width = 8; }"
    "      }"
    "    }"
    "  }"
    "  : boxed_column {"
    "    label = \"What will happen\";"
    "    : text { key = \"howto\";   label = \"\"; width = 110; }"
    "    : text { key = \"preview\"; label = \"\"; width = 110; }"
    "  }"
    "  ok_cancel;"
    "  errtile;"
    "}")
)

(setq *inc:tilekeys*
  '("digit" "upper" "lower" "hex" "roman" "t_text" "t_mtext" "t_block"
    "start" "step" "prefix" "suffix" "sep" "height" "trot" "scale" "brot"
    "func" "insmode" "action" "copyprops" "sufown")
)

(defun inc:writedcl (/ fn f)
  (setq fn (strcat (getvar "TEMPPREFIX") "IncrementLsp_v1.dcl"))
  (if (setq f (open fn "w"))
    (progn (foreach l *inc:dcl* (write-line l f)) (close f) fn)
  )
)

(defun inc:en (keys on) (foreach k keys (mode_tile k (if on 0 1))))

(defun inc:fill (k vlist dlist cur / i)
  (start_list k)
  (mapcar 'add_list dlist)
  (end_list)
  (setq i (inc:index cur vlist))
  (set_tile k (itoa (if i i 0)))
)

(defun inc:pickval (k lst) (cond ((nth (atoi (get_tile k)) lst)) ("")))

(defun inc:dcl-save ()
  (foreach k *inc:tilekeys* (inc:put k (get_tile k)))
  (inc:put "style"    (inc:pickval "style" *inc:Lstyle*))
  (inc:put "just"     (inc:pickval "just" (mapcar 'car *inc:justs*)))
  (inc:put "order1"   (inc:pickval "order1" *inc:orders*))
  (inc:put "order2"   (inc:pickval "order2" *inc:orders*))
  (inc:put "coords"   (inc:pickval "coords" '("WCS" "UCS")))
  (inc:put "block"    (inc:pickval "block" *inc:Lblock*))
  (inc:put "tag"      (inc:pickval "tag" *inc:Ltag*))
  (inc:put "selblock" (inc:pickval "selblock" *inc:Lblock*))
  (inc:put "seltag"   (inc:pickval "seltag" *inc:Lseltag*))
)

(defun inc:dcl-tags (k blk cur / tags)
  (setq tags (cons "" (inc:blocktags blk)))
  (inc:fill k tags (cons "<first attribute>" (cdr tags)) cur)
  tags
)

(defun inc:dcl-preview (/ f)
  (inc:dcl-save)
  (setq f (get_tile "func"))
  (set_tile "howto" (inc:howto f))
  (set_tile "preview" (inc:example f))
)

(defun inc:dcl-types ()
  (cond
    ((= (get_tile "roman") "1") (inc:en '("digit" "upper" "lower" "hex") nil) (inc:en '("roman") T))
    ((= (get_tile "hex") "1") (inc:en '("digit" "upper" "lower" "roman") nil) (inc:en '("hex") T))
    (T (inc:en '("digit" "upper" "lower" "hex" "roman") T))
  )
  (inc:dcl-preview)
)

(defun inc:dcl-mode (/ f sel)
  (setq f (get_tile "func")
        sel (member f '("incsuf" "incsel" "incadd" "incauto")))
  (inc:en '("style" "just" "height" "trot") (= f "inctxt"))
  (inc:en '("pickblk" "browse" "block" "tag" "scale" "brot") (= f "incatt"))
  (inc:en '("point" "divide" "measure") (member f '("inctxt" "incatt")))
  (inc:en '("t_text" "t_mtext" "t_block") sel)
  (inc:en '("selblock" "seltag") (and sel (= (get_tile "t_block") "1")))
  (inc:en '("copyprops") sel)
  (inc:en '("sufown") (= f "incsuf"))
  (inc:en '("a_prefix" "a_suffix" "a_replace") (member f '("incadd" "incauto")))
  (inc:en '("order1" "order2" "coords") (member f '("incsel" "incadd" "incauto")))
  (inc:en '("start") (/= f "incsuf"))
  (inc:en '("prefix" "suffix") (member f '("inctxt" "incatt" "incadd" "incauto")))
  (inc:en '("sep") (and (member f '("incadd" "incauto")) (/= (get_tile "action") "a_replace")))
  (inc:dcl-preview)
)

(defun inc:validate (/ f)
  (setq f (inc:get "func"))
  (cond
    ((not (or (inc:on "digit") (inc:on "upper") (inc:on "lower") (inc:on "hex") (inc:on "roman")))
      "Select at least one value type.")
    ((not (inc:isint (inc:get "step"))) "The increment must be a whole number.")
    ((and (/= f "incsuf") (not (inc:startval)))
      "The start value has nothing to increment for the chosen value type.")
    ((and (= f "inctxt") (not (inc:posreal (inc:get "height")))) "The text height must be a positive number.")
    ((and (= f "inctxt") (not (inc:anyreal (inc:get "trot")))) "The text rotation must be a number.")
    ((and (= f "incatt") (not (inc:posreal (inc:get "scale")))) "The block scale must be a positive number.")
    ((and (= f "incatt") (not (inc:anyreal (inc:get "brot")))) "The block rotation must be a number.")
    ((and (= f "incatt") (= (inc:get "block") "")) "Choose a block (Pick, Browse or the Name list).")
    ((and (= f "incatt") (null (inc:blocktags (inc:get "block")))) "That block has no editable attributes.")
    ((and (member f '("incsuf" "incsel" "incadd" "incauto"))
          (not (or (inc:on "t_text") (inc:on "t_mtext") (inc:on "t_block"))))
      "Select at least one target object type.")
  )
)

(defun inc:dcl-ok (/ err)
  (inc:dcl-save)
  (if (setq err (inc:validate)) (set_tile "error" err) (done_dialog 1))
)

(defun inc:dcl-init (lock)
  (foreach k *inc:tilekeys* (set_tile k (inc:get k)))
  (setq *inc:Lstyle* (inc:stylenames)
        *inc:Lblock* (cons "" (inc:blocknames)))
  (inc:fill "style" *inc:Lstyle* *inc:Lstyle* (inc:style))
  (inc:fill "just" (mapcar 'car *inc:justs*) (mapcar 'car *inc:justs*) (inc:get "just"))
  (inc:fill "order1" *inc:orders* *inc:orders* (inc:get "order1"))
  (inc:fill "order2" *inc:orders* *inc:orders* (inc:get "order2"))
  (inc:fill "coords" '("WCS" "UCS") '("WCS" "UCS") (inc:get "coords"))
  (inc:fill "block" *inc:Lblock* (cons "(none)" (cdr *inc:Lblock*)) (inc:get "block"))
  (inc:fill "selblock" *inc:Lblock* (cons "(any block)" (cdr *inc:Lblock*)) (inc:get "selblock"))
  (setq *inc:Ltag*    (inc:dcl-tags "tag" (inc:get "block") (inc:get "tag"))
        *inc:Lseltag* (inc:dcl-tags "seltag" (inc:get "selblock") (inc:get "seltag")))
  (if lock (progn (set_tile "func" lock) (inc:en *inc:funcs* nil)))
  (action_tile "func"     "(inc:dcl-mode)")
  (action_tile "action"   "(inc:dcl-mode)")
  (action_tile "t_block"  "(inc:dcl-mode)")
  (action_tile "sufown"   "(inc:dcl-mode)")
  (action_tile "roman"    "(if (= $value \"1\") (set_tile \"hex\" \"0\")) (inc:dcl-types)")
  (action_tile "hex"      "(if (= $value \"1\") (set_tile \"roman\" \"0\")) (inc:dcl-types)")
  (foreach k '("digit" "upper" "lower" "start" "step" "prefix" "suffix" "sep" "order1" "order2")
    (action_tile k "(inc:dcl-preview)")
  )
  (action_tile "block"    "(setq *inc:Ltag* (inc:dcl-tags \"tag\" (inc:pickval \"block\" *inc:Lblock*) (inc:get \"tag\")))")
  (action_tile "selblock" "(setq *inc:Lseltag* (inc:dcl-tags \"seltag\" (inc:pickval \"selblock\" *inc:Lblock*) (inc:get \"seltag\")))")
  (action_tile "pickblk"  "(inc:dcl-save) (done_dialog 2)")
  (action_tile "browse"   "(inc:dcl-save) (done_dialog 3)")
  (action_tile "accept"   "(inc:dcl-ok)")
  (action_tile "cancel"   "(done_dialog 0)")
  (inc:dcl-mode)
  (inc:dcl-types)
)

;; Returns T (OK), nil (Cancel) or 'nodcl (dialogs unavailable)
(defun inc:dialog (lock / dcl id what backup s f)
  (if (and (/= (getenv "IncrementLspNoDialog") "1")
           (= (type load_dialog) 'SUBR)
           (setq dcl (inc:writedcl))
           (= (type (setq id (vl-catch-all-apply 'load_dialog (list dcl)))) 'INT)
           (> id 0))
    (progn
      (setq backup *inc:cfg* what 2)
      (while (> what 1)
        (if (new_dialog "inc_dlg" id)
          (progn
            (inc:dcl-init lock)
            (setq what (start_dialog))
            (cond
              ((= what 2)
                (if (and (setq s (entsel "\nSelect a block reference: "))
                         (= "INSERT" (cdr (assoc 0 (entget (car s))))))
                  (inc:put "block" (inc:effname (car s)))
                  (princ "\nNo block selected.")
                )
              )
              ((= what 3)
                (if (setq f (getfiled "Select block drawing" (inc:get "blockfile") "dwg" 0))
                  (inc:useblockfile f)
                )
              )
            )
          )
          (setq what -1)
        )
      )
      (unload_dialog id)
      (vl-catch-all-apply 'vl-file-delete (list dcl))
      (cond
        ((= what 1) (inc:savecfg) T)
        ((= what -1) (setq *inc:cfg* backup) 'nodcl)
        (T (setq *inc:cfg* backup) nil)
      )
    )
    'nodcl
  )
)

(defun inc:settings (lock)
  (if (eq (inc:dialog lock) 'nodcl) (inc:clisettings lock))
)

;; INCR without dialogs
(defun inc:clichoose (/ k)
  (setq k "sEttings")
  (while (= k "sEttings")
    (initget "Text Attribute Suffix Renumber Add aUto sEttings")
    (setq k (getkword "\nIncrement [Text/Attribute/Suffix/Renumber/Add/aUto/sEttings] <Text>: "))
    (if (= k "sEttings") (inc:clisettings nil))
  )
  (inc:run
    (cdr (assoc (cond (k) ("Text"))
                '(("Text" . "inctxt") ("Attribute" . "incatt") ("Suffix" . "incsuf")
                  ("Renumber" . "incsel") ("Add" . "incadd") ("aUto" . "incauto"))))
  )
)

;;; --------------------------------------------------------------------------
;;;  Commands
;;; --------------------------------------------------------------------------

(defun c:incr (/ r)
  (inc:loadcfg)
  (setq r (inc:dialog nil))
  (cond
    ((= r T) (inc:run (inc:get "func")))
    ((eq r 'nodcl) (inc:clichoose))
  )
  (princ)
)

(defun c:inctxt () (inc:run "inctxt"))
(defun c:incatt () (inc:run "incatt"))
(defun c:incsuf () (inc:run "incsuf"))
(defun c:incsel () (inc:run "incsel"))
(defun c:incadd () (inc:run "incadd"))
(defun c:incauto () (inc:run "incauto"))
(defun c:incset () (inc:loadcfg) (inc:clisettings nil) (princ))

(princ "\nIncrement.lsp loaded. Commands: INCR (dialog), INCTXT, INCATT, INCSUF, INCSEL, INCADD, INCAUTO, INCSET.")
(princ)
