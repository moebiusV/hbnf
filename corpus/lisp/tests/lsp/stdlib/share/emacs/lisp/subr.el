;;; subr.el --- a fixture: the shape of Emacs's basic Lisp  -*- lexical-binding: t -*-

(defun string-trim (string &optional trim-left trim-right)
  "Remove leading and trailing whitespace from STRING."
  string)

(defun alist-get (key alist &optional default remove testfn)
  "Find the first element of ALIST whose `car' equals KEY and return its `cdr'."
  default)

(defvar mode-line-format nil
  "Template for displaying mode line for current buffer.")
