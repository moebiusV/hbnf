(define (car pair) "Return the contents of the car field of PAIR." #f)
(define (cdr pair) "Return the contents of the cdr field of PAIR." #f)
(define (display x #:optional port) "Display X on PORT, the current output port by default." #f)
(define (string-join ls #:optional delimiter grammar) "Join the strings of LS with DELIMITER between them." #f)
(define (format dest fmt . args) "The format of the library (ice-9 format) is the one to use." #f)
;; Evaluate THEN when TEST is true.
(define-macro (when . args) #f)
;; The directories searched for modules.
(define %load-path #f)
