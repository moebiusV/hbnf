#lang racket
(define (f)
  (let* ([a 1] [b (+ a 1)])
    b))
(let* ([a 1] [b 2]) (+ a b))
