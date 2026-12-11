(letrec ((odd? (lambda (n) (even? n)))
         (even? (lambda (n) (odd? n))))
  (even? 2))
