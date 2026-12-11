#lang racket
(define (f) (let ([n 1] [total 2]) (for ([i (in-range n)]) (+ i total))))
