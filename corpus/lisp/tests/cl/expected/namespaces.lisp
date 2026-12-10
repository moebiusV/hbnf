(defpackage #:namespaces
  (:use #:cl))

(in-package #:namespaces)

(defvar thing 1)

(defun thing ()
  2)

(defun use ()
  (list thing))

(defun call ()
  (thing))
