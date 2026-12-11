#lang racket
(define (f x)
  #;(ignored)
  (cond [(assq x env) => cdr]
        [else 'none]
        [(f x) 1]))
