#lang racket
(define (f x [y 1] #:key [k 2] . rest) (list x k))
(define (g a #:flag flag) a)
(define (h _ unused-arg) 1)
