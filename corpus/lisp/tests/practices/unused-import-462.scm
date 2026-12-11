(define-library (my lib)
  (export run)
  (import (scheme base) (only (srfi 1) car))
  (define (run) 1))
