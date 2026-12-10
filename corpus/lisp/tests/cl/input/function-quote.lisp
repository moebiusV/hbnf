(defpackage #:quote-demo
  (:use #:cl))

(in-package #:quote-demo)

(defun helper (x)
  x)

(defun use (xs)
  (mapcar #'helper xs))
