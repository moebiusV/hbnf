#lang racket
(define (f xs)
  (for ([x xs])
    (if [> x 1] (displayln x))))
