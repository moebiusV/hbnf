#lang racket
(define (f a b c d e g)
  (cond [a (cond [b (cond [c (cond [d (cond [e (cond [g 1])])])])])]))
