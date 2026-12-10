(define a (let () (f x)))
(define b (let* ((x 1)) (g x) (h x)))
(define c (let* ((x 1) (y 2)) x))
(define d (let* ((x (let* ((y 1)) y))) x))
