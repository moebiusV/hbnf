(define-module (app util)
  #:export (sum square))

(define (sum xs) (fold + 0 xs))
(define (square n) (* n n))
