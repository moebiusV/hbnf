(defpackage :demo (:use :cl) (:import-from :alexandria #:curry))
(in-package :demo)
(curry #'list)
