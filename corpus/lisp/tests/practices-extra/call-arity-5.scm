(define (g a) a)
(define (h)
  (g 1)
  (define (g a b) a))
