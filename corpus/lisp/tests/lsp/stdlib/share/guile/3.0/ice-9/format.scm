;;; format.scm -- a fixture: the shape of Guile's (ice-9 format)
(define-module (ice-9 format)
  #:export (format))

(define (format destination format-string . arguments)
  "Write ARGUMENTS to DESTINATION as FORMAT-STRING says (#t the current output port, #f a string)."
  (if destination #t #f))
