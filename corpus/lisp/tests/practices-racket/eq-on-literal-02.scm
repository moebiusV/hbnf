#lang racket/base
(require racket/match)
(define (f x)
  (match x
    [(list a b) (eq? a 'sym)]
    [_ (for/list ([i (in-range 3)]) (eq? i 1))]))
