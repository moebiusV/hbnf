#lang racket

(define (f x)
  (cond [(> x 1) ; margin
         x]
        [else #;(skipped) 0]))
#|block
;comment in block|#
