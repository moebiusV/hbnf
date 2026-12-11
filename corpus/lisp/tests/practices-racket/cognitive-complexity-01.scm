#lang racket
(define (f a b c)
  (if a (if b (if c 1 2) 3) 4))
