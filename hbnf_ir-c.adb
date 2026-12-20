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

   --  `(list-rule "CN" "NAME" FLAG... (limits MIN MAX) (names "NODE" "LISTTYPE" "TAG") (layout "INIT" "APPEND" "FIRST" "NEXT" "RELINK")
   --  [(span-start "C")] [(deferrals (text ..))] (entry NODE) [(converts (text ..))] [(action (text ..))])`: the body of a rule that is a list.
   --  Each iteration takes a node from the arena before it is known to succeed, and the iteration that ends the list does not keep it:
   --  where the arena stood is noted, and it goes back there if the last iteration was not kept.
   function Lower_List_Rule (N : Node_Access) return String is
      LF      : constant Character := Ada.Characters.Latin_1.LF;
      CN      : constant String := To_String (N.Atoms (1).Text);
      Keeps_Tail, Root, Bounded, Nullable, Ctx, Spans, Alloc_Mark, Skip_Ws, Listops : Boolean := False;
      Min_Count, Max_Count : Integer := 0;
      Node_T, List_T, Tag, Init, App, First, Next, Relink, Span, Defer, Conv, Act : Unbounded_String;
      Entry_Node : Node_Access;
      R : Unbounded_String;
      function Img (X : Integer) return String is
         S : constant String := Integer'Image (X);
      begin
         return (if X >= 0 then S (S'First + 1 .. S'Last) else S);
      end Img;
      function Text_Of (K : Node_Access) return Unbounded_String is
        (To_Unbounded_String (Lower (K.Kids.First_Element)));
   begin
      for K in 3 .. Natural (N.Atoms.Length) loop
         declare
            F : constant String := To_String (N.Atoms (K).Text);
         begin
            if F = "keeps-tail" then
               Keeps_Tail := True;
            elsif F = "root" then
               Root := True;
            elsif F = "bounded" then
               Bounded := True;
            elsif F = "nullable" then
               Nullable := True;
            elsif F = "ctx" then
               Ctx := True;
            elsif F = "spans" then
               Spans := True;
            elsif F = "alloc-mark" then
               Alloc_Mark := True;
            elsif F = "skip-ws" then
               Skip_Ws := True;
            elsif F = "listops" then
               Listops := True;
            else
               raise Program_Error with "HBNF_IR.C.Lower: list-rule: a flag it does not know: " & F;
            end if;
         end;
      end loop;
      for K of N.Kids loop
         declare
            Op : constant String := To_String (K.Op);
         begin
            if Op = "limits" then
               Min_Count := Integer'Value (To_String (K.Atoms (1).Text));
               Max_Count := Integer'Value (To_String (K.Atoms (2).Text));
            elsif Op = "names" then
               Node_T := K.Atoms (1).Text;
               List_T := K.Atoms (2).Text;
               Tag := K.Atoms (3).Text;
            elsif Op = "layout" then
               Init := K.Atoms (1).Text;
               App := K.Atoms (2).Text;
               First := K.Atoms (3).Text;
               Next := K.Atoms (4).Text;
               Relink := K.Atoms (5).Text;
            elsif Op = "span-start" then
               Span := K.Atoms (1).Text;
            elsif Op = "deferrals" then
               Defer := Text_Of (K);
            elsif Op = "entry" then
               Entry_Node := K.Kids.First_Element;
            elsif Op = "converts" then
               Conv := Text_Of (K);
            elsif Op = "action" then
               Act := Text_Of (K);
            else
               raise Program_Error with "HBNF_IR.C.Lower: list-rule: a part it does not know: " & Op;
            end if;
         end;
      end loop;
      Append (R, "    struct " & To_String (List_T) & " head;" & LF);
      if Keeps_Tail then
         Append (R, "    " & To_String (Init) & LF);
      else
         --  the list is built with a tail of its own, and stored with its head alone
         Append (R, "    struct " & To_String (Tag) & " *bh_ = NULL, **bt_ = &bh_;" & LF);
      end if;
      --  Repetition bounds: only a bounded rule pays for the count.
      if Bounded then
         Append (R, "    size_t count = 0;" & LF);
      end if;
      if Min_Count > 0 then
         Append (R, "    size_t start = p->pos;" & LF);
      end if;
      Append (R, "    hbnf_chunk *ac_ = NULL; size_t au_ = 0; int open_ = 0;" & LF);
      --  The loop stops at the end of the text, unless what it repeats can match nothing: then an iteration there is still one
      --  (`1*x` over an empty `x` is satisfied by no input at all).
      declare
         At_End : constant String := (if Nullable then "" else "p->pos < p->len");
      begin
         if Max_Count >= 0 then
            Append (R, "    while (" & (if At_End = "" then "" else At_End & " && ") & "count < " & Img (Max_Count) & ") {");
         else
            Append (R, "    while (" & (if At_End = "" then "1" else At_End) & ") {");
         end if;
      end;
      Append (R, LF);
      Append (R, "        ac_ = hbnf_arena; au_ = ac_ ? ac_->used : 0; open_ = 1;" & LF);
      Append (R, "        " & To_String (Node_T) & " *nn = (" & To_String (Node_T) & " *)hbnf_alloc(sizeof(*nn));" & LF);
      Append (R, "        if (!nn) hbnf_oom();" & LF);
      Append (R, "        size_t save = p->pos;");
      if Alloc_Mark then
         --  (the node of the iteration was taken above the mark: it stays)
         Append (R, " hbnf_amark_t am_ __attribute__((unused)) = hbnf_amark();");
      end if;
      if Ctx then
         Append (R, LF & "        hbnf_mark_t lm_;  lm_ = hbnf_mark();");
      end if;
      if Spans then
         Append (R, LF & "        " & To_String (Span));
      end if;
      Append (R, LF);
      --  Only the two template paths skip here; the alternation paths lead with it themselves or hoist it over the branches, so
      --  emitting it for them too left two skip_ws calls in a row.
      if Skip_Ws then
         Append (R, "        skip_ws(p);" & LF);
      end if;
      Append (R, Defer);
      declare
         Op : constant String := To_String (Entry_Node.Op);
         V  : HBNF_Template.Context := HBNF_Template.View;
      begin
         if Op = "read-core-entry" then
            HBNF_Template.Put (V, "scan", To_String (Entry_Node.Atoms (1).Text));
            HBNF_Template.Put (V, "reject", To_String (Entry_Node.Atoms (2).Text));
            HBNF_Template.Put (V, "field", To_String (Entry_Node.Atoms (3).Text));
            HBNF_Template.Put (V, "expr", To_String (Entry_Node.Atoms (4).Text));
            HBNF_Template.Put (V, "desc", To_String (Entry_Node.Atoms (5).Text));
            Append (R, HBNF_Template.Render_File ("c_rule_list_core", V) & LF);
         elsif Op = "read-rule-entry" then
            HBNF_Template.Put (V, "call", To_String (Entry_Node.Atoms (1).Text));
            Append (R, HBNF_Template.Render_File ("c_rule_list_name", V) & LF);
         else
            Append (R, Lower (Entry_Node));
         end if;
      end;
      Append (R, "        " & (if Ctx then "hbnf_reset (&lm_); " else "") & "p->pos = save; break;" & LF);
      Append (R, "have:" & LF);
      if Spans then
         Append (R, "        nn->_end = p->pos;" & LF);
      end if;
      Append (R, Conv);
      Append (R, Act);
      if Keeps_Tail then
         Append (R, "        " & To_String (App));
      else
         Append (R, "        *bt_ = nn; bt_ = &(nn)->_link;");
      end if;
      Append (R, LF);
      Append (R, "        open_ = 0;" & LF);
      if Bounded then
         Append (R, "        count++;" & LF);
      end if;
      --  What is repeated can match nothing: an iteration that did not advance would match the same nothing again, forever.
      if Nullable then
         Append (R, "        if (p->pos == save) break;" & LF);
      end if;
      Append (R, "    }" & LF);
      --  (the arena hands out memory it cleared once, so what goes back is cleared again)
      Append (R, "    if (open_ && ac_ && hbnf_arena == ac_) { memset (ac_->data + au_, 0, ac_->used - au_); ac_->used = au_; }" & LF);
      if Min_Count > 0 then
         --  The root's free_ also frees the arena, which the error message still reads: free just the nodes there.
         if Root then
            Append (R, "    if (count < " & Img (Min_Count) & ") { " & To_String (Node_T) & " *dn = " & To_String (First)
              & ", *dx; while (dn) { dx = " & To_String (Next) & "; free_" & CN & "_fields(dn); dn = dx; }"
              & " p->pos = start; return false; }");
         else
            Append (R, "    if (count < " & Img (Min_Count) & ") { "
              & (if Keeps_Tail then "" else "head.head = bh_; ")
              & "free_" & CN & "(&head); p->pos = start; return false; }");
         end if;
         Append (R, LF);
      end if;
      if Keeps_Tail then
         --  the head is copied out, and an empty list's tail pointed into the copy's frame
         Append (R, "    *out = head; " & (if Listops then "" else To_String (Relink) & " ") & "return true;");
      else
         Append (R, "    head.head = bh_; *out = head; return true;");
      end if;
      Append (R, LF);
      return To_String (R);
   end Lower_List_Rule;

   --  The operations of a sequence's elements.  Each has the indentation it stands at as its first atom (until the structure of
   --  the sequences is in the IR, where the lowering will make it).
   --    (skip-ws "IND")                                        skip the white space of the grammar
   --    (expect "IND" "MATCHER" "LITERAL" "FAIL")              the literal, or the action FAIL
   --    (read-scalar "IND" "SCANNER" "REJECT" "WHAT" "FAIL" "STORE")   a core scalar scanned in place and stored
   --    (scan-skip "IND" "SCANNER" "NAME" "FAIL" "empty-ok"|"")        a hidden token: run by its scanner, nothing kept
   --    (ctx-change "IND" "add"|"del" "CTXID" "TAG")                  the text kept as TAG is added to, or taken out of, a context
   --    (fact-put "IND" "CTXID" "TAG" "TAG2")                         the text kept as TAG2 is the attribute of the name kept as TAG
   --    (fact-inc "IND" "CTXID" "TAG" "DELTA")                        add a signed integer to a numeric attribute of the name
   --    (fact-test "IND" "CTXID" "TAG" "CMP" "K" "RULE" "FAIL")       a comparison of a numeric attribute with a number, or FAIL
   --    (grammar-push "IND" "INDEX")                                  an included grammar becomes the current one
   --    (grammar-named "IND" "TAG" "NAMES" "FAIL")                    the grammar is named by the text kept as TAG
   --    (ctx-test "IND" "SPAN" "NEG" "TEST" "WHAT" "FAIL")            the text just matched is (not) in a context, or FAIL
   --    (in-words "IND" "SPAN" "FAIL" (word "memcmp"|"strncasecmp" "LITERAL" | rule "TYPE" "CALL")...)   `x in ( "a" r )`
   --    (intersect "IND" "SPAN" "TYPE" "CALL" "RULE" "FAIL")           the text just matched is also read whole by a rule
   --    (inside "IND" "TYPE" "START" "LENGTH" "CALL" "TAG" "FAIL")      a rule reads the text kept as TAG; nothing is consumed
   --    (bind-field "IND" "view"|"text" "PATH" "CTXID")                 the text of a field is added to a context
   --    (bind-code "IND" "SPAN" "ID" "NODE")                            the code of a `%bind { }` is run on the text just matched
   --    (scope-enter "IND" "VAR" "TAG")                               a named scope is entered; VAR holds the scope to go back to
   --    (scope-mark "IND" "VAR")                                      a plain scope: where to go back to
   --    (scope-import "IND" "TAG" "NAME" "FAIL")                      the scope the tag names becomes visible, or FAIL
   --    (keep-span "IND" "SPAN" "TAG")                                keep where the text of the element before began and its length
   --    (keep-frame "IND" "SPAN" "POS" "LEN")                         the same, in the frame of a rule that reads it
   --    (guard "IND" "COND" "FAIL")                                   the clause of a rule with numeric parameters applies, or FAIL
   --    (spaces "IND" "COUNT" "FAIL")                                 exactly that many spaces
   --    (bol "IND" "TEST" "FAIL")                                     the position is the start of a line; TEST is the C `if (..) `
   --    (grammar-is "IND" "!("|"(" "COND" "FAIL")                     the grammar in force is (not) one of those written
   --    (eol "IND" "FAIL")                                            a line feed, a carriage return or the end of the input follows
   --    (col-test "IND" "COND" "WHAT" "FAIL")                         a test of the column at this position
   --    (col "IND" "SLOT")                                            the column is kept in a slot of the frame
   --    (num "IND" "SPAN" "SLOT")                                     the number the element before matched is kept in a slot
   --    (val-test "IND" "SPAN" "COND" "WHAT" "FAIL")                  the number the element before matched, and its column, tested
   --    (where "IND" "SPAN" "ID" "NODE" "RULE" "FAIL")                the code of a `%where { }` is run on the text just matched
   --    (scope-leave "IND" "leave"|"end" "VAR")                       what a scope bound ends with its segment
   --    (exit-scope "IND" "DECL" "CTXID" "MARK" "FILTER" "MODE")      each name bound in the scope: filter it, then run the exit code or test its count
   --    (reread "IND" "SPAN" "FAIL" "TEMPLATE" "FACT" "HIDE" "RULE" "0"|"1")  `=> template`: the match is replaced and the parse starts again
   --    (tree "IND" "TEMPLATE" "BACK" "RULE" "FAIL" "tape"|"")        `-> template`: the tree of the rule is as if the template had matched
   --    (same-up-open "IND" "POS" "LEN") (same-up-close "IND")        the text to repeat is read through the frame
   --    (same-front "IND" "word"|"plain" "WORDSCAN" "FRONT" "POS" "LEN" "CMP" "TAG" "FAIL")   a front, then the text kept as TAG
   --    (same-text "IND" "POS" "LEN" "CMP" "TAG" "FAIL")              the text kept as TAG again
   --    (pick-repeat "IND" "GID" "MIN" "MAX" "FAIL" (member "CNAME" "ACCFIELD" (text ..))...)   `choose n with replacement`: each list rule as often as it comes, counted
   --    (any-order "IND" "GID" "N" "choose"|"" "PRE" "CHECK" (member "SJ" "COND" "HEAD" "INDEX" (text ..))...)
   --                       `all of ( .. )`, `choose`, `permute`: the members not yet taken are tried; PRE is the cap test of a pass, CHECK what must hold at the end
   --    (lookahead "IND" "not"|"and" "ws"|"" "DESC" "FAIL" CHILD...)   `!x`, `&x`: x is run on a copy of the parser and nothing is consumed; a child is
   --       (branch-open) | (skip) | (lit "MATCHER" "LITERAL") | (scan "SCANNER") | (rule-rollback "TYPE" "SAVE" "CNAME" "RESTORE")
   --       | (rule-phrase "TYPE" "CNAME" "ctx"|"" "FREE") | (branch-close)
   --    (declare-span "IND" "TAGID")        the place and length of a kept text, both 0
   --    (declare-start "IND" "VAR")         VAR = where the segment (or the element) began
   --    (declare-init "IND" "VAR")          the same, in one statement (valued rules)  (scope-open "IND" "VAR")  where the scope to end began
   --    (declare-before "IND" "B" "A") (set-after "IND" "A")   where the position stood before and after a self-skipping element
   --    (restore "IND" "STMT")              put the position back when the element before skipped nothing
   --    (alt-reset "IND" "CX" "FREE" "CLEARS" "unwind"|"" (zero "FIELD")...)   what a failed branch leaves is put back: contexts, position, fields
   --    (alt-mark "IND" "CX")  (alt-hoist "IND")                    the context mark taken where the alternation began; the white space skipped once for all branches
   --    (alt-resume "IND" "LABEL" "NB")                            a retry of a forked rule goes on at the branch after the one it used
   --    (alt-dispatch "IND" "LABEL" (to "BRANCH" "BYTE"...)...)    a quiet parse goes straight to the first branch that can begin with the next byte
   --    (alt-tag "IND" "ACC" "VALUE")  (alt-kind "IND" "ACC" "PREFIX" "TAG")   which branch matched, and the keyword tag of the branch
   --    (alt-goto "IND" "LABEL")  (alt-label "LABEL" "empty"|"")  (alt-void "IND" "CX")   a branch is taken; where a failed one goes; the mark kept
   --    (run-declare "IND" "ID" "unwind"|"" "binds"|"")  (run-save ..)   the place a shared beginning of branches ended, to come back to
   --    (run-back "LABEL" "IND" "ID" "binds"|"" "CLEARS" "unwind"|"" (zero "FIELD")...)   a branch of a run failed: back to just after the shared part
   --    (alt-guard "IND" "LABEL" "TARGET" "TABLE1" "TABLE2")      the byte tables that rule a branch out before it is tried
   --    (alt-first-wins "IND" "ws"|"" "GUARD" "LABEL")            a branch is taken only if the next code point can follow the choice
   --    (alt-fork-used "IND" "N")                                 which branch a forked rule was read with
   --    (num-defer "IND" "FIELD")  (num-convert "IND" "CHECK" "ACC" "FIELD" "CONVERT")   a number is read as text, and converted where the branch commits
   --    (rule-open "arena"|"" "SPANSTART")      the head of a struct rule's body: where it began, the arena mark, `r`, the span start
   --    (rule-fail "CNAME" "arena"|"")           the last branch failed: free what it built
   --    (rule-ok "span"|"")  (rule-ok-tail "span"|"")   the label a matching branch goes to, with the end of the span; the end of the span alone
   --    (rule-return "line"|"")                  the action's line number, and the return
   --    (ladder "LEVELS" "ws"|"" "LO" "HI" "FAIL" "OPERAND" (level "CALL")...)   a chain of single-level rules: one look past the first operand, then each level
   --    (scan-keep "IND" "SCANNER" "NAME" "FAIL" "empty-ok"|"" "FIELD"|"")   a rule of characters read by its scanner, its text kept in FIELD (valued rules)
   --    (call-plain "IND" "CALL" "FAIL")    a rule called into a local, or FAIL
   --    (byte-range "IND" "LO" "HI" "FAIL") one byte of the range
   --    (emit-code "IND" "CODE")            the code of an `%emit`, in a block of its own
   --    (repeat-open "IND" "ID" "SAVE" "MAX"|"")  (repeat-guard "IND" "ID" "ws"|"" "TABLE")  (repeat-close "IND" "ID" "MIN"|"" "FAIL")
   --                                        an element as often as its bounds say (valued rules); the guard is the table of bytes it can begin with
   --    (v-start "") (v-end "")                         the start of a valued rule's body, and its return
   --    (v-local "TYPE" "FIELD" "clear"|"")             a local that stands for a field; cleared when the emit code names it
   --    (v-open "IND" "ID" "SAVE") (v-close "IND" "ID")   an alternation: where it began, and the label the branches go to when done
   --    (v-switch "IND" "ID" "FAIL" "ws"|"" (case "BYTE" "BRANCH")...)   the next byte picks the branch
   --    (v-block-open "IND") (v-block-close "IND") (v-goto-done "IND" "ID")   a branch
   --    (v-run-save "IND" "NAME" "SAVE") (v-run-back "IND" "LABEL" "NAME" "RESTORE")   a shared beginning of branches, and back to just after it
   --    (v-label "IND" "LABEL" "STMT")                  a label, with the statement that follows it ("" for an empty one)
   --  The scanners of rules of characters (the same function body for each, `s`, `pos`, `off`, `len`):
   --    (s-decode "IND" "COND" "FAIL")   one code point that satisfies COND, decoded
   --    (s-byte "IND" "COND" "FAIL")     one byte that satisfies COND
   --    (s-class-repeat "IND" "TABLE" "cnt"|"" "MAX" "SSEBAD"|"" "OTHER" "MIN"|"" "FAIL")   a class of code points repeated: a table for the ASCII ones
   --    (s-repeat-bytes "IND" "cnt"|"" "MAX" "COND" "MIN"|"" "FAIL")   a flat ASCII class, as raw bytes
   --    (s-repeat-dnf "IND" "cnt"|"" "MAX" "MIN"|"" "FAIL" (branch (cp "COND")...)...)   the longest branch, as often as MAX allows
   --    (s-look "IND" "!"|"" "FN" "FAIL") (s-bol "IND" "FAIL") (s-eol "IND" "FAIL") (s-col "IND" "COND" "FAIL")   tests that consume nothing
   --    (s-loop "IND" "cnt"|"" "MAX" "MIN"|"" "FAIL" "FN" "fast"|"" "SSEBAD"|"")   an Iter: the function written for it as often as it matches
   --    (s-look-fn-open "NAME") (s-look-always) (s-branch-open) (s-branch-close) (s-look-fn-close)   the function a lookahead calls
   --    (s-rt-table "NAME" "TABLE") (s-loop-fn-open "NAME") (s-loop-branch-close) (s-loop-fn-close)   the function an Iter calls: the longest branch that matches
   --    (keywords (ids "KWNAME"...) (nocase "LEN" "LITERAL" "KWNAME")... (length "L" (first "CH" (kw "LITERAL" "KWNAME")...)...)...)
   --       the keyword ids and the function that interns a word: those that ignore case first, then a switch on the length, then on the first byte
   --  The types:
   --    (type-comment "TEXT") (type-scalar "TYPE" "NAME")
   --    (type-enum "NAME" "BASEIDENT"|"" "BASESUFFIX" (item "IDENT" "LITERAL" "INIT")...)   an enum; BASEIDENT first entry is the base of a left-recursive list
   --    (type-struct "NAME" (pre DECL...) (items DECL...) (post DECL...))   a struct, or the node of a list; a DECL is
   --       (decl-idref) | (decl-kind "TYPE") | (decl-alt-ast) | (decl-alt-choice) | (decl-alt-overlay) | (decl-span) | (decl-up)
   --       | (decl-entry "ENTRY") | (decl-value) | (decl-line) | (field "TEMPLATE" "TYPE" "NAME") | (union-open) | (union-close)
   --  The tools (the functions written over the types):
   --    (section "TITLE") (fn-open "SIGNATURE") (fn-close) (decl-fn "SIGNATURE") (guard-null)   a section comment, a function, its forward declaration
   --    (stmt "IND" "STATEMENT")                    a C statement the layout or the generator has already made
   --    (switch-alt) (case "K") (break "IND") (switch-end)   a switch on the alternative taken
   --    (blank)   an empty line
   --    (node-kinds (kind "NAME")...) (walk-typedefs)   the enum of the node kinds, and the types of the visit and map functions
   --    (switch-at "IND") (case-at "IND" "K") (switch-end-at "IND")   the same, at an indentation
   --    (free-child "IND" "TYPE" "FORM") (null-field "IND" "FIELD")   free a child of a node, with the form of the call; forget a back edge
   --    (call-rule "TEMPLATE" "IND" "CALL" "ACC" "FIELD" "FAIL")       a rule read into the field (by value, or through a pointer)
   --    (call-scratch "IND" "TYPE" "CALL" "FAIL")                      a hidden rule: read into a scratch value, the tree has no field
   --    (fork "IND" "ID" "CNAME" "ACCFIELD" "FAIL" "TARGET" "FREES" [ctx] (rest (text ..)))
   --                       a forked rule followed by more of the sequence: when the rest fails it is read again with its next alternative
   function Lower_Element (N : Node_Access) return String is
      LF  : constant Character := Ada.Characters.Latin_1.LF;
      Op  : constant String := To_String (N.Op);
      function A (K : Positive) return String is (To_String (N.Atoms (K).Text));
      function Img (X : Natural) return String is
         S : constant String := Natural'Image (X);
      begin
         return S (S'First + 1 .. S'Last);
      end Img;
   begin
      if Op = "skip-ws" then
         return A (1) & "skip_ws(p);" & LF;
      elsif Op = "expect" then
         return A (1) & "if (!" & A (2) & "(p, """ & C_Escape (A (3)) & """, " & Img (A (3)'Length) & ")) { " & A (4) & " }" & LF;
      elsif Op = "read-scalar" then
         return A (1) & "{ size_t n = " & A (2) & "(p->text, p->pos, p->len); if (!n" & A (3) & ") { fail(p, """ & A (4)
           & """, 0, p->text + p->pos, 0); " & A (5) & " } " & A (6) & "; p->pos += n; }" & LF;
      elsif Op = "ctx-change" then
         return A (1) & "hbnf_ctx_" & A (2) & " (CTX_" & A (3) & ", p->text + cp_" & A (4) & ", cl_" & A (4) & ");" & LF;
      elsif Op = "fact-put" then
         return A (1) & "hbnf_fact_put (CTX_" & A (2) & ", p->text + cp_" & A (3) & ", cl_" & A (3) & ", p->text + cp_" & A (4)
           & ", cl_" & A (4) & ");" & LF;
      elsif Op = "fact-inc" then
         return A (1) & "hbnf_fact_inc (CTX_" & A (2) & ", p->text + cp_" & A (3) & ", cl_" & A (3) & ", " & A (4) & "LL);" & LF;
      elsif Op = "fact-test" then
         return A (1) & "if (!(hbnf_fact_count (CTX_" & A (2) & ", p->text + cp_" & A (3) & ", cl_" & A (3) & ") " & A (4) & " " & A (5)
           & "LL)) { fail(p, ""a valid " & A (6) & """, 0, p->text + p->pos, 0); " & A (7) & " }" & LF;
      elsif Op = "grammar-push" then
         return A (1) & "hbnf_push(p, " & A (2) & ");" & LF;
      elsif Op = "grammar-named" then
         return A (1) & "{ int g_ = hbnf_grammar_named(p->text + cp_" & A (2) & ", cl_" & A (2) & ");" & LF
           & A (1) & "  if (g_ < 0) { size_t at_ = p->pos; p->pos = cp_" & A (2) & "; fail(p, ""a grammar: " & C_Escape (A (3))
           & """, 0, p->text + cp_" & A (2) & ", cl_" & A (2) & "); p->pos = at_; " & A (4) & " }" & LF
           & A (1) & "  hbnf_push(p, g_); }" & LF;
      elsif Op = "ctx-test" then
         return A (1) & "{ " & A (2) & LF
           & A (1) & "  if (" & A (3) & A (4) & LF
           & A (1) & "      p->pos = st_; fail(p, """ & A (5) & """, 0, p->text + st_, 0); p->pos = k_; " & A (6) & " } }" & LF;
      elsif Op = "in-words" then
         declare
            Ind : constant String := A (1);
            R   : Unbounded_String := To_Unbounded_String (Ind & "{ " & A (2) & "  int in_ = 0;" & LF);
         begin
            for W of N.Kids loop
               if To_String (W.Op) = "word" then
                  declare
                     L : constant String := To_String (W.Atoms (2).Text);
                  begin
                     Append (R, Ind & "  if (!in_ && k_ - st_ == " & Img (L'Length) & " && " & To_String (W.Atoms (1).Text)
                       & " (p->text + st_, """ & C_Escape (L) & """, " & Img (L'Length) & ") == 0) in_ = 1;" & LF);
                  end;
               else
                  Append (R, Ind & "  if (!in_) { " & To_String (W.Atoms (1).Text) & " h_;  parser_t sb_ = *p;"
                    & "  memset(&h_, 0, sizeof h_);  sb_.pos = st_;  sb_.len = k_;" & LF
                    & Ind & "    if (" & To_String (W.Atoms (2).Text) & " && sb_.pos == k_) in_ = 1; }" & LF);
               end if;
            end loop;
            Append (R, Ind & "  if (!in_) { p->pos = st_; fail(p, ""one of the words written"", 0, p->text + st_, 0); p->pos = k_; "
              & A (3) & " } }" & LF);
            return To_String (R);
         end;
      elsif Op = "intersect" then
         return A (1) & "{ " & A (2) & LF
           & A (1) & "  " & A (3) & " h_;  parser_t sb_ = *p;  memset(&h_, 0, sizeof h_);  sb_.pos = st_;  sb_.len = k_;" & LF
           & A (1) & "  if (!" & A (4) & " || sb_.pos != k_) {" & LF
           & A (1) & "      p->pos = st_; fail(p, ""text that is also `" & A (5) & "`"", 0, p->text + st_, 0); p->pos = k_; "
           & A (6) & " } }" & LF;
      elsif Op = "inside" then
         return A (1) & "{ " & A (2) & " h_;  parser_t sb_ = *p;  size_t be_ = " & A (3) & " + " & A (4) & ";  int ok_;" & LF
           & A (1) & "  memset(&h_, 0, sizeof h_);  sb_.pos = " & A (3) & ";  sb_.len = be_;" & LF
           & A (1) & "  ok_ = " & A (5) & ";" & LF
           & A (1) & "  if (!ok_ || sb_.pos != be_) {" & LF
           & A (1) & "    if (!p->quiet) {" & LF
           & A (1) & "      if (!ok_ && sb_.err_pos != (size_t)-1) { p->err_pos = sb_.err_pos;"
           & " p->err_expected = sb_.err_expected; p->err_found = sb_.err_found;"
           & " p->err_found_len = sb_.err_found_len; p->err_is_lit = sb_.err_is_lit;"
           & " memcpy(p->alt_exp, sb_.alt_exp, sizeof p->alt_exp);"
           & " memcpy(p->alt_lit, sb_.alt_lit, sizeof p->alt_lit);"
           & " p->alt_n = sb_.alt_n; p->alt_more = sb_.alt_more; }" & LF
           & A (1) & "      else { size_t at_ = p->pos; p->pos = sb_.pos; fail(p, ""the end of the text kept as `" & A (6)
           & "`"", 0, p->text + sb_.pos, 0); p->pos = at_; }" & LF
           & A (1) & "    }" & LF
           & A (1) & "    " & A (7) & " } }" & LF;
      elsif Op = "bind-field" then
         if A (2) = "view" then
            return A (1) & "{ hbnf_str v_ = " & A (3) & "; if (v_) hbnf_ctx_add (CTX_" & A (4) & ", hbnf_sp (v_), hbnf_sn (v_)); }" & LF;
         end if;
         return A (1) & "{ const char *v_ = " & A (3) & "; if (v_) hbnf_ctx_add (CTX_" & A (4) & ", v_, strlen (v_)); }" & LF;
      elsif Op = "bind-code" then
         return A (1) & "{ " & A (2) & "bindc_" & A (3) & " (p, p->text + st_, k_ - st_, " & A (4) & "); }" & LF;
      elsif Op = "scope-enter" then
         return A (1) & "unsigned " & A (2) & ";  " & A (2) & " = hbnf_scope_enter (p->text + cp_" & A (3) & ", cl_" & A (3) & ");" & LF;
      elsif Op = "scope-mark" then
         return A (1) & "hbnf_mark_t " & A (2) & ";  " & A (2) & " = hbnf_mark();" & LF;
      elsif Op = "scope-import" then
         return A (1) & "if (!hbnf_scope_import (p->text + cp_" & A (2) & ", cl_" & A (2) & ")) { size_t at_ = p->pos; p->pos = cp_"
           & A (2) & "; fail(p, ""a scope that was opened: `" & A (3) & "`"", 0, p->text + cp_" & A (2)
           & ", 0); p->pos = at_; " & A (4) & " }" & LF;
      elsif Op = "keep-span" then
         return A (1) & "{ " & A (2) & "cp_" & A (3) & " = st_;  cl_" & A (3) & " = k_ - st_; }" & LF;
      elsif Op = "keep-frame" then
         return A (1) & "{ " & A (2) & "(void) k_; " & A (3) & " = (long)st_; " & A (4) & " = (long)(k_ - st_); }" & LF;
      elsif Op = "guard" then
         return A (1) & "if (!" & A (2) & ") { fail(p, ""a number the rule takes"", 0, p->text + p->pos, 0); " & A (3) & " }" & LF;
      elsif Op = "spaces" then
         return A (1) & "{ long n_ = " & A (2) & "; long i_ = 0; while (i_ < n_ && p->pos + (size_t)i_ < p->len"
           & " && p->text[p->pos + (size_t)i_] == ' ') i_++; if (i_ != n_) { fail(p, ""the indentation"", 0, p->text + p->pos, 0); "
           & A (3) & " } p->pos += (size_t)n_; }" & LF;
      elsif Op = "bol" then
         return A (1) & A (2) & "{ fail(p, ""the beginning of a line"", 0, p->text + p->pos, 0); " & A (3) & " }" & LF;
      elsif Op = "grammar-is" then
         return A (1) & "if (" & A (2) & A (3) & ")) { " & A (4) & " }" & LF;
      elsif Op = "eol" then
         return A (1) & "if (!(p->pos >= p->len || p->text[p->pos] == '\n' || p->text[p->pos] == '\r')) "
           & "{ fail(p, ""the end of a line"", 0, p->text + p->pos, 0); " & A (2) & " }" & LF;
      elsif Op = "col-test" then
         return A (1) & "{ size_t b_ = p->pos; long c_ = 0; "
           & "while (b_ > 0 && p->text[b_ - 1] != '\n' && p->text[b_ - 1] != '\r') "
           & "{ b_--; if ((p->text[b_] & 0xC0) != 0x80) c_++; } "
           & "if (!(" & A (2) & ")) { fail(p, ""a column where `" & A (3) & "`"", 0, p->text + p->pos, 0); " & A (4) & " } }" & LF;
      elsif Op = "col" then
         return A (1) & "{ size_t b_ = p->pos; long c_ = 0; "
           & "while (b_ > 0 && p->text[b_ - 1] != '\n' && p->text[b_ - 1] != '\r') "
           & "{ b_--; if ((p->text[b_] & 0xC0) != 0x80) c_++; } HF(" & A (2) & ") = c_; }" & LF;
      elsif Op = "num" then
         return A (1) & "{ " & A (2) & "long v_ = 0; size_t q_; "
           & "for (q_ = st_; q_ < k_; q_++) v_ = v_ * 10 + (p->text[q_] - '0'); HF(" & A (3) & ") = v_; }" & LF;
      elsif Op = "val-test" then
         return A (1) & "{ " & A (2) & "long v_ = 0, c_ = 0; size_t q_ = st_, b_ = st_; int n_ = 0; "
           & "if (q_ < k_ && p->text[q_] == '-') { n_ = 1; q_++; } "
           & "for (; q_ < k_ && p->text[q_] >= '0' && p->text[q_] <= '9'; q_++) v_ = v_ * 10 + (p->text[q_] - '0'); "
           & "if (n_) v_ = -v_; "
           & "while (b_ > 0 && p->text[b_ - 1] != '\n' && p->text[b_ - 1] != '\r') "
           & "{ b_--; if ((p->text[b_] & 0xC0) != 0x80) c_++; } (void) v_; (void) c_; "
           & "if (!(" & A (3) & ")) { p->pos = st_; fail(p, ""a value where `" & A (4) & "`"", 0, p->text + st_, 0); p->pos = k_; "
           & A (5) & " } }" & LF;
      elsif Op = "where" then
         return A (1) & "{ " & A (2) & LF
           & A (1) & "  if (!where_" & A (3) & " (p, p->text + st_, k_ - st_, " & A (4) & ")) {" & LF
           & A (1) & "      p->pos = st_; fail(p, ""a valid " & A (5) & """, 0, p->text + st_, 0); p->pos = k_; " & A (6) & " } }" & LF;
      elsif Op = "scope-leave" then
         return A (1) & (if A (2) = "leave" then "hbnf_scope_leave (" & A (3) & ");" else "hbnf_scope_end (&" & A (3) & ");") & LF;
      elsif Op = "exit-scope" then
         return A (1) & "{ " & A (2) & "hbnf_name_t *ex_ns_ = 0; size_t ex_n_ = hbnf_scope_names (CTX_" & A (3) & ", &" & A (4)
           & ", &ex_ns_); size_t ex_i_;" & LF
           & A (1) & "  for (ex_i_ = 0; ex_i_ < ex_n_; ex_i_++) {" & LF
           & (if A (5) /= "" then A (1) & A (5) & LF else "")
           & A (1) & A (6) & LF
           & A (1) & "  }" & LF
           & A (1) & "  free (ex_ns_);" & LF
           & A (1) & "}" & LF;
      elsif Op = "reread" then
         return A (1) & "{ " & A (2) & "hbnf_sb sb_ = { 0, 0, 0 };" & LF
           & A (1) & "  if ((HBNF_MAX_REREAD && hbnf_rr_n >= HBNF_MAX_REREAD) || (HBNF_MAX_REWORK && hbnf_rr_work >= HBNF_MAX_REWORK"
           & ")) { fail(p, ""a rewrite that ends"", 0, p->text + st_, 0); " & A (3) & " }" & LF
           & A (4)
           & (if A (5) /= "" then A (1) & A (5) & LF else "")
           & (if A (6) /= "" then A (1) & A (6) & LF else "")
           & A (1) & "  if (!hbnf_rr) hbnf_rr_len0 = p->len;  hbnf_reread (st_, k_, &sb_, """ & A (7) & """, "
           & (if A (8) = "1" then "0" else "1") & ");  p->len = p->pos;   /* nothing more can match: "
           & (if A (8) = "1" then "the parse is read again from its start" else "the rule that began here reads it again") & " */" & LF
           & A (1) & "  " & A (3) & " }" & LF;
      elsif Op = "tree" then
         declare
            Tape : constant Boolean := A (6) = "tape";
            I    : constant String := A (1);
         begin
            return I & "{ hbnf_sb sb_ = { 0, 0, 0 };" & LF
              & A (2)
              & I & "  { parser_t sp_ = *p;  char *t_ = (char *)hbnf_alloc (sb_.n + 1);" & LF
              & I & "    if (sb_.s) memcpy (t_, sb_.s, sb_.n);  t_[sb_.n] = 0;  free (sb_.s);" & LF
              & I & "    sp_.text = t_;  sp_.len = sb_.n;  sp_.pos = 0;  sp_.err_pos = (size_t)-1;" & LF
              & I & "    if (hbnf_td >= HBNF_MAX_TREE_DEPTH) { fail(p, ""a rewrite that ends"", 0, p->text + p->pos, 0); " & A (5) & " }" & LF
              & (if A (3) /= "" then I & A (3) & LF else "")
              & I & "    { int ok_;" & (if Tape then "  const char *ib_ = tape_ibase;  tape_ibase = t_;" else "")
              & "  hbnf_td++;  ok_ = parse_rule_" & A (4) & " (&sp_, out) && sp_.pos == sp_.len;  hbnf_td--;"
              & (if Tape then "  tape_ibase = ib_;" else "") & LF
              & I & "      if (!ok_) { fail(p, ""a tree that is as `" & A (4) & "`"", 0, p->text + p->pos, 0); " & A (5) & " } }" & LF
              & (if Tape then I & "    return true;" & LF else "")
              & I & "  }" & LF
              & I & "}" & LF;
         end;
      elsif Op = "same-up-open" then
         return A (1) & "{ size_t upp_ = (size_t)" & A (2) & ", upl_ = (size_t)" & A (3) & ";" & LF;
      elsif Op = "same-up-close" then
         return A (1) & "}" & LF;
      elsif Op = "same-front" then
         declare
            I    : constant String := A (1);
            PL   : constant String := Img (A (4)'Length);
            Bad  : constant String := "fail(p, ""`" & C_Escape (A (4)) & "` and the text kept as `" & A (8)
              & "`"", 0, p->text + p->pos, 0); " & A (9);
         begin
            if A (2) = "word" then
               return I & "{ size_t n_ = HBNF_WORD_AT(p, " & A (3) & ");" & LF
                 & I & "  if (n_ != " & PL & " + " & A (6) & " || " & A (7) & " (p->text + p->pos, """ & C_Escape (A (4)) & """, " & PL
                 & ") || " & A (7) & " (p->text + p->pos + " & PL & ", p->text + " & A (5) & ", " & A (6) & ")) { " & Bad & " }" & LF
                 & I & "  p->pos += n_; }" & LF;
            end if;
            return I & "if (p->pos + " & PL & " + " & A (6) & " > p->len || " & A (7) & " (p->text + p->pos, """ & C_Escape (A (4))
              & """, " & PL & ") || " & A (7) & " (p->text + p->pos + " & PL & ", p->text + " & A (5) & ", " & A (6) & ")) { " & Bad & " }" & LF
              & I & "p->pos += " & PL & " + " & A (6) & ";" & LF;
         end;
      elsif Op = "same-text" then
         return A (1) & "if (p->pos + " & A (3) & " > p->len || " & A (4) & " (p->text + p->pos, p->text + " & A (2) & ", " & A (3)
           & ")) { fail(p, ""the same text again, `" & A (5) & "`"", 0, p->text + p->pos, 0); " & A (6) & " }" & LF
           & A (1) & "p->pos += " & A (3) & ";" & LF;
      elsif Op = "pick-repeat" then
         declare
            I   : constant String := A (1);
            Gid : constant String := A (2);
            R   : Unbounded_String := To_Unbounded_String (I & "{ size_t cn" & Gid & " = 0;" & LF);
         begin
            for M of N.Kids loop
               Append (R, To_String (M.Kids.First_Element.Atoms (1).Text));
               Append (R, I & "  { struct " & To_String (M.Atoms (1).Text) & "_s *q_; for (q_ = " & To_String (M.Atoms (2).Text)
                 & ".head; q_; q_ = q_->_link) cn" & Gid & "++; }" & LF);
            end loop;
            Append (R, I & "  if (cn" & Gid & " < " & A (3) & " || cn" & Gid & " > " & A (4) & ") { " & A (5) & " }" & LF
              & I & "}" & LF);
            return To_String (R);
         end;
      elsif Op = "any-order" then
         declare
            I   : constant String := A (1);
            Gid : constant String := A (2);
            Cmb : constant Boolean := A (4) = "choose";
            R   : Unbounded_String :=
              To_Unbounded_String (I & "{ unsigned char ao" & Gid & "[" & A (3) & "] = {0}; unsigned an" & Gid & " = 0;" & LF);
         begin
            if not Cmb then
               Append (R, I & "  for (;;) {" & LF);
               if A (5) /= "" then
                  Append (R, I & "    " & A (5) & LF);
               end if;
            end if;
            for M of N.Kids loop
               declare
                  Sj : constant String := To_String (M.Atoms (1).Text);
               begin
                  Append (R, I & "    if (" & To_String (M.Atoms (2).Text) & ") { size_t sv" & Sj & " = p->pos;"
                    & To_String (M.Atoms (3).Text) & LF);
                  Append (R, To_String (M.Kids.First_Element.Atoms (1).Text));
                  Append (R, I & "      if (p->pos > sv" & Sj & ") { ao" & Gid & "[" & To_String (M.Atoms (4).Text) & "] = 1; an" & Gid & "++;"
                    & (if Cmb then "" else "  continue;") & " } }" & LF
                    & I & "    no" & Sj & ": ;" & LF);
               end;
            end loop;
            if not Cmb then
               Append (R, I & "    break;" & LF & I & "  }" & LF);
            end if;
            if A (6) /= "" then
               Append (R, I & "  " & A (6) & LF);
            end if;
            Append (R, I & "}" & LF);
            return To_String (R);
         end;
      elsif Op = "lookahead" then
         declare
            I   : constant String := A (1);
            Ws  : constant Boolean := A (3) = "ws";
            R   : Unbounded_String;
         begin
            Append (R, I & "{ parser_t sv_;  size_t sp_ = p->pos;  int hit_ = 0;  size_t h_;" & LF
              & I & "  if (!p->quiet) sv_ = *p; else sv_.pos = 0;" & LF);
            if Ws then
               Append (R, I & "  skip_ws(p);" & LF
                 & I & "  { size_t hs_[2] = { sp_, p->pos };  int ps_;" & LF
                 & I & "  for (ps_ = 0; ps_ < 2 && !hit_; ps_++) {" & LF
                 & I & "  if (ps_ && hs_[1] == sp_) break;" & LF
                 & I & "  h_ = hs_[ps_];" & LF);
            else
               Append (R, I & "  h_ = p->pos;" & LF);
            end if;
            for C of N.Kids loop
               declare
                  Cop : constant String := To_String (C.Op);
                  function B (K : Positive) return String is (To_String (C.Atoms (K).Text));
               begin
                  if Cop = "branch-open" then
                     Append (R, I & "  if (!hit_) { int ok_ = 1; size_t n_ = 0;  p->pos = h_;" & LF);
                  elsif Cop = "branch-close" then
                     Append (R, I & "    (void)n_;  if (ok_) hit_ = 1; }" & LF);
                  elsif Cop = "skip" then
                     Append (R, I & "    if (ok_) skip_ws(p);" & LF);
                  elsif Cop = "lit" then
                     Append (R, I & "    if (ok_) ok_ = " & B (1) & "(p, """ & C_Escape (B (2)) & """, " & Img (B (2)'Length) & ");" & LF);
                  elsif Cop = "scan" then
                     Append (R, I & "    if (ok_) { n_ = " & B (1) & "(p->text, p->pos, p->len); if (n_) p->pos += n_; else ok_ = 0; }" & LF);
                  elsif Cop = "rule-rollback" then
                     Append (R, I & "    if (ok_) { " & B (1) & " t_; memset(&t_, 0, sizeof t_); " & B (2) & "ok_ = parse_rule_" & B (3)
                       & "(p, &t_); " & B (4) & "(void)n_; }" & LF);
                  elsif Cop = "rule-phrase" then
                     Append (R, I & "    if (ok_) { " & B (1) & " t_; memset(&t_, 0, sizeof t_); hbnf_chunk *lc_ = hbnf_arena;"
                       & " size_t lu_ = lc_ ? lc_->used : 0;" & (if B (3) = "ctx" then " hbnf_mark_t cx_ = hbnf_mark();" else "")
                       & " ok_ = parse_rule_" & B (2) & "(p, &t_);" & (if B (4) /= "" then " " & B (4) & "(&t_);" else "")
                       & " if (lc_ && hbnf_arena == lc_) { memset(lc_->data + lu_, 0, lc_->used - lu_); lc_->used = lu_; }"
                       & (if B (3) = "ctx" then " hbnf_reset (&cx_);" else "") & " (void)n_; }" & LF);
                  else
                     raise Program_Error with "HBNF_IR.C.Lower: a lookahead child it does not know: " & Cop;
                  end if;
               end;
            end loop;
            if Ws then
               Append (R, I & "  } }" & LF);
            end if;
            Append (R, I & "  if (p->quiet) p->pos = sp_; else *p = sv_;" & LF);
            if A (2) = "not" then
               Append (R, I & "  if (hit_) { fail(p, ""something other than " & A (4) & """, 0, p->text + p->pos, 0); " & A (5) & " } }" & LF);
            else
               Append (R, I & "  if (!hit_) { fail(p, """ & A (4) & """, 1, p->text + p->pos, 0); " & A (5) & " } }" & LF);
            end if;
            return To_String (R);
         end;
      elsif Op = "declare-span" then
         return A (1) & "size_t cp_" & A (2) & ", cl_" & A (2) & ";  cp_" & A (2) & " = 0;  cl_" & A (2) & " = 0;" & LF;
      elsif Op = "declare-start" then
         return A (1) & "size_t " & A (2) & ";  " & A (2) & " = p->pos;" & LF;
      elsif Op = "declare-before" then
         return A (1) & "size_t " & A (2) & ", " & A (3) & ";  " & A (2) & " = p->pos;" & LF;
      elsif Op = "set-after" then
         return A (1) & A (2) & " = p->pos;" & LF;
      elsif Op = "restore" then
         return A (1) & A (2) & LF;
      elsif Op = "alt-reset" then
         declare
            R : Unbounded_String;
         begin
            if A (2) /= "" then
               Append (R, A (1) & "hbnf_reset (&" & A (2) & ");" & LF);
            end if;
            Append (R, A (1) & "p->pos = save; " & A (3));
            for Z of N.Kids loop
               Append (R, "; memset(&" & To_String (Z.Atoms (1).Text) & ", 0, sizeof " & To_String (Z.Atoms (1).Text) & ")");
            end loop;
            Append (R, A (4) & ";");
            if A (5) = "unwind" then
               Append (R, " hbnf_arena_back(am_);");
            end if;
            Append (R, LF);
            return To_String (R);
         end;
      elsif Op = "alt-mark" then
         return A (1) & "hbnf_mark_t " & A (2) & ";  " & A (2) & " = hbnf_mark();" & LF;
      elsif Op = "alt-hoist" then
         return A (1) & "skip_ws(p);" & LF & A (1) & "save = p->pos;" & LF;
      elsif Op = "alt-resume" then
         declare
            NB : constant Natural := Natural'Value (A (3));
            R  : Unbounded_String :=
              To_Unbounded_String (A (1) & "{ size_t fs_ = hbnf_fork_start;  hbnf_fork_start = 0;" & LF & A (1) & "  switch (fs_) { case 0: break;");
         begin
            for B in 1 .. NB - 1 loop
               Append (R, " case " & Img (B) & ": goto " & A (2) & "alt_fail_" & Img (B) & ";");
            end loop;
            Append (R, " default: goto " & A (2) & "alt_fail_" & Img (NB) & "; } }" & LF);
            return To_String (R);
         end;
      elsif Op = "alt-dispatch" then
         declare
            I : constant String := A (1);
            R : Unbounded_String :=
              To_Unbounded_String (I & "if (p->quiet && p->pos < p->len) {" & LF & I & "    switch ((unsigned char)p->text[p->pos]) {" & LF);
         begin
            for T of N.Kids loop
               for K in 2 .. Natural (T.Atoms.Length) loop
                  Append (R, I & "    case " & To_String (T.Atoms (K).Text) & ":" & LF);
               end loop;
               Append (R, I & "        goto " & A (2) & "alt_entry_" & To_String (T.Atoms (1).Text) & ";" & LF);
            end loop;
            Append (R, I & "    }" & LF & I & "}" & LF);
            return To_String (R);
         end;
      elsif Op = "alt-tag" then
         return A (1) & A (2) & "_alt = " & A (3) & ";" & LF;
      elsif Op = "alt-kind" then
         return A (1) & A (2) & "kind = " & A (3) & "_" & A (4) & ";" & LF;
      elsif Op = "alt-goto" then
         return A (1) & "goto " & A (2) & ";" & LF;
      elsif Op = "alt-label" then
         return A (1) & (if A (2) = "empty" then ": ;" else ":") & LF;
      elsif Op = "alt-void" then
         return A (1) & "(void) " & A (2) & ";" & LF;
      elsif Op = "run-declare" then
         return A (1) & "size_t pf_" & A (2) & "_;  pf_" & A (2) & "_ = 0;" & LF
           & (if A (3) = "unwind" then A (1) & "hbnf_amark_t pa_" & A (2) & "_ __attribute__((unused));" & LF else "")
           & (if A (4) = "binds" then A (1) & "hbnf_mark_t cm_" & A (2) & "_;" & LF else "");
      elsif Op = "run-save" then
         return A (1) & "pf_" & A (2) & "_ = p->pos;" & (if A (3) = "unwind" then " pa_" & A (2) & "_ = hbnf_amark();" else "") & LF
           & (if A (4) = "binds" then A (1) & "cm_" & A (2) & "_ = hbnf_mark();" & LF else "");
      elsif Op = "run-back" then
         declare
            R : Unbounded_String := To_Unbounded_String (A (1) & ":" & LF & A (2) & "p->pos = pf_" & A (3) & "_;");
         begin
            if A (4) = "binds" then
               Append (R, " hbnf_reset (&cm_" & A (3) & "_);");
            end if;
            for Z of N.Kids loop
               Append (R, " memset(&" & To_String (Z.Atoms (1).Text) & ", 0, sizeof " & To_String (Z.Atoms (1).Text) & ");");
            end loop;
            Append (R, A (5) & ";");
            if A (6) = "unwind" then
               Append (R, " hbnf_arena_back(pa_" & A (3) & "_);");
            end if;
            Append (R, LF);
            return To_String (R);
         end;
      elsif Op = "alt-guard" then
         declare
            L1 : constant String := A (2);
            R  : Unbounded_String := To_Unbounded_String (A (1) & "if (p->quiet && p->pos < p->len) {");
         begin
            if A (4) /= "" then
               Append (R, " static const unsigned char gb" & L1 & "_[256] = {" & A (4) & "}; if (!gb" & L1
                 & "_[(unsigned char)p->text[p->pos]]) goto " & A (3) & ";");
            end if;
            if A (5) /= "" then
               Append (R, " static const unsigned char gc" & L1 & "_[256] = {" & A (5) & "}; if (p->pos + 1 < p->len && !gc" & L1
                 & "_[(unsigned char)p->text[p->pos + 1]]) goto " & A (3) & ";");
            end if;
            Append (R, " }" & LF);
            return To_String (R);
         end;
      elsif Op = "alt-first-wins" then
         return A (1) & "{ size_t g_sv = p->pos;" & (if A (2) = "ws" then " skip_ws(p);" else "")
           & " bool g_ok = guard_" & A (3) & "(p); p->pos = g_sv; if (!g_ok) goto " & A (4) & "; }" & LF;
      elsif Op = "alt-fork-used" then
         return A (1) & "hbnf_fork_used = " & A (2) & ";" & LF;
      elsif Op = "num-defer" then
         return A (1) & "const char *num_" & A (2) & " = NULL;" & LF;
      elsif Op = "num-convert" then
         return A (1) & A (2) & A (3) & A (4) & " = " & A (5) & ";" & LF;
      elsif Op = "rule-open" then
         return "    size_t save = p->pos;" & LF
           & (if A (1) = "arena" then "    hbnf_amark_t am_ __attribute__((unused)) = hbnf_amark();" & LF else "")
           & LF & "#define r (*out)" & LF
           & (if A (2) /= "" then "    " & A (2) & LF else "");
      elsif Op = "rule-fail" then
         return "    p->pos = save; free_" & A (1) & "_fields(&r); memset(&r, 0, sizeof r); "
           & (if A (2) = "arena" then "hbnf_arena_back(am_); " else "") & "return false;" & LF;
      elsif Op = "rule-ok" then
         return "ok:" & LF & (if A (1) = "span" then "    r._end = p->pos;" & LF else "");
      elsif Op = "rule-ok-tail" then
         return (if A (1) = "span" then "    r._end = p->pos;" & LF else "");
      elsif Op = "rule-return" then
         return (if A (1) = "line" then "    { size_t _l, _c; line_col(p, save, &_l, &_c); r._line = _l; }" & LF else "")
           & "    return true;" & LF;
      elsif Op = "ladder" then
         declare
            M    : constant Natural := Natural'Value (A (1));
            Skip : constant String := (if A (2) = "ws" then "        skip_ws(p);" & LF else "");
            R    : Unbounded_String :=
              To_Unbounded_String ("    /* a ladder of " & A (1) & " level" & (if M = 1 then "" else "s")
                & ": one look past the first operand */" & LF & "    if (p->quiet) {" & LF & Skip
                & "        if (!" & A (6) & ") " & A (5) & LF & Skip
                & "        if (p->pos >= p->len) return true;" & LF
                & "        { unsigned b_ = (unsigned char)p->text[p->pos];" & LF
                & "          if (b_ >= 128 || !(((b_ < 64 ? 0x" & A (3) & "ULL : 0x" & A (4)
                & "ULL) >> (b_ & 63)) & 1ULL)) return true; }" & LF);
         begin
            for L of N.Kids loop
               Append (R, Skip & "        if (!" & To_String (L.Atoms (1).Text) & ") " & A (5) & LF);
            end loop;
            Append (R, "        return true;" & LF & "    }" & LF);
            return To_String (R);
         end;
      elsif Op = "scan-keep" then
         return A (1) & "{ size_t n_ = " & A (2) & "(p->text, p->pos, p->len);"
           & (if A (5) = "empty-ok" then "" else " if (!n_) { fail(p, """ & A (3) & """, 0, p->text + p->pos, 0); " & A (4) & " }")
           & (if A (6) = "" then "" else " " & A (6) & " = hbnf_mkstr (p->text + p->pos, n_);")
           & " p->pos += n_; }" & LF;
      elsif Op = "call-plain" then
         return A (1) & "if (!" & A (2) & ") { " & A (3) & " }" & LF;
      elsif Op = "byte-range" then
         return A (1) & "if (p->pos >= p->len || (unsigned char)p->text[p->pos] < " & A (2)
           & " || (unsigned char)p->text[p->pos] > " & A (3) & ") { fail(p, ""a character in the range"", 0, "
           & "p->text + p->pos, 0); " & A (4) & " } p->pos++;" & LF;
      elsif Op = "emit-code" then
         return A (1) & "{" & LF & A (1) & "    " & A (2) & LF & A (1) & "}" & LF;
      elsif Op = "repeat-open" then
         return A (1) & "{ size_t cnt" & A (2) & " = 0;" & LF
           & A (1) & "  for (;;) {" & LF
           & A (1) & "    size_t sv" & A (2) & " = p->pos;  " & A (3) & LF
           & (if A (4) /= "" then A (1) & "    if (cnt" & A (2) & " >= " & A (4) & ") break;" & LF else "");
      elsif Op = "repeat-guard" then
         return (if A (3) = "ws" then A (1) & "    skip_ws(p);" & LF else "")
           & A (1) & "    { static const unsigned char gt_" & A (2) & "[256] = {" & A (4)
           & "}; if (p->pos >= p->len || !gt_" & A (2) & "[(unsigned char)p->text[p->pos]]) { p->pos = sv"
           & A (2) & "; break; } }" & LF;
      elsif Op = "repeat-close" then
         return A (1) & "    cnt" & A (2) & "++;" & LF
           & A (1) & "    if (p->pos == sv" & A (2) & ") break;" & LF
           & A (1) & "  }" & LF
           & (if A (3) /= "" then A (1) & "  if (cnt" & A (2) & " < " & A (3) & ") { " & A (4) & " }" & LF else "")
           & A (1) & "}" & LF;
      elsif Op = "declare-init" then
         return A (1) & "size_t " & A (2) & " = p->pos;" & LF;
      elsif Op = "scope-open" then
         return A (1) & "hbnf_mark_t " & A (2) & " = hbnf_mark();" & LF;
      elsif Op = "v-start" then
         return "    size_t start_ = p->pos;" & LF;
      elsif Op = "v-end" then
         return "    return true;" & LF;
      elsif Op = "v-local" then
         return "    " & A (1) & " " & A (2) & ";" & (if A (3) = "clear" then "  memset(&" & A (2) & ", 0, sizeof " & A (2) & ");" else "") & LF;
      elsif Op = "v-open" then
         return A (1) & "{ size_t as" & A (2) & " = p->pos;  " & A (3) & LF;
      elsif Op = "v-close" then
         return A (1) & "  done" & A (2) & ": ;" & LF & A (1) & "}" & LF;
      elsif Op = "v-switch" then
         declare
            I : constant String := A (1);
            R : Unbounded_String := To_Unbounded_String ((if A (4) = "ws" then I & "  skip_ws(p);" & LF else "")
              & I & "  switch (p->pos < p->len ? (unsigned char)p->text[p->pos] : 256) {" & LF);
         begin
            for C of N.Kids loop
               Append (R, I & "  case " & To_String (C.Atoms (1).Text) & ": goto br" & A (2) & "_" & To_String (C.Atoms (2).Text) & ";" & LF);
            end loop;
            Append (R, I & "  default: " & A (3) & LF & I & "  }" & LF);
            return To_String (R);
         end;
      elsif Op = "v-block-open" then
         return A (1) & "{" & LF;
      elsif Op = "v-block-close" then
         return A (1) & "}" & LF;
      elsif Op = "v-goto-done" then
         return A (1) & "  goto done" & A (2) & ";" & LF;
      elsif Op = "v-run-save" then
         return A (1) & "  size_t " & A (2) & " = p->pos;  " & A (3) & LF;
      elsif Op = "v-run-back" then
         return A (1) & "  " & A (2) & ": p->pos = " & A (3) & "; " & A (4) & LF;
      elsif Op = "v-label" then
         return A (1) & "  " & A (2) & ": " & (if A (3) = "" then ";" else A (3)) & LF;
      elsif Op = "s-decode" then
         return A (1) & "{ uint32_t c; size_t n = hbnf_decode_utf8(s, pos + off, len, &c); if (!n || !" & A (2) & ") " & A (3)
           & "; off += n; }" & LF;
      elsif Op = "s-byte" then
         return A (1) & "if (pos + off >= len) " & A (3) & ";" & LF
           & A (1) & "{ unsigned char b = (unsigned char)s[pos + off];" & LF
           & A (1) & "  if (!" & A (2) & ") " & A (3) & "; }" & LF
           & A (1) & "off++;" & LF;
      elsif Op = "s-class-repeat" then
         declare
            I     : constant String := A (1);
            Cnt   : constant Boolean := A (3) = "cnt";
            Max   : constant String := A (4);
            R     : Unbounded_String :=
              To_Unbounded_String (I & "{ static const unsigned char tb[128] = {" & A (2) & "};" & (if Cnt then " size_t cnt = 0;" else "") & LF
                & I & (if Max = "0" then "    for (;;) {" else "    while (cnt < " & Max & ") {") & LF);
         begin
            if A (5) /= "" then
               Append (R, "#if defined(__SSE2__)" & LF
                 & I & "        while (pos + off + 16 <= len) {" & LF
                 & I & "            __m128i v = _mm_loadu_si128((const __m128i *)(s + pos + off));" & LF
                 & I & "            unsigned mk = (unsigned)_mm_movemask_epi8(v" & A (5) & ");" & LF
                 & I & "            if (mk) { unsigned k = (unsigned)__builtin_ctz(mk); off += k;" & (if Cnt then " cnt += k;" else "") & " break; }" & LF
                 & I & "            off += 16;" & (if Cnt then " cnt += 16;" else "") & LF
                 & I & "        }" & LF
                 & "#endif" & LF);
            end if;
            Append (R, I & "        unsigned char b;" & LF
              & I & "        if (pos + off >= len) break;" & LF
              & I & "        b = (unsigned char)s[pos + off];" & LF
              & I & "        if (b < 0x80) { if (!tb[b]) break; off++; }" & LF
              & I & "        else { uint32_t c; size_t n = hbnf_decode_utf8(s, pos + off, len, &c); if (!n || !(" & A (6) & ")) break; off += n; }" & LF
              & (if Cnt then I & "        cnt++;" & LF else "")
              & I & "    }" & LF
              & (if A (7) /= "" then I & "    if (cnt < " & A (7) & ") " & A (8) & ";" & LF else "")
              & I & "}" & LF);
            return To_String (R);
         end;
      elsif Op = "s-repeat-bytes" then
         declare
            I   : constant String := A (1);
            Cnt : constant Boolean := A (2) = "cnt";
         begin
            return I & "{" & (if Cnt then " size_t cnt = 0;" else "") & LF
              & I & (if A (3) = "0" then "    for (;;) {" else "    while (cnt < " & A (3) & ") {") & LF
              & I & "        if (pos + off >= len) break;" & LF
              & I & "        { unsigned char b = (unsigned char)s[pos + off];" & LF
              & I & "          if (!(" & A (4) & ")) break; }" & LF
              & I & "        off++;" & (if Cnt then " cnt++;" else "") & LF
              & I & "    }" & LF
              & (if A (5) /= "" then I & "    if (cnt < " & A (5) & ") " & A (6) & ";" & LF else "")
              & I & "}" & LF;
         end;
      elsif Op = "s-repeat-dnf" then
         declare
            I   : constant String := A (1);
            Cnt : constant Boolean := A (2) = "cnt";
            R   : Unbounded_String :=
              To_Unbounded_String (I & "{" & (if Cnt then " size_t cnt = 0;" else "") & LF
                & I & (if A (3) = "0" then "    for (;;) {" else "    while (cnt < " & A (3) & ") {") & LF
                & I & "        size_t br = 0;" & LF);
         begin
            for B of N.Kids loop
               Append (R, I & "        { size_t o = 0; int ok = 1;" & LF);
               for P of B.Kids loop
                  Append (R, I & "          if (ok) { uint32_t c; size_t n = hbnf_decode_utf8(s, pos + off + o, len, &c); if (!n || !"
                    & To_String (P.Atoms (1).Text) & ") ok = 0; else o += n; }" & LF);
               end loop;
               Append (R, I & "          if (ok && o > br) br = o; }" & LF);
            end loop;
            Append (R, I & "        if (br == 0) break;" & LF
              & I & "        off += br;" & (if Cnt then " cnt++;" else "") & LF
              & I & "    }" & LF
              & (if A (4) /= "" then I & "    if (cnt < " & A (4) & ") " & A (5) & ";" & LF else "")
              & I & "}" & LF);
            return To_String (R);
         end;
      elsif Op = "s-look" then
         return A (1) & "if (" & A (2) & "look_" & A (3) & "(s, pos + off, len)) " & A (4) & ";" & LF;
      elsif Op = "s-bol" then
         return A (1) & "if (!(pos + off == 0 || s[pos + off - 1] == '\n')) " & A (2) & ";" & LF;
      elsif Op = "s-eol" then
         return A (1) & "if (!(pos + off >= len || s[pos + off] == '\n' || s[pos + off] == '\r')) " & A (2) & ";" & LF;
      elsif Op = "s-col" then
         return A (1) & "{ size_t b_ = pos + off; long c_ = 0; "
           & "while (b_ > 0 && s[b_ - 1] != '\n' && s[b_ - 1] != '\r') { b_--; if ((s[b_] & 0xC0) != 0x80) c_++; } "
           & "if (!(" & A (2) & ")) " & A (3) & "; }" & LF;
      elsif Op = "s-loop" then
         declare
            I    : constant String := A (1);
            Cnt  : constant Boolean := A (2) = "cnt";
            Fast : constant Boolean := A (7) = "fast";
            R    : Unbounded_String :=
              To_Unbounded_String (I & "{" & (if Cnt then " size_t cnt = 0;" else "") & LF
                & I & (if A (3) = "0" then "    for (;;) {" else "    while (cnt < " & A (3) & ") {") & LF);
         begin
            if Fast then
               if A (8) /= "" then
                  Append (R, "#if defined(__SSE2__)" & LF
                    & I & "        while (pos + off + 16 <= len) {" & LF
                    & I & "            __m128i v = _mm_loadu_si128((const __m128i *)(s + pos + off));" & LF
                    & I & "            unsigned mk = (unsigned)_mm_movemask_epi8(v" & A (8) & ");" & LF
                    & I & "            if (mk) { unsigned k = (unsigned)__builtin_ctz(mk); off += k;" & (if Cnt then " cnt += k;" else "") & " break; }" & LF
                    & I & "            off += 16;" & (if Cnt then " cnt += 16;" else "") & LF
                    & I & "        }" & LF
                    & "#endif" & LF);
               end if;
               Append (R, I & "        while (pos + off < len && (unsigned char)s[pos + off] < 0x80 && rt_" & A (6)
                 & "[(unsigned char)s[pos + off]]" & (if A (3) = "0" then "" else " && cnt < " & A (3))
                 & ") { off++;" & (if Cnt then " cnt++;" else "") & " }" & LF);
               if A (3) /= "0" then
                  Append (R, I & "        if (cnt >= " & A (3) & ") break;" & LF);
               end if;
            end if;
            Append (R, I & "        size_t n = loop_" & A (6) & "(s, pos + off, len);" & LF
              & I & "        if (!n) break;" & LF
              & I & "        off += n;" & (if Cnt then " cnt++;" else "") & LF
              & I & "    }" & LF
              & (if A (4) /= "" then I & "    if (cnt < " & A (4) & ") " & A (5) & ";" & LF else "")
              & I & "}" & LF);
            return To_String (R);
         end;
      elsif Op = "s-look-fn-open" then
         return "static int look_" & A (1) & "(const char *s, size_t pos, size_t len) {" & LF;
      elsif Op = "s-look-always" then
         return "    return 1;" & LF;
      elsif Op = "s-branch-open" then
         return "    do {" & LF & "        size_t off = 0;" & LF;
      elsif Op = "s-branch-close" then
         return "        return 1;" & LF & "    } while (0);" & LF;
      elsif Op = "s-look-fn-close" then
         return "    return 0;" & LF & "}" & LF & LF;
      elsif Op = "s-rt-table" then
         return "static const unsigned char rt_" & A (1) & "[128] = {" & A (2) & "};" & LF;
      elsif Op = "s-loop-fn-open" then
         return "static size_t loop_" & A (1) & "(const char *s, size_t pos, size_t len) {" & LF & "    size_t best = 0;" & LF;
      elsif Op = "s-loop-branch-close" then
         return "        if (off > best) best = off;" & LF & "    } while (0);" & LF;
      elsif Op = "s-loop-fn-close" then
         return "    return best;" & LF & "}" & LF & LF;
      elsif Op = "keywords" then
         declare
            R : Unbounded_String := To_Unbounded_String ("typedef enum { KWID_NONE = 0");
         begin
            for K of N.Kids.First_Element.Atoms loop
               Append (R, ", " & To_String (K.Text));
            end loop;
            Append (R, " } kwid_t;" & LF & LF
              & "static kwid_t __attribute__((unused)) kw_lookup(const char *s, size_t len) {" & LF
              & "    (void)s;   /* unused when no keyword is case-sensitive */" & LF);
            for K of N.Kids loop
               if To_String (K.Op) = "nocase" then
                  Append (R, "    if (len == " & To_String (K.Atoms (1).Text) & " && strncasecmp(s, """ & C_Escape (To_String (K.Atoms (2).Text))
                    & """, " & To_String (K.Atoms (1).Text) & ") == 0) return " & To_String (K.Atoms (3).Text) & ";   /* %i */" & LF);
               end if;
            end loop;
            Append (R, "    switch (len) {" & LF);
            for K of N.Kids loop
               if To_String (K.Op) = "length" then
                  declare
                     L : constant String := To_String (K.Atoms (1).Text);
                  begin
                     Append (R, "    case " & L & ":" & LF & "        switch (s[0]) {" & LF);
                     for F of K.Kids loop
                        Append (R, "        case '" & To_String (F.Atoms (1).Text) & "':" & LF);
                        for W of F.Kids loop
                           Append (R, "            if (memcmp(s, """ & C_Escape (To_String (W.Atoms (1).Text)) & """, " & L
                             & ") == 0) return " & To_String (W.Atoms (2).Text) & ";" & LF);
                        end loop;
                        Append (R, "            break;" & LF);
                     end loop;
                     Append (R, "        }" & LF & "        break;" & LF);
                  end;
               end if;
            end loop;
            Append (R, "    }" & LF & "    return KWID_NONE;" & LF & "}" & LF);
            return To_String (R);
         end;
      elsif Op = "type-comment" then
         return "/* " & A (1) & " */" & LF;
      elsif Op = "type-scalar" then
         declare
            V : HBNF_Template.Context := HBNF_Template.View;
         begin
            HBNF_Template.Put (V, "type", A (1));
            HBNF_Template.Put (V, "name", A (2));
            return HBNF_Template.Render_File ("c_scalar", V) & LF;
         end;
      elsif Op = "type-enum" then
         declare
            Items : Unbounded_String;
            Cnt   : constant Natural := Natural (N.Kids.Length);
            K     : Natural := 0;
         begin
            if A (2) /= "" then
               declare
                  V : HBNF_Template.Context := HBNF_Template.View;
               begin
                  HBNF_Template.Put (V, "ident", A (2));
                  HBNF_Template.Put (V, "suffix", A (3));
                  Append (Items, HBNF_Template.Render_File ("c_enum_base", V) & LF);
               end;
            end if;
            for It of N.Kids loop
               K := K + 1;
               declare
                  V : HBNF_Template.Context := HBNF_Template.View;
               begin
                  HBNF_Template.Put (V, "ident", To_String (It.Atoms (1).Text));
                  HBNF_Template.Put (V, "lit", To_String (It.Atoms (2).Text));
                  HBNF_Template.Put (V, "init", To_String (It.Atoms (3).Text));
                  Append (Items, HBNF_Template.Render_File ((if K < Cnt then "c_enum_item" else "c_enum_item_last"), V) & LF);
               end;
            end loop;
            declare
               V : HBNF_Template.Context := HBNF_Template.View;
            begin
               HBNF_Template.Put (V, "name", A (1));
               HBNF_Template.Put (V, "items", To_String (Items));
               return HBNF_Template.Render_File ("c_enum", V) & LF;
            end;
         end;
      elsif Op = "type-struct" then
         declare
            function Part (P : Node_Access) return String is
               R : Unbounded_String;
            begin
               for D of P.Kids loop
                  declare
                     Dop : constant String := To_String (D.Op);
                     function B (K : Positive) return String is (To_String (D.Atoms (K).Text));
                     V : HBNF_Template.Context := HBNF_Template.View;
                  begin
                     if Dop = "decl-idref" then
                        Append (R, HBNF_Template.Get ("c_idref") & LF);
                     elsif Dop = "decl-kind" then
                        HBNF_Template.Put (V, "kind", B (1));
                        Append (R, HBNF_Template.Render_File ("c_kind", V) & LF);
                     elsif Dop = "decl-alt-ast" then
                        Append (R, "    unsigned short _alt;   /* the alternative taken (--ast) */" & LF);
                     elsif Dop = "decl-alt-choice" then
                        Append (R, "    unsigned short _alt;   /* the alternative taken, from 1: the member of the union that is set */" & LF);
                     elsif Dop = "decl-alt-overlay" then
                        Append (R, "    unsigned short _alt;   /* the alternative taken, from 1: only its fields are set,"
                          & " and fields of different alternatives share space */" & LF);
                     elsif Dop = "decl-span" then
                        Append (R, "    size_t _pos, _end;   /* where in the text (--spans) */" & LF);
                     elsif Dop = "decl-up" then
                        Append (R, "    const void *_up;   /* the node that holds this one (--parents; node_link) */" & LF
                          & "    unsigned short _upk;   /* and its rule */" & LF);
                     elsif Dop = "decl-entry" then
                        HBNF_Template.Put (V, "entry", B (1));
                        Append (R, HBNF_Template.Render_File ("c_entry", V) & LF);
                     elsif Dop = "decl-value" then
                        Append (R, HBNF_Template.Get ("c_value") & LF);
                     elsif Dop = "decl-line" then
                        Append (R, HBNF_Template.Get ("c_line") & LF);
                     elsif Dop = "field" then
                        HBNF_Template.Put (V, "type", B (2));
                        HBNF_Template.Put (V, "field", B (3));
                        Append (R, HBNF_Template.Render_File (B (1), V) & LF);
                     elsif Dop = "union-open" then
                        Append (R, "    union {" & LF);
                     elsif Dop = "union-close" then
                        Append (R, "    };" & LF);
                     else
                        raise Program_Error with "HBNF_IR.C.Lower: a declaration it does not know: " & Dop;
                     end if;
                  end;
               end loop;
               return To_String (R);
            end Part;
            V : HBNF_Template.Context := HBNF_Template.View;
            Kids : Node_Vectors.Vector renames N.Kids;
         begin
            HBNF_Template.Put (V, "name", A (1));
            HBNF_Template.Put (V, "pre", Part (Kids (Kids.First_Index)));
            HBNF_Template.Put (V, "items", Part (Kids (Kids.First_Index + 1)));
            HBNF_Template.Put (V, "post", Part (Kids (Kids.First_Index + 2)));
            return HBNF_Template.Render_File ("c_struct", V) & LF;
         end;
      elsif Op = "section" then
         return "/* ---- " & A (1) & " ---- */" & LF;
      elsif Op = "fn-open" then
         return A (1) & " {" & LF;
      elsif Op = "fn-close" then
         return "}" & LF;
      elsif Op = "decl-fn" then
         return A (1) & ";" & LF;
      elsif Op = "guard-null" then
         return "    if (!n) return;" & LF;
      elsif Op = "stmt" then
         return A (1) & A (2) & LF;
      elsif Op = "switch-alt" then
         return "    switch (n->_alt) {" & LF;
      elsif Op = "case" then
         return "    case " & A (1) & ":" & LF;
      elsif Op = "break" then
         return A (1) & "break;" & LF;
      elsif Op = "switch-end" then
         return "    default: break;" & LF & "    }" & LF;
      elsif Op = "blank" then
         return (1 => LF);
      elsif Op = "node-kinds" then
         declare
            R : Unbounded_String := To_Unbounded_String ("typedef enum {");
            First : Boolean := True;
         begin
            for K of N.Kids loop
               if not First then
                  Append (R, ",");
               end if;
               Append (R, LF & "    " & To_String (K.Atoms (1).Text));
               First := False;
            end loop;
            if First then
               --  No tree nodes (an all-scalar schema): a sentinel, as an empty enum is not C.
               Append (R, "    NODE_NONE");
            end if;
            return To_String (R) & LF & "} node_kind_t;" & LF & LF;
         end;
      elsif Op = "walk-typedefs" then
         return "typedef void (*visit_fn)(const void *node, node_kind_t kind, void *ctx);" & LF
           & "typedef void (*map_fn)(void *node, node_kind_t kind, void *ctx);" & LF & LF;
      elsif Op = "switch-at" then
         return A (1) & "switch (n->_alt) {" & LF;
      elsif Op = "case-at" then
         return A (1) & "case " & A (2) & ":" & LF;
      elsif Op = "switch-end-at" then
         return A (1) & "default: break;" & LF & A (1) & "}" & LF;
      elsif Op = "free-child" then
         return A (1) & "free_" & A (2) & A (3) & LF;
      elsif Op = "null-field" then
         return A (1) & "n->" & A (2) & " = NULL;" & LF;
      elsif Op = "call-rule" then
         declare
            V : HBNF_Template.Context := HBNF_Template.View;
         begin
            HBNF_Template.Put (V, "ind", A (2));
            HBNF_Template.Put (V, "call", A (3));
            HBNF_Template.Put (V, "acc", A (4));
            HBNF_Template.Put (V, "field", A (5));
            HBNF_Template.Put (V, "fail", A (6));
            return HBNF_Template.Render_File (A (1), V) & LF;
         end;
      elsif Op = "call-scratch" then
         return A (1) & "{ " & A (2) & " h_; memset(&h_, 0, sizeof h_); if (!" & A (3) & ") { " & A (4) & " } }" & LF;
      elsif Op = "fork" then
         declare
            Ind  : constant String := A (1);
            Fid  : constant String := A (2);
            Af   : constant String := A (4);
            Ctx  : Boolean := False;
         begin
            for K in 8 .. Natural (N.Atoms.Length) loop
               if A (K) = "ctx" then
                  Ctx := True;
               end if;
            end loop;
            return Ind & "{ size_t fk" & Fid & " = 0, fu" & Fid & " = 0, fsv" & Fid & " = p->pos;"
              & (if Ctx then "  hbnf_mark_t fm" & Fid & " = hbnf_mark();" else "") & LF
              & "fork" & Fid & ":" & LF
              & Ind & "  p->pos = fsv" & Fid & ";  hbnf_fork_start = fk" & Fid & ";" & LF
              & Ind & "  if (!parse_rule_" & A (3) & "(p, &" & Af & ")) { " & A (5) & " }" & LF
              & Ind & "  fu" & Fid & " = hbnf_fork_used;" & LF
              & Lower (N.Kids.First_Element.Kids.First_Element)
              & Ind & "  goto fkd" & Fid & ";" & LF
              & "fkf" & Fid & ":" & LF
              & Ind & "  free_" & A (6) & "(&" & Af & ");  memset(&" & Af & ", 0, sizeof " & Af & ");" & LF
              & A (7)
              & (if Ctx then Ind & "  hbnf_reset (&fm" & Fid & ");" & LF else "")
              & Ind & "  fk" & Fid & " = fu" & Fid & ";  goto fork" & Fid & ";" & LF
              & "fkd" & Fid & ": ;" & LF
              & Ind & "}" & LF;
         end;
      elsif Op = "scan-skip" then
         return A (1) & "{ size_t n_ = " & A (2) & "(p->text, p->pos, p->len);"
           & (if A (5) = "empty-ok" then "" else " if (!n_) { fail(p, """ & A (3) & """, 0, p->text + p->pos, 0); " & A (4) & " }")
           & " p->pos += n_; }" & LF;
      end if;
      raise Program_Error with "HBNF_IR.C.Lower: an element operation it does not know: " & Op;
   end Lower_Element;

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
      elsif Op in "skip-ws" | "expect" | "read-scalar" | "scan-skip" | "call-rule" | "call-scratch" | "fork"
        | "ctx-change" | "fact-put" | "fact-inc" | "fact-test" | "grammar-push" | "grammar-named" | "ctx-test" | "in-words" | "intersect" | "inside" | "bind-field" | "bind-code"
        | "scope-enter" | "scope-mark" | "scope-import" | "keep-span" | "keep-frame" | "guard" | "spaces" | "bol"
        | "grammar-is" | "eol" | "col-test" | "col" | "num" | "val-test" | "where" | "scope-leave"
        | "exit-scope" | "reread" | "tree" | "same-up-open" | "same-up-close" | "same-front" | "same-text" | "pick-repeat" | "any-order" | "lookahead"
        | "declare-span" | "declare-start" | "declare-before" | "set-after" | "restore"
        | "alt-reset" | "alt-mark" | "alt-hoist" | "alt-resume" | "alt-dispatch"
        | "alt-tag" | "alt-kind" | "alt-goto" | "alt-label" | "alt-void" | "run-declare" | "run-save" | "run-back" | "alt-guard"
        | "alt-first-wins" | "alt-fork-used"
        | "num-defer" | "num-convert" | "rule-open" | "rule-fail" | "rule-ok" | "rule-ok-tail" | "rule-return" | "ladder" | "scan-keep" | "call-plain" | "byte-range" | "emit-code"
        | "repeat-open" | "repeat-guard" | "repeat-close" | "scope-open" | "declare-init"
        | "v-start" | "v-end" | "v-local" | "v-open" | "v-close" | "v-switch" | "v-block-open" | "v-block-close" | "v-goto-done"
        | "v-run-save" | "v-run-back" | "v-label"
        | "s-decode" | "s-byte" | "s-class-repeat" | "s-repeat-bytes" | "s-repeat-dnf" | "s-look" | "s-bol" | "s-eol" | "s-col"
        | "s-loop" | "s-look-fn-open" | "s-look-always" | "s-branch-open" | "s-branch-close" | "s-look-fn-close"
        | "s-rt-table" | "s-loop-fn-open" | "s-loop-branch-close" | "s-loop-fn-close" | "keywords"
        | "type-comment" | "type-scalar" | "type-enum" | "type-struct"
        | "section" | "fn-open" | "fn-close" | "decl-fn" | "guard-null" | "stmt" | "switch-alt" | "case" | "break" | "switch-end"
        | "free-child" | "null-field" | "switch-at" | "case-at" | "switch-end-at" | "blank" | "node-kinds" | "walk-typedefs" then
         return Lower_Element (N);
      elsif Op = "list-rule" then
         return Lower_List_Rule (N);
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
