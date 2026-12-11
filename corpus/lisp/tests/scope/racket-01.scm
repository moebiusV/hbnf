#lang racket
(define (f x)
  (let ([used 1] [unused 2] [_ignored 3])
    (+ used x)))
(define (g)
  (let*-values ([(a b) (values 1 2)]) a))
(letrec ([ev? (lambda (n) (if (zero? n) #t (od? (- n 1))))] [od? (lambda (n) (and (not (zero? n)) (ev? (- n 1))))]) (ev? 4))
(let loop ([i 0] [acc 0]) (if (> i 3) acc (loop (+ i 1) acc)))
