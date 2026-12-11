#lang racket
(define (g xs) (map (lambda (x) (f x)) xs))
(define (h xs) (map (lambda (x) (match x [1 2])) xs))
(display ((lambda (n) (* n n)) (read)))
(define y (let ([a (compute 1)]) a))
(define z (let* ([b (compute 2)]) (add1 b)))
(define w (let () (displayln 1)))
(define v (let ([c 1] [d 2]) (list c d #:k)))
(define u (let ([e (vector 1 2)]) (#(1 2) e)))
