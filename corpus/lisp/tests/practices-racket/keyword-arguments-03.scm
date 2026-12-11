#lang racket
(define (g) (make-thing 1 2 3 #:a 4 5 6 7))
(struct point (x y z a b c) #:transparent)
