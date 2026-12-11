#lang racket
(define (f x) `(#(1 ,2) [a ,x] ,@'(1)))
