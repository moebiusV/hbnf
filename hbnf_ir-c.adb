pragma Ada_2022;

--  Copyright (c) 2026 David Walther
--
--  Permission to use, copy, modify, and/or distribute this software for any
--  purpose with or without fee is hereby granted, provided that the above
--  copyright notice and this permission notice appear in all copies.

with Ada.Characters.Latin_1;
with HBNF_Template;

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

   --  A rule's parse function: the checked entry `parse_rule_NAME` (depth, the path of rules, the contexts put back on failure) around
   --  `parse_body_NAME`, whose text is the node's last child.  `(rule-parser NAME "TYPE" INDEX FLAG... [(loud (text ..))] (text ..))`;
   --  the flags: valued (it runs emits: a loud and a quiet body), ctx (it can bind: contexts put back), token (a scanner: the first pass
   --  goes straight to the body), cycle (the rules of a cycle go back to it: the stack is guarded), continue (a rewrite that goes on reading
   --  is made by the outermost rule that began where its text began).
   function Lower_Rule_Parser (N : Node_Access) return String is
      LF      : constant Character := Ada.Characters.Latin_1.LF;
      Name    : constant String := To_String (N.Atoms (1).Text);
      Typ     : constant String := To_String (N.Atoms (2).Text);
      Idx     : constant String := To_String (N.Atoms (3).Text);
      Valued, Ctx, Token, Cycle, Continue : Boolean := False;
      Loud_Text, Body_Text : Unbounded_String;
      R       : Unbounded_String;
      Params  : constant String := "(parser_t *p, " & Typ & ")";
   begin
      for K in 4 .. Natural (N.Atoms.Length) loop
         declare
            F : constant String := To_String (N.Atoms (K).Text);
         begin
            if F = "valued" then
               Valued := True;
            elsif F = "ctx" then
               Ctx := True;
            elsif F = "token" then
               Token := True;
            elsif F = "cycle" then
               Cycle := True;
            elsif F = "continue" then
               Continue := True;
            else
               raise Program_Error with "HBNF_IR.C.Lower: rule-parser: a flag it does not know: " & F;
            end if;
         end;
      end loop;
      for K of N.Kids loop
         if To_String (K.Op) = "loud" then
            Loud_Text := To_Unbounded_String (Lower (K.Kids.First_Element));
         else
            Body_Text := To_Unbounded_String (Lower (K));
         end if;
      end loop;
      if Valued then
         Append (R, "static bool parse_loud_" & Name & Params & " {" & LF & To_String (Loud_Text) & "}" & LF & LF);
      end if;
      Append (R, "static bool parse_body_" & Name & Params & ";" & LF
        & "static bool (parse_rule_" & Name & ")" & Params & " {" & LF
        & "    bool ok_;" & LF
        & (if Ctx then "    hbnf_mark_t m_;  m_ = hbnf_mark();" & LF else "")
        & (if Token then "    if (p->quiet) return parse_body_" & Name & "(p, out);" & LF else "")
        & "    if (p->depth >= HBNF_MAX_DEPTH) {"
        & " fail (p, ""shallower nesting"", 0,"
        & " p->text + p->pos, p->pos < p->len ? 1 : 0);"
        & " return false; }" & LF
        & "    if (!p->quiet && p->depth < 24) { p->stk[p->depth] = "
        & " " & Idx & "; p->stkpos[p->depth] = p->pos; }" & LF
        & "    p->depth++;" & LF
        & "    ok_ = " & (if Valued then "parse_loud_" else "parse_body_") & Name & "(p, out);" & LF
        & "    p->depth--;" & LF
        & (if Ctx then "    if (!ok_) hbnf_reset (&m_);" & LF else "")
        & "    return ok_;" & LF & "}" & LF
        & (if Cycle then "static bool" else "static inline bool")
        & (if Continue then " parse_core_" else " parse_body_") & Name & Params & " {" & LF
        & (if Cycle
           then (if Valued then "    HBNF_STACK_GUARD(p);" & LF else "    if (p->quiet) HBNF_STACK_GUARD(p);" & LF)
           else ""));
      Append (R, Body_Text);
      Append (R, "}" & LF & "#undef r" & LF & LF);
      if Continue then
         --  a rewrite that goes on reading is made by the outermost rule that began where its text began: it reads the new text from
         --  there, from its first alternative (what failed in the rules below it was only the old text)
         Append (R, "static bool parse_body_" & Name & Params & " {" & LF
           & "    size_t s0 = p->pos;  unsigned d = hbnf_rd;  bool ok;" & LF
           & "    if (d < 4096) hbnf_rs[d] = s0;" & LF
           & "    hbnf_rd++;" & LF
           & "    for (;;) {" & LF
           & "        ok = parse_core_" & Name & "(p, out);" & LF
           & "        if (!hbnf_rr) break;" & LF
           & "        ok = false;   /* a rewrite is waiting: what matched meanwhile was matched on text that is going away */" & LF
           & "        if (!hbnf_rr_cont || d >= 4096 || !hbnf_rr_mine(p, s0, d)) break;" & LF
           & "        hbnf_rr_apply(p);  p->pos = s0;" & LF
           & "    }" & LF
           & "    hbnf_rd--;" & LF
           & "    return ok;" & LF & "}" & LF & LF);
      end if;
      return To_String (R);
   end Lower_Rule_Parser;

   function C_Escape (S : String) return String is
      Buf : U;
      Oct : constant String := "01234567";
   begin
      for C of S loop
         case C is
            when '\' => Append (Buf, "\\");
            when '"' => Append (Buf, "\""");
            when others =>
               case Character'Pos (C) is
                  when 7  => Append (Buf, "\a");
                  when 8  => Append (Buf, "\b");
                  when 9  => Append (Buf, "\t");
                  when 10 => Append (Buf, "\n");
                  when 11 => Append (Buf, "\v");
                  when 12 => Append (Buf, "\f");
                  when 13 => Append (Buf, "\r");
                  when 32 .. 126 => Append (Buf, C);
                  when others =>
                     declare
                        V : constant Natural := Character'Pos (C);
                     begin
                        Append (Buf, "\");
                        Append (Buf, Oct (V / 64 + 1));
                        Append (Buf, Oct ((V / 8) mod 8 + 1));
                        Append (Buf, Oct (V mod 8 + 1));
                     end;
               end case;
         end case;
      end loop;
      return To_String (Buf);
   end C_Escape;

   --  `(enum-body "NAME" (alt "LITERAL" "VALUE" [nocase] [word "SCANNER"] [bound])...)`: the body of a rule that is a set of literals.
   function Lower_Enum_Body (N : Node_Access) return String is
      LF     : constant Character := Ada.Characters.Latin_1.LF;
      R      : Unbounded_String;
      Branch : Natural := 0;
      Wants  : Unbounded_String;
      function Img (X : Natural) return String is
         S : constant String := Natural'Image (X);
      begin
         return S (S'First + 1 .. S'Last);
      end Img;
   begin
      Append (R, "    if (p->pos >= p->len) { fail(p, ""a " & To_String (N.Atoms (1).Text) & """, 0, ""end of input"", 0); return false; }" & LF);
      for A of N.Kids loop
         declare
            L      : constant String := To_String (A.Atoms (1).Text);
            NL     : constant String := Img (L'Length);
            Nocase : Boolean := False;
            Bound  : Boolean := False;
            Word   : Unbounded_String;
         begin
            for K in 3 .. Natural (A.Atoms.Length) loop
               declare
                  F : constant String := To_String (A.Atoms (K).Text);
               begin
                  if F = "nocase" then
                     Nocase := True;
                  elsif F = "bound" then
                     Bound := True;
                  elsif F = "word" then
                     Word := A.Atoms (K + 1).Text;
                  end if;
               end;
            end loop;
            Append (R, (if Branch = 0 then "    if (" else "    else if ("));
            if Word /= Null_Unbounded_String then
               Append (R, "HBNF_WORD_AT(p, " & To_String (Word) & ") == " & NL & " && ");
            else
               Append (R, "p->pos + " & NL & " <= p->len && ");
            end if;
            Append (R, (if Nocase then "strncasecmp" elsif Word /= Null_Unbounded_String then "memcmp" else "strncmp")
              & "(p->text + p->pos, """ & C_Escape (L) & """, " & NL & ") == 0"
              & (if Bound and then Word = Null_Unbounded_String then " && hbnf_lit_end(p, " & NL & ")" else "")
              & ") {" & LF);
            Append (R, "        p->pos += " & NL & "; *out = " & To_String (A.Atoms (2).Text) & "; return true; }" & LF);
            if Branch > 0 then
               Append (Wants, " or ");
            end if;
            Append (Wants, "`" & C_Escape (L) & "`");
            Branch := Branch + 1;
         end;
      end loop;
      Append (R, "    else { fail(p, """ & To_String (Wants) & """, 0, p->text + p->pos, 0); return false; }" & LF);
      return To_String (R);
   end Lower_Enum_Body;

   --  `(alias-core "SCANNER" "REJECT" "WHAT" "VALUE")`, `(alias-ref "CALL")` and `(except-body "A" "B" "DECL" "FREE-B" "FREE-A" "C-A" "C-B")`: a rule that is
   --  one other rule: a core scalar scanned in place, the rule called, or the rule `A` that must not match what the rule `B` matches.
   function Lower_Alias (N : Node_Access) return String is
      LF  : constant Character := Ada.Characters.Latin_1.LF;
      Op  : constant String := To_String (N.Op);
      function At_Atom (K : Positive) return String is (To_String (N.Atoms (K).Text));
   begin
      if Op = "alias-ref" then
         return "    return " & At_Atom (1) & ";" & LF;
      elsif Op = "alias-core" then
         declare
            V : HBNF_Template.Context := HBNF_Template.View;
         begin
            HBNF_Template.Put (V, "scan", At_Atom (1));
            HBNF_Template.Put (V, "reject", At_Atom (2));
            HBNF_Template.Put (V, "desc", At_Atom (3));
            HBNF_Template.Put (V, "expr", At_Atom (4));
            return HBNF_Template.Render_File ("c_rule_alias_core", V) & LF;
         end;
      end if;
      --  except-body: parse A; then try B on exactly the text A matched (the input ends where A did, and B must end there too);
      --  if it does, the rule does not match.
      declare
         A      : constant String := At_Atom (1);
         B      : constant String := At_Atom (2);
         Decl   : constant String := At_Atom (3);
         Free_B : constant String := At_Atom (4);
         Free_A : constant String := At_Atom (5);
         CA     : constant String := At_Atom (6);
         CB     : constant String := At_Atom (7);
         R      : Unbounded_String;
      begin
         Append (R, "    size_t save = p->pos;" & LF);
         Append (R, "    if (!parse_rule_" & CA & "(p, out)) return false;" & LF);
         Append (R, "    {" & LF);
         Append (R, "        size_t end = p->pos;" & LF);
         Append (R, "        " & Decl & " tmp; parser_t keep = *p; bool ok, same;" & LF);
         Append (R, "        memset(&tmp, 0, sizeof tmp);" & LF);
         Append (R, "        p->pos = save; p->len = end;" & LF);
         Append (R, "        ok = parse_rule_" & CB & "(p, &tmp);" & LF);
         Append (R, "        same = ok && p->pos == end;" & LF);
         if Free_B /= "" then
            Append (R, "        if (ok) { " & Free_B & " }" & LF);
         end if;
         Append (R, "        *p = keep;" & LF);
         Append (R, "        if (same) {" & LF);
         if Free_A /= "" then
            Append (R, "            " & Free_A & LF);
         end if;
         Append (R, "            p->pos = save;" & LF);
         Append (R, "            fail(p, ""`" & A & "` that is not `" & B & """, 0, p->text + save, 0);" & LF);
         Append (R, "            return false;" & LF);
         Append (R, "        }" & LF);
         Append (R, "    }" & LF);
         Append (R, "    return true;" & LF);
         return To_String (R);
      end;
   end Lower_Alias;

   --  `(union-body "NAME" (read-core ..) | (read-rule ..)...)` and `(literal-body "MATCHER" "LITERAL" "MAKER")`: a rule that is a scalar union
   --  (the first branch that reads gives the value) or one literal (matched, its text is the value).
   function Lower_Scalar (N : Node_Access) return String is
      LF : constant Character := Ada.Characters.Latin_1.LF;
      R  : Unbounded_String;
      function Img (X : Natural) return String is
         S : constant String := Natural'Image (X);
      begin
         return S (S'First + 1 .. S'Last);
      end Img;
   begin
      if To_String (N.Op) = "literal-body" then
         declare
            Fn : constant String := To_String (N.Atoms (1).Text);
            L  : constant String := To_String (N.Atoms (2).Text);
            Mk : constant String := To_String (N.Atoms (3).Text);
         begin
            return "    size_t start = p->pos;" & LF
              & "    if (!" & Fn & "(p, """ & C_Escape (L) & """, " & Img (L'Length) & ")) return false;" & LF
              & "    *out = " & Mk & "(p->text + start, " & Img (L'Length) & ");" & LF
              & "    return true;" & LF;
         end;
      end if;
      for A of N.Kids loop
         if To_String (A.Op) = "read-core" then
            Append (R, "    { size_t n = " & To_String (A.Atoms (1).Text) & "(p->text, p->pos, p->len); if (n"
              & To_String (A.Atoms (2).Text) & ") { *out = " & To_String (A.Atoms (3).Text)
              & "; p->pos += n; return true; } }" & LF);
         else
            Append (R, "    if (parse_rule_" & To_String (A.Atoms (1).Text) & "(p, out)) return true;" & LF);
         end if;
      end loop;
      Append (R, "    fail(p, ""a " & To_String (N.Atoms (1).Text) & """, 0, p->text + p->pos, 0);" & LF);
      Append (R, "    return false;" & LF);
      return To_String (R);
   end Lower_Scalar;

   --  `(scan-body "SCANNER" "VALUE" "WHAT" [empty-ok])`: the body of a rule that is a scanner (templates c_rule_jet, c_rule_scan_opt).
   function Lower_Scan_Body (N : Node_Access) return String is
      V : HBNF_Template.Context := HBNF_Template.View;
      Empty_Ok : Boolean := False;
   begin
      if Natural (N.Atoms.Length) < 3 then
         raise Program_Error with "HBNF_IR.C.Lower: scan-body wants a scanner, a value and a name";
      end if;
      for K in 4 .. Natural (N.Atoms.Length) loop
         if To_String (N.Atoms (K).Text) = "empty-ok" then
            Empty_Ok := True;
         else
            raise Program_Error with "HBNF_IR.C.Lower: scan-body: a flag it does not know: " & To_String (N.Atoms (K).Text);
         end if;
      end loop;
      HBNF_Template.Put (V, "scan", To_String (N.Atoms (1).Text));
      HBNF_Template.Put (V, "val", To_String (N.Atoms (2).Text));
      HBNF_Template.Put (V, "desc", To_String (N.Atoms (3).Text));
      return HBNF_Template.Render_File ((if Empty_Ok then "c_rule_scan_opt" else "c_rule_jet"), V) & Ada.Characters.Latin_1.LF;
   end Lower_Scan_Body;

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
      elsif Op in "alias-core" | "alias-ref" | "except-body" then
         return Lower_Alias (N);
      elsif Op in "union-body" | "literal-body" then
         return Lower_Scalar (N);
      elsif Op = "enum-body" then
         return Lower_Enum_Body (N);
      elsif Op = "scan-body" then
         return Lower_Scan_Body (N);
      elsif Op = "rule-parser" and then Natural (N.Atoms.Length) >= 3 then
         return Lower_Rule_Parser (N);
      elsif Op = "hook-restores" and then Natural (N.Kids.Length) = 1 then
         return Hook_Restores (Lower (N.Kids.First_Element));
      end if;
      raise Program_Error with "HBNF_IR.C.Lower: an operation it does not know: " & Op;
   end Lower;

end HBNF_IR.C;
