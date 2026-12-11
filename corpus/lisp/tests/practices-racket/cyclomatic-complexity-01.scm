#lang racket
(define (f a b c d e g h)
  (cond [a 1] [b 2] [c 3] [d 4] [e 5] [g 6] [h 7] [else (if a 1 (if b 2 (if c 3 (if d 4 5))))]))
