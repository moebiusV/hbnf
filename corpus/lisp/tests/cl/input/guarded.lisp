(defpackage #:guarded
  (:use #:cl))

(in-package #:guarded)

#+sbcl (defun sbcl-only () (list 1))

#-sbcl (defun other-only () (list 2))

(defun read-time ()
  #.(+ 1 2))
