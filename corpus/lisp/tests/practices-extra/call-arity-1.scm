(define (f a) a)
(define (outer)
  (define (inner a b) 0)
  (inner 1))
