#lang racket
(define (f)
  (let ([a 1]
        [b (add1 a)]
        #;[c a])
    (list a b)))
(define (g) (let-values ([(p q) (values 1 2)]) (list p q)))
