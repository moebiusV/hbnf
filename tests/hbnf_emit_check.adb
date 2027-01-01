pragma Ada_2022;

with Ada.Command_Line;
with Ada.Exceptions;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with HBNF_Compilable;
with HBNF_Grammar;
use type HBNF_Grammar.Element_Kind;
with HBNF_Ada;
with HBNF_C;
with HBNF_Rust;
with HBNF_Zig;
with HBNF_Template;

--  Check the parser and the four emitters against two schema files passed on
--  the command line.  Usage: hbnf_emit_check <server.hbnf> <hbnf_schema.hbnf>
--  The first is the small server example, which drives the C/Ada/Rust/Zig
--  emitters; the second is the hbnf config grammar (hbnf_schema.hbnf, the obconf
--  grammar), checked at the parse level here (its entry/block rules are mutually
--  recursive); the file's own header says it generates in any backend.
procedure Hbnf_Emit_Check is

   use Ada.Strings.Unbounded;

   Failures : Natural := 0;
   Checks   : Natural := 0;

   procedure Check (Name : String; Cond : Boolean) is
   begin
      Checks := Checks + 1;
      if Cond then
         Ada.Text_IO.Put_Line ("ok: " & Name);
      else
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Name);
      end if;
   end Check;

   function Has (Hay, Needle : String) return Boolean is
   begin
      if Needle'Length = 0 then
         return True;
      end if;
      for I in Hay'First .. Hay'Last - Needle'Length + 1 loop
         if Hay (I .. I + Needle'Length - 1) = Needle then
            return True;
         end if;
      end loop;
      return False;
   end Has;

   function Read_File (Path : String) return String is
      F   : Ada.Text_IO.File_Type;
      Buf : Unbounded_String;
   begin
      Ada.Text_IO.Open (F, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (F) loop
         Append (Buf, Ada.Text_IO.Get_Line (F));
         if not Ada.Text_IO.End_Of_File (F) then
            Append (Buf, ASCII.LF);
         end if;
      end loop;
      Ada.Text_IO.Close (F);
      return To_String (Buf);
   end Read_File;

   function Find_Rule
     (Rules : HBNF_Grammar.Rule_Vectors.Vector; Name : String) return Natural is
   begin
      for I in 1 .. Natural (Rules.Length) loop
         if To_String (Rules (I).Name) = Name then
            return I;
         end if;
      end loop;
      return 0;
   end Find_Rule;

   procedure Check_Server (Path : String) is
      Rules       : constant HBNF_Grammar.Rule_Vectors.Vector :=
        HBNF_Grammar.Parse (Read_File (Path));
      C_Text      : constant String := HBNF_C.Emit (Rules);
      Ada_Text    : constant String := HBNF_Ada.Emit (Rules, "Server_Schema");
      Rust_Text   : constant String := HBNF_Rust.Emit (Rules);
      Zig_Text    : constant String := HBNF_Zig.Emit (Rules);
      Parser_Text : constant String := HBNF_C.Emit_Parser (Rules);
      Ada_Parser  : constant String := HBNF_Ada.Emit_Parser (Rules, "Server_Schema");
      Rust_Parser : constant String := HBNF_Rust.Emit_Parser (Rules);
      Zig_Parser  : constant String := HBNF_Zig.Emit_Parser (Rules);
   begin
      --  Plus the four built-in lexical jets (word/int/str/ws).
      Check ("13 rules", Natural (Rules.Length) = 17);
      Check ("first rule server", To_String (Rules (1).Name) = "server");

      Check ("C enum", Has (C_Text, "DIRECTION_IN"));
      Check ("C struct", Has (C_Text, "typedef struct"));
      Check ("C scalar", Has (C_Text, "typedef const char * name_t;"));
      Check ("C comment", Has (C_Text, "/* host name"));

      Check ("C parser fn", Has (Parser_Text, "parse_rule_server"));
      Check ("C parser link", Has (Parser_Text, "hbnf_alloc(p->x, sizeof"));
      Check ("C parser expect", Has (Parser_Text, "expect_lit"));
      Check ("C parser err", Has (Parser_Text, "err_line"));
      Check ("C parser caret", Has (Parser_Text, "memset(pad"));

      Check ("Ada enum", Has (Ada_Text, "Direction_In"));
      Check ("Ada record", Has (Ada_Text, "type Server_Type is record"));
      Check ("Ada subtype",
             Has (Ada_Text, "subtype Port_Type is Unsigned_16"));
      Check ("Ada comment", Has (Ada_Text, "-- host name"));

      Check ("Ada parser fn", Has (Ada_Parser, "Parse_Server"));
      Check ("Ada parser except", Has (Ada_Parser, "Parse_Error"));
      Check ("Ada parser expect", Has (Ada_Parser, "Expect_Lit"));
      Check ("Ada parser caret", Has (Ada_Parser, "& ""^"""));

      Check ("Rust enum", Has (Rust_Text, "pub enum Direction"));
      Check ("Rust struct", Has (Rust_Text, "pub struct Server"));
      Check ("Rust scalar", Has (Rust_Text, "pub type Port = u16;"));
      Check ("Rust comment", Has (Rust_Text, "// host name"));

      Check ("Rust parser fn", Has (Rust_Parser, "parse_server"));
      Check ("Rust parser err", Has (Rust_Parser, "ParseError"));
      Check ("Rust parser expect", Has (Rust_Parser, "expect_lit"));
      Check ("Rust parser caret", Has (Rust_Parser, "{}^"));

      Check ("Zig enum", Has (Zig_Text, "const Direction = enum"));
      Check ("Zig struct", Has (Zig_Text, "const Server = struct"));
      Check ("Zig scalar", Has (Zig_Text, "const Port = u16;"));
      Check ("Zig comment", Has (Zig_Text, "// host name"));

      Check ("Zig parser fn", Has (Zig_Parser, "parse_server"));
      Check ("Zig parser err", Has (Zig_Parser, "ParseError"));
      Check ("Zig parser expect", Has (Zig_Parser, "expect_lit"));
      Check ("Zig parser caret", Has (Zig_Parser, "self.emit(""^"")"));
   end Check_Server;

   procedure Check_Hbnf (Path : String) is
      --  The schema includes grammars/obconf.hbnf for its leaves, so it is
      --  read as a file (an include is resolved against the file's own
      --  directory), not parsed from text.
      Rules : constant HBNF_Grammar.Rule_Vectors.Vector :=
        HBNF_Grammar.Parse_File (Path);
      I     : Natural;

      procedure Need (Name : String) is
      begin
         Check ("hbnf has rule " & Name, Find_Rule (Rules, Name) /= 0);
      end Need;
   begin
      Need ("config");
      Need ("entry");
      Need ("statement");
      Need ("block");
      Need ("qualifier");
      Need ("arg");
      Need ("percent");
      Need ("semicolon");

      --  The first rule is the root, as the backends read it.
      Check ("hbnf root is config",
             not Rules.Is_Empty
               and then To_String (Rules (1).Name) = "config");

      --  entry = block | statement : block first, so a block's "{" wins.
      I := Find_Rule (Rules, "entry");
      Check ("entry is block/statement",
             I /= 0 and then Natural (Rules (I).Pattern.Length) = 3
               and then Rules (I).Pattern (2).Kind = HBNF_Grammar.Alt
               and then To_String (Rules (I).Pattern (1).Name) = "block"
               and then To_String (Rules (I).Pattern (3).Name) = "statement");

      --  statement = word *arg (a statement ends where its line does).
      I := Find_Rule (Rules, "statement");
      Check ("statement is word *arg",
             I /= 0 and then Natural (Rules (I).Pattern.Length) = 2
               and then To_String (Rules (I).Pattern (1).Name) = "word"
               and then Rules (I).Pattern (2).Min = 0
               and then Rules (I).Pattern (2).Max = -1);

      --  ws is what a phrase rule skips between its elements.  It must not
      --  hold the newline, or `statement` could never stop at the end of its
      --  line: that is the whole reason the schema overrides obconf's `ws`.
      I := Find_Rule (Rules, "ws");
      Check ("ws is defined",
             I /= 0);
      if I /= 0 then
         declare
            No_LF : Boolean := True;
         begin
            for E of Rules (I).Pattern loop
               if E.Kind = HBNF_Grammar.Name
                 and then To_String (E.Name) = "LF"
               then
                  No_LF := False;
               end if;
            end loop;
            Check ("ws does not skip the newline", No_LF);
         end;
      end if;

      I := Find_Rule (Rules, "semicolon");
      Check ("semicolon is a literal ';'",
             I /= 0 and then Natural (Rules (I).Pattern.Length) = 1
               and then Rules (I).Pattern (1).Kind = HBNF_Grammar.Literal
               and then To_String (Rules (I).Pattern (1).Lit) = ";");
   end Check_Hbnf;

   procedure Check_Include is
      Rules : constant HBNF_Grammar.Rule_Vectors.Vector :=
        HBNF_Grammar.Parse_File ("tests/include/httpd.hbnf");
      I     : Natural;
   begin
      --  core.hbnf (listen, iface, port) + httpd.hbnf (listen override, tls,
      --  server, alias) merge to six distinct rules.
      Check ("include 6 rules", Natural (Rules.Length) = 10);

      --  listen comes from core but the daemon overrides it: five elements
      --  ("on" iface "port" port tls), not the core's four.
      I := Find_Rule (Rules, "listen");
      Check ("include overrides listen",
             I /= 0 and then Natural (Rules (I).Pattern.Length) = 5);

      --  iface/port are pulled in from core; tls/server/alias are local-only.
      Check ("include pulls iface", Find_Rule (Rules, "iface") /= 0);
      Check ("include pulls port", Find_Rule (Rules, "port") /= 0);
      Check ("include local tls", Find_Rule (Rules, "tls") /= 0);
      Check ("include local server", Find_Rule (Rules, "server") /= 0);
      Check ("include local alias", Find_Rule (Rules, "alias") /= 0);
   end Check_Include;

   --  Include once, a later `=` overrides, and the two kinds of directive
   --  (RFCPLAN.md decisions 3 to 5), on the files in tests/include/.
   procedure Check_Scoping is
      use HBNF_Grammar;

      --  The number of times Needle occurs in Hay.
      function Count (Hay, Needle : String) return Natural is
         N : Natural := 0;
      begin
         for I in Hay'First .. Hay'Last - Needle'Length + 1 loop
            if Hay (I .. I + Needle'Length - 1) = Needle then
               N := N + 1;
            end if;
         end loop;
         return N;
      end Count;

      --  True when Parse_File (Path) is refused with a message that
      --  contains Needle.
      function Refused (Path, Needle : String) return Boolean is
         R : Rule_Vectors.Vector;
      begin
         R := Parse_File (Path);
         return R.Is_Empty and then False;   --  accepted: not refused
      exception
         when E : Parse_Error =>
            Ada.Text_IO.Put_Line
              ("   (" & Ada.Exceptions.Exception_Message (E) & ")");
            return Has (Ada.Exceptions.Exception_Message (E), Needle);
      end Refused;
   begin
      declare
         Rules : constant Rule_Vectors.Vector :=
           Parse_File ("tests/include/once.hbnf");
         X, Y  : Natural;
      begin
         Check ("include once: four rules", Natural (Rules.Length) = 8);
         Check ("include once: one preamble",
                Count (Preamble ("C"), "/* once_a */") = 1);
         Check ("override: the root stays the root",
                To_String (Rules (1).Name) = "top");
         X := Find_Rule (Rules, "x");
         Check ("override in one file: the later x, in the first x's place",
                X = 2 and then Natural (Rules (X).Pattern.Length) = 2);
         Y := Find_Rule (Rules, "y");
         Check ("override across includes: the later file's y",
                Y /= 0 and then Natural (Rules (Y).Pattern.Length) = 2);
      end;
      Check ("an include after a rule is refused",
             Refused ("tests/include/late.hbnf", "after the first rule"));
      Check ("a whole-parser directive set twice alike is kept",
             Natural (Parse_File ("tests/include/prefix_same.hbnf").Length) = 6
             and then Type_Prefix = "b_");
      Check ("keyword lists merge",
             Natural (Keyword_Table.Length) = 3);
      Check ("a whole-parser directive set twice differently is refused",
             Refused ("tests/include/prefix_clash.hbnf", "`prefix`"));
      Check ("the refusal names the file",
             Refused ("tests/include/prefix_clash.hbnf",
                      "tests/include/prefix_clash.hbnf:"));
      declare
         Rules : constant Rule_Vectors.Vector :=
           Parse_File ("tests/include/lang_rust.hbnf");
      begin
         Check ("language is per file: the top file's",
                Natural (Rules.Length) = 6 and then Language = "Rust");
         Check ("language is per file: the Rust preamble",
                Has (Preamble ("Rust"), "// rust preamble")
                and then not Has (Preamble ("Rust"), "c preamble"));
         Check ("language is per file: the included C preamble",
                Has (Preamble ("C"), "/* c preamble */")
                and then not Has (Preamble ("C"), "rust"));
      end;
   end Check_Scoping;

   --  RFC 5234 forms the reader takes (RFCPLAN.md step 1), at the level
   --  of the rules it makes; tests/abnf.sh runs them through C.
   procedure Check_Abnf is
      use HBNF_Grammar;
      LF : constant Character := ASCII.LF;

      function Refused (Text, Needle : String) return Boolean is
         R : Rule_Vectors.Vector;
      begin
         R := Parse (Text);
         return R.Is_Empty and then False;   --  accepted: not refused
      exception
         when E : Parse_Error =>
            return Has (Error_Message (E), Needle);
      end Refused;
   begin
      declare
         R : constant Rule_Vectors.Vector := Parse ("crlf = 13 10" & LF);
      begin
         Check ("13 10 is two code points in sequence",
                Natural (R (1).Pattern.Length) = 2
                and then R (1).Pattern (1).Kind = Char_Range
                and then R (1).Pattern (1).Lo = 13
                and then R (1).Pattern (2).Lo = 10);
      end;
      declare
         R : constant Rule_Vectors.Vector :=
           Parse ("d = *2x" & LF & "x = 0x30..0x39" & LF);
      begin
         Check ("*2x is zero to two",
                R (1).Pattern (1).Min = 0 and then R (1).Pattern (1).Max = 2);
      end;
      declare
         R : constant Rule_Vectors.Vector :=
           Parse ("r = a ; a comment inside the rule" & LF
                  & "    b" & LF & "a = 0x41" & LF & "b = 0x42" & LF);
      begin
         Check ("an indented line goes on with the rule",
                Natural (R.Length) = 7
                and then Natural (R (1).Pattern.Length) = 2);
      end;
      declare
         R : constant Rule_Vectors.Vector :=
           Parse ("r = 1*( a" & LF & "  / b )" & LF
                  & "a = 0x41" & LF & "b = 0x42" & LF);
      begin
         Check ("a group across lines, joined by /",
                Natural (R (1).Pattern (1).Items.Length) = 3
                and then R (1).Pattern (1).Items (2).Kind = Alt
                and then R (1).Pattern (1).Items (2).Union);
      end;
      declare
         R : constant Rule_Vectors.Vector :=
           Parse ("r = a" & LF & "a = 0x41" & LF & "a =/ 0x42" & LF);
      begin
         Check ("=/ adds an alternative in the rule's place",
                Natural (R.Length) = 6
                and then To_String (R (2).Name) = "a"
                and then Natural (R (2).Pattern.Length) = 3
                and then R (2).Pattern (2).Union);
      end;
      declare
         R : constant Rule_Vectors.Vector :=
           Parse ("sensitivity string %i" & LF
                  & "r = ""a"" s""b"" i""c""" & LF);
      begin
         Check ("sensitivity string %i: a bare literal ignores case",
                R (1).Pattern (1).No_Case
                and then not R (1).Pattern (2).No_Case
                and then R (1).Pattern (3).No_Case);
      end;
      declare
         R : constant Rule_Vectors.Vector :=
           Parse ("sensitivity rule-name %i" & LF
                  & "r = digit" & LF & "DIGIT = 0x30..0x39" & LF);
      begin
         Check ("sensitivity rule-name %i: digit finds DIGIT",
                To_String (R (1).Pattern (1).Name) = "DIGIT");
      end;
      Check ("a <prose-val> the parser uses is reported with its line",
             Refused ("r = x <to be written>" & LF & "x = 0x41" & LF,
                      "1:7: not written yet, in `r`: <to be written>")
             and then Refused ("r = x <to be written>" & LF & "x = 0x41" & LF,
                               "  r = x <to be written>" & LF & "        ^"));
      Check ("an unused <prose-val> is not",
             not Refused ("r = x" & LF & "x = 0x41" & LF & "y = <later>" & LF,
                          "not written yet"));
      Check ("/ between phrases that match the same text is first match wins",
             not Refused ("r = x / y" & LF & "x = ""a"" ""b""" & LF
                          & "y = 1*( ""a"" / ""b"" )" & LF,
                          "ABNF's union"));
      Check ("=/ with no = before it is refused",
             Refused ("r =/ ""a""" & LF, "which no `=` before it defines"));
      declare
         R : constant Rule_Vectors.Vector :=
           Parse ("r = w ',' w" & LF & "w = word" & LF
                  & "ne = '!' '='" & LF);
      begin
         Check ("',' in a rule of words is the literal "",""",
                R (1).Pattern (2).Kind = Literal
                and then To_String (R (1).Pattern (2).Lit) = ",");
         Check ("'!' in a character rule stays a code point",
                R (3).Pattern (1).Kind = Char_Range);
      end;
      Check ("a range in a rule of words is a rule of its own",
             not Refused ("r = w 0x30..0x39" & LF & "w = word" & LF,
                          "is in a rule that is not a character rule"));
      Check ("names that differ only in case are refused",
             Refused ("r = a A" & LF & "a = 0x41" & LF & "A = 0x42" & LF,
                      "differ only in case"));
   end Check_Abnf;

   --  Step 2: what the backends do not take inside a sequence becomes a
   --  rule of its own (HBNF_Grammar.Lift).
   procedure Check_Lift is
      use HBNF_Grammar;
      LF : constant Character := ASCII.LF;
      R  : constant Rule_Vectors.Vector :=
        Lift (Parse ("x = a [ b c ] d *( ',' e ) ( f | g ) ( a b )" & LF
                     & "x_2 = word" & LF
                     & "xs = xs ',' [ ""q"" ] e | e" & LF
                     & "a = word" & LF & "b = word" & LF & "c = word" & LF
                     & "d = word" & LF & "e = word" & LF & "f = ""f""" & LF
                     & "g = ""g""" & LF));

      function Named (N : String) return Natural is
        (Find_Rule (R, N));

      function Ref (V : Element_Vectors.Vector; I : Positive; N : String)
        return Boolean is
        (Natural (V.Length) >= I and then V (I).Kind = Name
         and then To_String (V (I).Name) = N
         and then V (I).Min = 1 and then V (I).Max = 1);
   begin
      Check ("lift: x reads a x_1 d x_3 x_4 a_2 b",
             Natural (R (1).Pattern.Length) = 7
             and then Ref (R (1).Pattern, 2, "x_1")
             and then Ref (R (1).Pattern, 4, "x_3")
             and then Ref (R (1).Pattern, 5, "x_4")
             and then Ref (R (1).Pattern, 6, "a_2")
             and then Ref (R (1).Pattern, 7, "b"));
      --  `a` is named twice in one alternative (the spliced `( a b )` is the
      --  second), so the later one becomes an alias rule: the field is `a_2`
      --  and its type is still a's.
      Check ("lift: the second `a` is an alias rule a_2 = a",
             Named ("a_2") /= 0
             and then Natural (R (Named ("a_2")).Pattern.Length) = 1
             and then R (Named ("a_2")).Pattern (1).Kind = Name
             and then To_String (R (Named ("a_2")).Pattern (1).Name) = "a");
      Check ("lift: x_1 is the optional [ b c ]",
             Named ("x_1") /= 0
             and then R (Named ("x_1")).Pattern (1).Kind = Group
             and then R (Named ("x_1")).Pattern (1).Min = 0
             and then R (Named ("x_1")).Pattern (1).Max = 1);
      Check ("lift: x_2 is the user's rule; the repetition is x_3",
             Named ("x_3") /= 0
             and then R (Named ("x_3")).Pattern (1).Max = -1
             and then R (Named ("x_2")).Pattern (1).Kind = Name);
      Check ("lift: x_4 is the alternation f | g",
             Named ("x_4") /= 0
             and then Natural (R (Named ("x_4")).Pattern.Length) = 3
             and then R (Named ("x_4")).Pattern (2).Kind = Alt);
      Check ("lift: a left-recursive list keeps its bases and tails",
             R (Named ("xs")).Left_Bases = 1
             and then Named ("xs_1") /= 0
             and then R (Named ("xs_1")).Pattern (1).Min = 0);
   end Check_Lift;

   --  Left recursion, which the reader turns into a list: the rule's
   --  shape, and the generic matcher reading a base and then its tails.
   --  Left recursion is rewritten into a loop by the reader: a list with one
   --  base.  That the generated parsers then accept `a,b,c` and refuse `,a` is
   --  tests/portable.sh's (all four backends), and that a repeated rule that
   --  can match nothing still terminates is tests/schema.sh's.
   procedure Check_Left_Recursion is
      Rules : constant HBNF_Grammar.Rule_Vectors.Vector :=
        HBNF_Grammar.Parse
          ("hosts = hosts "","" host | host" & ASCII.LF
           & "host = atom" & ASCII.LF);
   begin
      Check ("left recursion: a list with one base",
             Natural (Rules (1).Pattern.Length) = 1
             and then Rules (1).Left_Bases = 1
             and then Rules (1).Pattern (1).Min = 1
             and then Rules (1).Pattern (1).Max = -1);
   end Check_Left_Recursion;

   --  Whether what a repetition repeats can match nothing.  A loop over such
   --  a body must stop when an iteration does not advance, or it never ends
   --  (RFCPLAN decision 9); the backends ask this to decide, and
   --  tests/schema.sh runs the parsers it makes.
   procedure Check_Nullable_Repetition is
      LF : constant Character := ASCII.LF;

      --  The repeated element of the first rule of Text.
      function Body_Nullable (Text : String) return Boolean is
         Rules : constant HBNF_Grammar.Rule_Vectors.Vector :=
           HBNF_Grammar.Parse (Text);
      begin
         return HBNF_Compilable.Repeated_Body_Nullable
           (Rules, Rules (1).Pattern (1));
      end Body_Nullable;
   begin
      Check ("nullable body: a rule that is one optional",
             Body_Nullable ("x = *empty" & LF & "empty = [ ""a"" ]" & LF));
      Check ("nullable body: under a minimum of one",
             Body_Nullable ("x = 1*empty" & LF & "empty = [ ""a"" ]" & LF));
      Check ("nullable body: a group of one optional",
             Body_Nullable ("x = *( [ ""a"" ] )" & LF));
      Check ("nullable body: an alternation with an empty branch",
             Body_Nullable ("x = *( ""a"" | [ ""b"" ] )" & LF));
      Check ("nullable body: a rule with a nullable branch",
             Body_Nullable ("x = *a" & LF & "a = ""a"" | empty" & LF
                            & "empty = [ ""b"" ]" & LF));
      Check ("nullable body: through a chain of rules",
             Body_Nullable ("x = *a" & LF & "a = b" & LF & "b = *c" & LF
                            & "c = ""c""" & LF));
      Check ("solid body: a literal",
             not Body_Nullable ("x = *item" & LF & "item = ""a""" & LF));
      Check ("solid body: a group of two literals",
             not Body_Nullable ("x = *( ""a"" ""b"" )" & LF));
      Check ("solid body: a character class",
             not Body_Nullable ("x = *d" & LF & "d = 0x30..0x39" & LF));
   end Check_Nullable_Repetition;

   --  The Mustache renderer (HBNF_Template, RFCPLAN.md step 3b): the raw
   --  interpolation hbnf's templates must use, sections over a list, and the
   --  one guarantee the switchover gave up.
   procedure Check_Templates is
      use HBNF_Template;
      LFc : constant Character := ASCII.LF;
   begin
      --  Every hole in hbnf's templates is `{{&name}}`, never `{{name}}`:
      --  Mustache is spec-conformant, so the plain form HTML-escapes, and a
      --  generated C type holding & < > " would come back corrupted.
      declare
         V : Context := View;
      begin
         Put (V, "t", "struct l &x <y>");
         Check ("template: {{&x}} is raw",
                Render ("[{{&t}}]", V) = "[struct l &x <y>]");
         Check ("template: {{x}} escapes, which is why hbnf never uses it",
                Render ("[{{t}}]", V) = "[struct l &amp;x &lt;y&gt;]");
      end;

      --  A section over a list is the per-element loop the emitters used to
      --  write out in Ada, one copy per backend.
      declare
         V   : Context := View;
         Lst : constant Value_Access := New_List;
         Row : Value_Access;
      begin
         for C of String'("ab") loop
            Row := New_Map;
            Insert (Row, "f", New_Scalar ((1 => C)));
            Append (Lst, Row);
         end loop;
         Put (V, "items", Lst);
         Check ("template: a section iterates a list",
                Render ("{{#items}}<{{&f}}>" & LFc & "{{/items}}", V)
                  = "<a>" & LFc & "<b>" & LFc);
         Check ("template: an inverted section covers the empty case",
                Render ("{{^none}}none{{/none}}{{^items}}some{{/items}}", V)
                  = "none");
      end;
   end Check_Templates;

begin
   HBNF_Template.Load ("templates");
   Check_Server (Ada.Command_Line.Argument (1));
   Check_Hbnf (Ada.Command_Line.Argument (2));
   Check_Include;
   Check_Scoping;
   Check_Abnf;
   Check_Lift;
   Check_Left_Recursion;
   Check_Nullable_Repetition;
   Check_Templates;

   Ada.Text_IO.Put_Line
     ("checks: " & Natural'Image (Checks) &
      ", failures: " & Natural'Image (Failures));
   if Failures = 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Success);
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Hbnf_Emit_Check;
