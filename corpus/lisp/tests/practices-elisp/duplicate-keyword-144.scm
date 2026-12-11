(defun test (s)
  (loop for c across s
        for pointer :of-type fixnum = 0 then (1+ pointer)
        with res :of-type list = nil
        do (push c res)))
