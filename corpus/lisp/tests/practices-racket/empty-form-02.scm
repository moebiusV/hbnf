#lang racket
(define (f) (list 1 ()))
(define (g) (match 1 [() 2] [_ '()]))
