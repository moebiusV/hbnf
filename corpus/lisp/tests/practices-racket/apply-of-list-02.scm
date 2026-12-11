#lang racket
(define (f x) (apply g x (list [h 1] 2)))
