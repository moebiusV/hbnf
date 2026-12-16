pragma Ada_2022;

--  Copyright (c) 2026 David Walther
--
--  Permission to use, copy, modify, and/or distribute this software for any
--  purpose with or without fee is hereby granted, provided that the above
--  copyright notice and this permission notice appear in all copies.

with Ada.Characters.Latin_1;

package body HBNF_IR.C is

   use Ada.Strings.Unbounded;

   --  Every `p->pos = name;` becomes HBNF_SETPOS(p, name): where the parser goes back, the
   --  switches it passed are undone (the macro is in Switch_Support).
   function Hook_Restores (S : String) return String is
      R   : Unbounded_String;
      I   : Natural := S'First;
      Pat : constant String := "p->pos = ";
      function Is_Id (C : Character) return Boolean is
        (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_');
   begin
      while I <= S'Last loop
         if I + Pat'Length <= S'Last and then S (I .. I + Pat'Length - 1) = Pat
           and then (I = S'First or else not Is_Id (S (I - 1)))
         then
            declare
               J : Natural := I + Pat'Length;
            begin
               while J <= S'Last and then Is_Id (S (J)) loop
                  J := J + 1;
               end loop;
               if J > I + Pat'Length and then J <= S'Last and then S (J) = ';'
                 and then S (I + Pat'Length) not in '0' .. '9'
               then
                  Append (R, "HBNF_SETPOS(p, " & S (I + Pat'Length .. J - 1) & ");");
                  I := J + 1;
               else
                  Append (R, S (I));
                  I := I + 1;
               end if;
            end;
         else
            Append (R, S (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (R);
   end Hook_Restores;

   function Bound_Helpers return String is
      LF : constant Character := Ada.Characters.Latin_1.LF;
      R : U;
   begin
         Append (R, "/* A letter-led literal of a phrase rule is a whole word: no letter, digit or `_` follows it. */" & LF);
         Append (R, "static inline __attribute__((unused)) bool hbnf_lit_end(parser_t *p, size_t n) {" & LF);
         Append (R, "    unsigned char c;" & LF);
         Append (R, "    if (p->pos + n >= p->len) return true;" & LF);
         Append (R, "    c = (unsigned char)p->text[p->pos + n];" & LF);
         Append (R, "    return !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_');" & LF);
         Append (R, "}" & LF);
         Append (R, "static inline __attribute__((unused)) bool expect_lit_b(parser_t *p, const char *lit, size_t lit_len) {" & LF);
         Append (R, "    if (p->pos + lit_len <= p->len && memcmp(p->text + p->pos, lit, lit_len) == 0 && hbnf_lit_end(p, lit_len)) {" & LF);
         Append (R, "        p->pos += lit_len; return true;" & LF);
         Append (R, "    }" & LF);
         Append (R, "    fail(p, lit, 1, p->pos < p->len ? p->text + p->pos : ""end of input"", p->pos < p->len ? 1 : 0);" & LF);
         Append (R, "    return false;" & LF);
         Append (R, "}" & LF);
         Append (R, "static bool expect_lit_nocase_b(parser_t *p, const char *lit, size_t lit_len) {" & LF);
         Append (R, "    if (p->pos + lit_len <= p->len && strncasecmp(p->text + p->pos, lit, lit_len) == 0 && hbnf_lit_end(p, lit_len)) {" & LF);
         Append (R, "        p->pos += lit_len; return true;" & LF);
         Append (R, "    }" & LF);
         Append (R, "    fail(p, lit, 1, p->pos < p->len ? p->text + p->pos : ""end of input"", p->pos < p->len ? 1 : 0);" & LF);
         Append (R, "    return false;" & LF);
         Append (R, "}" & LF & LF);
      return To_String (R);
   end Bound_Helpers;

   function Lower (N : Node_Access) return String is
      Op : constant String := To_String (N.Op);
   begin
      if Op = "program" then
         declare
            R : Unbounded_String;
         begin
            for K of N.Kids loop
               Append (R, Lower (K));
            end loop;
            return To_String (R);
         end;
      elsif Op = "text" and then Natural (N.Atoms.Length) = 1 then
         return To_String (N.Atoms.First_Element.Text);
      elsif Op = "helpers" and then Natural (N.Atoms.Length) = 1
        and then To_String (N.Atoms.First_Element.Text) = "bound"
      then
         return Bound_Helpers;
      elsif Op = "hook-restores" and then Natural (N.Kids.Length) = 1 then
         return Hook_Restores (Lower (N.Kids.First_Element));
      end if;
      raise Program_Error with "HBNF_IR.C.Lower: an operation it does not know: " & Op;
   end Lower;

end HBNF_IR.C;
