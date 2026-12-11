(define (f x)
  (let ((y (car x)))
    (cond [(null? y) 1]
          [else 2])))
