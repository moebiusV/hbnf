(defpackage #:one
  (:use #:cl)
  (:export #:run))

(defpackage #:two
  (:use #:cl)
  (:export #:run))

(in-package #:one)

(defun run (x)
  x)

(in-package #:two)

(defun run (y)
  y)

(in-package #:one)

(defun caller ()
  (two:run 1))
