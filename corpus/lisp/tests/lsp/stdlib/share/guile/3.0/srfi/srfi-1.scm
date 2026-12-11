;;; srfi-1.scm -- a fixture: the shape of Guile's (srfi srfi-1)
(define-module (srfi srfi-1)
  #:export (fold iota first))

(define (fold kons knil lis1 . lists)
  "Combine the elements of LIS1 with KONS, from the left, starting at KNIL."
  knil)

(define* (iota count #:optional (start 0) (step 1))
  "Return a list of COUNT numbers, from START, STEP apart."
  '())

;; The first element of a list.
(define first car)
