#lang racket
(define (f x) (if (eq? '() x) [list] (equal? x 'nil)))
