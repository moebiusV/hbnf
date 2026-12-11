#lang racket
(define f (lambda (x) (g (h x))))
(define k (lambda (x [y 1]) (g (h x))))
