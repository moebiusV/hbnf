#lang racket/base
;; a fixture: the shape of racket/list
(provide first take)

(define (first l)
  "The first element of L."
  (car l))

(define (take lst pos)
  (if (zero? pos) '() (cons (car lst) (take (cdr lst) (sub1 pos)))))
