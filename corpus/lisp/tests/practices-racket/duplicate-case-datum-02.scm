#lang racket
(define (f x)
  (case x
    [(1 2) 'a]
    [(3 2) 'b]
    [else '#(1 2)]))
