(in-package :zoo)
(defclass animal () ())
(defun make-pet () (make-instance 'animal))
(defmethod speak ((a animal)) (list a))
