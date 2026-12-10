(modify-phases %standard-phases
  (add-before 'configure 'build (lambda _ #t))
  (add-after 'build 'check (lambda _ #t)))
