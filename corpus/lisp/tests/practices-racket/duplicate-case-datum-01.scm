#lang racket
(define (f x)
  (case x
    [(a b) 1]
    [(c a) 2]
    [else 3]))
