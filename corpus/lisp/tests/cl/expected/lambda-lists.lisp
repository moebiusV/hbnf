(defpackage #:shapes
  (:use #:cl))

(in-package #:shapes)

(defgeneric area (shape))

(defmethod area ((shape circle))
  1)

(defun width-of (width)
  1)
