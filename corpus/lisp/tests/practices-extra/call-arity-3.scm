(define (loop a) a)
(let loop ((i 0) (j 1))
  (if (< i 3) (loop (+ i 1) j) (loop 1)))
