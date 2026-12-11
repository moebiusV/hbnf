#lang racket
(define (f x)
  (cond [(eq? x 'a) 1]
        [else 2]
        [(eq? x 'b) 3]))
