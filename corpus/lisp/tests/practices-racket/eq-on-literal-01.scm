#lang racket
(define (f x)
  (cond [(eq? x 5) 'five]
        [(eq? x "s") 'str]
        [else x]))
