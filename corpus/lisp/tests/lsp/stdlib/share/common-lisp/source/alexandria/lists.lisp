;;; lists.lisp -- a fixture: the shape of Alexandria's lists
(defun flatten (tree)
  "Traverse the tree in order, collecting non-null leaves into a list."
  tree)

(defun mappend (function &rest lists)
  "Apply FUNCTION to respective elements of each list, appending all the results."
  lists)
