#lang racket
(define (f xs) (append xs '()))
(define (g xs) (append xs '(1) #;(skipped '())))
