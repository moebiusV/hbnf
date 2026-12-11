#lang racket
(define (f x)
  (cond ((eq? x 1) 10)
        (else 30)))
(define (g v)
  (match v ((list a b) a) (_ 0)))
(define (h x)
  (case x ((2) 20) (else 30)))
