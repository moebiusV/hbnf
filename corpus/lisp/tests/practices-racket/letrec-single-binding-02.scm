#lang racket
(define (f) (letrec ([loop (lambda (n) (if (zero? n) 0 (loop (- n 1))))]) (loop 3)))
(letrec* ([x 1]) x)
