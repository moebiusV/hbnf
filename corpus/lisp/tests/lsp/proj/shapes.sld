(define-library (shapes circle)
  (import (scheme base) (only (app util) square))
  (export area (rename internal-area area2))
  (begin
    (define (area r) (square r))
    (define (internal-area r) (define pi 3) (* pi (area r)))))
