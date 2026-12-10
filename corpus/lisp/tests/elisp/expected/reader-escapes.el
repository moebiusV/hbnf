;;; reader-escapes.el --- the escapes Emacs reads as one datum

(defvar ctrl-c-replacement ?\034)
(defvar latin-a ?\x41)
(defvar e-acute ?\u00e9)
(defvar grin ?\U0001F600)
(defvar max-code #x10FFFF)
(defvar bits #b00000000)
(defvar octal #o101)
(defvar radix #16r1f)
(defvar base36 #36rZZ)

(provide 'reader-escapes)
