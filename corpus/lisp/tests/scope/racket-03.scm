#lang racket
(let ([a 1] [b 2] [a 3]) (list a b))
(let* ([x 1] [y 2] [x 3]) (list x y))
(let loop ([i 0] [i 1]) i)
