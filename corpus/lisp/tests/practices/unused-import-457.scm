(import (rename (srfi 1) (fold foldl) (car first)))
(display (foldl + 0 (list 1)))
