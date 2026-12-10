(defpackage #:case-demo
  (:use #:cl)
  (:export #:run))

(in-package #:case-demo)

(defun run (x)
  (list x))

(defun caller ()
  (RUN 1))

(defun bar-caller ()
  (|Run| 1))
