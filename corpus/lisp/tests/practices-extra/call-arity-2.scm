(define (f a) a)
(let ((f (lambda (x y) x)))
  (f 1 2)
  (f 1))
