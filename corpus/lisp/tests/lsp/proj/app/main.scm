(define-module (app main)
  #:use-module (app util)
  #:export (run))

(define (run xs)
  (let ((total (sum xs)) (n (length xs)))
    (map (lambda (x) (+ x total n)) xs)))

(define limit 10)
(define (use-limit y) (let* ((limit (+ limit y)) (z limit)) (list limit z 'limit "limit")))
