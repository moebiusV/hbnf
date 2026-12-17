pragma Ada_2022;

--  Copyright (c) 2026 David Walther
--
--  Permission to use, copy, modify, and/or distribute this software for any
--  purpose with or without fee is hereby granted, provided that the above
--  copyright notice and this permission notice appear in all copies.

--  HBNF_IR.C: the lowering of the Parser IR to C (roadmap Phase 3.1, step 2).  Every text of C that the C generator makes comes through
--  `Lower`: a program of nodes that it prints in order.  The operations so far:
--
--    (program NODE...)       the nodes, one after the other
--    (text "C")              the C as it is: what the generator has not yet turned into operations (step 2 leaves nearly all of it so)
--    (helpers bound)         the helpers a literal that is a whole word needs (hbnf_lit_end, expect_lit_b, expect_lit_nocase_b)
--    (rule-parser NAME "TYPE" INDEX FLAG... [(loud NODE)] NODE)
--                            a rule's parse function, `parse_rule_NAME` around `parse_body_NAME`, whose C is the last node; FLAGs: valued,
--                            ctx, token, cycle, continue (see Lower_Rule_Parser in the body)
--    (scan-body "SCANNER" "VALUE" "WHAT" [empty-ok])
--                            the body of a rule that is a scanner: run it at the position, yield the text; empty-ok: it may match nothing
--    (enum-body "NAME" (alt "LITERAL" "VALUE" [nocase] [word "SCANNER"] [bound])...)
--                            the body of a rule that is a set of literals: the first alternative that matches at the position gives its value
--    (alias-core "SCANNER" "REJECT" "WHAT" "VALUE")   a rule that is a core scalar: scanned in place
--    (alias-ref "CALL")                              a rule that is one other rule: its call
--    (except-body "A" "B" "DECL" "FREE-B" "FREE-A" "C-A" "C-B")   `X = A - B`: A, unless B matches exactly the text A matched
--    (union-body "NAME" (read-core "SCANNER" "GUARD" "VALUE") | (read-rule "CNAME") ...)   a scalar union: the first branch that reads
--    (literal-body "MATCHER" "LITERAL" "MAKER")   a rule that is one literal: matched, its text is the value
--    (list-rule "CN" "NAME" FLAG... (limits MIN MAX) (names ..) (layout ..) [(span-start ..)] [(deferrals ..)] (entry NODE) [(converts ..)]
--               [(action ..)])   the body of a rule that is a list: the loop, the node taken from the arena, the count, what a failed list frees
--    (hook-restores NODE)    the node's C where every `p->pos = name;` is HBNF_SETPOS(p, name), so that going back to a position undoes
--                            the switches of grammar passed since (a grammar that switches)
--
--  An operation it does not know is Program_Error: the lowering never prints what it does not understand.
package HBNF_IR.C is

   function Lower (N : Node_Access) return String;

   --  A string as the inside of a C string literal: backslash and the double quote escaped, the named controls short, other bytes
   --  outside 32 .. 126 as three octal digits (C's `\x` is greedy over the hex digits that follow; `\NNN` is exactly three).
   function C_Escape (S : String) return String;

end HBNF_IR.C;
