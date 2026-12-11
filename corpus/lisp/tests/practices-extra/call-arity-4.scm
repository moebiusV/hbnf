(define (g a) a)
(define (h g) (g 1 2))
((lambda (g) (g 1 2)) car)
(g 1 2)
