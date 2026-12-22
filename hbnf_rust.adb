pragma Ada_2022;

with Ada.Characters.Handling;
with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with HBNF_IR;
with HBNF_Template;
with HBNF_Shape;
with HBNF_Compilable;
with Ada.Strings.Fixed;
with HBNF_Lookahead;

package body HBNF_Rust is

   --  A whole-file template whose one hole is the root rule's type: the
   --  `@ROOT_TYPE@` substitution is now `{{&root_type}}` (RFCPLAN step 3b).
   function Render_Root (Name, Root_T : String) return String is
      V : HBNF_Template.Context := HBNF_Template.View;
   begin
      HBNF_Template.Put (V, "root_type", Root_T);
      return HBNF_Template.Render_File (Name, V);
   end Render_Root;

   use Ada.Strings.Unbounded;
   use HBNF_Grammar;
   use HBNF_Compilable;
   use HBNF_Shape;

   subtype U is Unbounded_String;

   LF : constant Character := ASCII.LF;


   --  The Rust type for a built-in core rule, or "" if not a core scalar.
   function Scalar_Rust_Type (Name : String) return String is
   begin
      if Name = "str" or else Name = "atom" or else Name = "word" then
         return "String";
      elsif Name = "int" then
         return "i64";
      elsif Name = "bool" or else Name = "flag" then
         return "bool";
      elsif Name'Length >= 2 then
         declare
            P : constant Character := Name (Name'First);
            R : constant String := Name (Name'First + 1 .. Name'Last);
         begin
            if (P = 'u' or else P = 'i')
              and then (for all C of R => C in '0' .. '9')
            then
               return (if P = 'u' then "u" else "i") & R;
            end if;
         end;
      end if;
      return "";
   end Scalar_Rust_Type;

   --  A snake_case identifier from a schema name ('-' -> '_', upper -> lower).
   function Rust_Snake (S : String) return String is
      Buf : U;
   begin
      for C of HBNF_Grammar.Prefixed (S) loop
         if C = '-' then
            Append (Buf, '_');
         elsif C in 'A' .. 'Z' then
            Append (Buf, Character'Val (Character'Pos (C) + 32));
         else
            Append (Buf, C);
         end if;
      end loop;
      return To_String (Buf);
   end Rust_Snake;

   --  A PascalCase type name from a schema name ('-' / '_' split a word).
   function Rust_Type (S : String) return String is
      Buf : U;
      Up  : Boolean := True;
      Num : Boolean := False;      --  the word before the separator was only digits
      Cur : Boolean := True;       --  the word being read is only digits so far
   begin
      for C of HBNF_Grammar.Prefixed (S) loop
         if C = '-' or else C = '_' then
            Up := True;
            Num := Cur and then Length (Buf) > 0;
            Cur := True;
         elsif Up then
            --  `select-clause-1-1` and `select-clause-11` are two types: a number that follows a number across a
            --  separator keeps an `_`
            if Num and then C in '0' .. '9' then
               Append (Buf, '_');
            end if;
            Num := False;
            Cur := C in '0' .. '9';
            Append (Buf, (if C in 'a' .. 'z'
                          then Character'Val (Character'Pos (C) - 32)
                          else C));
            Up := False;
         else
            Cur := Cur and then C in '0' .. '9';
            Append (Buf, C);
         end if;
      end loop;
      --  A rule named after a std prelude type would shadow it and break the
      --  generated parser (which uses Option/Result/Vec/String unqualified).
      declare
         T : constant String := To_String (Buf);
      begin
         if T = "Option" or else T = "Result" or else T = "String"
           or else T = "Vec" or else T = "Box"
         then
            return T & "_";
         end if;
         return T;
      end;
   end Rust_Type;

   function Type_Key (S : String) return String is (Rust_Type (S));

   --  A field name: snake_case, with the dialect prefix if it is a Rust keyword.
   function Rust_Field (S : String) return String is
      N : constant String := Rust_Snake (S);
   begin
      if N = "as" or else N = "break" or else N = "const"
        or else N = "continue" or else N = "crate" or else N = "dyn"
        or else N = "else" or else N = "enum" or else N = "extern"
        or else N = "false" or else N = "fn" or else N = "for"
        or else N = "if" or else N = "impl" or else N = "in"
        or else N = "let" or else N = "loop" or else N = "match"
        or else N = "mod" or else N = "move" or else N = "mut"
        or else N = "pub" or else N = "ref" or else N = "return"
        or else N = "self" or else N = "static" or else N = "struct"
        or else N = "super" or else N = "trait" or else N = "true"
        or else N = "type" or else N = "unsafe" or else N = "use"
        or else N = "where" or else N = "while" or else N = "async"
        or else N = "await" or else N = "box" or else N = "do"
        or else N = "final" or else N = "macro" or else N = "override"
        or else N = "priv" or else N = "try" or else N = "typeof"
        or else N = "unsized" or else N = "virtual" or else N = "yield"
      then
         return HBNF_Grammar.Dialect_Prefix & N;     --  `type` is `hyper_type`
      end if;
      return N;
   end Rust_Field;

   --  Escape a literal for a Rust string literal.  Rust's `\x` takes exactly
   --  two hex digits (unlike C), so `\xNN` is safe to emit for any non-ASCII-
   --  printable byte; the named controls use their short forms.
   function Rust_Escape (S : String) return String is
      Buf : U;
      Hex : constant String := "0123456789abcdef";
   begin
      for C of S loop
         case C is
            when '\' => Append (Buf, "\\");
            when '"' => Append (Buf, "\""");
            when others =>
               case Character'Pos (C) is
                  when 9  => Append (Buf, "\t");
                  when 10 => Append (Buf, "\n");
                  when 13 => Append (Buf, "\r");
                  when 32 .. 126 => Append (Buf, C);
                  when others =>
                     declare
                        V : constant Natural := Character'Pos (C);
                     begin
                        Append (Buf, "\x");
                        Append (Buf, Hex (V / 16 + 1));
                        Append (Buf, Hex (V mod 16 + 1));
                     end;
               end case;
         end case;
      end loop;
      return To_String (Buf);
   end Rust_Escape;

   --  Unique enumerator names for a literal list.  Each literal is mapped
   --  through Rust_Type and then any non-alphanumeric folded to '_', so
   --  "tlsv1.0" -> "Tlsv1_0".  A name that is empty, all '_', or begins with
   --  a digit (pure punctuation like "*" or "!=") becomes `Op<pos>`; and
   --  collisions are deduped with _2, _3, ...
   function Enum_Names (Lits : String_Vectors.Vector) return String_Vectors.Vector is
      Names : String_Vectors.Vector;

      function Fold (S : String) return String is
         Buf : U;
      begin
         for C of S loop
            if C in 'a' .. 'z' or else C in 'A' .. 'Z'
              or else C in '0' .. '9'
            then
               Append (Buf, C);
            else
               Append (Buf, '_');
            end if;
         end loop;
         return To_String (Buf);
      end Fold;

      function Used (S : String) return Boolean is
      begin
         for X of Names loop
            if To_String (X) = S then
               return True;
            end if;
         end loop;
         return False;
      end Used;
   begin
      for I in 1 .. Natural (Lits.Length) loop
         declare
            Base : constant String := Fold (Rust_Type (To_String (Lits (I))));
            N    : U;
         begin
            if Base = "" or else (for all C of Base => C = '_')
              or else Base (Base'First) in '0' .. '9'
            then
               N := To_Unbounded_String ("Op" & Img (I));
            else
               N := To_Unbounded_String (Base);
            end if;
            if Used (To_String (N)) then
               declare
                  K : Natural := 2;
               begin
                  while Used (To_String (N) & "_" & Img (K)) loop
                     K := K + 1;
                  end loop;
                  N := To_Unbounded_String (To_String (N) & "_" & Img (K));
               end;
            end if;
            Names.Append (N);
         end;
      end loop;
      return Names;
   end Enum_Names;

   --  Append Text as `//` line comments, prefixing every line (a schema's
   --  leading comment block spans multiple lines joined by LF).
   procedure Append_Comment (B : in out U; Text : String) is
      Line_Start : Natural := Text'First;
   begin
      if Text'Length = 0 then
         return;
      end if;
      for K in Text'Range loop
         if Text (K) = ASCII.LF then
            Append (B, "// " & Text (Line_Start .. K - 1) & LF);
            Line_Start := K + 1;
         end if;
      end loop;
      Append (B, "// " & Text (Line_Start .. Text'Last) & LF);
   end Append_Comment;

   --  =====================================================================
   --  Rule classification, and the by-value graph the one cycle detector in
   --  HBNF_Compilable runs on.  At package level, parameterised by Rules,
   --  because Emit (the types and walkers) and Emit_Parser (the commit
   --  point) are separate functions with separate local state and both need
   --  to know which member is the back edge.

   function Find (Rules : Rule_Vectors.Vector; Name : String) return Natural is
   begin
      for I in 1 .. Natural (Rules.Length) loop
         if To_String (Rules (I).Name) = Name then
            return I;
         end if;
      end loop;
      return 0;
   end Find;

   Writer_On    : Boolean := False;   --  --writer: write_<root>
   Ast_On       : Boolean := False;   --  --ast: the walker and the dump
   Bref_Seq     : Natural := 0;       --  numbers the sequences that have `as` / `$K`
   Spans_On     : Boolean := False;   --  --spans: where each node is in the text
   Parents_On   : Boolean := False;   --  --parents: which node holds each node
   Hosted_Types : U;
   Hosted_Code  : U;
   Hosted_Walks : U;                --  the bit rules with a walk_<rule>, space-separated
   Hosted_Acts  : Boolean := False; --  some %action to run after the text is read
   Is_Hosted    : Boolean := False;

   procedure Set_Writer (On : Boolean) is
   begin
      Writer_On := On;
   end Set_Writer;

   procedure Set_Ast (On : Boolean) is
   begin
      Ast_On := On;
   end Set_Ast;

   Compact_On : Boolean := True;

   --  Contexts (RFCPLAN.md decision 13): named sets of names the parser keeps while it
   --  reads, which a `%bind` adds to, a `?` asks, and a failed branch, rule or `%scope`
   --  puts back to what they were.
   function Ctx_On return Boolean is (HBNF_Grammar.Context_Count > 0);

   --  The grammar wrote this scanner in Rust (`ws = Rust { ... }`): a core scanner
   --  (`word`, `int`, `str`, `ws`) with such a body runs it instead of the built-in one.
   function Has_Rust_Body (Nm : String) return Boolean is
     (HBNF_Grammar.Jet_Body (Nm, HBNF_Grammar.Rust_Target) /= "");
   function Ctx_Const (Name : String) return String is
     ("CTX_" & Ada.Characters.Handling.To_Upper (Rust_Snake (Name)));

   procedure Set_Compact (On : Boolean) is
   begin
      Compact_On := On;
   end Set_Compact;

   procedure Set_Parents (On : Boolean) is
   begin
      Parents_On := On;
   end Set_Parents;

   procedure Set_Spans (On : Boolean) is
   begin
      Spans_On := On;
   end Set_Spans;

   procedure Set_Hosted (Types, Code : String; Walks : String := "") is
   begin
      Hosted_Walks := To_Unbounded_String (" " & Walks & " ");
      Hosted_Acts  := Walks /= "";
      Hosted_Types := To_Unbounded_String (Types);
      Hosted_Code  := To_Unbounded_String (Code);
      Is_Hosted := True;
   end Set_Hosted;

   --  The name of the function that parses a rule.  A rule called `text` would be
   --  the public parse_text.
   function Rule_Fn (Snake : String) return String is
     (if Snake = "text" then "parse_rule_text" else "parse_" & Snake);

   --  True when some rule has a `-> template` (the tree rewrite): the parser then keeps a depth counter, `td`,
   --  so that a template that re-matches its own rewriting alternative ends with an error.
   function Any_Tree (Rules : Rule_Vectors.Vector) return Boolean is
      function Holds (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if (E.Kind = Block and then E.Op = B_Tree)
              or else (E.Kind = Group and then Holds (E.Items))
            then
               return True;
            end if;
         end loop;
         return False;
      end Holds;
   begin
      for R of Rules loop
         if Holds (R.Pattern) then
            return True;
         end if;
      end loop;
      return False;
   end Any_Tree;

   --  The most rewrites inside one another (the same bound as the C backend's HBNF_MAX_TREE_DEPTH).
   Max_Tree_Depth : constant := 200;

   function Guard_Slot (K : Natural) return String is ("p.fs[p.fb + " & Img (K) & "]");

   --  A number expression of a rule with a frame (`k + 1`) as Rust: the names
   --  are slots of the frame, which is the top of p.fs from p.fb.
   function Frame_Expr (Owner, Text : String) return String is
      R : Unbounded_String;
      I : Natural := Text'First;
   begin
      while I <= Text'Last loop
         if Text (I) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
            declare
               J : Natural := I;
            begin
               while J <= Text'Last
                 and then Text (J) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_'
               loop
                  J := J + 1;
               end loop;
               Append (R, "p.fs[p.fb + "
                 & Img (Natural'Max (0, HBNF_Grammar.Slot_Of (Owner, Text (I .. J - 1))))
                 & "]");
               I := J;
            end;
         else
            Append (R, Text (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (R);
   end Frame_Expr;

   --  The Rust expression that parses a reference to a rule (Call is the call of
   --  the rule's function, a Result).  A rule with parameters that are numbers
   --  runs in a frame the reference makes from its arguments, worked out in the
   --  frame it stands in.
   function Rule_Call_Named (Owner, Name, Arguments, Call : String) return String is
      Callee : constant HBNF_Grammar.Frame_Info :=
        HBNF_Grammar.Frame_Of (Name);
      Args   : Unbounded_String;
      Set    : Unbounded_String;
      N      : Natural := 0;
      Text   : constant String := Arguments;
      Start  : Natural := Text'First;
      Depth  : Natural := 0;

      procedure One (A : String) is
      begin
         Append (Args, "let a" & Img (N) & "_: i64 = " & Frame_Expr (Owner, A) & "; ");
         Append (Set, " p.fs[p.fb + " & Img (N) & "] = a" & Img (N) & "_;");
         N := N + 1;
      end One;
   begin
      if Length (Callee.Slots) = 0 or else Callee.Shares then
         return Call;
      end if;
      for I in Text'Range loop
         if Text (I) = '(' then
            Depth := Depth + 1;
         elsif Text (I) = ')' then
            Depth := Depth - 1;
         elsif Text (I) = ',' and then Depth = 0 then
            One (Text (Start .. I - 1));
            Start := I + 1;
         end if;
      end loop;
      if Text'Length > 0 then
         One (Text (Start .. Text'Last));
      end if;
      declare
         Slots : Natural := 1;
      begin
         for C of To_String (Callee.Slots) loop
            if C = ' ' then
               Slots := Slots + 1;
            end if;
         end loop;
         return "{ " & To_String (Args) & "let ob_ = p.fpush(" & Img (Slots) & ");"
           & To_String (Set) & " let r_ = " & Call & "; p.fpop(ob_); r_ }";
      end;
   end Rule_Call_Named;

   function Rule_Call (Owner : String; E : Element_Access; Call : String) return String is
     (Rule_Call_Named (Owner, To_String (E.Name), To_String (E.Args), Call));

   function Type_Name (Rule : String) return String is (Rust_Type (Rule));
   function Parse_Fn (Rule : String) return String is
     (Rule_Fn (Rust_Snake (Rule)));
   function Scan_Fn (Rule : String) return String is
     ("scan_" & Rust_Snake (Rule));

   --  The scanner a phrase rule calls for a token rule: the host's, or the one of a grammar the parser switches to that replaces it,
   --  while that grammar is in force (`(if p.g == 1 { scan_x_n } else { scan_n })`: both are fn items, which coerce to one type).
   function Scan_Sel (Rules : HBNF_Grammar.Rule_Vectors.Vector; Rule : String) return String is
      Res : Unbounded_String := To_Unbounded_String (Scan_Fn (Rule));
   begin
      if HBNF_Grammar.Uses_Switch and then HBNF_Grammar.Grammar_Of (Rule) = 0 then
         for K in 1 .. HBNF_Grammar.Switch_Count loop
            if HBNF_Grammar.Is_Switch_Target (K) then
               declare
                  Full : constant String := HBNF_Grammar.Switch_Prefix (K) & "--" & Rule;
               begin
                  if HBNF_Grammar.Is_Token_Override (Rules, Full) then
                     Res := To_Unbounded_String
                       ("(if p.g == " & Img (K) & " { " & Scan_Fn (Full) & " } else { " & To_String (Res) & " })");
                  end if;
               end;
            end if;
         end loop;
      end if;
      return To_String (Res);
   end Scan_Sel;

   --  The Rust type a rule reference denotes: a core scalar inlines; any
   --  other reference resolves to the referenced rule's own type name.
   function Rust_Type_Of (Rules : Rule_Vectors.Vector; Ref : String)
     return String is
      S : constant String := Scalar_Rust_Type (Ref);
   begin
      if S /= "" then
         return S;
      end if;
      if Find (Rules, Ref) = 0 and then not HBNF_Grammar.Is_Wire_Rule (Ref) then
         raise Parse_Error with "undefined rule: " & HBNF_Grammar.Spelled (Ref)
           & (if HBNF_Grammar.Spelled (Ref) /= Ref then ", which no `::=` defines" else "");
      end if;
      return Rust_Type (Ref);
   end Rust_Type_Of;

   --  The underlying scalar Rust type a rule name resolves to, chasing
   --  single-name aliases and scanner actions to their target (so `str | word` and
   --  `ipv4 | ipv6` both collapse to `String`).  "" if not scalar.
   function Resolve_Type
     (Rules : Rule_Vectors.Vector; N : String; Depth : Natural := 0)
     return String is
      C : constant String := Scalar_Rust_Type (N);
   begin
      if C /= "" then
         return C;
      end if;
      if Depth > 8 then
         return "";
      end if;
      declare
         J : constant Natural := Find (Rules, N);
      begin
         if J = 0 then
            return "";
         end if;
         declare
            R : constant Rule := Rules (J);
            P : constant Element_Vectors.Vector := R.Pattern;
         begin
            if R.Jet_Code /= Null_Unbounded_String then
               return "String";
            end if;
            if Natural (P.Length) = 1
              and then P (1).Kind = Name
              and then P (1).Min = 1
              and then P (1).Max = 1
            then
               return Resolve_Type (Rules, To_String (P (1).Name), Depth + 1);
            end if;
         end;
      end;
      return "";
   end Resolve_Type;

   --  If the pattern is a pure alternation of names that all resolve to
   --  the same scalar Rust type, that type (a scalar union); else "".
   function Scalar_Union_Type
     (Rules : Rule_Vectors.Vector; Els : Element_Vectors.Vector) return String is
      T       : U := Null_Unbounded_String;
      Has_Alt : Boolean := False;
      Named  : Boolean := False;   --  the branch has its name already
   begin
      for E of Els loop
         if E.Kind = Alt then
            Has_Alt := True;
            Named := False;
      elsif E.Kind = Name and then not Named and then E.Min = 1 and then E.Max = 1 then
         Named := True;
            declare
               R : constant String := Resolve_Type (Rules, To_String (E.Name));
            begin
               if R = "" then
                  return "";
               end if;
               if T = Null_Unbounded_String then
                  T := To_Unbounded_String (R);
               elsif To_String (T) /= R then
                  return "";
               end if;
            end;
         else
            return "";
         end if;
      end loop;
      if Has_Alt and then T /= Null_Unbounded_String then
         return To_String (T);
      end if;
      return "";
   end Scalar_Union_Type;

   --  A struct member: the referenced name, and whether it is a list
   --  (appeared with a repetition prefix) rather than a single value.
   type Rule_Info (Kind : Class_Kind := Scalar) is record
      case Kind is
         when Enum =>
            Literals : String_Vectors.Vector := String_Vectors.Empty_Vector;
         when Scalar =>
            Inline_Type : U := Null_Unbounded_String;
         when List =>
            Elem_Name    : U := Null_Unbounded_String;
            Elem_Members : Member_Vectors.Vector;
         when Struct =>
            Members : Member_Vectors.Vector := Member_Vectors.Empty_Vector;
      end case;
   end record;

   package Info_Vectors is new Ada.Containers.Vectors (Positive, Rule_Info);

   --  Whether a pattern holds an `%emit` (groups too).
   function Holds_Emit (V : Element_Vectors.Vector) return Boolean is
   begin
      for E of V loop
         if (E.Kind = Block and then E.Op = B_Emit) or else (E.Kind = Group and then Holds_Emit (E.Items)) then
            return True;
         end if;
      end loop;
      return False;
   end Holds_Emit;

   --  The Rust type of the value a rule makes: the one it declares (`name :: u32 = ...`), or `u8` for a rule that only holds an
   --  `%emit`; empty for a rule that builds a tree.
   function Emit_Value_Type (R : Rule) return String is
      T : constant String := HBNF_Grammar.Value_Type (To_String (R.Name));
   begin
      if T /= "" then
         return T;
      elsif Holds_Emit (R.Pattern) then
         return "u8";
      end if;
      return "";
   end Emit_Value_Type;

   function Analyze (Rules : Rule_Vectors.Vector; Idx : Natural)
     return Rule_Info is
      R : constant Rule := Rules (Idx);
      P : constant Element_Vectors.Vector := R.Pattern;
   begin
      if Emit_Value_Type (R) /= "" then
         --  a rule that makes a value (`name :: Type = ...`, or holds an `%emit`) has no node: its type is the value's
         return (Kind        => Scalar,
                 Inline_Type => To_Unbounded_String (Emit_Value_Type (R)));
      end if;
      if Is_Char_Rule (Rules, To_String (R.Name)) then
         --  A character-level rule compiles to a scanner + token; its value
         --  is the matched text, so it is a scalar string.
         return (Kind => Scalar,
                 Inline_Type => To_Unbounded_String ("String"));
      end if;
      if R.Jet_Code /= Null_Unbounded_String then
         --  A scanner action reads its own token kind and yields the matched text.
         return (Kind => Scalar,
                 Inline_Type => To_Unbounded_String ("String"));
      end if;
      if Natural (P.Length) = 1 then
         declare
            E : constant Element_Access := P (1);
         begin
            --  Repetition => a list.
            if E.Min /= 1 or else E.Max /= 1 then
               if E.Kind = Name then
                  return (Kind        => List,
                          Elem_Name    => E.Name,
                          Elem_Members => Member_Vectors.Empty_Vector);
               elsif E.Kind = Group then
                  declare
                     Members : Member_Vectors.Vector;
                     Lits    : String_Vectors.Vector;
                     Has_Alt : Boolean := False;
                  begin
                     Collect (E.Items, Members, Lits, Has_Alt);
                     return (Kind        => List,
                             Elem_Name    => Null_Unbounded_String,
                             Elem_Members => Members);
                  end;
               else
                  return (Kind        => List,
                          Elem_Name    => Null_Unbounded_String,
                          Elem_Members => Member_Vectors.Empty_Vector);
               end if;
            end if;

            --  Single element, no repetition.
            if E.Kind = Name then
               return (Kind => Scalar,
                       Inline_Type =>
                         To_Unbounded_String
                           (Rust_Type_Of (Rules, To_String (E.Name))));
            elsif E.Kind = Group then
               declare
                  Members : Member_Vectors.Vector;
                  Lits    : String_Vectors.Vector;
                  Has_Alt : Boolean := False;
               begin
                  Collect (E.Items, Members, Lits, Has_Alt);
                  return (Kind => Struct, Members => Members);
               end;
            else
               return (Kind        => Scalar,
                       Inline_Type => To_Unbounded_String ("String"));
            end if;
         end;
      end if;

      declare
         Members : Member_Vectors.Vector;
         Lits    : String_Vectors.Vector;
         Has_Alt : Boolean := False;
      begin
         Collect (P, Members, Lits, Has_Alt);
         if Members.Is_Empty and then Is_Pure_Literal_Alt (P) then
            return (Kind => Enum, Literals => Lits);
         else
            declare
               SU : constant String := Scalar_Union_Type (Rules, P);
            begin
               if SU /= "" then
                  return (Kind => Scalar, Inline_Type => To_Unbounded_String (SU));
               end if;
            end;
            return (Kind => Struct, Members => Members);
         end if;
      end;
   end Analyze;


   --  The by-value edges of the tree-type graph, for the one cycle detector
   --  in HBNF_Compilable; the edges it picks to make indirect come back.
   function Back_Edges_Rust (Rules : Rule_Vectors.Vector)
     return HBNF_Compilable.Edge_Vectors.Vector
   is
      N     : constant Natural := Natural (Rules.Length);
      Infos : Info_Vectors.Vector;

      --  A struct is embedded by value; a list is a `Vec`, which is heap, so
      --  only structs impose a by-value order.
      function Is_By_Value (Info : Rule_Info) return Boolean is
        (Info.Kind = Struct);

      --  The rule a reference holds by value: chase a scalar alias
      --  (`src = host`) through to the struct its field really holds, so the
      --  containing struct is laid out after that struct and so the cycle
      --  detector sees the edge the field really makes.  A direct struct
      --  member is already there.  0 when it holds nothing by value.
      function Resolve (N : U) return Natural is
         J    : Natural := Find (Rules, To_String (N));
         Hops : Natural := 0;
      begin
         while J > 0 and then Hops < 20 and then Infos (J).Kind = Scalar loop
            Hops := Hops + 1;
            declare
               P : constant Element_Vectors.Vector := Rules (J).Pattern;
            begin
               if Natural (P.Length) = 1 and then P (1).Kind = Name
                 and then P (1).Min = 1 and then P (1).Max = 1
               then
                  J := Find (Rules, To_String (P (1).Name));
               else
                  J := 0;
               end if;
            end;
         end loop;
         if J > 0 and then Hops < 20 and then Is_By_Value (Infos (J)) then
            return J;
         end if;
         return 0;
      end Resolve;

      --  The by-value edges of the tree-type graph, for the one cycle
      --  detector in HBNF_Compilable.  Only a struct's non-list member and a
      --  scalar's alias are edges: a list field holds a `Vec`, which is heap,
      --  so it is indirect and imposes no order.
      function By_Value_Edges return HBNF_Compilable.Edge_Vectors.Vector is
         E : HBNF_Compilable.Edge_Vectors.Vector;
      begin
         for I in 1 .. N loop
            declare
               Info : constant Rule_Info := Infos (I);
            begin
               case Info.Kind is
                  when Struct =>
                     for M of Info.Members loop
                        if not M.Is_List then
                           declare
                              J : constant Natural := Resolve (M.Name);
                           begin
                              if J > 0 then
                                 E.Append
                                   (HBNF_Compilable.By_Value_Edge'
                                      (Owner => I, Member => M.Name,
                                       Target => J));
                              end if;
                           end;
                        end if;
                     end loop;
                  when Scalar =>
                     --  A rule that is one name is an alias; the edge has no
                     --  member, so it can order but never be broken.
                     if Info.Inline_Type /= Null_Unbounded_String then
                        declare
                           P : constant Element_Vectors.Vector :=
                             Rules (I).Pattern;
                           J : constant Natural := Resolve (Rules (I).Name);
                        begin
                           if J > 0
                             and then Natural (P.Length) = 1
                             and then P (1).Kind = Name
                           then
                              E.Append
                                (HBNF_Compilable.By_Value_Edge'
                                   (Owner => I, Member => Null_Unbounded_String,
                                    Target => J));
                           end if;
                        end;
                     end if;
                  when others =>
                     null;
               end case;
            end;
         end loop;
         return E;
      end By_Value_Edges;

   begin
      for I in 1 .. N loop
         Infos.Append (Analyze (Rules, I));
      end loop;
      declare
         R : HBNF_Compilable.Edge_Vectors.Vector :=
           HBNF_Compilable.Back_Edges (N, By_Value_Edges);
      begin
         --  Compact nodes: a struct-valued field that only some of a choice's
         --  alternatives hold is boxed too (as in the C backend).
         if Compact_On then
            for I in 1 .. N loop
               if Infos (I).Kind = Struct then
                  declare
                     Info : constant Rule_Info := Infos (I);
                  begin
                     for M of Info.Members loop
                        if not M.Is_List and then Resolve (M.Name) > 0
                          and then HBNF_Compilable.Partly_Held
                                     (Rules (I).Pattern, To_String (M.Name))
                        then
                           declare
                              Have : Boolean := False;
                           begin
                              for X of R loop
                                 if X.Owner = I and then X.Member = M.Name then
                                    Have := True;
                                 end if;
                              end loop;
                              if not Have then
                                 R.Append
                                   (HBNF_Compilable.By_Value_Edge'
                                      (Owner => I, Member => M.Name,
                                       Target => Resolve (M.Name)));
                              end if;
                           end;
                        end if;
                     end loop;
                  end;
               end if;
            end loop;
         end if;
         return R;
      end;
   end Back_Edges_Rust;

   --  True when (Owner, Member) is a back edge: that field is emitted
   --  indirectly.  A member name is unique within its struct, so the pair
   --  names the edge.
   function Is_Back (Backs : HBNF_Compilable.Edge_Vectors.Vector;
                     Owner : Natural; Member : String) return Boolean is
   begin
      for E of Backs loop
         if E.Owner = Owner and then To_String (E.Member) = Member then
            return True;
         end if;
      end loop;
      return False;
   end Is_Back;

   --  The rule a back edge points at, or 0 when (Owner, Member) is not one.
   function Back_Target (Backs : HBNF_Compilable.Edge_Vectors.Vector;
                         Owner : Natural; Member : String) return Natural is
   begin
      for E of Backs loop
         if E.Owner = Owner and then To_String (E.Member) = Member then
            return E.Target;
         end if;
      end loop;
      return 0;
   end Back_Target;


   --  The Rust/Zig/Ada type a value of rule N is written as: a core scalar, a token, a
   --  rule that is one name (chased), or a choice of names that all come to the same type;
   --  "" if it is none of these.
   function Value_Type
     (Rules : Rule_Vectors.Vector; N : String; Depth : Natural := 0) return String
   is
      C : constant String := Scalar_Rust_Type (N);
   begin
      if C /= "" then
         return C;
      elsif Is_Char_Rule (Rules, N) then
         return "String";
      elsif Depth > 8 then
         return "";
      end if;
      declare
         J : constant Natural := Find (Rules, N);
      begin
         if J = 0 then
            return "";
         elsif Rules (J).Jet_Code /= Null_Unbounded_String then
            return "String";
         elsif Natural (Rules (J).Pattern.Length) = 1
           and then Rules (J).Pattern (1).Kind = Name
           and then Rules (J).Pattern (1).Min = 1
           and then Rules (J).Pattern (1).Max = 1
         then
            return Value_Type (Rules, To_String (Rules (J).Pattern (1).Name), Depth + 1);
         end if;
         return Scalar_Union_Type (Rules, Rules (J).Pattern);
      end;
   end Value_Type;

   --  With --writer, a rule with alternatives records the one it took
   --  (`_alt`, from 1): a struct whose pattern has a top-level alternation, and
   --  a list entry that is a group with one.  The writer needs it; the C tree
   --  has the same.
   function Struct_Alt (R : Rule; Info : Rule_Info) return Boolean is
     ((Writer_On or else Ast_On) and then Info.Kind = Struct
      and then Natural (R.Pattern.Length) > 1
      and then (for some X of R.Pattern => X.Kind = Alt));

   function Entry_Alt (R : Rule; Info : Rule_Info) return Boolean is
     ((Writer_On or else Ast_On) and then Info.Kind = List
      and then not Info.Elem_Members.Is_Empty
      and then Natural (R.Pattern.Length) = 1
      and then R.Pattern (1).Kind = Group
      and then (for some X of R.Pattern (1).Items => X.Kind = Alt));

   --  With --spans a struct and a list entry record where they are in the text
   --  (`_pos`, `_end`, byte offsets; the blanks before a node are not in it).
   function Has_Span (Info : Rule_Info) return Boolean is
     (Spans_On and then (Info.Kind = Struct
                         or else (Info.Kind = List and then not Info.Elem_Members.Is_Empty)));

   --  How many alternatives a flat list of elements with Alt separators has.
   function Alt_Labels_Count (Els : Element_Vectors.Vector) return Natural is
      N : Natural := 1;
   begin
      for X of Els loop
         if X.Kind = Alt then
            N := N + 1;
         end if;
      end loop;
      return N;
   end Alt_Labels_Count;

   --  Whether a text rule has an `%action { }`; the nodes then carry where they began (`_pos`), so that the action says the line.
   function Any_Text_Action (Rules : Rule_Vectors.Vector) return Boolean is
   begin
      for R of Rules loop
         if R.Action_Code /= Null_Unbounded_String then
            return True;
         end if;
      end loop;
      return False;
   end Any_Text_Action;

   function Force_Spans (Rules : Rule_Vectors.Vector) return Boolean is
   begin
      if Any_Text_Action (Rules) and then not Is_Hosted then
         Spans_On := True;
      end if;
      return Spans_On;
   end Force_Spans;

   function Emit (Rules : Rule_Vectors.Vector) return String is
      Spans_Forced : constant Boolean := Force_Spans (Rules);
      pragma Unreferenced (Spans_Forced);
      N : constant Natural := Natural (Rules.Length);

      Infos : Info_Vectors.Vector;

      --  The fields that break a cycle, emitted `Option<Box<T>>`.
      Backs : constant HBNF_Compilable.Edge_Vectors.Vector :=
        Back_Edges_Rust (Rules);

      function Emit_Rule (Idx : Natural; Info : Rule_Info) return String is
         R    : constant Rule := Rules (Idx);
         Base : constant String := Rust_Type (To_String (R.Name));
         Buf  : U;
      begin
         if R.Leading_Comment /= Null_Unbounded_String then
            Append_Comment (Buf, To_String (R.Leading_Comment));
         end if;

         case Info.Kind is
            when Scalar =>
               --  A rule whose name already names its resolved type (e.g.
               --  `string` -> `String`) is that type; a self-alias `type
               --  String = String` would shadow std and is omitted.
               if Base /= To_String (Info.Inline_Type) then
                  declare
                     V : HBNF_Template.Context := HBNF_Template.View;
                  begin
                     HBNF_Template.Put (V, "name", Base);
                     HBNF_Template.Put (V, "type", To_String (Info.Inline_Type));
                     Append (Buf, HBNF_Template.Render_File ("rust_scalar", V));
                  end;
                  Append (Buf, LF);
               end if;
            when Enum =>
               declare
                  Ty    : constant HBNF_IR.Node_Access := HBNF_IR.Enum_Type (Rules, Idx);
                  Lits  : constant String_Vectors.Vector := HBNF_IR.Variant_Literals (Ty);
                  Names : constant String_Vectors.Vector := Enum_Names (Lits);
                  Items : constant HBNF_Template.Value_Access := HBNF_Template.New_List;
                  Row   : HBNF_Template.Value_Access;
                  V     : HBNF_Template.Context := HBNF_Template.View;
                  --  The values follow the numbers the author gave the
                  --  alternatives, or their order as written, not the order
                  --  the parser tries them in (see Enum_Value).
                  Count : constant Natural := Natural (Lits.Length);
                  Vals  : constant Value_Array (1 .. Count) :=
                    [for K in 1 .. Count => HBNF_IR.Variant_Value (Ty, K)];
                  Ord   : constant Order_Array := Enum_Order (Vals);
               begin
                  for J in 1 .. Count loop
                     declare
                        I : constant Positive := Ord (J);
                     begin
                     Row := HBNF_Template.New_Map;
                     HBNF_Template.Insert
                       (Row, "ident",
                        HBNF_Template.New_Scalar
                          (Base & "_" & To_String (Names (I))));
                     HBNF_Template.Insert
                       (Row, "init",
                        HBNF_Template.New_Scalar (Enum_Init (Vals, Ord, J)));
                     --  `#[default]` goes on the first variant only: the two
                     --  item templates became one `{{#first}}` section.
                     if J = 1 then
                        HBNF_Template.Insert (Row, "first", HBNF_Template.New_Scalar ("1"));
                     end if;
                     HBNF_Template.Append (Items, Row);
                     end;
                  end loop;
                  HBNF_Template.Put (V, "name", Base);
                  HBNF_Template.Put (V, "items", Items);
                  declare
                     Text   : constant String := HBNF_Template.Render_File ("rust_enum", V);
                     Derive : constant String := "#[derive(Default)]";
                     K0     : constant Natural := Ada.Strings.Fixed.Index (Text, Derive);
                  begin
                     if K0 > 0 and then HBNF_Grammar.Is_Enum_Field_Target (To_String (R.Name)) then
                        --  a record of bits holds it, and that derives Debug, Clone and PartialEq
                        Append (Buf, Text (Text'First .. K0 - 1) & "#[derive(Debug, Clone, Copy, PartialEq, Default)]"
                                & Text (K0 + Derive'Length .. Text'Last));
                     else
                        Append (Buf, Text);
                     end if;
                  end;
                  --  a bit field typed by this enum (`sub:4 of op-code`) reads and writes it by number
                  if HBNF_Grammar.Is_Enum_Field_Target (To_String (R.Name)) then
                     declare
                        From_Arms, To_Arms : Unbounded_String;
                        function Img (X : Integer) return String is
                          (Ada.Strings.Fixed.Trim (Integer'Image (X), Ada.Strings.Both));
                     begin
                        for K in 1 .. Count loop
                           Append (From_Arms, "            " & Img (Vals (K)) & " => Some(" & Base & "::" & Base & "_"
                                   & To_String (Names (K)) & ")," & LF);
                           Append (To_Arms, "            " & Base & "::" & Base & "_" & To_String (Names (K)) & " => "
                                   & Img (Vals (K)) & "," & LF);
                        end loop;
                        Append (Buf, LF & "#[allow(dead_code)]" & LF & "impl " & Base & " {" & LF
                                & "    pub fn from_u64(v: u64) -> Option<" & Base & "> {" & LF
                                & "        match v {" & LF & To_String (From_Arms)
                                & "            _ => None," & LF & "        }" & LF & "    }" & LF
                                & "    pub fn to_u64(&self) -> u64 {" & LF
                                & "        match self {" & LF & To_String (To_Arms) & "        }" & LF & "    }" & LF
                                & "}" & LF);
                     end;
                  end if;
               end;
               Append (Buf, LF);
            when Struct =>
               declare
                  Items : constant HBNF_Template.Value_Access := HBNF_Template.New_List;
                  Row   : HBNF_Template.Value_Access;
                  V     : HBNF_Template.Context := HBNF_Template.View;
               begin
                  for M of Info.Members loop
                     Row := HBNF_Template.New_Map;
                     HBNF_Template.Insert
                       (Row, "field",
                        HBNF_Template.New_Scalar (Rust_Field (To_String (M.Name))));
                     --  A back edge is the one field that holds its subtree
                     --  behind a pointer.  `Option`, because a struct
                     --  derives Default and `Box<T>::default()` would
                     --  recurse without end; `None` is the empty field.
                     HBNF_Template.Insert
                       (Row, "type",
                        HBNF_Template.New_Scalar
                          (if M.Is_List
                           then "Vec<" & Rust_Type_Of (Rules, To_String (M.Name)) & ">"
                           elsif Is_Back (Backs, Idx, To_String (M.Name))
                           then "Option<Box<"
                                & Rust_Type_Of (Rules, To_String (M.Name)) & ">>"
                           else Rust_Type_Of (Rules, To_String (M.Name))));
                     HBNF_Template.Append (Items, Row);
                  end loop;
                  if Struct_Alt (R, Info) then
                     Row := HBNF_Template.New_Map;
                     HBNF_Template.Insert (Row, "field", HBNF_Template.New_Scalar ("_alt"));
                     HBNF_Template.Insert (Row, "type", HBNF_Template.New_Scalar ("u16"));
                     HBNF_Template.Append (Items, Row);
                  end if;
                  if Has_Span (Info) then
                     for F in 1 .. 2 loop
                        Row := HBNF_Template.New_Map;
                        HBNF_Template.Insert (Row, "field", HBNF_Template.New_Scalar (if F = 1 then "_pos" else "_end"));
                        HBNF_Template.Insert (Row, "type", HBNF_Template.New_Scalar ("usize"));
                        HBNF_Template.Append (Items, Row);
                     end loop;
                  end if;
                  HBNF_Template.Put (V, "name", Base);
                  HBNF_Template.Put (V, "items", Items);
                  Append (Buf, HBNF_Template.Render_File ("rust_struct", V));
               end;
               Append (Buf, LF);
            when List =>
               null;  --  handled by Emit_List
         end case;

         if R.Trailing_Comment /= Null_Unbounded_String then
            Append (Buf, " // " & To_String (R.Trailing_Comment));
            Append (Buf, LF);
         end if;
         return To_String (Buf);
      end Emit_Rule;

      --  A top-level list rule: a `Vec<T>` alias.  A group element becomes a
      --  named `BaseEntry` struct first.
      function Emit_List (Idx : Natural; Info : Rule_Info) return String is
         R    : constant Rule := Rules (Idx);
         Base : constant String := Rust_Type (To_String (R.Name));
         Buf  : U;
      begin
         if R.Leading_Comment /= Null_Unbounded_String then
            Append_Comment (Buf, To_String (R.Leading_Comment));
         end if;

         if Info.Elem_Members.Is_Empty then
            if Info.Elem_Name = Null_Unbounded_String then
               declare
                  V : HBNF_Template.Context := HBNF_Template.View;
               begin
                  HBNF_Template.Put (V, "name", Base);
                  Append (Buf, HBNF_Template.Render_File ("rust_list_bytes", V));
               end;
            else
               declare
                  V : HBNF_Template.Context := HBNF_Template.View;
               begin
                  HBNF_Template.Put (V, "name", Base);
                  HBNF_Template.Put
                    (V, "type", Rust_Type_Of (Rules, To_String (Info.Elem_Name)));
                  Append (Buf, HBNF_Template.Render_File ("rust_list_simple", V));
               end;
            end if;
         else
            declare
               Items : constant HBNF_Template.Value_Access := HBNF_Template.New_List;
               Row   : HBNF_Template.Value_Access;
               V     : HBNF_Template.Context := HBNF_Template.View;
            begin
               for M of Info.Elem_Members loop
                  Row := HBNF_Template.New_Map;
                  HBNF_Template.Insert
                    (Row, "field",
                     HBNF_Template.New_Scalar (Rust_Field (To_String (M.Name))));
                  HBNF_Template.Insert
                    (Row, "type",
                     HBNF_Template.New_Scalar (Rust_Type_Of (Rules, To_String (M.Name))));
                  HBNF_Template.Append (Items, Row);
               end loop;
               if Entry_Alt (Rules (Idx), Info) then
                  Row := HBNF_Template.New_Map;
                  HBNF_Template.Insert (Row, "field", HBNF_Template.New_Scalar ("_alt"));
                  HBNF_Template.Insert (Row, "type", HBNF_Template.New_Scalar ("u16"));
                  HBNF_Template.Append (Items, Row);
               end if;
               if Has_Span (Info) then
                  for F in 1 .. 2 loop
                     Row := HBNF_Template.New_Map;
                     HBNF_Template.Insert (Row, "field", HBNF_Template.New_Scalar (if F = 1 then "_pos" else "_end"));
                     HBNF_Template.Insert (Row, "type", HBNF_Template.New_Scalar ("usize"));
                     HBNF_Template.Append (Items, Row);
                  end loop;
               end if;
               HBNF_Template.Put (V, "name", Base);
               HBNF_Template.Put (V, "items", Items);
               Append (Buf, HBNF_Template.Render_File ("rust_list_entry", V));
            end;
         end if;
         Append (Buf, LF);

         if R.Trailing_Comment /= Null_Unbounded_String then
            Append (Buf, " // " & To_String (R.Trailing_Comment));
            Append (Buf, LF);
         end if;
         return To_String (Buf);
      end Emit_List;

      --  Emit AST walk (visit) and transform (fold) helpers, syn-style: a
      --  `Visitor` and a `Folder` trait with a defaulted method per composite
      --  type, plus visit_<rule>/fold_<rule> free functions that do the
      --  structural recursion.  visit_ is pre-order and read-only; fold_
      --  rebuilds bottom-up.  A scalar or enum member (and a Vec<scalar>) is a
      --  leaf and is not recursed into.
      procedure Emit_Walk (Buf : in out U) is

         function Ref_Kind (Name : String) return Class_Kind is
            J : constant Natural := Find (Rules, Name);
         begin
            if J = 0 then
               return Scalar;
            end if;
            return Infos (J).Kind;
         end Ref_Kind;

         --  The visit/fold function base for the ELEMENT of a list rule Name,
         --  or "" when the element is a scalar/enum leaf: a group element
         --  becomes `<snake>_entry`, a single-name struct element that struct.
         function Elem_Fn (Name : String) return String is
            J    : constant Natural := Find (Rules, Name);
            Info : constant Rule_Info := Infos (J);
         begin
            if J = 0 then
               return "";
            end if;
            if not Info.Elem_Members.Is_Empty then
               return Rust_Snake (Name) & "_entry";
            elsif Info.Elem_Name /= Null_Unbounded_String
              and then Ref_Kind (To_String (Info.Elem_Name)) = Struct
            then
               return Rust_Snake (To_String (Info.Elem_Name));
            else
               return "";
            end if;
         end Elem_Fn;

         --  True when a member Name recurses: a struct, or a list whose
         --  element is itself composite.
         function Recurses (Name : String) return Boolean is
         begin
            case Ref_Kind (Name) is
               when Struct => return True;
               when List => return Elem_Fn (Name) /= "";
               when others => return False;
            end case;
         end Recurses;

         --  Back is the rule a back edge points at, or 0.  The box holds that
         --  rule whatever the member names, so it is walked through `Back`
         --  rather than through the member's own kind, which for a member
         --  naming a scalar alias (`expr = prim`) is not Struct.
         procedure Visit_Field
           (Name : String; Back : Natural; Buf : in out U; Ind : String) is
            F : constant String := Rust_Field (Name);
         begin
            if Back > 0 then
               Append (Buf, Ind & "if let Some(" & F & ") = &n." & F
                 & " { visit_" & Rust_Snake (To_String (Rules (Back).Name))
                 & "(" & F & ", v); }");
               Append (Buf, LF);
               return;
            end if;
            case Ref_Kind (Name) is
               when Struct =>
                  Append (Buf, Ind & "visit_" & Rust_Snake (Name)
                    & "(&n." & F & ", v);");
                  Append (Buf, LF);
               when List =>
                  declare
                     E : constant String := Elem_Fn (Name);
                  begin
                     if E /= "" then
                        Append (Buf, Ind & "for e in &n." & F & " { visit_"
                          & E & "(e, v); }");
                        Append (Buf, LF);
                     end if;
                  end;
               when others =>
                  null;
            end case;
         end Visit_Field;

         procedure Fold_Field
           (Name : String; Back : Natural; Buf : in out U; Ind : String) is
            F : constant String := Rust_Field (Name);
         begin
            if Back > 0 then
               Append (Buf, Ind & "let " & F & " = " & F
                 & ".map(|b| Box::new(fold_"
                 & Rust_Snake (To_String (Rules (Back).Name)) & "(*b, f)));");
               Append (Buf, LF);
               return;
            end if;
            case Ref_Kind (Name) is
               when Struct =>
                  Append (Buf, Ind & "let " & F & " = fold_"
                    & Rust_Snake (Name) & "(" & F & ", f);");
                  Append (Buf, LF);
               when List =>
                  declare
                     E : constant String := Elem_Fn (Name);
                  begin
                     if E /= "" then
                        Append (Buf, Ind & "let " & F & " = " & F
                          & ".into_iter().map(|e| fold_" & E
                          & "(e, f)).collect::<Vec<_>>();");
                        Append (Buf, LF);
                     end if;
                  end;
               when others =>
                  null;
            end case;
         end Fold_Field;

         procedure Emit_Node (Owner : Natural; Type_Name, Fn : String;
                              Members : Member_Vectors.Vector;
                              Buf : in out U) is
            Has_Child : Boolean := False;
            Has_Alt_Field : constant Boolean :=
              Struct_Alt (Rules (Owner), Infos (Owner))
              or else Entry_Alt (Rules (Owner), Infos (Owner));
            Extra : constant String :=
              (if Has_Alt_Field then "_alt" else "")
              & (if Has_Span (Infos (Owner))
                 then (if Has_Alt_Field then ", " else "") & "_pos, _end" else "");
         begin
            for M of Members loop
               if Recurses (To_String (M.Name))
                 or else Back_Target (Backs, Owner, To_String (M.Name)) > 0
               then
                  Has_Child := True;
               end if;
            end loop;

            Append (Buf, "pub fn visit_" & Fn & "(n: &" & Type_Name
              & ", v: &mut impl Visitor) {");
            Append (Buf, LF);
            Append (Buf, "    v.visit_" & Fn & "(n);");
            Append (Buf, LF);
            for M of Members loop
               Visit_Field
                 (To_String (M.Name),
                  Back_Target (Backs, Owner, To_String (M.Name)), Buf, "    ");
            end loop;
            Append (Buf, "}");
            Append (Buf, LF);
            Append (Buf, LF);

            Append (Buf, "pub fn fold_" & Fn & "(n: " & Type_Name
              & ", f: &mut impl Folder) -> " & Type_Name & " {");
            Append (Buf, LF);
            if not Has_Child then
               Append (Buf, "    f.fold_" & Fn & "(n)");
            else
               Append (Buf, "    let " & Type_Name & " { ");
               declare
                  First : Boolean := True;
               begin
                  for M of Members loop
                     if not First then
                        Append (Buf, ", ");
                     end if;
                     Append (Buf, Rust_Field (To_String (M.Name)));
                     First := False;
                  end loop;
               end;
               if Extra /= "" then
                  Append (Buf, (if Members.Is_Empty then "" else ", ") & Extra);
               end if;
               Append (Buf, " } = n;");
               Append (Buf, LF);
               for M of Members loop
                  Fold_Field
                    (To_String (M.Name),
                     Back_Target (Backs, Owner, To_String (M.Name)), Buf, "    ");
               end loop;
               Append (Buf, "    let n = " & Type_Name & " { ");
               declare
                  First : Boolean := True;
               begin
                  for M of Members loop
                     if not First then
                        Append (Buf, ", ");
                     end if;
                     Append (Buf, Rust_Field (To_String (M.Name)));
                     First := False;
                  end loop;
               end;
               if Extra /= "" then
                  Append (Buf, (if Members.Is_Empty then "" else ", ") & Extra);
               end if;
               Append (Buf, " };");
               Append (Buf, LF);
               Append (Buf, "    f.fold_" & Fn & "(n)");
            end if;
            Append (Buf, LF);
            Append (Buf, "}");
            Append (Buf, LF);
         end Emit_Node;

         function Is_Node (Idx : Natural) return Boolean is
            Info : constant Rule_Info := Infos (Idx);
         begin
            return Info.Kind = Struct
              or else (Info.Kind = List and then not Info.Elem_Members.Is_Empty);
         end Is_Node;

         function Node_Type (Idx : Natural) return String is
            Info : constant Rule_Info := Infos (Idx);
            Base : constant String := Rust_Type (To_String (Rules (Idx).Name));
         begin
            if Info.Kind = Struct then
               return Base;
            else
               return Base & "Entry";
            end if;
         end Node_Type;

         function Node_Fn (Idx : Natural) return String is
            Info : constant Rule_Info := Infos (Idx);
            Base : constant String := Rust_Snake (To_String (Rules (Idx).Name));
         begin
            if Info.Kind = Struct then
               return Base;
            else
               return Base & "_entry";
            end if;
         end Node_Fn;

         function Node_Members (Idx : Natural) return Member_Vectors.Vector is
            Info : constant Rule_Info := Infos (Idx);
         begin
            if Info.Kind = Struct then
               return Info.Members;
            else
               return Info.Elem_Members;
            end if;
         end Node_Members;

      begin
         Append (Buf, "// ---- AST traversal (visit) and transform (fold) ----");
         Append (Buf, LF);

         Append (Buf, "pub trait Visitor {");
         Append (Buf, LF);
         for I in 1 .. N loop
            if Is_Node (I) then
               Append (Buf, "    fn visit_" & Node_Fn (I)
                 & "(&mut self, _n: &" & Node_Type (I) & ") {}");
               Append (Buf, LF);
            end if;
         end loop;
         Append (Buf, "}");
         Append (Buf, LF);
         Append (Buf, LF);

         Append (Buf, "pub trait Folder {");
         Append (Buf, LF);
         for I in 1 .. N loop
            if Is_Node (I) then
               Append (Buf, "    fn fold_" & Node_Fn (I)
                 & "(&mut self, n: " & Node_Type (I) & ") -> "
                 & Node_Type (I) & " { n }");
               Append (Buf, LF);
            end if;
         end loop;
         Append (Buf, "}");
         Append (Buf, LF);
         Append (Buf, LF);

         for I in 1 .. N loop
            if Is_Node (I) then
               Emit_Node (I, Node_Type (I), Node_Fn (I), Node_Members (I), Buf);
               Append (Buf, LF);
            end if;
         end loop;

         --  The %actions of the bit rules a text rule holds, run after the whole
         --  text has been read: bnf_act_<rule> walks a node, children first, and
         --  calls the walk_<bit rule> of each bit rule it holds.
         if (Is_Hosted and then Hosted_Acts) or else (not Is_Hosted and then Any_Text_Action (Rules)) then
            declare
               function Walked (Name : String) return Boolean is
                 (Find (Rules, Name) = 0
                  and then Index (Hosted_Walks, " " & Name & " ") > 0);

               --  The struct or list a reference ends at, chasing scalar aliases.
               function Leaf (Ref : String) return Natural is
                  J    : Natural := Find (Rules, Ref);
                  Hops : Natural := 0;
               begin
                  while J > 0 and then Hops < 20 and then Infos (J).Kind = Scalar
                  loop
                     Hops := Hops + 1;
                     declare
                        P : constant Element_Vectors.Vector := Rules (J).Pattern;
                     begin
                        if Natural (P.Length) = 1 and then P (1).Kind = Name
                          and then P (1).Min = 1 and then P (1).Max = 1
                        then
                           J := Find (Rules, To_String (P (1).Name));
                        else
                           J := 0;
                        end if;
                     end;
                  end loop;
                  if J > 0 and then Hops < 20
                    and then (Infos (J).Kind = Struct or else Infos (J).Kind = List)
                  then
                     return J;
                  end if;
                  return 0;
               end Leaf;

               procedure Act_Stmt
                 (Name : String; Is_List : Boolean; Back : Natural;
                  Expr : String; Buf : in out U; Ind : String)
               is
                  L : constant Natural := Leaf (Name);

                  procedure Elems (E : String; Idx : Natural) is
                     Info : constant Rule_Info := Infos (Idx);
                  begin
                     if not Info.Elem_Members.Is_Empty then
                        Append (Buf, Ind & "for e in &" & E & " { bnf_act_"
                          & Rust_Snake (To_String (Rules (Idx).Name))
                          & "_entry(e, h)?; }" & LF);
                     elsif Info.Elem_Name /= Null_Unbounded_String then
                        declare
                           EN : constant String := To_String (Info.Elem_Name);
                           EL : constant Natural := Leaf (EN);
                        begin
                           if Walked (EN) then
                              Append (Buf, Ind & "for e in &" & E & " { walk_"
                                & EN & "(e, h)?; }" & LF);
                           elsif EL > 0 and then Infos (EL).Kind = Struct then
                              Append (Buf, Ind & "for e in &" & E & " { bnf_act_"
                                & Rust_Snake (To_String (Rules (EL).Name))
                                & "(e, h)?; }" & LF);
                           end if;
                        end;
                     end if;
                  end Elems;
               begin
                  if Back > 0 then
                     Append (Buf, Ind & "if let Some(c) = &" & Expr & " { bnf_act_"
                       & Rust_Snake (To_String (Rules (Back).Name)) & "(c, h)?; }" & LF);
                  elsif Walked (Name) then
                     if Is_List then
                        Append (Buf, Ind & "for e in &" & Expr & " { walk_"
                          & Name & "(e, h)?; }" & LF);
                     else
                        Append (Buf, Ind & "walk_" & Name & "(&" & Expr
                          & ", h)?;" & LF);
                     end if;
                  elsif L > 0 and then Infos (L).Kind = Struct then
                     if Is_List then
                        Append (Buf, Ind & "for e in &" & Expr & " { bnf_act_"
                          & Rust_Snake (To_String (Rules (L).Name)) & "(e, h)?; }" & LF);
                     else
                        Append (Buf, Ind & "bnf_act_"
                          & Rust_Snake (To_String (Rules (L).Name)) & "(&" & Expr
                          & ", h)?;" & LF);
                     end if;
                  elsif L > 0 and then Infos (L).Kind = List then
                     Elems (Expr, L);
                  end if;
               end Act_Stmt;

               procedure Act_Node
                 (Owner : Natural; Type_Name, Fn : String; Rep : Boolean;
                  Members : Member_Vectors.Vector; Buf : in out U) is
               begin
                  Append (Buf, "fn bnf_act_" & Fn & "(n: &" & Type_Name
                    & ", h: &mut Hooks) -> Result<(), String> {" & LF);
                  for M of Members loop
                     Act_Stmt (To_String (M.Name), Rep and then M.Is_List,
                               Back_Target (Backs, Owner, To_String (M.Name)),
                               "n." & Rust_Field (To_String (M.Name)), Buf, "    ");
                  end loop;
                  if Rules (Owner).Action_Code /= Null_Unbounded_String and then not Is_Hosted then
                     --  the author's Rust, over the node `n` once its children are done (as C's is): `h.line` is the line the node began
                     --  on and `h.bind_error(format!(...))` reports a mistake without stopping the walk; the read fails when it ends
                     if Has_Span (Infos (Owner)) then
                        Append (Buf, "    h.line = bnf_line(h.text, n._pos);" & LF);
                     end if;
                     Append (Buf, "    {" & To_String (Rules (Owner).Action_Code) & "}" & LF);
                  end if;
                  Append (Buf, "    Ok(())" & LF & "}" & LF & LF);
               end Act_Node;
            begin
               if not Is_Hosted then
                  for I in 1 .. N loop
                     if Rules (I).Action_Code /= Null_Unbounded_String
                       and then Infos (I).Kind not in Struct | List
                     then
                        --  the walk visits nodes; an enum or scalar is a field of one, and its action would never run
                        raise HBNF_Grammar.Parse_Error with
                          To_String (Rules (I).Name) & ": an action runs on a node (a sequence, alternation or list rule); this rule is "
                          & (if Infos (I).Kind = Enum then "an enum" else "a scalar") & ", so put the action on the rule that uses it";
                     end if;
                  end loop;
                  Append (Buf, "// ---- the %actions of the rules, after the read: children first, then the rule's own ----" & LF
                    & "pub struct Hooks<'a> { pub text: &'a str, pub line: usize, pub errors: Vec<(usize, String)> }" & LF
                    & "impl<'a> Hooks<'a> {" & LF
                    & "    pub fn bind_error(&mut self, msg: String) { self.errors.push((self.line, msg)); }" & LF
                    & "}" & LF
                    & "fn bnf_line(text: &str, pos: usize) -> usize { text.as_bytes()[..pos.min(text.len())].iter().filter(|&&c| c == b'\n').count() + 1 }" & LF & LF);
               end if;
               Append (Buf, "// ---- the %actions of the bit rules, after the read ----" & LF);
               for I in 1 .. N loop
                  case Infos (I).Kind is
                     when Struct =>
                        Act_Node (I, Node_Type (I), Node_Fn (I), True,
                                  Node_Members (I), Buf);
                     when List =>
                        if not Infos (I).Elem_Members.Is_Empty then
                           Act_Node (I, Node_Type (I), Node_Fn (I), False,
                                     Node_Members (I), Buf);
                        end if;
                     when others =>
                        null;
                  end case;
               end loop;
               declare
                  R : constant HBNF_Grammar.Rule := Rules (1);
                  P : constant HBNF_Grammar.Element_Vectors.Vector := R.Pattern;
                  Root_T : constant String :=
                    (if Is_Char_Rule (Rules, To_String (R.Name))
                     then Rust_Type (To_String (R.Name))
                     elsif Natural (P.Length) = 1
                       and then (P (1).Min /= 1 or else P (1).Max /= 1)
                     then
                        (if P (1).Kind = HBNF_Grammar.Name then
                           "Vec<" & (if Scalar_Rust_Type (To_String (P (1).Name)) /= "" then
                                       Scalar_Rust_Type (To_String (P (1).Name))
                                     else Rust_Type (To_String (P (1).Name))) & ">"
                         else "Vec<" & Rust_Type (To_String (R.Name)) & "Entry>")
                     else Rust_Type (To_String (R.Name)));
               begin
                  Append (Buf, "fn bnf_act_root(n: &" & Root_T
                    & ", h: &mut Hooks) -> Result<(), String> {" & LF);
                  Act_Stmt (To_String (R.Name), False, 0, "(*n)", Buf, "    ");
                  Append (Buf, "    Ok(())" & LF & "}" & LF & LF);
               end;
            end;
         end if;
      end Emit_Walk;

      --  write_<root>: the tree as text, when the grammar was generated with
      --  --writer.  Canonical, not lossless: literals come from the grammar,
      --  tokens from their text, and a blank goes between two items only where
      --  they would run together.  A bit rule in the text is written by its own
      --  emit_bits_<rule> (which runs its %emit), its octets going in as they
      --  are.  What it cannot write it says at run time, at the node, so a
      --  shape that is not built yet is never written as something close:
      --  alternatives are not recorded in this tree, so a rule that has them
      --  is not written.
      procedure Emit_Writer (Buf : in out U) is

         procedure P (Ind : Natural; S : String) is
         begin
            Append (Buf, [1 .. 4 * Ind => ' ']);
            Append (Buf, S);
            Append (Buf, LF);
         end P;

         --  The struct or list a reference ends at, chasing scalar aliases.
         function Alias_Leaf (Ref : String) return Natural is
            J    : Natural := Find (Rules, Ref);
            Hops : Natural := 0;
         begin
            while J > 0 and then Hops < 20 and then Infos (J).Kind = Scalar loop
               Hops := Hops + 1;
               declare
                  Pt : constant Element_Vectors.Vector := Rules (J).Pattern;
               begin
                  if Natural (Pt.Length) = 1 and then Pt (1).Kind = Name
                    and then Pt (1).Min = 1 and then Pt (1).Max = 1
                  then
                     J := Find (Rules, To_String (Pt (1).Name));
                  else
                     J := 0;
                  end if;
               end;
            end loop;
            if J > 0 and then Hops < 20 and then Infos (J).Kind in Struct | List then
               return J;
            end if;
            return 0;
         end Alias_Leaf;

         function Bad (Why : String) return String is
           ("w.badw(""" & Rust_Escape (Why) & """);");

         function Elem_Type (I : Natural) return String is
            Info : constant Rule_Info := Infos (I);
         begin
            if not Info.Elem_Members.Is_Empty then
               return Rust_Type (To_String (Rules (I).Name)) & "Entry";
            elsif Info.Elem_Name /= Null_Unbounded_String then
               return Rust_Type_Of (Rules, To_String (Info.Elem_Name));
            end if;
            return "String";
         end Elem_Type;

         --  The scanner that reads a token of this rule, "None" if none is
         --  known (the fit of two items is then not checked).
         --  The built-in scanners exist for a core rule the grammar leaves
         --  to them (or, for `word`, does not name at all).
         function Core_Ok (Core : String) return Boolean is
            J : constant Natural := Find (Rules, Core);
         begin
            return (J > 0 and then Rules (J).Jet_Code /= Null_Unbounded_String)
              or else (Core = "word" and then J = 0);
         end Core_Ok;

         function Scan_Of (Nm : String; Depth : Natural := 0) return String is
            J : constant Natural := Find (Rules, Nm);
         begin
            if Nm = "str" then
               return (if Core_Ok ("str") then "Some(scan_str)" else "None");
            elsif Nm = "int" or else (Scalar_Rust_Type (Nm) /= ""
                                      and then Nm /= "word" and then Nm /= "atom"
                                      and then Nm /= "bool" and then Nm /= "flag")
            then
               return (if Core_Ok ("int") then "Some(scan_int)" else "None");
            elsif Nm = "word" or else Nm = "atom" or else Nm = "bool"
              or else Nm = "flag"
            then
               return (if Core_Ok ("word") then "Some(scan_word)" else "None");
            end if;
            if J = 0 or else Depth > 8 then
               return "None";
            end if;
            if Is_Char_Rule (Rules, Nm) then
               return "Some(scan_" & Rust_Snake (Nm) & ")";
            end if;
            if Rules (J).Jet_Code /= Null_Unbounded_String then
               return "Some(jet_" & Rust_Snake (Nm) & ")";
            end if;
            if Natural (Rules (J).Pattern.Length) = 1
              and then Rules (J).Pattern (1).Kind = Name
              and then Rules (J).Pattern (1).Min = 1
              and then Rules (J).Pattern (1).Max = 1
            then
               return Scan_Of (To_String (Rules (J).Pattern (1).Name), Depth + 1);
            end if;
            return "None";
         end Scan_Of;

         --  A rule whose value came from the core `str` (quoted again).
         function Has_Str (Nm : String; Depth : Natural := 0) return Boolean is
            J : constant Natural := Find (Rules, Nm);
         begin
            if Nm = "str" then
               return True;
            end if;
            if J = 0 or else Depth > 8 then
               return False;
            end if;
            for E of Rules (J).Pattern loop
               if E.Kind = Name and then Has_Str (To_String (E.Name), Depth + 1)
               then
                  return True;
               end if;
            end loop;
            return False;
         end Has_Str;

         --  The text of a rule that is only literals.
         function Lit_Text (J : Natural) return String is
            R : U;
         begin
            for X of Rules (J).Pattern loop
               Append (R, X.Lit);
            end loop;
            return To_String (R);
         end Lit_Text;

         --  Write the value Expr (a place) of a name.
         procedure Value (Nm, Expr, Gap : String; Ind : Natural) is
            J : constant Natural := Find (Rules, Nm);
            T : constant String :=
              Value_Type (Rules, Nm);
         begin
            if J = 0 and then Scalar_Rust_Type (Nm) = ""
              and then HBNF_Grammar.Is_Wire_Rule (Nm)
            then
               P (Ind, "match emit_bits_" & Nm & "(&" & Expr & ") {");
               P (Ind + 1, "Ok((b_, nb_)) => {");
               P (Ind + 2, "if nb_ % 8 != 0 { w.badw(""`" & Nm
                  & "` does not end on an octet, so it cannot be written as text""); }");
               P (Ind + 2, "else { w.put(&b_[..nb_ / 8]); }");
               P (Ind + 1, "}");
               P (Ind + 1, "Err(m_) => w.badw(&m_),");
               P (Ind, "}");
            elsif J > 0 and then Infos (J).Kind = Scalar
              and then not Rules (J).Pattern.Is_Empty
              and then (for all X of Rules (J).Pattern =>
                          X.Kind = Literal and then X.Min = 1 and then X.Max = 1)
            then
               --  a rule that is one literal: the literal is its value
               P (Ind, "w.lit(" & Gap & ", b"""
                  & Rust_Escape (Lit_Text (J)) & """);");
            elsif J > 0 and then Infos (J).Kind in Struct | List | Enum and then Scalar_Rust_Type (Nm) = "" then
               P (Ind, "wr_" & Rust_Snake (Nm) & "(w, &" & Expr & ");");
            elsif Alias_Leaf (Nm) > 0 and then Scalar_Rust_Type (Nm) = "" then
               --  a rule that is only another (`hostfrom = hostatom`): that rule writes it
               P (Ind, "wr_" & Rust_Snake (To_String (Rules (Alias_Leaf (Nm)).Name)) & "(w, &" & Expr & ");");
            elsif T = "String" then
               P (Ind, "w." & (if Has_Str (Nm) then "str" else "tok") & "("
                  & Gap & ", " & Expr & ".as_bytes(), " & Scan_Of (Nm) & ");");
            elsif T = "bool" then
               P (Ind, "w.tok(" & Gap & ", if " & Expr
                  & " { b""yes"" } else { b""no"" }, " & Scan_Of ("word") & ");");
            elsif T'Length > 1 and then T (T'First) in 'i' | 'u' then
               P (Ind, "w.tok(" & Gap & ", format!(""{}"", " & Expr
                  & ").as_bytes(), " & Scan_Of ("int") & ");");
            else
               P (Ind, Bad ("`" & Nm & "` is not a value the writer knows how to write"));
            end if;
         end Value;

         --  The elements of a sequence, through accessor Acc.
         procedure Elements
           (Idx : Natural; Els : Element_Vectors.Vector; Acc, Gap : String;
            Ind : Natural; Alt_Ok : Boolean := False; Alt_Off : Natural := 0) is
            --  `x as K`: how x is written, for the `$K` that writes it again
            Tag_Name, Tag_Nm, Tag_Ex : String_Vectors.Vector;
            Last_Nm, Last_Ex : Unbounded_String;
         begin
            if (for some X of Els => X.Kind = Alt) then
               if not Alt_Ok then
                  P (Ind, Bad ("an alternation inside a group is not recorded in a Rust tree, so it is not written yet"));
                  return;
               end if;
               --  one branch per alternative, chosen by the one the parser took
               declare
                  St : Natural := 1;
                  Br : Natural := 0;
                  Nn : constant Natural := Natural (Els.Length);
               begin
                  P (Ind, "match " & Acc & "_alt {");
                  for K in 1 .. Nn + 1 loop
                     if K > Nn or else Els (K).Kind = Alt then
                        Br := Br + 1;
                        declare
                           Sub : Element_Vectors.Vector;
                        begin
                           for J in St .. K - 1 loop
                              Sub.Append (Els (J));
                           end loop;
                           P (Ind + 1, Img (Br + Alt_Off) & " => {");
                           Elements (Idx, Sub, Acc, Gap, Ind + 2);
                           P (Ind + 1, "}");
                        end;
                        St := K + 1;
                     end if;
                  end loop;
                  P (Ind + 1, "_ => { " & Bad ("no alternative was recorded (generate with --writer)") & " }");
                  P (Ind, "}");
               end;
               return;
            end if;
            for E of Els loop
               case E.Kind is
                  when Literal =>
                     P (Ind, "w.lit(" & Gap & ", b""" & Rust_Escape (To_String (E.Lit)) & """);");
                  when Name =>
                     declare
                        Nm : constant String := To_String (E.Name);
                        F  : constant String := Acc & Rust_Field (Nm);
                     begin
                        if E.Min /= 1 or else E.Max /= 1 then
                           P (Ind, "for e_ in &" & F & " {");
                           Value (Nm, "(*e_)", Gap, Ind + 1);
                           P (Ind, "}");
                        elsif Is_Back (Backs, Idx, Nm) then
                           P (Ind, "if let Some(c_) = &" & F & " {");
                           Value (Nm, "(*c_)", Gap, Ind + 1);
                           P (Ind, "}");
                        else
                           Value (Nm, F, Gap, Ind);
                           Last_Nm := To_Unbounded_String (Nm);
                           Last_Ex := To_Unbounded_String (F);
                        end if;
                     end;
                  when Block =>
                     if E.Op = B_As and then Last_Nm /= Null_Unbounded_String then
                        Tag_Name.Append (E.Ctx);
                        Tag_Nm.Append (Last_Nm);
                        Tag_Ex.Append (Last_Ex);
                     elsif E.Op = B_Same and then E.Path /= Null_Unbounded_String then
                        for T in 1 .. Natural (Tag_Name.Length) loop
                           if Tag_Name (T) = E.Ctx then
                              P (Ind, "w.lit(" & Gap & ", b""" & Rust_Escape (To_String (E.Path)) & """);");
                              Value (To_String (Tag_Nm (T)), To_String (Tag_Ex (T)), "false", Ind);
                           end if;
                        end loop;
                     elsif E.Op = B_Same then
                        for T in 1 .. Natural (Tag_Name.Length) loop
                           if Tag_Name (T) = E.Ctx then
                              Value (To_String (Tag_Nm (T)), To_String (Tag_Ex (T)), Gap, Ind);
                           end if;
                        end loop;
                     end if;
                  when Group =>
                     if E.Min /= 1 or else E.Max /= 1 then
                        P (Ind, Bad ("a repeated group inside a sequence"));
                     else
                        Elements (Idx, E.Items, Acc, Gap, Ind);
                     end if;
                  when others =>
                     P (Ind, Bad ("an element the writer does not know"));
               end case;
            end loop;
         end Elements;


         function Ref_Name (Idx : Natural) return String is
           (Rust_Snake (To_String (Rules (Idx).Name)));
      begin
         P (0, "// ---- write (the tree as text, canonical) ----");
         P (0, "type BnfScan = fn(&[u8], usize, usize) -> usize;");
         P (0, "/// A pretty-printer's say in how the tree is written.  `before` is asked before each");
         P (0, "/// token or literal and returns what goes before it (None: the writer's own spacing);");
         P (0, "/// `replace` may give other text for it; `enter` and `leave` are called on entering and");
         P (0, "/// leaving each node, with its rule's name.");
         P (0, "pub trait Layout {");
         P (1, "fn before(&mut self, _s: &str) -> Option<String> { None }");
         P (1, "fn replace(&mut self, _s: &str) -> Option<String> { None }");
         P (1, "fn enter(&mut self, _rule: &str) {}");
         P (1, "fn leave(&mut self, _rule: &str) {}");
         P (0, "}");
         P (0, "");
         P (0, "struct BnfW<'a> {");
         P (1, "buf: Vec<u8>,");
         P (1, "last: u8,");
         P (1, "bad: Option<String>,");
         P (1, "pscan: Option<BnfScan>,");
         P (1, "ptxt: Vec<u8>,");
         P (1, "lay: Option<&'a mut dyn Layout>,");
         P (0, "}");
         P (0, "");
         P (0, "impl<'a> BnfW<'a> {");
         P (1, "fn enter(&mut self, rule: &str) {");
         P (2, "if let Some(l) = self.lay.as_mut() { l.enter(rule); }");
         P (1, "}");
         P (0, "");
         P (1, "fn leave(&mut self, rule: &str) {");
         P (2, "if let Some(l) = self.lay.as_mut() { l.leave(rule); }");
         P (1, "}");
         P (0, "");
         P (1, "fn badw(&mut self, why: &str) {");
         P (2, "if self.bad.is_none() { self.bad = Some(why.to_string()); }");
         P (1, "}");
         P (0, "");
         P (1, "fn put(&mut self, s: &[u8]) {");
         P (2, "self.buf.extend_from_slice(s);");
         P (2, "if let Some(c) = s.last() { self.last = *c; }");
         P (1, "}");
         P (0, "");
         P (1, "fn delim(c: u8) -> bool {");
         P (2, "c != 0 && b""()[],;"".contains(&c)");
         P (1, "}");
         P (0, "");
         P (1, "// Would the item just written, with mid and s after it, still end where it");
         P (1, "// did when the grammar's own scanner reads it?");
         P (1, "fn fits(&self, mid: &[u8], s: &[u8]) -> bool {");
         P (2, "let mut t = self.ptxt.clone();");
         P (2, "t.extend_from_slice(mid);");
         P (2, "t.extend_from_slice(s);");
         P (2, "(self.pscan.unwrap())(&t, 0, t.len()) == self.ptxt.len()");
         P (1, "}");
         P (0, "");
         P (1, "// What goes between the last item and s: nothing, a blank or a newline, the");
         P (1, "// first that keeps the last item from reading on into s.");
         P (1, "fn between(&mut self, gap: bool, s: &[u8]) {");
         P (2, "if self.buf.is_empty() || s.is_empty() { return; }");
         P (2, "let a = self.last;");
         P (2, "let b = s[0];");
         P (2, "let pref: &[u8] = if gap && a > b' ' && b > b' ' && !Self::delim(a) && !Self::delim(b) { b"" "" } else { b"""" };");
         P (2, "if self.pscan.is_some() && a > b' ' {");
         P (3, "let c: [&[u8]; 3] = [pref, b"" "", b""\n""];");
         P (3, "let n = if gap { 3 } else { 1 };");
         P (3, "for x in &c[..n] {");
         P (4, "if self.fits(x, s) {");
         P (5, "self.put(x);");
         P (5, "return;");
         P (4, "}");
         P (3, "}");
         P (3, "self.badw(""two items cannot be written apart: the first would read on into the second"");");
         P (3, "return;");
         P (2, "}");
         P (2, "self.put(pref);");
         P (1, "}");
         P (0, "");
         P (1, "fn text(&mut self, gap: bool, s: &[u8], scan: Option<BnfScan>) {");
         P (2, "let st = String::from_utf8_lossy(s).into_owned();");
         P (2, "let sep = if s.is_empty() { None } else { self.lay.as_mut().and_then(|l| l.before(&st)) };");
         P (2, "match sep {");
         P (3, "Some(x) => self.put(x.as_bytes()),");
         P (3, "None => self.between(gap, s),");
         P (2, "}");
         P (2, "let mut out: Vec<u8> = s.to_vec();");
         P (2, "if !s.is_empty() {");
         P (3, "if let Some(r) = self.lay.as_mut().and_then(|l| l.replace(&st)) { out = r.into_bytes(); }");
         P (2, "}");
         P (2, "self.put(&out);");
         P (2, "self.pscan = scan;");
         P (2, "if scan.is_some() {");
         P (3, "self.ptxt.clear();");
         P (3, "self.ptxt.extend_from_slice(&out);");
         P (2, "}");
         P (1, "}");
         P (0, "");
         P (1, "fn lit(&mut self, gap: bool, s: &[u8]) {");
         P (2, "self.text(gap, s, None);");
         P (1, "}");
         P (0, "");
         P (1, "fn tok(&mut self, gap: bool, s: &[u8], scan: Option<BnfScan>) {");
         P (2, "self.text(gap, s, scan);");
         P (1, "}");
         P (0, "");
         P (1, "fn str(&mut self, gap: bool, s: &[u8], scan: Option<BnfScan>) {");
         P (2, "let mut t: Vec<u8> = vec![b'""'];");
         P (2, "for &c in s {");
         P (3, "if c == b'""' || c == b'\\' { t.push(b'\\'); }");
         P (3, "t.push(c);");
         P (2, "}");
         P (2, "t.push(b'""');");
         P (2, "self.text(gap, &t, scan);");
         P (1, "}");
         P (0, "}");
         P (0, "");
         for I in 1 .. N loop
            declare
               R    : constant Rule := Rules (I);
               NM   : constant String := To_String (R.Name);
               Info : constant Rule_Info := Infos (I);
               Gap  : constant String :=
                 (if R.Whitespace /= Null_Unbounded_String then "true" else "false");
               Fn   : constant String := Ref_Name (I);
            begin
               case Info.Kind is
                  when Struct =>
                     P (0, "fn wr_" & Fn & "(w: &mut BnfW<'_>, n: &" & Rust_Type (NM) & ") {");
                     P (1, "let _ = &n;");
                     P (1, "w.enter(" & """" & Rust_Escape (NM) & """" & ");");
                     if Natural (R.Pattern.Length) = 1
                       and then R.Pattern (1).Kind = Group
                     then
                        Elements (I, R.Pattern (1).Items, "n.", Gap, 1);
                     else
                        Elements (I, R.Pattern, "n.", Gap, 1, Struct_Alt (R, Info));
                     end if;
                     P (1, "w.leave(" & """" & Rust_Escape (NM) & """" & ");");
                     P (0, "}");
                     P (0, "");
                  when List =>
                     P (0, "fn wr_" & Fn & "(w: &mut BnfW<'_>, n: &Vec<" & Elem_Type (I) & ">) {");
                     P (1, "let _ = &n;");
                     P (1, "w.enter(" & """" & Rust_Escape (NM) & """" & ");");
                     declare
                        Nl : constant String :=
                          (if I = 1 and then HBNF_Grammar.Statements
                           then " w.lit(false, b""\n"");" else "");
                     begin
                        if Info.Elem_Members.Is_Empty and then Info.Elem_Name = Null_Unbounded_String then
                           --  repeated literals: each element is the text it matched
                           P (1, "for e_ in n { w.lit(" & Gap & ", e_.as_bytes());" & Nl & " }");
                        elsif not Info.Elem_Members.Is_Empty and then R.Left_Bases > 0 then
                           P (1, "for (i_, e_) in n.iter().enumerate() {");
                           P (2, "if i_ == 0 {");
                           Elements (I, Base_Branches (R), "e_.", Gap, 3, True, 0);
                           P (2, "} else {");
                           Elements (I, Tail_Branches (R), "e_.", Gap, 3, True,
                                     Alt_Labels_Count (Base_Branches (R)));
                           P (2, "}");
                           if Nl /= "" then
                              P (2, Nl);
                           end if;
                           P (1, "}");
                        elsif not Info.Elem_Members.Is_Empty then
                           P (1, "for e_ in n {");
                           Elements (I, R.Pattern (1).Items, "e_.", Gap, 2, Entry_Alt (R, Info));
                           if Nl /= "" then
                              P (2, Nl);
                           end if;
                           P (1, "}");
                        else
                           P (1, "for e_ in n {");
                           Value (To_String (Info.Elem_Name), "(*e_)", Gap, 2);
                           if Nl /= "" then
                              P (2, Nl);
                           end if;
                           P (1, "}");
                        end if;
                     end;
                     P (1, "w.leave(" & """" & Rust_Escape (NM) & """" & ");");
                     P (0, "}");
                     P (0, "");
                  when Enum =>
                     declare
                        Names : constant String_Vectors.Vector :=
                          Enum_Names (Info.Literals);
                     begin
                        P (0, "fn wr_" & Fn & "(w: &mut BnfW<'_>, v: &" & Rust_Type (NM) & ") {");
                        P (1, "match v {");
                        for K in 1 .. Natural (Info.Literals.Length) loop
                           P (2, Rust_Type (NM) & "::" & Rust_Type (NM) & "_"
                              & To_String (Names (K)) & " => w.lit(" & Gap & ", b"""
                              & Rust_Escape (To_String (Info.Literals (K))) & """),");
                        end loop;
                        P (2, "#[allow(unreachable_patterns)] _ => {}");
                        P (1, "}");
                        P (0, "}");
                        P (0, "");
                     end;
                  when Scalar =>
                     null;
               end case;
            end;
         end loop;
         if Infos (1).Kind in Struct | List then
            declare
               R      : constant Rule := Rules (1);
               Root_T : constant String :=
                 (if Infos (1).Kind = Struct then Rust_Type (To_String (R.Name))
                  elsif Natural (R.Pattern.Length) = 1
                    and then R.Pattern (1).Kind = Name
                    and then (R.Pattern (1).Min /= 1 or else R.Pattern (1).Max /= 1)
                  then
                     "Vec<" & (if Scalar_Rust_Type (To_String (R.Pattern (1).Name)) /= ""
                               then Scalar_Rust_Type (To_String (R.Pattern (1).Name))
                               else Rust_Type (To_String (R.Pattern (1).Name))) & ">"
                  else "Vec<" & Rust_Type (To_String (R.Name)) & "Entry>");
            begin
               P (0, "/// The tree as text, or why a node cannot be written.");
               P (0, "pub fn write_" & Ref_Name (1) & "(root: &" & Root_T
                  & ") -> Result<Vec<u8>, String> {");
               P (1, "write_" & Ref_Name (1) & "_with(root, None)");
               P (0, "}");
               P (0, "");
               P (0, "/// The same, with a pretty-printer's say (Layout).");
               P (0, "pub fn write_" & Ref_Name (1) & "_with(root: &" & Root_T
                  & ", lay: Option<&mut dyn Layout>) -> Result<Vec<u8>, String> {");
               P (1, "let mut w = BnfW { buf: Vec::new(), last: 0, bad: None, pscan: None, ptxt: Vec::new(), lay };");
               P (1, "wr_" & Ref_Name (1) & "(&mut w, root);");
               P (1, "match w.bad {");
               P (2, "Some(b) => Err(b),");
               P (2, "None => Ok(w.buf),");
               P (1, "}");
               P (0, "}");
               P (0, "");
            end;
         elsif Alias_Leaf (To_String (Rules (1).Name)) > 0 then
            --  a root that is only another rule (`json = value`) is written by that rule
            declare
               T : constant Natural := Alias_Leaf (To_String (Rules (1).Name));
            begin
               P (0, "/// The tree as text, or why a node cannot be written.");
               P (0, "pub fn write_" & Ref_Name (1) & "(root: &" & Rust_Type (To_String (Rules (1).Name))
                  & ") -> Result<Vec<u8>, String> {");
               P (1, "write_" & Ref_Name (1) & "_with(root, None)");
               P (0, "}");
               P (0, "");
               P (0, "/// The same, with a pretty-printer's say (Layout).");
               P (0, "pub fn write_" & Ref_Name (1) & "_with(root: &" & Rust_Type (To_String (Rules (1).Name))
                  & ", lay: Option<&mut dyn Layout>) -> Result<Vec<u8>, String> {");
               P (1, "let mut w = BnfW { buf: Vec::new(), last: 0, bad: None, pscan: None, ptxt: Vec::new(), lay };");
               P (1, "wr_" & Ref_Name (T) & "(&mut w, root);");
               P (1, "match w.bad {");
               P (2, "Some(b) => Err(b),");
               P (2, "None => Ok(w.buf),");
               P (1, "}");
               P (0, "}");
               P (0, "");
            end;
         end if;
      end Emit_Writer;

      --  The tree as nodes (--ast): `Node` is any struct or list element of the
      --  tree, `node_walk` visits them (enter, leave, skip, stop), `node_kids`
      --  lists a node's members, and `node_dump` writes the S-expression C's
      --  node_dump writes, so a tree dumps the same in every language.  Plain
      --  Rust over the types above; the walker knows nothing of the grammar.
      procedure Emit_Ast (Buf : in out U) is

         procedure P (Ind : Natural; S : String) is
         begin
            Append (Buf, [1 .. 4 * Ind => ' ']);
            Append (Buf, S);
            Append (Buf, LF);
         end P;

         function Q (S : String) return String is ("""" & Rust_Escape (S) & """");

         function Walked_Kind (I : Natural) return Boolean is
           (Infos (I).Kind in Struct | List);

         --  The Rust type of one element of list rule I.
         function Elem_Type (I : Natural) return String is
            Info : constant Rule_Info := Infos (I);
         begin
            if not Info.Elem_Members.Is_Empty then
               return Rust_Type (To_String (Rules (I).Name)) & "Entry";
            elsif Info.Elem_Name /= Null_Unbounded_String then
               return Rust_Type_Of (Rules, To_String (Info.Elem_Name));
            end if;
            return "String";
         end Elem_Type;

         --  The struct or list a reference ends at, chasing scalar aliases.
         function Leaf (Ref : String) return Natural is
            J    : Natural := Find (Rules, Ref);
            Hops : Natural := 0;
         begin
            while J > 0 and then Hops < 20 and then Infos (J).Kind = Scalar loop
               Hops := Hops + 1;
               declare
                  Pt : constant Element_Vectors.Vector := Rules (J).Pattern;
               begin
                  if Natural (Pt.Length) = 1 and then Pt (1).Kind = Name
                    and then Pt (1).Min = 1 and then Pt (1).Max = 1
                  then
                     J := Find (Rules, To_String (Pt (1).Name));
                  else
                     J := 0;
                  end if;
               end;
            end loop;
            if J > 0 and then Hops < 20 and then Infos (J).Kind in Struct | List then
               return J;
            end if;
            return 0;
         end Leaf;

         function Variant (I : Natural) return String is
           (Rust_Type (To_String (Rules (I).Name)));

         --  Push the kid for member Nm, whose field is Expr; Base_Index is
         --  the first of its elements when it is a repeated reference.
         procedure Kid (Idx : Natural; Nm : String; Is_List : Boolean;
                        Expr : String; Ind : Natural)
         is
            L   : constant Natural := Leaf (Nm);
            Lbl : constant String := Q (Member_Label (Nm));
            J   : constant Natural := Find (Rules, Nm);
            T   : constant String :=
              Value_Type (Rules, Nm);

            procedure Push (Index, Val : String) is
            begin
               P (Ind, "v.push(Kid { name: " & Lbl & ", index: " & Index
                  & ", value: " & Val & " });");
            end Push;
         begin
            if Back_Target (Backs, Idx, Nm) > 0 then
               P (Ind, "if let Some(c) = &" & Expr & " {");
               Push ("None", "Val::Node(Node::" & Variant (Back_Target (Backs, Idx, Nm)) & "(c))");
               P (Ind, "}");
            elsif L > 0 and then Infos (L).Kind = Struct and then Scalar_Rust_Type (Nm) = "" then
               if Is_List then
                  P (Ind, "for (i, e) in " & Expr & ".iter().enumerate() {");
                  Push ("Some(i)", "Val::Node(Node::" & Variant (L) & "(e))");
                  P (Ind, "}");
               else
                  Push ("None", "Val::Node(Node::" & Variant (L) & "(&" & Expr & "))");
               end if;
            elsif L > 0 and then Infos (L).Kind = List and then Scalar_Rust_Type (Nm) = "" then
               P (Ind, "for (i, e) in " & Expr & ".iter().enumerate() {");
               Push ("Some(i)", "Val::Node(Node::" & Variant (L) & "(e))");
               P (Ind, "}");
            elsif J > 0 and then Infos (J).Kind = Enum and then Scalar_Rust_Type (Nm) = "" then
               declare
                  Names : constant String_Vectors.Vector :=
                    Enum_Names (Infos (J).Literals);
                  RT    : constant String := Rust_Type (Nm);
               begin
                  P (Ind, "{");
                  P (Ind + 1, "let s = match " & Expr & " {");
                  for K in 1 .. Natural (Infos (J).Literals.Length) loop
                     P (Ind + 2, RT & "::" & RT & "_" & To_String (Names (K))
                        & " => " & Q (To_String (Infos (J).Literals (K))) & ",");
                  end loop;
                  P (Ind + 2, "#[allow(unreachable_patterns)] _ => ""?"",");
                  P (Ind + 1, "};");
                  Push ("None", "Val::Enum(s)");
                  P (Ind, "}");
               end;
            elsif T = "String" then
               if Is_List then
                  P (Ind, "for (i, e) in " & Expr & ".iter().enumerate() {");
                  Push ("Some(i)", "Val::Str(e)");
                  P (Ind, "}");
               else
                  Push ("None", "Val::Str(&" & Expr & ")");
               end if;
            elsif T = "bool" then
               Push ("None", "Val::Bool(" & Expr & ")");
            elsif T'Length > 1 and then T (T'First) = 'i' then
               Push ("None", "Val::Int(" & Expr & " as i64)");
            elsif T'Length > 1 and then T (T'First) = 'u' then
               Push ("None", "Val::UInt(" & Expr & " as u64)");
            end if;
         end Kid;

         --  The members of a node, all of them or those of the alternative it
         --  took.
         procedure Members
           (Idx : Natural; Alts_Of : Element_Vectors.Vector; Has_Alts : Boolean;
            All_Members : Member_Vectors.Vector; Bare : Boolean; Ind : Natural)
         is
         begin
            if not Has_Alts then
               for M of All_Members loop
                  Kid (Idx, To_String (M.Name), M.Is_List and then not Bare,
                       "x." & Rust_Field (To_String (M.Name)), Ind);
               end loop;
               return;
            end if;
            P (Ind, "match x._alt {");
            declare
               St : Natural := 1;
               Br : Natural := 0;
               Nn : constant Natural := Natural (Alts_Of.Length);
            begin
               for K in 1 .. Nn + 1 loop
                  if K > Nn or else Alts_Of (K).Kind = Alt then
                     Br := Br + 1;
                     declare
                        Sub  : Element_Vectors.Vector;
                        Ms   : Member_Vectors.Vector;
                        Lits : String_Vectors.Vector;
                        Hasa : Boolean := False;
                     begin
                        for J in St .. K - 1 loop
                           Sub.Append (Alts_Of (J));
                        end loop;
                        Collect (Sub, Ms, Lits, Hasa);
                        P (Ind + 1, Img (Br) & " => {");
                        for M of Ms loop
                           Kid (Idx, To_String (M.Name), M.Is_List and then not Bare,
                                "x." & Rust_Field (To_String (M.Name)), Ind + 2);
                        end loop;
                        P (Ind + 1, "}");
                     end;
                     St := K + 1;
                  end if;
               end loop;
            end;
            P (Ind + 1, "_ => {}");
            P (Ind, "}");
         end Members;

         function Has_Alts (I : Natural) return Boolean is
           (Struct_Alt (Rules (I), Infos (I))
            or else (Entry_Alt (Rules (I), Infos (I)) and then Rules (I).Left_Bases = 0));

         function Alt_Els (I : Natural) return Element_Vectors.Vector is
           (if Infos (I).Kind = Struct then Rules (I).Pattern
            else Rules (I).Pattern (1).Items);

      begin
         P (0, "// ---- the tree as nodes: walk and dump (--ast) ----");
         P (0, "#[derive(Clone, Copy)]");
         P (0, "pub enum Node<'a> {");
         for I in 1 .. N loop
            if Walked_Kind (I) then
               P (1, Variant (I) & "(&'a " & (if Infos (I).Kind = Struct
                                                 then Rust_Type (To_String (Rules (I).Name))
                                                 else Elem_Type (I)) & "),");
            end if;
         end loop;
         P (0, "}");
         P (0, "");
         P (0, "pub enum Val<'a> { Node(Node<'a>), Str(&'a str), Int(i64), UInt(u64), Bool(bool), Enum(&'static str) }");
         P (0, "/// A member of a node: its name, the place in a list if it is an element, and what it holds.");
         P (0, "pub struct Kid<'a> { pub name: &'static str, pub index: Option<usize>, pub value: Val<'a> }");
         P (0, "pub enum Walk { Continue, Skip, Stop }");
         P (0, "");
         P (0, "pub fn node_kind_name(n: Node) -> &'static str {");
         P (1, "match n {");
         for I in 1 .. N loop
            if Walked_Kind (I) then
               P (2, "Node::" & Variant (I) & "(_) => " & Q (To_String (Rules (I).Name)) & ",");
            end if;
         end loop;
         P (1, "}");
         P (0, "}");
         P (0, "");
         P (0, "/// Which alternative a node took, from 1; 0 for a node whose rule has none recorded.");
         P (0, "pub fn node_alt(n: Node) -> usize {");
         P (1, "match n {");
         for I in 1 .. N loop
            if Walked_Kind (I) and then Has_Alts (I) then
               P (2, "Node::" & Variant (I) & "(x) => x._alt as usize,");
            end if;
         end loop;
         P (2, "#[allow(unreachable_patterns)] _ => 0,");
         P (1, "}");
         P (0, "}");
         P (0, "");
         P (0, "pub fn node_alt_name(n: Node, alt: usize) -> &'static str {");
         P (1, "match n {");
         for I in 1 .. N loop
            if Walked_Kind (I) and then Has_Alts (I) then
               P (2, "Node::" & Variant (I) & "(_) => match alt {");
               declare
                  Els : constant Element_Vectors.Vector := Alt_Els (I);
                  Nb  : Natural := 1;
               begin
                  for X of Els loop
                     if X.Kind = Alt then
                        Nb := Nb + 1;
                     end if;
                  end loop;
                  for B in 1 .. Nb loop
                     P (3, Img (B) & " => " & Q (Alt_Label (Els, B)) & ",");
                  end loop;
               end;
               P (3, "_ => """",");
               P (2, "},");
            end if;
         end loop;
         P (2, "#[allow(unreachable_patterns)] _ => """",");
         P (1, "}");
         P (0, "}");
         P (0, "");
         P (0, "/// The members of a node, in the order the grammar has them (those of the alternative it took).");
         P (0, "pub fn node_kids<'a>(n: Node<'a>) -> Vec<Kid<'a>> {");
         P (1, "let mut v: Vec<Kid<'a>> = Vec::new();");
         P (1, "match n {");
         for I in 1 .. N loop
            if Walked_Kind (I) then
               declare
                  Info : constant Rule_Info := Infos (I);
               begin
                  P (2, "Node::" & Variant (I) & "(x) => {");
                  if Info.Kind = Struct then
                     Members (I, Alt_Els (I), Has_Alts (I), Info.Members, False, 3);
                  elsif not Info.Elem_Members.Is_Empty then
                     Members (I, Alt_Els (I), Has_Alts (I), Info.Elem_Members, True, 3);
                  elsif Info.Elem_Name /= Null_Unbounded_String then
                     declare
                        EN : constant String := To_String (Info.Elem_Name);
                        L  : constant Natural := Leaf (EN);
                     begin
                        if L > 0 and then Infos (L).Kind = Struct then
                           P (3, "v.push(Kid { name: " & Q (Member_Label (EN))
                              & ", index: None, value: Val::Node(Node::" & Variant (L) & "(x)) });");
                        elsif Resolve_Type (Rules, EN) = "String" then
                           P (3, "v.push(Kid { name: " & Q (Member_Label (EN))
                              & ", index: None, value: Val::Str(x) });");
                        else
                           P (3, "let _ = x;");
                        end if;
                     end;
                  else
                     P (3, "v.push(Kid { name: ""value"", index: None, value: Val::Str(x) });");
                  end if;
                  P (2, "}");
               end;
            end if;
         end loop;
         P (1, "}");
         P (1, "v");
         P (0, "}");
         P (0, "");
         P (0, "/// Enter and leave every node under n; enter answers Continue, Skip (no descent, no leave) or Stop.");
         P (0, "pub trait Walker {");
         P (1, "fn enter(&mut self, _n: Node) -> Walk { Walk::Continue }");
         P (1, "fn leave(&mut self, _n: Node) -> Walk { Walk::Continue }");
         P (0, "}");
         P (0, "");
         P (0, "/// False if the walk was stopped.");
         P (0, "pub fn node_walk(n: Node, w: &mut impl Walker) -> bool {");
         P (1, "match w.enter(n) {");
         P (2, "Walk::Stop => return false,");
         P (2, "Walk::Skip => return true,");
         P (2, "Walk::Continue => {}");
         P (1, "}");
         P (1, "for k in node_kids(n) {");
         P (2, "if let Val::Node(c) = k.value {");
         P (3, "if !node_walk(c, w) { return false; }");
         P (2, "}");
         P (1, "}");
         P (1, "!matches!(w.leave(n), Walk::Stop)");
         P (0, "}");
         P (0, "");
         P (0, "fn dump_into(s: &mut String, n: Node) {");
         P (1, "s.push('(');");
         P (1, "s.push_str(node_kind_name(n));");
         P (1, "let a = node_alt(n);");
         P (1, "if a != 0 { s.push('['); s.push_str(node_alt_name(n, a)); s.push(']'); }");
         P (1, "for k in node_kids(n) {");
         P (2, "s.push(' ');");
         P (2, "s.push_str(k.name);");
         P (2, "if let Some(i) = k.index { s.push_str(&format!(""[{}]"", i)); }");
         P (2, "s.push('=');");
         P (2, "match k.value {");
         P (3, "Val::Node(c) => dump_into(s, c),");
         P (3, "Val::Str(t) => {");
         P (4, "s.push('""');");
         P (4, "for c in t.chars() {");
         P (5, "if c == '""' || c == '\\' { s.push('\\'); }");
         P (5, "if c == '\n' { s.push_str(""\\n""); } else { s.push(c); }");
         P (4, "}");
         P (4, "s.push('""');");
         P (3, "}");
         P (3, "Val::Int(i) => s.push_str(&i.to_string()),");
         P (3, "Val::UInt(u) => s.push_str(&u.to_string()),");
         P (3, "Val::Bool(b) => s.push_str(if b { ""true"" } else { ""false"" }),");
         P (3, "Val::Enum(e) => s.push_str(e),");
         P (2, "}");
         P (1, "}");
         P (1, "s.push(')');");
         P (0, "}");
         P (0, "");
         P (0, "/// Two nodes are equal when their dumps are: same rules, alternatives, members and values.");
         P (0, "pub fn node_equal(a: Node, b: Node) -> bool { node_dump(a) == node_dump(b) }");
         P (0, "");
         P (0, "/// The S-expression of a node: (kind[alternative] member=value ...).");
         P (0, "pub fn node_dump(n: Node) -> String {");
         P (1, "let mut s = String::new();");
         P (1, "dump_into(&mut s, n);");
         P (1, "s");
         P (0, "}");
         P (0, "");
         if Spans_On then
            P (0, "/// Where a node is in the text: its first and last byte + 1 (the blanks before it are not in it).");
            P (0, "pub fn node_span(n: Node) -> Option<(usize, usize)> {");
            P (1, "match n {");
            for I in 1 .. N loop
               if Walked_Kind (I) then
                  declare
                     Info : constant Rule_Info := Infos (I);
                     L    : constant Natural :=
                       (if Info.Kind = List and then Info.Elem_Members.Is_Empty
                             and then Info.Elem_Name /= Null_Unbounded_String
                        then Leaf (To_String (Info.Elem_Name)) else 0);
                  begin
                     if Has_Span (Info) or else (L > 0 and then Has_Span (Infos (L))) then
                        P (2, "Node::" & Variant (I) & "(x) => Some((x._pos, x._end)),");
                     end if;
                  end;
               end if;
            end loop;
            P (2, "#[allow(unreachable_patterns)] _ => None,");
            P (1, "}");
            P (0, "}");
            P (0, "");
            P (0, "/// The line and the column, both from 1, of a byte offset of text.");
            P (0, "pub fn node_where(text: &str, pos: usize) -> (usize, usize) {");
            P (1, "let (mut l, mut c) = (1usize, 1usize);");
            P (1, "for (i, ch) in text.bytes().enumerate() {");
            P (2, "if i >= pos { break; }");
            P (2, "if ch == b'\n' { l += 1; c = 1; } else { c += 1; }");
            P (1, "}");
            P (1, "(l, c)");
            P (0, "}");
            P (0, "");
         end if;
         if Parents_On then
            P (0, "fn node_addr(n: Node) -> usize {");
            P (1, "match n {");
            for I in 1 .. N loop
               if Walked_Kind (I) then
                  P (2, "Node::" & Variant (I) & "(x) => x as *const _ as usize,");
               end if;
            end loop;
            P (1, "}");
            P (0, "}");
            P (0, "");
            P (0, "/// Which node holds each node (--parents): built by `link_<root>`, read by `parent`.");
            P (0, "pub struct Parents<'a> { map: std::collections::HashMap<(usize, &'static str), Node<'a>> }");
            P (0, "impl<'a> Parents<'a> {");
            P (1, "/// The node that holds n, or None for a root.");
            P (1, "pub fn parent(&self, n: Node) -> Option<Node<'a>> {");
            P (2, "self.map.get(&(node_addr(n), node_kind_name(n))).copied()");
            P (1, "}");
            P (0, "}");
            P (0, "fn link_into<'a>(map: &mut std::collections::HashMap<(usize, &'static str), Node<'a>>, n: Node<'a>) {");
            P (1, "for k in node_kids(n) {");
            P (2, "if let Val::Node(c) = k.value {");
            P (3, "map.insert((node_addr(c), node_kind_name(c)), n);");
            P (3, "link_into(map, c);");
            P (2, "}");
            P (1, "}");
            P (0, "}");
            P (0, "");
         end if;
         --  the whole tree
         declare
            R  : constant Rule := Rules (1);
            RN : constant String := Rust_Snake (To_String (R.Name));
         begin
            if Infos (1).Kind = Struct then
               P (0, "pub fn walk_" & RN & "(root: &" & Rust_Type (To_String (R.Name))
                  & ", w: &mut impl Walker) -> bool { node_walk(Node::" & Variant (1)
                  & "(root), w) }");
               P (0, "pub fn dump_" & RN & "(root: &" & Rust_Type (To_String (R.Name))
                  & ") -> String { node_dump(Node::" & Variant (1) & "(root)) }");
               if Parents_On then
                  P (0, "pub fn link_" & RN & "(root: &" & Rust_Type (To_String (R.Name))
                     & ") -> Parents<'_> {");
                  P (1, "let mut map = std::collections::HashMap::new();");
                  P (1, "link_into(&mut map, Node::" & Variant (1) & "(root));");
                  P (1, "Parents { map }");
                  P (0, "}");
               end if;
            elsif Leaf (To_String (R.Name)) > 0 and then Infos (Leaf (To_String (R.Name))).Kind = Struct then
               P (0, "pub fn walk_" & RN & "(root: &" & Rust_Type (To_String (R.Name))
                  & ", w: &mut impl Walker) -> bool { node_walk(Node::" & Variant (Leaf (To_String (R.Name)))
                  & "(root), w) }");
               P (0, "pub fn dump_" & RN & "(root: &" & Rust_Type (To_String (R.Name))
                  & ") -> String { node_dump(Node::" & Variant (Leaf (To_String (R.Name))) & "(root)) }");
            elsif Infos (1).Kind = List then
               P (0, "pub fn walk_" & RN & "(root: &[" & Elem_Type (1)
                  & "], w: &mut impl Walker) -> bool {");
               P (1, "for e in root { if !node_walk(Node::" & Variant (1) & "(e), w) { return false; } }");
               P (1, "true");
               P (0, "}");
               if Parents_On then
                  P (0, "pub fn link_" & RN & "(root: &[" & Elem_Type (1) & "]) -> Parents<'_> {");
                  P (1, "let mut map = std::collections::HashMap::new();");
                  P (1, "for e in root { link_into(&mut map, Node::" & Variant (1) & "(e)); }");
                  P (1, "Parents { map }");
                  P (0, "}");
               end if;
               P (0, "pub fn dump_" & RN & "(root: &[" & Elem_Type (1) & "]) -> String {");
               P (1, "let mut s = String::from(""(" & To_String (R.Name) & """);");
               P (1, "for e in root { s.push(' '); dump_into(&mut s, Node::" & Variant (1) & "(e)); }");
               P (1, "s.push(')');");
               P (1, "s");
               P (0, "}");
            end if;
         end;
      end Emit_Ast;

      Res : U;
   begin
      for I in 1 .. N loop
         Infos.Append (Analyze (Rules, I));
      end loop;

      Append (Res, "// generated by hbnf -- do not edit");
      Append (Res, LF);
      Append (Res, "#![allow(non_camel_case_types, dead_code)]");
      Append (Res, LF);
      Append (Res, LF);

      --  Rust needs no forward declarations or ordering: every rule emits in
      --  source order, and `Vec<T>` (heap) breaks any recursion a repetition
      --  introduces.
      for I in 1 .. N loop
         if Infos (I).Kind = List then
            Append (Res, Emit_List (I, Infos (I)));
         else
            Append (Res, Emit_Rule (I, Infos (I)));
         end if;
         Append (Res, LF);
      end loop;

      Emit_Walk (Res);
      Append (Res, LF);
      Append (Res, Hosted_Types);
      if Writer_On then
         Emit_Writer (Res);
      end if;
      if Ast_On then
         Emit_Ast (Res);
      end if;

      return To_String (Res);
   end Emit;

   function Switch_Names return String is
      R : Unbounded_String;
   begin
      for K in 1 .. HBNF_Grammar.Switch_Count loop
         if HBNF_Grammar.Is_Switch_Target (K) then
            if R /= Null_Unbounded_String then
               Append (R, ", ");
            end if;
            Append (R, HBNF_Grammar.Switch_Dotted (K));
         end if;
      end loop;
      return To_String (R);
   end Switch_Names;

   --  The methods of a parser that switches grammars: the journal of switches, and going back
   --  to a position undoes the ones after it.
   function Switch_Methods return String is
      R : Unbounded_String;
   begin
      if not HBNF_Grammar.Uses_Switch then
         return "";
      end if;
      Append (R, LF & "    // The grammar the parser is in, and the switches that put it there: a switch is an event"
        & LF & "    // at the position where its alternative ended, and going back before it undoes it."
        & LF & "    fn push_g(&mut self, g: usize) { self.ev.push((self.pos, g)); self.g = g; }"
        & LF & "    fn set_pos(&mut self, pos: usize) {"
        & LF & "        self.pos = pos;"
        & LF & "        if self.ev.last().map_or(false, |e| e.0 > pos) {"
        & LF & "            while self.ev.last().map_or(false, |e| e.0 > pos) { self.ev.pop(); }"
        & LF & "            self.g = self.ev.last().map_or(0, |e| e.1);"
        & LF & "        }"
        & LF & "    }"
        & LF & "    fn grammar_named(s: &str) -> Option<usize> {"
        & LF & "        match s {");
      for K in 1 .. HBNF_Grammar.Switch_Count loop
         if HBNF_Grammar.Is_Switch_Target (K) then
            Append (R, LF & "            """ & Rust_Escape (HBNF_Grammar.Switch_Dotted (K)) & """ => Some("
              & Img (K) & "),");
         end if;
      end loop;
      Append (R, LF & "            _ => None,"
        & LF & "        }"
        & LF & "    }");
      return To_String (R);
   end Switch_Methods;

   function Emit_Parser (Rules : HBNF_Grammar.Rule_Vectors.Vector) return String is
      Spans_Forced : constant Boolean := Force_Spans (Rules);
      pragma Unreferenced (Spans_Forced);
      --  Can a rule match the empty text?  Then a scan of length 0 is a match,
      --  not a failure (a lifted `[ x ]` of a token is such a rule).
      Nullable : constant HBNF_Lookahead.Flags :=
        HBNF_Lookahead.Nullable_Set (Rules);

      function Can_Be_Empty (Nm : String) return Boolean is
        (Find (Rules, Nm) > 0 and then Nullable (Find (Rules, Nm)));

      N : constant Natural := Natural (Rules.Length);

      --  The fields Emit declared `Option<Box<T>>`: the commit point boxes
      --  what it parsed.
      Backs : constant HBNF_Compilable.Edge_Vectors.Vector :=
        Back_Edges_Rust (Rules);

      function Is_Core (Name : String) return Boolean is
        (Scalar_Rust_Type (Name) /= "");

      function Has_Alt (Els : Element_Vectors.Vector) return Boolean is
      begin
         for E of Els loop
            if E.Kind = Alt then
               return True;
            end if;
         end loop;
         return False;
      end Has_Alt;

      --  The Rust type a rule reference denotes.
      function Rust_Type_Of (Ref : String) return String is
         S : constant String := Scalar_Rust_Type (Ref);
      begin
         if S /= "" then
            return S;
         end if;
         return Rust_Type (Ref);
      end Rust_Type_Of;

      --  A human-readable description of a core scalar.
      function Core_Desc (Name : String) return String is
      begin
         if Name = "str" or else Name = "atom" or else Name = "word" then
            return "a string";
         elsif Name = "bool" or else Name = "flag" then
            return "yes or no";
         else
            return "a number";
         end if;
      end Core_Desc;

      --  The token kind a core scalar reads.
      --  The core scanner a core scalar reads: `word`/`atom`/`bool`/`flag`
      --  read the `word` rule, `int`/`uN`/`iN` the `int` rule, `str` the `str`
      --  rule.  The rule is the grammar's own char rule when it defines one,
      --  else the built-in scanner of the same name.
      function Core_Base (Name : String) return String is
      begin
         if Name = "str" then
            return "str";
         elsif Name = "int" then
            return "int";
         elsif Name'Length >= 2
           and then (Name (Name'First) = 'u' or else Name (Name'First) = 'i')
           and then (for all C of Name (Name'First + 1 .. Name'Last)
                     => C in '0' .. '9')
         then
            return "int";
         end if;
         return "word";
      end Core_Base;

      --  The call that scans a core scalar at the parser's position.
      function Scan_Call (Name : String) return String is
        ("scan_" & Rust_Snake (Core_Base (Name))
         & "(p.text.as_bytes(), p.pos, p.text.len())");

      --  The type a number of a core scalar (int / uN / iN) is read as, or
      --  "" for another scalar.
      function Number_Type (Name : String) return String is
        (if Name = "int" then "i64"
         elsif Core_Base (Name) = "int" then Name
         else "");

      --  The extra condition that rejects a matched bareword that is a
      --  keyword (`word` must not swallow a directive's keyword), or a number
      --  that does not fit its type, and its positive form.  n is the matched
      --  length, the text starts at p.pos.
      function Scalar_Reject (Name : String) return String is
        (if Name = "atom" or else Name = "word"
         then " || is_keyword(&p.text[p.pos..p.pos + n])"
         elsif Number_Type (Name) /= ""
         then " || p.text[p.pos..p.pos + n].parse::<" & Number_Type (Name) & ">().is_err()"
         else "");

      function Scalar_Guard (Name : String) return String is
        (if Name = "atom" or else Name = "word"
         then " && !is_keyword(&p.text[p.pos..p.pos + n])"
         elsif Number_Type (Name) /= ""
         then " && p.text[p.pos..p.pos + n].parse::<" & Number_Type (Name) & ">().is_ok()"
         else "");

      --  The Rust expression that converts the matched text into a core value.
      function Scalar_Value (Name : String) return String is
         Raw : constant String := "p.text[p.pos..p.pos + n]";
      begin
         if Name = "str" then
            return "str_value(&" & Raw & ")";
         elsif Name = "atom" or else Name = "word" then
            return Raw & ".to_string()";
         elsif Name = "bool" or else Name = "flag" then
            return "matches!(&" & Raw & ", ""yes"" | ""on"" | ""true"")";
         else
            return Raw & ".parse().unwrap()";
         end if;
      end Scalar_Value;

      --  A letter-led literal is a keyword: matched by the `word` scanner, so
      --  `in` never matches the front of `input`.  Any other literal compares
      --  bytes.  (Same rule as the C backend's.)
      function Is_Keyword_Lit (S : String) return Boolean renames HBNF_Grammar.Keyword_Literal;

      --  A letter-led literal of a phrase rule is a whole word (`§26/34 & 51`): see HBNF_Grammar.Boundary_Literal.
      function Lit_Fn (Owner : Natural; No_Case : Boolean; Lit : String) return String is
      begin
         if Is_Keyword_Lit (Lit) then
            return (if No_Case then "p.expect_word_nocase" else "p.expect_word");
         elsif HBNF_Grammar.Boundary_Literal (Lit) and then Owner in 1 .. N
           and then Rules (Owner).Whitespace /= Null_Unbounded_String
         then
            return (if No_Case then "p.expect_lit_nocase_b" else "p.expect_lit_b");
         end if;
         return (if No_Case then "p.expect_lit_nocase" else "p.expect_lit");
      end Lit_Fn;

      --  The rule phrase rules skip between their elements, "" when none.
      function Whitespace_Rule_Name return String is
      begin
         for I in 1 .. N loop
            if Rules (I).Whitespace /= Null_Unbounded_String then
               return To_String (Rules (I).Whitespace);
            end if;
         end loop;
         return "";
      end Whitespace_Rule_Name;

      Ws_Name : constant String := Whitespace_Rule_Name;

      --  The words `word` must not match: the `keywords` table when there is
      --  one, else every letter-led literal in the grammar, in first-appearance
      --  order.  (As the C backend collects them.)
      function Collect_Keywords return String_Vectors.Vector is
         K : String_Vectors.Vector;

         function Present (X : U) return Boolean is
           (for some Y of K => Y = X);

         procedure Walk (Els : Element_Vectors.Vector) is
         begin
            for E of Els loop
               case E.Kind is
                  when Literal =>
                     if Is_Keyword_Lit (To_String (E.Lit))
                       and then not Present (E.Lit)
                     then
                        K.Append (E.Lit);
                     end if;
                  when Group =>
                     Walk (E.Items);
                  when others =>
                     null;
               end case;
            end loop;
         end Walk;
      begin
         if not HBNF_Grammar.Keyword_Table.Is_Empty then
            for W of HBNF_Grammar.Keyword_Table loop
               K.Append (W);
            end loop;
            return K;
         end if;
         for I in 1 .. N loop
            Walk (Rules (I).Pattern);
         end loop;
         return K;
      end Collect_Keywords;

      Keywords : constant String_Vectors.Vector := Collect_Keywords;

      --  The four core scanners a grammar may leave undefined: the compiler
      --  injects each as a C scanner action, and this backend has its own Rust for them.
      function Is_Builtin_Jet (Nm : String) return Boolean is
        (Nm = "word" or else Nm = "int" or else Nm = "str" or else Nm = "ws");

      --  The scanner a scanner action rule runs: the built-in one, or the stub for
      --  hand-written C.
      function Jet_Fn (Nm : String) return String is
        ((if Is_Builtin_Jet (Nm) then "scan_" else "jet_") & Rust_Snake (Nm));

      --  A list's element type: Vec<T> wraps the referenced rule's type (a
      --  plain reference) or the entry struct a grouped alternation builds.
      --  A group of literals only, `0*1( "log" )`: its list entries carry
      --  no field, so each is a String, as the list's type says.
      function Lit_Only (V : Element_Vectors.Vector) return Boolean is
        (for all X of V =>
           (X.Kind /= HBNF_Grammar.Name or else Is_Hidden (To_String (X.Name)))
           and then (X.Kind /= HBNF_Grammar.Group or else Lit_Only (X.Items)));

      function Ret_Type (Idx : Natural) return String is
         R : constant Rule := Rules (Idx);
         P : constant Element_Vectors.Vector := R.Pattern;
      begin
         if Is_Char_Rule (Rules, To_String (R.Name)) then
            return Rust_Type (To_String (R.Name));
         end if;
         if Natural (P.Length) = 1
           and then (P (1).Min /= 1 or else P (1).Max /= 1)
         then
            if P (1).Kind = HBNF_Grammar.Name then
               return "Vec<" & Rust_Type_Of (To_String (P (1).Name)) & ">";
            elsif P (1).Kind = HBNF_Grammar.Group and then Lit_Only (P (1).Items)
            then
               return "Vec<String>";
            else
               return "Vec<" & Rust_Type (To_String (R.Name)) & "Entry>";
            end if;
         end if;
         return Rust_Type (To_String (R.Name));
      end Ret_Type;

      --  The condition that the code point (in `c`) lies in [Lo, Hi].  `c >= 0`
      --  is a useless comparison for an unsigned code point (rustc's
      --  -D unused-comparisons rejects it), so the lower bound is dropped when
      --  Lo = 0.  The upper bound is never useless: a permissive 4-byte decode
      --  can yield code points above 0x10FFFF.
      function Range_Cond (Lo, Hi : Natural) return String is
      begin
         if Lo = 0 then
            return "(c <= " & Img (Hi) & ")";
         else
            return "(c >= " & Img (Lo) & " && c <= " & Img (Hi) & ")";
         end if;
      end Range_Cond;

      --  The same for a position that may be a second range too (a letter of a case-insensitive literal).
      function Range_Cond (Lo, Hi, Lo2, Hi2 : Natural) return String is
        (if Hi2 >= Lo2
         then "(" & Range_Cond (Lo, Hi) & " || " & Range_Cond (Lo2, Hi2) & ")"
         else Range_Cond (Lo, Hi));

      --  Contexts (RFCPLAN.md decision 13): named sets of names the parser keeps while it
      --  reads, which a `%bind` adds to, a `?` asks, and a failed branch, rule or `%scope`
      --  puts back to what they were.
      Scope_Seq : Natural := 0;

      --  A reference to the name NM with the arguments Args, from the rule Owner, its value (if kept) put in Dst's field.
      procedure Put_Name (Owner : Natural; NM, Args, Dst : String; Buf : in out U; Ind : String) is
         function Call (C : String) return String is
           (Rule_Call_Named (To_String (Rules (Owner).Name), NM, Args, C));
      begin
         if Is_Core (NM) then
            --  A core scalar: run its scanner at the position and
            --  convert the matched text.
            Append (Buf, Ind & "{ let n = " & Scan_Call (NM)
                 & "; if n == 0" & Scalar_Reject (NM)
                 & " { return Err(p.fail(""" & Core_Desc (NM)
                 & """)); } " & Dst & Rust_Field (NM) & " = "
                 & Scalar_Value (NM) & "; p.pos += n; }");
            Append (Buf, LF);
         elsif Is_Hidden (NM) then
            --  Matched, and kept nowhere: the tree has no field for it.
            if Is_Char_Rule (Rules, NM) then
               Append (Buf, Ind & "{ let n = " & Scan_Sel (Rules, NM)
                 & "(p.text.as_bytes(), p.pos, p.text.len());"
                 & (if Can_Be_Empty (NM) then " "
                    else " if n == 0 { return Err(p.fail(""" & NM
                         & """)); } ")
                 & "p.pos += n; }");
            else
               Append (Buf, Ind & "let _ = "
                 & Call ("parse_" & Rust_Snake (NM) & "(p)")
                 & "?;");
            end if;
            Append (Buf, LF);
         elsif Is_Char_Rule (Rules, NM) then
            --  A char-rule reference runs its scanner here and
            --  yields the matched text.
            Append (Buf, Ind & "{ let n = " & Scan_Sel (Rules, NM)
                 & "(p.text.as_bytes(), p.pos, p.text.len());"
                 & (if Can_Be_Empty (NM) then " "
                 else " if n == 0 { return Err(p.fail(""" & NM
                      & """)); } ")
                 & Dst & Rust_Field (NM)
                 & " = p.text[p.pos..p.pos + n].to_string();"
                 & " p.pos += n; }");
            Append (Buf, LF);
         elsif Is_Back (Backs, Owner, NM) then
            Append (Buf, Ind & Dst
              & Rust_Field (NM) & " = Some(Box::new("
              & Call ("parse_" & Rust_Snake (NM) & "(p)")
              & "?));");
            Append (Buf, LF);
         else
            Append (Buf, Ind & Dst
              & Rust_Field (NM) & " = "
              & Call ("parse_" & Rust_Snake (NM) & "(p)")
              & "?;");
            Append (Buf, LF);
         end if;
      end Put_Name;

      --  `!x` / `&x`: the IR's `not` / `ahead` node, lowered.  x is tried at this place and nothing is consumed.  Skips: the rule
      --  passes white space.
      procedure Put_Look (Owner : Natural; Op_Not : Boolean; Look : HBNF_IR.Node_Access; Skips : Boolean; Buf : in out U; Ind : String)
      is
         Desc  : Unbounded_String;
         Open  : Boolean := False;
         First_Alt : Boolean := True;

         function Fn_Of (X : HBNF_IR.Node_Access) return String is
            NC : constant String := (if HBNF_IR.Has (X, "nocase") then "_nocase" else "");
         begin
            return (if HBNF_IR.Has (X, "word") then "p.expect_word" & NC
                    elsif HBNF_IR.Has (X, "boundary") then "p.expect_lit" & NC & "_b"
                    else "p.expect_lit" & NC);
         end Fn_Of;

                        procedure Close is
      begin
                           if Open then
                              Append (Buf, Ind & "    if ok_ { hit_ = true; }");
                              Append (Buf, LF);
                              Append (Buf, Ind & "}");
                              Append (Buf, LF);
                              Open := False;
                           end if;
                        end Close;
                     begin
                        Append (Buf, Ind & "{ let sv_ = (p.pos, p.err_pos, p.err.clone(), p.ex.clone()); let mut hit_ = false;"
                          & (if Skips
                             then " let sp_ = p.pos; p.skip_ws(); let hs_ = [sp_, p.pos];"
                               & " for ps_ in 0..2 { if hit_ || (ps_ == 1 && hs_[1] == sp_) { break; }"
                               & " let h0_ = hs_[ps_];"
                             else " let h0_ = p.pos;"));
                        Append (Buf, LF);
      for Alt of Look.Kids loop
         if not First_Alt then
            Close;
            Append (Desc, " or ");
         end if;
         for X of Alt.Kids loop
            if HBNF_IR.Op (X) = "skip" then
               Append (Buf, Ind & "    if ok_ { p.skip_ws(); }");
               Append (Buf, LF);
            else
               if not Open then
                  Append (Buf, Ind & "  if !hit_ { let mut ok_ = true; p.pos = h0_;");
                  Append (Buf, LF);
                  Open := True;
               end if;
      if HBNF_IR.Op (X) = "lit" then
                                       declare
                                          Lit : constant String := HBNF_IR.Text (X, 1);
                                       begin
                                          Append (Desc, "`" & Lit & "`");
                                          Append (Buf, Ind & "    if ok_ { ok_ = "
                                            & Fn_Of (X)
                                            & "(""" & Rust_Escape (Lit) & """).is_ok(); }");
                                       end;
                                    else
                                       declare
                                          NM : constant String := HBNF_IR.Text (X, 1);
                                          Scan : constant String :=
                                            (if HBNF_IR.Op (X) = "scan" then Scan_Call (NM)
                                             elsif Is_Char_Rule (Rules, NM)
                                             then Scan_Sel (Rules, NM)
                                                  & "(p.text.as_bytes(), p.pos, p.text.len())"
                                             else "");
                                       begin
                                          Append (Desc, NM);
                                          if Scan /= "" then
                                             Append (Buf, Ind & "    if ok_ { let n_ = " & Scan
                                               & "; if n_ > 0 { p.pos += n_; } else { ok_ = false; } }");
                                          elsif Find (Rules, NM) = 0 then
                                             raise Parse_Error with
                                               "a lookahead (`!` or `&`) looks at a literal, a rule or "
                                               & "alternatives of those, and `" & NM & "` is not defined";
                                          else
                                             --  a phrase rule: parsed here and thrown away; the position and the
                                             --  errors are put back below, the contexts it bound here
                                             Append (Buf, Ind & "    if ok_ { "
                                               & (if Ctx_On then "let cx_ = p.cx_mark(); " else "")
                                               & "ok_ = " & Rule_Call_Named (To_String (Rules (Owner).Name), NM, HBNF_IR.Quoted_Text (X), Rule_Fn (Rust_Snake (NM)) & "(p)")
                                               & ".is_ok(); "
                                               & (if Ctx_On then "p.cx_reset(&cx_); " else "") & "}");
                                          end if;
                                       end;
                                    end if;
               
               Append (Buf, LF);
            end if;
         end loop;
         First_Alt := False;
      end loop;
                        Close;
                        if Skips then
                           Append (Buf, Ind & "  }");
                           Append (Buf, LF);
                        end if;
                        Append (Buf, Ind & "  p.pos = sv_.0; p.err_pos = sv_.1; p.err = sv_.2; { let d_ = p.ex.depth; p.ex = sv_.3; p.ex.depth = d_; }");
                        Append (Buf, LF);
                        if Op_Not then
                           Append (Buf, Ind & "  if hit_ { return Err(p.fail(""something other than "
                             & Rust_Escape (To_String (Desc)) & """)); } }");
                        else
                           Append (Buf, Ind & "  if !hit_ { return Err(p.fail("""
                             & Rust_Escape (To_String (Desc)) & """)); } }");
                        end if;
                        Append (Buf, LF);
      end Put_Look;

      --  `$K`, the IR's `same`: the text kept as Tag again, here, after the front text Pre if there is one (Word: as one word).  Cp and
      --  Cl are where the kept text began and how long it is.
      procedure Put_Same (Cp, Cl, Tag, Pre : String; Word, No_Case : Boolean; Buf : in out U; Ind : String) is
      begin
         if Pre /= "" then
            declare
               Same : constant String :=
                 (if No_Case then "b_[p.pos + pre_.len()..end_].eq_ignore_ascii_case(&b_[" & Cp & ".." & Cp & " + cl_])"
                  else "b_[p.pos + pre_.len()..end_] == b_[" & Cp & ".." & Cp & " + cl_]");
               Front : constant String :=
                 (if No_Case then "b_[p.pos..p.pos + pre_.len()].eq_ignore_ascii_case(pre_)"
                  else "&b_[p.pos..p.pos + pre_.len()] == pre_");
               Msg : constant String := "`" & Rust_Escape (Pre) & "` and the text kept as `" & Rust_Escape (Tag) & "`";
            begin
               Append (Buf, Ind & "{ let b_ = p.text.as_bytes(); let pre_ = """ & Rust_Escape (Pre)
                 & """.as_bytes(); let cl_ = " & Cl & ";");
               Append (Buf, LF);
               if Word then
                  Append (Buf, Ind & "  let n_ = scan_word(b_, p.pos, p.text.len()); let end_ = p.pos + n_;");
                  Append (Buf, LF);
                  Append (Buf, Ind & "  if n_ != pre_.len() + cl_ || !(" & Front & ") || !(" & Same
                    & ") { return Err(p.fail(""" & Msg & """)); }");
                  Append (Buf, LF);
                  Append (Buf, Ind & "  p.pos = end_; }");
               else
                  Append (Buf, Ind & "  let end_ = p.pos + pre_.len() + cl_;");
                  Append (Buf, LF);
                  Append (Buf, Ind & "  if end_ > b_.len() || !(" & Front & ") || !(" & Same
                    & ") { return Err(p.fail(""" & Msg & """)); }");
                  Append (Buf, LF);
                  Append (Buf, Ind & "  p.pos = end_; }");
               end if;
               Append (Buf, LF);
            end;
            return;
         end if;
         Append (Buf, Ind & "{ let b_ = p.text.as_bytes(); let (cp_, cl_) = (" & Cp & ", " & Cl & ");");
         Append (Buf, LF);
         Append (Buf, Ind & "  if p.pos + cl_ > b_.len() || "
           & (if No_Case
              then "!b_[p.pos..p.pos + cl_].eq_ignore_ascii_case(&b_[cp_..cp_ + cl_])"
              else "b_[p.pos..p.pos + cl_] != b_[cp_..cp_ + cl_]")
           & " { return Err(p.fail(""the same text again, `" & Rust_Escape (Tag) & "`"")); }");
         Append (Buf, LF);
         Append (Buf, Ind & "  p.pos += cl_; }");
         Append (Buf, LF);
      end Put_Same;

      --  `x ? types` / `x ?! types`, the IR's `in-ctx` / `not-in-ctx`: the text the step before matched, from st_ to k_, is (not) in the
      --  context.  Pre: what finds st_ after the white space; Start: where the text began.
      procedure Put_Ctx_Test (Is_Test : Boolean; Ctx, Pre, Start : String; Buf : in out U; Ind : String) is
      begin
         Append (Buf, Ind & "{ let k_ = p.pos; " & Pre & "let st_ = " & Start & "; p.pos = k_;");
         Append (Buf, LF);
         Append (Buf, Ind & "  if " & (if Is_Test then "!" else "") & "p.cx_has(" & Ctx_Const (Ctx) & ", &p.text[st_..k_]) {");
         Append (Buf, LF);
         Append (Buf, Ind & "    p.pos = st_; let e_ = p.fail(""a name " & (if Is_Test then "in `" else "not in `") & Ctx
           & "`""); p.pos = k_; return Err(e_); } }");
         Append (Buf, LF);
      end Put_Ctx_Test;

      --  `=> set += tag` / `set -= tag`, the IR's `add` / `remove`: the text kept as the tag (Cp: where, Cl: how long), in the set.
      procedure Put_Ctx_Add (Is_Add : Boolean; Set, Cp, Cl : String; Buf : in out U; Ind : String) is
      begin
         Append (Buf, Ind & "{ let full_ = p.text; p.cx_" & (if Is_Add then "add(" else "del(") & Ctx_Const (Set) & ", &full_[" & Cp
           & " .. " & Cp & " + " & Cl & "]); }");
         Append (Buf, LF);
      end Put_Ctx_Add;

      --  `%bind ctx += field.path`, the IR's `bind`.  Dst: `r.` or `e.`.
      procedure Put_Bind (Ctx, Path, Dst : String; Buf : in out U; Ind : String) is
         R : Unbounded_String := To_Unbounded_String (Dst);
         B : Natural := Path'First;
      begin
         for Q in Path'Range loop
            if Path (Q) = '.' then
               Append (R, Rust_Field (Path (B .. Q - 1)) & ".");
               B := Q + 1;
            end if;
         end loop;
         Append (R, Rust_Field (Path (B .. Path'Last)));
         Append (Buf, Ind & "{ let v_ = " & To_String (R) & ".clone()" & "; p.cx_add(" & Ctx_Const (Ctx) & ", &v_); }");
         Append (Buf, LF);
      end Put_Bind;

      procedure Emit_Seq
        (Owner : Natural;
         Els : Element_Vectors.Vector; First, Last : Natural;
         Dst  : String; Buf : in out U; Ind : String := "    ";
         Active_Scope : String := "") is
         Scopes : String_Vectors.Vector;
         --  Whether this rule's file skips whitespace between elements
         --  (`whitespace none` says it does not).
         Skips : constant Boolean :=
           Rules (Owner).Whitespace /= Null_Unbounded_String;
         --  `x as K` keeps where the text x matched is and how long; `$K`
         --  is that text again.  The pair is local to this sequence.
         Sid : constant String := Img (Bref_Seq + 1);
         Skip_To : Natural := 0;     --  the members of an `all of ( ... )` that its marker has written
         --  Several operations may follow one element (`x in S not in T`): each asks about the text of that element, so each
         --  refers to where the element began, not to the operation before it.
         function Base_Of (K : Natural) return Natural is
            J : Natural := K - 1;
         begin
            while J > First and then Els (J).Kind = Block
              and then Els (J).Op in B_Test | B_Not_Test | B_As | B_Num | B_Val_Test | B_Both | B_Where | B_Bind_Code
            loop
               J := J - 1;
            end loop;
            return J;
         end Base_Of;

         function Blanks_Before (K : Natural) return Boolean is
           (Skips and then HBNF_Grammar.Is_Blanks_Element (Rules (Owner), Els (Base_Of (K))));

         --  A rule that is one repetition that may be empty (`*x`, `[ x ]`) skips white space before each item and
         --  puts the position back where none comes, so no skip is made before the call (see hbnf_c.adb).
         Pend : Unbounded_String;     --  the restore to write ahead of the next element

         function Self_Skipping (E : Element_Access; K : Natural) return Boolean is
            J : Natural;
         begin
            if not Skips or else E.Kind /= Name or else Is_Core (To_String (E.Name))
              or else (K < Last and then Els (K + 1).Kind = Block
                  and then Els (K + 1).Op in B_As | B_Test | B_Not_Test | B_Num | B_Val_Test | B_Both | B_Where | B_Bind_Code)
              or else HBNF_Grammar.Is_Char_Rule (Rules, To_String (E.Name))
            then
               return False;
            end if;
            J := Find (Rules, To_String (E.Name));
            return J /= 0 and then Rules (J).Jet_Code = Null_Unbounded_String
              and then Natural (Rules (J).Pattern.Length) = 1
              and then Rules (J).Pattern (1).Min = 0
              and then Analyze (Rules, J).Kind = List;
         end Self_Skipping;

         function Tag_Var (Pfx : String; Tag : Unbounded_String) return String is
           (Pfx & "_" & Rust_Snake (To_String (Tag)) & "_" & Sid);
         --  A capture read through the frame (`$K^`): the number of the frame, as a usize.
         function Up_Slot_Img (E : Element_Access; Part : Character) return String is
           ("p.fs[p.fb + " & Img (Natural'Max (0, HBNF_Grammar.Slot_Of
              (To_String (Rules (Owner).Name),
               HBNF_Grammar.Up_Slot_Of (To_String (E.Ctx), Part)))) & "]");
         function Cap (Pfx : String; E : Element_Access) return String is
           (if HBNF_Grammar.Up_Level (To_String (E.Ctx)) >= 0
            then "(" & Up_Slot_Img (E, (if Pfx = "cp" then 'p' else 'l')) & " as usize)"
            else Tag_Var (Pfx, E.Ctx));
         --  The text a tag kept, as a slice of the text `full_`
         function Tag_Slice (Tag : String) return String is
           ("&full_[" & Tag_Var ("cp", To_Unbounded_String (Tag)) & " .. " & Tag_Var ("cp", To_Unbounded_String (Tag))
            & " + " & Tag_Var ("cl", To_Unbounded_String (Tag)) & "]");
         --  A rewrite's template (CONTEXTS.md section 30) as the statements that put its parts, one after the other, in the string
         --  `sb_`: a string as written, a tag as the text it kept, `tag.attr` as the fact the context `attr` holds for that text.
         --  A function of a tag (`f(tag)`) is not generated here.
         function Tmpl_Rust (T : String) return String is
            R : U;
            K : Natural := T'First;
         begin
            while K <= T'Last loop
               if T (K) in ' ' | ASCII.HT then
                  K := K + 1;
               elsif T (K) = '"' then
                  declare
                     S0 : constant Natural := K + 1;
                  begin
                     K := S0;
                     while K <= T'Last and then T (K) /= '"' loop
                        if T (K) = '\' then
                           K := K + 1;
                        end if;
                        K := K + 1;
                     end loop;
                     Append (R, Ind & "  sb_.push_str(""" & T (S0 .. K - 1) & """);" & LF);
                     K := K + 1;
                  end;
               else
                  declare
                     S0 : constant Natural := K;
                  begin
                     while K <= T'Last and then T (K) not in ' ' | ASCII.HT | '(' loop
                        K := K + 1;
                     end loop;
                     if K <= T'Last and then T (K) = '(' then
                        raise Parse_Error with
                          "rule `" & To_String (Rules (Owner).Name) & "` has a rewrite whose template calls a function (`"
                          & T (S0 .. K - 1) & "(...)`), which only the C backend generates";
                     end if;
                     declare
                        W : constant String := T (S0 .. K - 1);
                        D : Natural := 0;
                     begin
                        for I in W'Range loop
                           if W (I) = '.' then
                              D := I;
                           end if;
                        end loop;
                        if D > 0 then
                           Append (R, Ind & "  if let Some(v_) = p.cx_fact_get(" & Ctx_Const (W (D + 1 .. W'Last)) & ", "
                             & Tag_Slice (W (W'First .. D - 1)) & ") { sb_.push_str(&v_); }" & LF);
                        else
                           Append (R, Ind & "  sb_.push_str(" & Tag_Slice (W) & ");" & LF);
                        end if;
                     end;
                  end;
               end if;
            end loop;
            return To_String (R);
         end Tmpl_Rust;
         function Local_Reader (Tag : String) return Boolean is
           (for some I in First .. Last =>
              Els (I).Kind = Block and then Els (I).Op = B_Same
              and then To_String (Els (I).Ctx) = Tag);
      begin
         Bref_Seq := Bref_Seq + 1;
         for K in First .. Last loop
            if Els (K).Kind = Block and then Els (K).Op = B_As
              and then (Els (K).Id /= 1 or else Local_Reader (To_String (Els (K).Ctx)))
            then
               Append (Buf, Ind & "#[allow(unused_assignments)] let mut " & Tag_Var ("cp", Els (K).Ctx) & " = 0usize;");
               Append (Buf, LF);
               Append (Buf, Ind & "#[allow(unused_assignments)] let mut " & Tag_Var ("cl", Els (K).Ctx) & " = 0usize;");
               Append (Buf, LF);
            end if;
         end loop;
         if (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op = B_Reread) then
            Append (Buf, Ind & "let sg_" & Sid & " = p.pos;");   --  where this sequence began: a rewrite replaces what it matched
            Append (Buf, LF);
         end if;
         for K in First .. Last loop
            if Length (Pend) > 0 then
               Append (Buf, Ind & To_String (Pend));
               Append (Buf, LF);
               Pend := Null_Unbounded_String;
            end if;
            if K <= Skip_To then
               null;
            elsif Els (K).Kind = Block and then Els (K).Op = B_Any_Order and then HBNF_Grammar.Pick_Kind (Els (K)) = 'S' then
               raise Parse_Error with
                 "rule `" & To_String (Rules (Owner).Name) & "` has `choose ... with replacement`, which only the C backend generates";
            elsif Els (K).Kind = Block and then Els (K).Op = B_Any_Order then
               --  `all of ( a [b] c )`, `some of`, `any of`, `choose`, `permute` (CONTEXTS section 29): each member at most once.  A
               --  pass tries the members not yet taken, in the order written, each as the sequence would write it, inside a
               --  closure that says whether it matched; one that did is marked and the pass starts again, and when none matches
               --  the group is over.  A member that failed gives back its input and its fields.
               declare
                  N    : constant Natural := Els (K).Id;
                  Gid  : constant String := Sid & "_" & Img (K);
                  Req  : Natural := 0;
                  Req_C : Unbounded_String;   --  the test that the members that may not be left out were all taken
                  Pk   : constant Character := HBNF_Grammar.Pick_Kind (Els (K));
                  Cmb  : constant Boolean := Pk = 'C';
                  PMin : constant Natural := HBNF_Grammar.Pick_Min (Els (K));
                  PMax : constant Natural := HBNF_Grammar.Pick_Max (Els (K));

                  procedure Reset_Fields (V : Element_Vectors.Vector) is
                  begin
                     for X of V loop
                        if X.Kind = Name then
                           if not Is_Hidden (To_String (X.Name)) then
                              Append (Buf, " " & Dst & Rust_Field (To_String (X.Name)) & " = Default::default();");
                           end if;
                        elsif X.Kind = Group then
                           Reset_Fields (X.Items);
                        end if;
                     end loop;
                  end Reset_Fields;
               begin
                  Append (Buf, Ind & "{ let mut ao" & Gid & " = [false; " & Img (N) & "]; let mut an" & Gid & ": u32 = 0;");
                  Append (Buf, LF);
                  if not Cmb then
                     Append (Buf, Ind & "  loop {");
                     Append (Buf, LF);
                     if Pk /= ' ' then
                        Append (Buf, Ind & "    if an" & Gid & " >= " & Img (PMax) & " { break; }");
                        Append (Buf, LF);
                     end if;
                  end if;
                  for J in 1 .. N loop
                     declare
                        Mem : constant Element_Access := new HBNF_Grammar.Element'(Els (K + J).all);
                        Sj  : constant String := Gid & "_" & Img (J);
                     begin
                        if Ada.Strings.Unbounded.Element (Els (K).Path, J) = '1' then
                           Req := Req + 1;
                           Append (Req_C, (if Length (Req_C) = 0 then "" else " && ") & "ao" & Gid & "[" & Img (J - 1) & "]");
                        end if;
                        Append (Buf, Ind & "    if " & (if Cmb then "an" & Gid & " < " & Img (PMax)
                                                       else "!ao" & Gid & "[" & Img (J - 1) & "]") & " {");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      let sv" & Sj & " = p.pos;" & (if Ctx_On then " let cp" & Sj & " = p.cx_mark();" else ""));
                        Append (Buf, LF);
                        Append (Buf, Ind & "      let ok" & Sj & " = (|| -> Result<(), ParseError> {");
                        Append (Buf, LF);
                        Emit_Seq (Owner, Element_Vectors.To_Vector (Mem, 1), 1, 1, Dst, Buf, Ind & "        ",
                                  Active_Scope => (if not Scopes.Is_Empty then To_String (Scopes.Last_Element) else Active_Scope));
                        Append (Buf, Ind & "        Ok(())");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      })().is_ok();");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      if !ok" & Sj & " { p.pos = sv" & Sj & ";" & (if Ctx_On then " p.cx_reset(&cp" & Sj & ");" else ""));
                        Reset_Fields (Element_Vectors.To_Vector (Mem, 1));
                        Append (Buf, " }");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      else if p.pos > sv" & Sj & " { ao" & Gid & "[" & Img (J - 1) & "] = true; an" & Gid & " += 1;"
                          & (if Cmb then "" else " continue;") & " }");
                        Append (Buf, LF);
                        Append (Buf, Ind & "    }");
                        Append (Buf, LF);
                     end;
                  end loop;
                  if not Cmb then
                     Append (Buf, Ind & "    break;");
                     Append (Buf, LF);
                     Append (Buf, Ind & "  }");
                     Append (Buf, LF);
                  end if;
                  if Pk /= ' ' then
                     if PMin > 0 then
                        Append (Buf, Ind & "  if an" & Gid & " < " & Img (PMin)
                          & " { return Err(p.fail(""the members of the group"")); }");
                        Append (Buf, LF);
                     end if;
                  elsif Req > 0 then
                     Append (Buf, Ind & "  if !(" & To_String (Req_C) & ")"
                       & " { return Err(p.fail(""all of the members of the group"")); }");
                     Append (Buf, LF);
                  elsif Els (K).Code /= Null_Unbounded_String then
                     Append (Buf, Ind & "  if an" & Gid & " == 0 { return Err(p.fail(""one of the members of the group"")); }");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, Ind & "}");
                  Append (Buf, LF);
                  Skip_To := K + N;
               end;
            else
            declare
               E : constant Element_Access := Els (K);
            begin
               if K < Last and then Els (K + 1).Kind = Block
                 and then Els (K + 1).Op in B_As | B_Test | B_Not_Test | B_Num | B_Val_Test | B_Both | B_Where | B_Bind_Code
                 and then not (Els (K).Kind = Block and then Els (K).Op in B_Test | B_Not_Test | B_As | B_Num | B_Val_Test | B_Both | B_Where | B_Bind_Code)
               then
                  Append (Buf, Ind & "let es_" & Sid & "_" & Img (K) & " = p.pos;");
                  Append (Buf, LF);
               end if;
               --  A phrase rule skips whitespace before each element.
               if Self_Skipping (E, K) then
                  Append (Buf, Ind & "let sb_" & Sid & "_" & Img (K) & " = p.pos; p.skip_ws(); let sa_" & Sid & "_"
                    & Img (K) & " = p.pos;");
                  Pend := To_Unbounded_String
                    ("if p.pos == sa_" & Sid & "_" & Img (K) & " { p.pos = sb_" & Sid & "_" & Img (K) & "; }");
                  Append (Buf, LF);
               elsif Skips and then (E.Kind = Literal or else E.Kind = Name)
                 and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), E)
               then
                  Append (Buf, Ind & "p.skip_ws();");
                  Append (Buf, LF);
               end if;
               case E.Kind is
                  when Literal =>
                     declare
                        Lit : constant String := To_String (E.Lit);
                     begin
                        Append (Buf, Ind & Lit_Fn (Owner, E.No_Case, Lit)
                          & "(""" & Rust_Escape (Lit) & """)?;");
                        Append (Buf, LF);
                     end;
                  when Name =>
                     Put_Name (Owner, To_String (E.Name), To_String (E.Args), Dst, Buf, Ind);
                  when Group =>
                     Emit_Seq (Owner, E.Items, 1, Natural (E.Items.Length), Dst, Buf,
                               Ind & "    ",
                               Active_Scope => (if not Scopes.Is_Empty then To_String (Scopes.Last_Element) else Active_Scope));
                  when Alt =>
                     null;
                  when Char_Range =>
                     null;
                  when Block =>
                     if E.Op = B_As then
                        --  where the text of the element before began, after the blanks
                        Append (Buf, Ind & "{ let k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "let st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_; "
                          & (if E.Id /= 1 or else Local_Reader (To_String (E.Ctx))
                             then Tag_Var ("cp", E.Ctx) & " = st_; " & Tag_Var ("cl", E.Ctx) & " = k_ - st_; "
                             else "")
                          & (if E.Id = 1
                             then Up_Slot_Img (E, 'p') & " = st_ as i64; "
                                  & Up_Slot_Img (E, 'l') & " = (k_ - st_) as i64; "
                             else "")
                          & "}");
                        Append (Buf, LF);
                     elsif E.Op = B_Guard then
                        --  the clause of a rule with numeric parameters applies
                        Append (Buf, Ind & "if !" & HBNF_Grammar.Render_Guard
                          (To_String (E.Ctx), Guard_Slot'Access,
                           "&&", "||", "!", "==", ">=", "<=")
                          & " { return Err(p.fail(""a number the rule takes"")); }");
                        Append (Buf, LF);
                     elsif E.Op = B_Spaces then
                        --  exactly that many spaces
                        Append (Buf, Ind & "{ let n_: i64 = "
                          & Frame_Expr (To_String (Rules (Owner).Name), To_String (E.Ctx))
                          & "; let b_ = p.text.as_bytes(); let mut i_: i64 = 0;"
                          & " while i_ < n_ && p.pos + (i_ as usize) < b_.len() && b_[p.pos + i_ as usize] == b' ' { i_ += 1; }"
                          & " if i_ != n_ { return Err(p.fail(""the indentation"")); } p.pos += n_ as usize; }");
                        Append (Buf, LF);
                     elsif E.Op = B_Bol then
                        --  the position is the start of a line; nothing is consumed
                        Append (Buf, Ind & "if !(p.pos == 0 || p.text.as_bytes()[p.pos - 1] == b'\n') "
                          & "{ return Err(p.fail(""the beginning of a line"")); }");
                        Append (Buf, LF);
                     elsif E.Op = B_Grammar_Is then
                        --  a phrase rule that the grammar in force replaces, or does not: this alternative is read only for the
                        --  grammars it is written for (nothing is consumed, and no failure is noted)
                        declare
                           Cond : Unbounded_String;
                           Txt  : constant String := To_String (E.Ctx);
                           Fst  : Positive := Txt'First;
                        begin
                           for I in Txt'Range loop
                              if Txt (I) = ',' or else I = Txt'Last then
                                 declare
                                    Pre : constant String := Txt (Fst .. (if Txt (I) = ',' then I - 1 else I));
                                 begin
                                    if Cond /= Null_Unbounded_String then
                                       Append (Cond, " || ");
                                    end if;
                                    Append (Cond, "p.g == " & Img (HBNF_Grammar.Switch_Index (Pre)));
                                    Fst := I + 1;
                                 end;
                              end if;
                           end loop;
                           Append (Buf, Ind & "if " & (if E.Path = Null_Unbounded_String then "!(" else "(") & To_String (Cond)
                             & ") { return Err(ParseError { line: 0, col: 0, msg: String::new() }); }");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Eol then
                        --  a line feed, a carriage return or the end of the input follows
                        Append (Buf, Ind & "if !(p.pos >= p.text.len() || p.text.as_bytes()[p.pos] == b'\n' "
                          & "|| p.text.as_bytes()[p.pos] == b'\r') "
                          & "{ return Err(p.fail(""the end of a line"")); }");
                        Append (Buf, LF);
                     elsif E.Op = B_Col_Test then
                        --  `x where (col = 6)`: a test of the column at this position
                        Append (Buf, Ind & "{ let b_ = p.text.as_bytes(); let mut q_ = p.pos; let mut c_: i64 = 0;"
                          & " while q_ > 0 && b_[q_ - 1] != b'\n' && b_[q_ - 1] != b'\r' { q_ -= 1; if (b_[q_] & 0xC0) != 0x80 { c_ += 1; } }"
                          & " if !(" & HBNF_Grammar.Col_Condition_Text (To_String (E.Path), "rust")
                          & ") { return Err(p.fail(""a column where `" & To_String (E.Path) & "`"")); } }");
                        Append (Buf, LF);
                     elsif E.Op = B_Col then
                        --  the column: the code points since the line began
                        Append (Buf, Ind & "{ let b_ = p.text.as_bytes(); let mut q_ = p.pos; let mut c_: i64 = 0;"
                          & " while q_ > 0 && b_[q_ - 1] != b'\n' && b_[q_ - 1] != b'\r' { q_ -= 1; if (b_[q_] & 0xC0) != 0x80 { c_ += 1; } }"
                          & " p.fs[p.fb + "
                          & Img (Natural'Max (0, HBNF_Grammar.Slot_Of
                              (To_String (Rules (Owner).Name), To_String (E.Ctx))))
                          & "] = c_; }");
                        Append (Buf, LF);
                     elsif E.Op = B_Num then
                        --  the number the element before matched
                        Append (Buf, Ind & "{ let b_ = p.text.as_bytes(); let mut v_: i64 = 0;"
                          & " for q_ in es_" & Sid & "_" & Img (Base_Of (K)) & "..p.pos { v_ = v_ * 10 + (b_[q_] - b'0') as i64; }"
                          & " p.fs[p.fb + "
                          & Img (Natural'Max (0, HBNF_Grammar.Slot_Of
                              (To_String (Rules (Owner).Name), To_String (E.Ctx))))
                          & "] = v_; }");
                        Append (Buf, LF);
                     elsif E.Op = B_Val_Test then
                        --  `x where (v <= 65535)`: the number the element before matched, and the column it starts in
                        Append (Buf, Ind & "{ let k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "let st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_; let b_ = p.text.as_bytes(); let mut v_: i64 = 0; let mut c_: i64 = 0;"
                          & " let mut q_ = st_; let mut n_ = false;"
                          & " if q_ < k_ && b_[q_] == b'-' { n_ = true; q_ += 1; }"
                          & " while q_ < k_ && b_[q_].is_ascii_digit() { v_ = v_.wrapping_mul(10).wrapping_add((b_[q_] - b'0') as i64); q_ += 1; }"
                          & " if n_ { v_ = -v_; } let mut r_ = st_;"
                          & " while r_ > 0 && b_[r_ - 1] != b'\n' && b_[r_ - 1] != b'\r' { r_ -= 1; if (b_[r_] & 0xC0) != 0x80 { c_ += 1; } }"
                          & " let _ = (v_, c_); if !(" & HBNF_Grammar.Col_Condition_Text (To_String (E.Path), "rust")
                          & ") { p.pos = st_; let e_ = p.fail(""a value where `" & To_String (E.Path) & "`""); p.pos = k_; return Err(e_); } }");
                        Append (Buf, LF);
                     elsif E.Op = B_Both then
                        --  `a intersect b` and `x in ( "a" "b" )`: the text the element before matched is read again by the rule b (or is
                        --  one of the literals and rules written), ending where it ended; the parser reads the text cut at k_ meanwhile
                        Append (Buf, Ind & "{ let k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "let st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_;");
                        Append (Buf, LF);
                        if E.Look.First_Element.Kind = Group then
                           Append (Buf, Ind & "  let mut in_ = false;");
                           Append (Buf, LF);
                           for X of E.Look.First_Element.Items loop
                              if X.Kind = Literal then
                                 Append (Buf, Ind & "  if !in_ && " & (if X.No_Case then "p.text[st_..k_].eq_ignore_ascii_case(""" else "&p.text[st_..k_] == """)
                                   & Rust_Escape (To_String (X.Lit)) & """" & (if X.No_Case then ")" else "") & " { in_ = true; }");
                                 Append (Buf, LF);
                              elsif X.Kind = Name then
                                 Append (Buf, Ind & "  if !in_ { let full_ = p.text; p.text = &full_[..k_]; p.pos = st_; let r_ = "
                                   & Rule_Call (To_String (Rules (Owner).Name), X, "parse_" & Rust_Snake (To_String (X.Name)) & "(p)")
                                   & "; let end_ = p.pos; p.text = full_; p.pos = k_; if r_.is_ok() && end_ == k_ { in_ = true; } }");
                                 Append (Buf, LF);
                              end if;
                           end loop;
                           Append (Buf, Ind & "  if !in_ { return Err(p.fail(""one of the words written"")); } }");
                           Append (Buf, LF);
                        else
                           declare
                              X  : constant Element_Access := E.Look.First_Element;
                              NM : constant String := To_String (X.Name);
                           begin
                              Append (Buf, Ind & "  let full_ = p.text; p.text = &full_[..k_]; p.pos = st_; let r_ = "
                                & Rule_Call (To_String (Rules (Owner).Name), X, "parse_" & Rust_Snake (NM) & "(p)")
                                & "; let end_ = p.pos; p.text = full_; p.pos = k_;");
                              Append (Buf, LF);
                              Append (Buf, Ind & "  if r_.is_err() || end_ != k_ { return Err(p.fail(""text that is also `" & NM & "`"")); } }");
                              Append (Buf, LF);
                           end;
                        end if;
                     elsif E.Op in B_Test | B_Not_Test then
                        --  `x ? types` / `x ?! types`: the text x matched is (not) in the context
                        Put_Ctx_Test (E.Op = B_Test, To_String (E.Ctx),
                                      (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                                         & "; p.skip_ws(); " else ""),
                                      (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K))),
                                      Buf, Ind);
                     elsif E.Op = B_Fact then
                        --  `=> tag.attr = tag2`: the text kept as tag2 is the attribute `attr` of the name kept as tag
                        Append (Buf, Ind & "{ let full_ = p.text; p.cx_fact_put(" & Ctx_Const (To_String (E.Path)) & ", "
                          & Tag_Slice (To_String (E.Ctx)) & ", " & Tag_Slice (To_String (E.Code)) & "); }");
                        Append (Buf, LF);
                     elsif E.Op = B_Fact_Inc then
                        Append (Buf, Ind & "{ let full_ = p.text; p.cx_fact_inc(" & Ctx_Const (To_String (E.Path)) & ", "
                          & Tag_Slice (To_String (E.Ctx)) & ", " & To_String (E.Code) & "i64); }");
                        Append (Buf, LF);
                     elsif E.Op = B_Fact_Test then
                        declare
                           OpS : constant String :=
                             (case E.Id is
                                 when 0 => "==",
                                 when 1 => "!=",
                                 when 2 => "<",
                                 when 3 => "<=",
                                 when 4 => ">",
                                 when others => ">=");
                        begin
                           Append (Buf, Ind & "{ let full_ = p.text; if !(p.cx_fact_count("
                             & Ctx_Const (To_String (E.Path)) & ", " & Tag_Slice (To_String (E.Ctx))
                             & ") " & OpS & " " & To_String (E.Code)
                             & "i64) { return Err(p.fail(""a valid " & To_String (Rules (Owner).Name) & """)); } }");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Exit then
                        declare
                           Mode   : constant Natural := E.Id mod 4;
                           Sc_Use : constant String :=
                             (if not Scopes.Is_Empty then To_String (Scopes.Last_Element)
                              elsif Active_Scope /= "" then Active_Scope
                              else "");
                           NLk    : constant Natural := Natural (E.Look.Length);
                           Has_Fl : constant Boolean := (Mode /= 2 and then NLk >= 1) or else (Mode = 2 and then NLk >= 2);
                           function Cmp_R (Id : Natural) return String is
                             (case Id is when 0 => "==", when 1 => "!=", when 2 => "<",
                                         when 3 => "<=", when 4 => ">", when others => ">=");
                        begin
                           Append (Buf, Ind & "{ ");
                           if Sc_Use = "" then
                              Append (Buf, "let ex_m_ = 0usize; ");
                           end if;
                           Append (Buf, "let ex_ns_ = p.cx_scope_names(" & Ctx_Const (To_String (E.Ctx)) & ", &"
                             & (if Sc_Use /= "" then Sc_Use else "ex_m_") & ");");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  for nm_ in ex_ns_ {");
                           Append (Buf, LF);
                           if Has_Fl then
                              declare
                                 Fl : constant Element_Access := E.Look (1);
                              begin
                                 Append (Buf, Ind & "    if !(p.cx_fact_count(" & Ctx_Const (To_String (Fl.Path))
                                   & ", &nm_) " & Cmp_R (Fl.Id) & " " & To_String (Fl.Code) & "i64) { continue; }");
                                 Append (Buf, LF);
                              end;
                           end if;
                           if Mode = 0 then
                              Append (Buf, Ind & "    let text: &str = nm_.as_str(); let len = text.len(); let _ = (text, len);" & LF);
                              Append (Buf, Ind & "    (|| { " & To_String (E.Code) & " })();");
                           elsif Mode = 1 then
                              Append (Buf, Ind & "    let text: &str = nm_.as_str(); let len = text.len(); let _ = (text, len);" & LF);
                              Append (Buf, Ind & "    if !(|| -> bool { " & To_String (E.Code)
                                & " })() { return Err(p.fail(""a valid " & To_String (Rules (Owner).Name) & """)); }");
                           else
                              declare
                                 Pr : constant Element_Access := E.Look (NLk);
                              begin
                                 Append (Buf, Ind & "    if !(p.cx_fact_count(" & Ctx_Const (To_String (Pr.Path))
                                   & ", &nm_) " & Cmp_R (Pr.Id) & " " & To_String (Pr.Code)
                                   & "i64) { return Err(p.fail(""a valid " & To_String (Rules (Owner).Name) & """)); }");
                              end;
                           end if;
                           Append (Buf, LF & Ind & "  } }");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Reread then
                        --  `=> template [with tag.attr = tag2]`: the match is replaced by the template, and the parse starts
                        --  again on the new text (the request is `p.rr`, and parse_text splices and goes round)
                        declare
                           W  : constant String := To_String (E.Path);
                           Eq : Natural := 0;
                        begin
                           Append (Buf, Ind & "{ let k_ = p.pos; "
                             & (if Skips then "p.pos = sg_" & Sid & "; p.skip_ws(); " else "")
                             & "let st_ = " & (if Skips then "p.pos" else "sg_" & Sid) & "; p.pos = k_;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  let full_ = p.text; let mut sb_ = String::new();");
                           Append (Buf, LF);
                           Append (Buf, Tmpl_Rust (To_String (E.Code)));
                           if W /= "" then
                              for I in W'Range loop
                                 if W (I) = '=' and then Eq = 0 then
                                    Eq := I;
                                 end if;
                              end loop;
                              declare
                                 L : constant String := Ada.Strings.Fixed.Trim (W (W'First .. Eq - 1), Ada.Strings.Both);
                                 A : constant String := Ada.Strings.Fixed.Trim (W (Eq + 1 .. W'Last), Ada.Strings.Both);
                                 D : Natural := 0;
                              begin
                                 for I in L'Range loop
                                    if L (I) = '.' then
                                       D := I;
                                    end if;
                                 end loop;
                                 Append (Buf, Ind & "  if let Some(ps_) = p.cx_fact_get(" & Ctx_Const (L (D + 1 .. L'Last)) & ", "
                                   & Tag_Slice (L (L'First .. D - 1)) & ") { sb_ = bnf_subst(&sb_, &ps_, "
                                   & Tag_Slice (A) & "); }");
                                 Append (Buf, LF);
                              end;
                           end if;
                           Append (Buf, Ind & "  if p.rr.is_none() { p.rr = Some((st_, k_, sb_)); } return Err(p.fail(""a rewrite"")); }");
                           Append (Buf, LF);
                        end;
                     elsif E.Op in B_Add | B_Remove then
                        --  `=> set += tag` and `set -= tag`: the text kept as the tag (Ctx) goes into the set (Path), or out of it
                        Put_Ctx_Add (E.Op = B_Add, To_String (E.Path), Tag_Var ("cp", E.Ctx), Tag_Var ("cl", E.Ctx), Buf, Ind);
                     elsif E.Op = B_Bind then
                        Put_Bind (To_String (E.Ctx), To_String (E.Path), Dst, Buf, Ind);
                     elsif E.Op = B_Switch then
                        if E.Path = Null_Unbounded_String then
                           Append (Buf, Ind & "p.push_g("
                             & Img (HBNF_Grammar.Switch_Index (To_String (E.Ctx))) & ");");
                        else
                           Append (Buf, Ind & "{ let (cp_, cl_) = ("
                             & Tag_Var ("cp", E.Ctx) & ", " & Tag_Var ("cl", E.Ctx) & ");");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  match P::grammar_named(std::str::from_utf8(&p.text.as_bytes()[cp_..cp_ + cl_]).unwrap_or("""")) {");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    Some(g_) => p.push_g(g_),");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    None => { let at_ = p.pos; p.pos = cp_; let e_ = p.fail(""a grammar: "
                             & Rust_Escape (Switch_Names) & """); p.pos = at_; return Err(e_); }");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  } }");
                        end if;
                        Append (Buf, LF);
                     elsif E.Op = B_Tree then
                        --  `-> template`: the tree of the rule is as if the template, parsed by the rule itself
                        --  (from its first alternative), had matched.  The template is built as text; the parser
                        --  reads it in place of the input (the strings of the tree are owned, so they outlive
                        --  the text), and the whole of it has to be read.  The input is not touched and the
                        --  position stays after the pattern.
                        declare
                           RN : constant String := To_String (Rules (Owner).Name);
                           T  : constant String := To_String (E.Code);
                           Q  : Natural := T'First;
                           function Bound (Tag : String) return Boolean is
                             (for some I in First .. Last =>
                                Els (I).Kind = Block and then Els (I).Op = B_As
                                and then To_String (Els (I).Ctx) = Tag);
                        begin
                           if Dst /= "r." or else Is_Hosted
                             or else Length (HBNF_Grammar.Frame_Of (RN).Slots) > 0
                           then
                              raise HBNF_Grammar.Parse_Error with
                                "rule `" & RN & "` has a `->` and its node is not a struct the Rust backend can "
                                & "rewrite: `->` is not built here for a list entry, a hosted parser or a rule "
                                & "with numeric parameters";
                           end if;
                           Append (Buf, Ind & "{ let mut sb_ = String::new();");
                           Append (Buf, LF);
                           while Q <= T'Last loop
                              if T (Q) in ' ' | ASCII.HT then
                                 Q := Q + 1;
                              elsif T (Q) = '"' then
                                 declare
                                    S : U;
                                 begin
                                    Q := Q + 1;
                                    while Q <= T'Last and then T (Q) /= '"' loop
                                       if T (Q) = '\' and then Q < T'Last then
                                          Q := Q + 1;
                                          case T (Q) is
                                             when 'n' => Append (S, ASCII.LF);
                                             when 't' => Append (S, ASCII.HT);
                                             when 'r' => Append (S, ASCII.CR);
                                             when '0' => Append (S, ASCII.NUL);
                                             when others => Append (S, T (Q));
                                          end case;
                                       else
                                          Append (S, T (Q));
                                       end if;
                                       Q := Q + 1;
                                    end loop;
                                    Q := Q + 1;
                                    Append (Buf, Ind & "  sb_.push_str(""" & Rust_Escape (To_String (S)) & """);");
                                    Append (Buf, LF);
                                 end;
                              else
                                 declare
                                    S0 : constant Natural := Q;
                                 begin
                                    while Q <= T'Last and then T (Q) not in ' ' | ASCII.HT loop
                                       Q := Q + 1;
                                    end loop;
                                    declare
                                       Tag : constant String := T (S0 .. Q - 1);
                                       Ut  : constant Unbounded_String := To_Unbounded_String (Tag);
                                    begin
                                       if not Bound (Tag) then
                                          raise HBNF_Grammar.Parse_Error with
                                            "rule `" & RN & "` has a `-> " & T & "` whose tag `" & Tag
                                            & "` is not kept by an `as` at the top level of the same sequence "
                                            & "(not inside a group, and not in a part shared with another alternative): "
                                            & "the Rust backend cannot read it here";
                                       end if;
                                       Append (Buf, Ind & "  sb_.push_str(&p.text[" & Tag_Var ("cp", Ut) & ".." & Tag_Var ("cp", Ut)
                                         & " + " & Tag_Var ("cl", Ut) & "]);");
                                       Append (Buf, LF);
                                    end;
                                 end;
                              end if;
                           end loop;
                           Append (Buf, Ind & "  if p.td >= " & Img (Max_Tree_Depth) & " { return Err(p.fail(""a rewrite that ends"")); }");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  let sv_ = (p.pos, p.err_pos, p.err.take(), p.ex.clone()); let full_ = p.text;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  p.text = unsafe { &*(sb_.as_str() as *const str) }; p.pos = 0; p.err_pos = 0; p.td += 1;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  let sub_ = " & Rule_Fn (Rust_Snake (RN)) & "(p); let whole_ = p.pos == p.text.len(); p.td -= 1;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  p.text = full_; p.pos = sv_.0; p.err_pos = sv_.1; p.err = sv_.2; p.ex = sv_.3;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  match sub_ { Ok(v_) if whole_ => { r = v_; } _ => { return Err(p.fail(""a tree that is as `"
                             & RN & "`"")); } } }");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Scope then
                        Scope_Seq := Scope_Seq + 1;
                        Scopes.Append (To_Unbounded_String ("sc_" & Img (Scope_Seq)));
                        Append (Buf, Ind & "let sc_" & Img (Scope_Seq) & " = p.cx_mark();");
                        Append (Buf, LF);
                     elsif E.Op in B_Where | B_Bind_Code then
                        --  the author's Rust, over the text of the element before (as C's is): `p` the parser, `text` what that
                        --  element matched, `len` its length, `n` the node being made.  `%where` is a body that gives a bool, `return` allowed
                        --  (false fails the alternative, as a test of a word does), `%bind { }` is statements; both are function bodies, as C's are.
                        Append (Buf, Ind & "{ let k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "let st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_; let full_ = p.text; let text: &str = &full_[st_..k_]; let len = text.len();");
                        Append (Buf, LF);
                        if E.Op = B_Where then
                           Append (Buf, Ind & "  let ok_: bool = (|| -> bool { " & To_String (E.Code) & " })();");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  if !ok_ { p.pos = st_; let e_ = p.fail(""a valid " & To_String (Rules (Owner).Name) & """); p.pos = k_; return Err(e_); } }");
                        else
                           Append (Buf, Ind & "  (|| { " & To_String (E.Code) & " })(); }");
                        end if;
                        Append (Buf, LF);
                     elsif E.Op in B_Not | B_And then
                        Put_Look (Owner, E.Op = B_Not, HBNF_IR.Look_Of (Rules, Rules (Owner), E), Skips, Buf, Ind);
                     elsif E.Op = B_Same and then E.Path /= Null_Unbounded_String then
                        --  `"END-" + $K`: the front and the text kept as K, one word
                        if Skips then
                           Append (Buf, Ind & "p.skip_ws();");
                           Append (Buf, LF);
                        end if;
                        Put_Same (Cap ("cp", E), Cap ("cl", E), To_String (E.Ctx), To_String (E.Path),
                                  Is_Keyword_Lit (To_String (E.Path)), E.Id = 2, Buf, Ind);
                     elsif E.Op = B_Same then
                        if Skips and then not HBNF_Grammar.Is_Blanks_Capture (Rules, To_String (E.Ctx)) then
                           Append (Buf, Ind & "p.skip_ws();");
                           Append (Buf, LF);
                        end if;
                        Put_Same (Cap ("cp", E), Cap ("cl", E), To_String (E.Ctx), "", False, E.Id = 2, Buf, Ind);
                     end if;
                  when Bit_Field =>
                     null;     --  a rule with bit fields never reaches here (Split_Wire)
                  when Negation =>
                     null;   --  resolved into a rule of ranges before this runs
               end case;
            end;
            end if;
         end loop;
         if Length (Pend) > 0 then
            Append (Buf, Ind & To_String (Pend));
            Append (Buf, LF);
            Pend := Null_Unbounded_String;
         end if;
         --  what a `%scope` bound ends with the segment
         for Q in reverse 1 .. Natural (Scopes.Length) loop
            Append (Buf, Ind & "p.cx_scope_end(&" & To_String (Scopes (Q)) & ");");
            Append (Buf, LF);
         end loop;
      end Emit_Seq;

      --  Emit a backtracking alternation over the Alt-separated branches in
      --  Els.  Each branch runs inside a closure so its `?` failures return to
      --  the branch check; a failed branch restores p.pos and resets the struct
      --  (Reset), a successful one breaks out of the labelled `'alt` block.
      --  After the last branch fails, control falls through for the caller's
      --  own failure handling.
      procedure Emit_Alternation
        (Owner : Natural;
         Els : Element_Vectors.Vector; Acc, Reset : String;
         Buf : in out U; Ind : String := "    "; Alt_Off : Natural := 0) is
         N  : constant Natural := Natural (Els.Length);
         Bs : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (Els);
         --  Alternatives that begin alike read the shared elements once, then try their own rests in the
         --  order written (HBNF_Lookahead.Factor; a run may hold runs).
         Pl : constant HBNF_Lookahead.Plan := HBNF_Lookahead.Factor (Els);

         --  The fields a stretch of elements sets, for putting back what a failed alternative set.
         procedure Add_Fields (R : in out String_Vectors.Vector; V : Element_Vectors.Vector; F, L : Natural) is
         begin
            for K in F .. L loop
               if V (K).Kind = Name then
                  if not Is_Hidden (To_String (V (K).Name)) then
                     declare
                        X : constant Unbounded_String := To_Unbounded_String (Rust_Field (To_String (V (K).Name)));
                     begin
                        if not R.Contains (X) then
                           R.Append (X);
                        end if;
                     end;
                  end if;
               elsif V (K).Kind = Group then
                  Add_Fields (R, V (K).Items, 1, Natural (V (K).Items.Length));
               end if;
            end loop;
         end Add_Fields;

         procedure Tag_Alt (Br : Natural; Ind2 : String) is
         begin
            if (Writer_On or else Ast_On)
              and then ((Acc = "r." and then Struct_Alt (Rules (Owner), Analyze (Rules, Owner)))
                        or else (Acc = "e." and then Entry_Alt (Rules (Owner), Analyze (Rules, Owner))))
            then
               Append (Buf, Ind2 & Acc & "_alt = " & Img (Br + Alt_Off) & ";");
               Append (Buf, LF);
            end if;
         end Tag_Alt;

         --  Node Un as a closure that returns whether it matched: Open before it ("if (" or "("), Close after
         --  it.  A run reads the shared elements, then tries its kids in turn, each given back to just after.
         procedure Node (Un : Positive; Ind2, Open, Close : String) is
            Nd : constant HBNF_Lookahead.Unit := Pl.Units (Un);
         begin
            Append (Buf, Ind2 & Open & "|| -> Result<(), ParseError> {");
            Append (Buf, LF);
            if Nd.Kind in HBNF_Lookahead.Leaf then
               if Nd.First <= Nd.Last then
                  Emit_Seq (Owner, Els, Nd.First, Nd.Last, Acc, Buf, Ind2 & "    ");
               end if;
               --  First match wins: this branch is taken only if the next
               --  code point can follow the choice.
               if Bs (Nd.Br).Last < N and then Els (Bs (Nd.Br).Last + 1).Kind = Alt
                 and then Els (Bs (Nd.Br).Last + 1).Guard /= 0
               then
                  declare
                     G : constant String := Natural'Image (Els (Bs (Nd.Br).Last + 1).Guard);
                  begin
                     Append (Buf, Ind2 & "    { let sv = p.pos;"
                       & (if Rules (Owner).Whitespace /= Null_Unbounded_String
                          then " p.skip_ws();" else "")
                       & " let g = p.guard_" & G (G'First + 1 .. G'Last)
                       & "(); p.pos = sv; if !g { return Err(p.fail(""what "
                       & "can follow here"")); } }");
                     Append (Buf, LF);
                  end;
               end if;
               --  a branch that ends in `->` does not number itself: the sub-parse's number stands
               if not (Nd.First <= Nd.Last and then Els (Nd.Last).Kind = Block and then Els (Nd.Last).Op = B_Tree) then
                  Tag_Alt (Nd.Br, Ind2 & "    ");
               end if;
               Append (Buf, Ind2 & "    Ok(())");
               Append (Buf, LF);
            else
               Emit_Seq (Owner, Els, Nd.First, Nd.Last, Acc, Buf, Ind2 & "    ");
               Append (Buf, Ind2 & "    let pf_ = p.pos;");
               Append (Buf, LF);
               if Ctx_On then
                  Append (Buf, Ind2 & "    let cp_ = p.cx_mark();");
                  Append (Buf, LF);
               end if;
               declare
                  Q  : Natural := 0;
                  NK : constant Natural := Natural (Nd.Kids.Length);
               begin
                  for Kid of Nd.Kids loop
                     Q := Q + 1;
                     if Q < NK then
                        Node (Kid, Ind2 & "    ", "if (", ")().is_ok() { return Ok(()); }");
                        Append (Buf, Ind2 & "    p.pos = pf_;" & (if Ctx_On then " p.cx_reset(&cp_);" else ""));
                        declare
                           Rs : HBNF_Lookahead.Bounds_Vectors.Vector;
                           Fs : String_Vectors.Vector;
                        begin
                           HBNF_Lookahead.Unit_Ranges (Pl, Kid, Rs);
                           for Rg of Rs loop
                              if Rg.First <= Rg.Last then
                                 Add_Fields (Fs, Els, Rg.First, Rg.Last);
                              end if;
                           end loop;
                           for F of Fs loop
                              Append (Buf, " " & Acc & To_String (F) & " = Default::default();");
                           end loop;
                        end;
                        Append (Buf, LF);
                     else
                        Node (Kid, Ind2 & "    ", "(", ")()");
                     end if;
                  end loop;
               end;
            end if;
            Append (Buf, Ind2 & "}" & Close);
            Append (Buf, LF);
         end Node;
      begin
         if Ctx_On then
            Append (Buf, Ind & "let cm_ = p.cx_mark();");
            Append (Buf, LF);
         end if;
         declare
            B : Natural := 0;
         begin
            for Tn of Pl.Top loop
               B := B + 1;
               if B > 1 then
                  Append (Buf, Ind & "p.pos = save;"
                    & (if Ctx_On then " p.cx_reset(&cm_);" else "")
                    & (if Reset = "" then "" else " " & Reset & ";"));
                  Append (Buf, LF);
               end if;
               Node (Tn, Ind, "if (", ")().is_ok() { break 'alt; }");
            end loop;
         end;
      end Emit_Alternation;

      --  A rule that declares a value (`name :: Type = ...`) or holds an `%emit`: a function that runs its pattern and returns the
      --  value, with no tree node.  `%emit{ code }` is the author's own Rust, run where its place in the sequence is reached, `$$` the
      --  value being made (`rv`), each element a local variable of its rule's name.  Rust has no goto, so a way that may fail is a
      --  closure that returns a Result; a choice tries each, giving back what it read and putting back what `rollback { place }`
      --  names (a place the emits change, saved and stored again).  A type of a value, a child or a local needs `Default`.
      procedure Emit_Valued (Idx : Natural; Buf : in out U) is
         R   : constant Rule := Rules (Idx);
         RN  : constant String := To_String (R.Name);
         Lbl : Natural := 0;
         Seen : String_Vectors.Vector;
         Rb  : String_Vectors.Vector;

         procedure Unsupported (What : String) is
         begin
            raise Parse_Error with "rule `" & RN & "` runs an %emit, and " & What & " is not generated for Rust in such a rule yet";
         end Unsupported;

         function Fresh return String is
         begin
            Lbl := Lbl + 1;
            return Img (Lbl);
         end Fresh;

         function Code_Of (Text : String) return String is
            Res : U;
            K   : Natural := Text'First;
         begin
            while K <= Text'Last loop
               if K < Text'Last and then Text (K) = '$' and then Text (K + 1) = '$' then
                  Append (Res, "rv");
                  K := K + 2;
               else
                  Append (Res, Text (K));
                  K := K + 1;
               end if;
            end loop;
            return To_String (Res);
         end Code_Of;

         function Save (Tag : String) return String is
            S : U;
         begin
            for K in 1 .. Natural (Rb.Length) loop
               Append (S, " let rb" & Tag & "_" & Img (K) & " = unsafe { " & To_String (Rb (K)) & " };");
            end loop;
            return To_String (S);
         end Save;

         function Restore (Tag : String) return String is
            S : U;
         begin
            for K in 1 .. Natural (Rb.Length) loop
               Append (S, "unsafe { " & To_String (Rb (K)) & " = rb" & Tag & "_" & Img (K) & "; } ");
            end loop;
            return To_String (S);
         end Restore;

         procedure Locals (V : Element_Vectors.Vector) is
         begin
            for E of V loop
               if E.Kind = Group then
                  Locals (E.Items);
               elsif E.Kind = Name then
                  declare
                     N : constant String := To_String (E.Name);
                  begin
                     if not Seen.Contains (E.Name) then
                        Seen.Append (E.Name);
                        Append (Buf, "    let mut " & Rust_Field (N) & ": " & Rust_Type_Of (Rules, N) & " = Default::default();" & LF);
                     end if;
                  end;
               end if;
            end loop;
         end Locals;

         procedure Gen (V : Element_Vectors.Vector; F, L : Natural; Ind : String);

         --  One occurrence of E: statements that return Err from the closure they are in when it is not there
         procedure One (E : Element_Access; Ind : String) is
            Single : constant Element_Vectors.Vector := Element_Vectors.To_Vector (E, 1);
         begin
            case E.Kind is
               when Group =>
                  Gen (E.Items, 1, Natural (E.Items.Length), Ind);
               when Name =>
                  declare
                     N : constant String := To_String (E.Name);
                     J : constant Natural := Find (Rules, N);
                  begin
                     if J > 0 and then Emit_Value_Type (Rules (J)) /= "" then
                        if E.Args /= Null_Unbounded_String then
                           Unsupported ("a call with parameters");
                        end if;
                        if Rules (Idx).Whitespace /= Null_Unbounded_String then
                           Append (Buf, Ind & "p.skip_ws();" & LF);
                        end if;
                        Append (Buf, Ind & Rust_Field (N) & " = " & Rule_Fn (Rust_Snake (N)) & "(p)?;" & LF);
                     else
                        Emit_Seq (Idx, Single, 1, 1, "", Buf, Ind);
                     end if;
                  end;
               when Block =>
                  if E.Op = B_Emit then
                     Append (Buf, Ind & "{" & LF & Ind & "    " & Code_Of (To_String (E.Code)) & LF & Ind & "}" & LF);
                  else
                     Unsupported ("a `" & HBNF_Grammar.Block_Op'Image (E.Op) & "` element");
                  end if;
               when Literal | Char_Range =>
                  Emit_Seq (Idx, Single, 1, 1, "", Buf, Ind);
               when others =>
                  Unsupported ("this kind of element");
            end case;
         end One;

         procedure Elem (E : Element_Access; Ind : String) is
         begin
            if E.Min = 1 and then E.Max = 1 then
               One (E, Ind);
               return;
            end if;
            declare
               Id : constant String := Fresh;
            begin
               Append (Buf, Ind & "{ let mut cnt" & Id & ": usize = 0;" & LF
                 & Ind & "  loop {" & LF
                 & Ind & "    let sv" & Id & " = p.pos;" & Save ("l" & Id) & LF);
               if E.Max >= 0 then
                  Append (Buf, Ind & "    if cnt" & Id & " >= " & Img (Natural (E.Max)) & " { break; }" & LF);
               end if;
               Append (Buf, Ind & "    let ok" & Id & " = (|| -> Result<(), ParseError> {" & LF);
               One (E, Ind & "        ");
               Append (Buf, Ind & "        Ok(())" & LF
                 & Ind & "    })().is_ok();" & LF
                 & Ind & "    if !ok" & Id & " { p.pos = sv" & Id & "; " & Restore ("l" & Id) & "break; }" & LF
                 & Ind & "    cnt" & Id & " += 1;" & LF
                 & Ind & "    if p.pos == sv" & Id & " { break; }" & LF
                 & Ind & "  }" & LF);
               if E.Min > 0 then
                  Append (Buf, Ind & "  if cnt" & Id & " < " & Img (E.Min) & " { return Err(p.fail(""more of it"")); }" & LF);
               end if;
               Append (Buf, Ind & "}" & LF);
            end;
         end Elem;

         procedure Seq_Range (V : Element_Vectors.Vector; St, En : Natural; Ind : String) is
         begin
            for K in St .. En loop
               Elem (V (K), Ind);
            end loop;
         end Seq_Range;

         procedure Gen (V : Element_Vectors.Vector; F, L : Natural; Ind : String) is
            Alts : Natural := 1;
         begin
            for K in F .. L loop
               if V (K).Kind = Alt then
                  Alts := Alts + 1;
               end if;
            end loop;
            if Alts = 1 then
               Seq_Range (V, F, L, Ind);
               return;
            end if;
            declare
               Id : constant String := Fresh;
               Bs : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (V);
               N  : Natural := 0;
            begin
               Append (Buf, Ind & "{ let as" & Id & " = p.pos;" & Save ("a" & Id) & "  let mut done" & Id & " = false;" & LF);
               for Br of Bs loop
                  N := N + 1;
                  if N < Natural (Bs.Length) then
                     Append (Buf, Ind & "  if !done" & Id & " {" & LF
                       & Ind & "    let ok = (|| -> Result<(), ParseError> {" & LF);
                     Seq_Range (V, Br.First, Br.Last, Ind & "        ");
                     Append (Buf, Ind & "        Ok(())" & LF
                       & Ind & "    })().is_ok();" & LF
                       & Ind & "    if ok { done" & Id & " = true; } else { p.pos = as" & Id & "; " & Restore ("a" & Id) & "}" & LF
                       & Ind & "  }" & LF);
                  else
                     Append (Buf, Ind & "  if !done" & Id & " {" & LF);
                     Seq_Range (V, Br.First, Br.Last, Ind & "    ");
                     Append (Buf, Ind & "  }" & LF);
                  end if;
               end loop;
               Append (Buf, Ind & "}" & LF);
            end;
         end Gen;
      begin
         declare
            T : constant String := HBNF_Grammar.Rollback_State;
            B : Natural := T'First;
            Depth : Integer := 0;
         begin
            for K in T'First .. T'Last + 1 loop
               if K > T'Last or else (T (K) = ',' and then Depth = 0) then
                  declare
                     Item : constant String := Ada.Strings.Fixed.Trim (T (B .. K - 1), Ada.Strings.Both);
                  begin
                     if Item /= "" then
                        Rb.Append (To_Unbounded_String (Item));
                     end if;
                  end;
                  B := K + 1;
               elsif T (K) in '(' | '[' then
                  Depth := Depth + 1;
               elsif T (K) in ')' | ']' then
                  Depth := Depth - 1;
               end if;
            end loop;
         end;
         Append (Buf, "    let start = p.pos;" & LF
           & "    let mut rv: " & Ret_Type (Idx) & " = Default::default();" & LF);
         Locals (R.Pattern);
         Append (Buf, "    let r_ = (|| -> Result<(), ParseError> {" & LF);
         Gen (R.Pattern, 1, Natural (R.Pattern.Length), "        ");
         Append (Buf, "        Ok(())" & LF
           & "    })();" & LF
           & "    match r_ { Ok(()) => Ok(rv), Err(e) => { p.pos = start; Err(e) } }" & LF);
      end Emit_Valued;

      --  The IR's plain `seq`, lowered: each step in order.  (What a `skip-back-if-empty` step skipped is given back before the step
      --  after it.)
      --  Before: how many elements of the rule come before these.
      procedure Lower_Sequence
        (Idx : Positive; Node : HBNF_IR.Node_Access; Dst : String; Buf : in out U; Ind : String := "    "; Before : Natural := 0)
      is
         Skips : constant Boolean := Rules (Idx).Whitespace /= Null_Unbounded_String;
         Scopes : String_Vectors.Vector;   --  the marks of the `scope` steps, ended with the run
         Base  : Natural := 0;        --  the element an `as` is about: the last one that is not itself an `as`
         Base_Blanks : Boolean := False;   --  it is the white space rule itself: those blanks are read where they stand

         function Tag_Of (Pfx, Tag : String) return String is (Pfx & "_" & Rust_Snake (Tag) & "_" & Img (Bref_Seq));
         Sid  : constant String := Img (Bref_Seq + 1);
         Pend : Unbounded_String;
         Skip : Boolean := False;
         K    : Natural := Before;  --  the element of the rule a step is
      begin
         Bref_Seq := Bref_Seq + 1;
         for S of Node.Kids loop
            if HBNF_IR.Op (S) = "as" then
               Append (Buf, Ind & "#[allow(unused_assignments)] let mut " & Tag_Of ("cp", HBNF_IR.Text (S, 1)) & " = 0usize;");
               Append (Buf, LF);
               Append (Buf, Ind & "#[allow(unused_assignments)] let mut " & Tag_Of ("cl", HBNF_IR.Text (S, 1)) & " = 0usize;");
               Append (Buf, LF);
            end if;
         end loop;
         for Pos in Node.Kids.First_Index .. Node.Kids.Last_Index loop
            declare
               Step : constant HBNF_IR.Node_Access := Node.Kids (Pos);
            begin
            if HBNF_IR.Op (Step) = "skip" then
               Skip := True;
            else
               K := K + 1;
               if Length (Pend) > 0 then
                  Append (Buf, Ind & To_String (Pend));
                  Append (Buf, LF);
                  Pend := Null_Unbounded_String;
               end if;
               if HBNF_IR.Op (Step) not in "as" | "in-ctx" | "not-in-ctx" then
                  Base := K;
                  Base_Blanks := Skips and then not Skip;
                  declare
                     Nxt : Natural := Pos + 1;
                  begin
                     if Nxt <= Node.Kids.Last_Index and then HBNF_IR.Op (Node.Kids (Nxt)) = "skip" then
                        Nxt := Nxt + 1;
                     end if;
                     if Nxt <= Node.Kids.Last_Index and then HBNF_IR.Op (Node.Kids (Nxt)) in "as" | "in-ctx" | "not-in-ctx" then
                        Append (Buf, Ind & "let es_" & Sid & "_" & Img (K) & " = p.pos;");
                        Append (Buf, LF);
                     end if;
                  end;
               end if;
               if HBNF_IR.Has (Step, "skip-back-if-empty") then
                  declare
                     Sb : constant String := "sb_" & Sid & "_" & Img (K);
                     Sa : constant String := "sa_" & Sid & "_" & Img (K);
                  begin
                     Append (Buf, Ind & "let " & Sb & " = p.pos; p.skip_ws(); let " & Sa & " = p.pos;");
                     Append (Buf, LF);
                     Pend := To_Unbounded_String ("if p.pos == " & Sa & " { p.pos = " & Sb & "; }");
                  end;
               elsif Skip then
                  Append (Buf, Ind & "p.skip_ws();");
                  Append (Buf, LF);
               end if;
               Skip := False;
               if HBNF_IR.Op (Step) = "scope" then
                  Scope_Seq := Scope_Seq + 1;
                  Scopes.Append (To_Unbounded_String ("sc_" & Img (Scope_Seq)));
                  Append (Buf, Ind & "let sc_" & Img (Scope_Seq) & " = p.cx_mark();");
                  Append (Buf, LF);
               elsif HBNF_IR.Op (Step) in "in-ctx" | "not-in-ctx" then
                  Put_Ctx_Test (HBNF_IR.Op (Step) = "in-ctx", HBNF_IR.Text (Step, 1),
                                (if Skips and then not Base_Blanks then "p.pos = es_" & Sid & "_" & Img (Base) & "; p.skip_ws(); " else ""),
                                (if Skips and then not Base_Blanks then "p.pos" else "es_" & Sid & "_" & Img (Base)), Buf, Ind);
               elsif HBNF_IR.Op (Step) in "add" | "remove" then
                  Put_Ctx_Add (HBNF_IR.Op (Step) = "add", HBNF_IR.Text (Step, 1), Tag_Of ("cp", HBNF_IR.Text (Step, 2)),
                               Tag_Of ("cl", HBNF_IR.Text (Step, 2)), Buf, Ind);
               elsif HBNF_IR.Op (Step) = "bind" then
                  Put_Bind (HBNF_IR.Text (Step, 1), HBNF_IR.Quoted_Text (Step), Dst, Buf, Ind);
               elsif HBNF_IR.Op (Step) = "as" then
                  Append (Buf, Ind & "{ let k_ = p.pos; "
                    & (if Skips and then not Base_Blanks then "p.pos = es_" & Sid & "_" & Img (Base) & "; p.skip_ws(); " else "")
                    & "let st_ = " & (if Skips and then not Base_Blanks then "p.pos" else "es_" & Sid & "_" & Img (Base))
                    & "; p.pos = k_; " & Tag_Of ("cp", HBNF_IR.Text (Step, 1)) & " = st_; "
                    & Tag_Of ("cl", HBNF_IR.Text (Step, 1)) & " = k_ - st_; }");
                  Append (Buf, LF);
               elsif HBNF_IR.Op (Step) = "same" then
                  Put_Same (Tag_Of ("cp", HBNF_IR.Text (Step, 1)), Tag_Of ("cl", HBNF_IR.Text (Step, 1)), HBNF_IR.Text (Step, 1),
                            HBNF_IR.Word_After (Step, "front"), HBNF_IR.Has (Step, "word"), HBNF_IR.Has (Step, "nocase"), Buf, Ind);
               elsif HBNF_IR.Op (Step) in "not" | "ahead" then
                  Put_Look (Idx, HBNF_IR.Op (Step) = "not", Step, Rules (Idx).Whitespace /= Null_Unbounded_String, Buf, Ind);
               elsif HBNF_IR.Op (Step) = "bol" then
                  Append (Buf, Ind & "if !(p.pos == 0 || p.text.as_bytes()[p.pos - 1] == b'\n') "
                    & "{ return Err(p.fail(""the beginning of a line"")); }");
                  Append (Buf, LF);
               elsif HBNF_IR.Op (Step) = "eol" then
                  Append (Buf, Ind & "if !(p.pos >= p.text.len() || p.text.as_bytes()[p.pos] == b'\n' "
                    & "|| p.text.as_bytes()[p.pos] == b'\r') "
                    & "{ return Err(p.fail(""the end of a line"")); }");
                  Append (Buf, LF);
               elsif HBNF_IR.Op (Step) = "lit" then
                  declare
                     NC : constant String := (if HBNF_IR.Has (Step, "nocase") then "_nocase" else "");
                  begin
                     Append (Buf, Ind
                       & (if HBNF_IR.Has (Step, "word") then "p.expect_word" & NC
                          elsif HBNF_IR.Has (Step, "boundary") then "p.expect_lit" & NC & "_b"
                          else "p.expect_lit" & NC)
                       & "(""" & Rust_Escape (HBNF_IR.Text (Step, 1)) & """)?;");
                     Append (Buf, LF);
                  end;
               else
                  Put_Name (Idx, HBNF_IR.Text (Step, 1), HBNF_IR.Quoted_Text (Step), Dst, Buf, Ind);
               end if;
            end if;
            end;
         end loop;
         if Length (Pend) > 0 then
            Append (Buf, Ind & To_String (Pend));
            Append (Buf, LF);
         end if;
         --  what a `scope` bound ends with the run
         for Q in reverse 1 .. Natural (Scopes.Length) loop
            Append (Buf, Ind & "p.cx_scope_end(&" & To_String (Scopes (Q)) & ");");
            Append (Buf, LF);
         end loop;
      end Lower_Sequence;

      --  The IR's `choose`, lowered: each item a closure that returns whether it matched, tried in order; a failed one puts back
      --  what it took.  A `shared` item reads its steps, then tries its items in turn, each from just after them.
      procedure Lower_Choice
        (Idx : Positive; Node : HBNF_IR.Node_Access; Reset : String; Buf : in out U; Ind : String; Acc : String := "r.")
      is
         Flat       : constant HBNF_IR.Node_Access := HBNF_IR.Flattened (Node);
         Tagged_Alt : constant Boolean :=
           (Writer_On or else Ast_On)
           and then (if Acc = "r." then Struct_Alt (Rules (Idx), Analyze (Rules, Idx))
                     else Entry_Alt (Rules (Idx), Analyze (Rules, Idx)));
         Next       : Positive := 1;    --  the number of the next branch in the order written

         function Reads (Seq : HBNF_IR.Node_Access) return Natural is
            N : Natural := 0;
         begin
            for S of Seq.Kids loop
               if HBNF_IR.Op (S) /= "skip" then
                  N := N + 1;
               end if;
            end loop;
            return N;
         end Reads;

         --  How many elements of the rule come before the branch X.
         function Offset (X : Positive) return Natural is
            N : Natural := 0;
         begin
            for Y in 1 .. X - 1 loop
               N := N + Reads (Flat.Kids (Y).Kids (1)) + 1;
            end loop;
            return N;
         end Offset;

         --  The fields the item sets.
         procedure Fields_Of (Item : HBNF_IR.Node_Access; Done : in out String_Vectors.Vector) is
         begin
            if HBNF_IR.Op (Item) = "seq" then
               for S of Item.Kids loop
                  declare
                     F : constant String := HBNF_IR.Word_After (S, "into");
                  begin
                     if F /= "" and then not Done.Contains (To_Unbounded_String (Rust_Field (F))) then
                        Done.Append (To_Unbounded_String (Rust_Field (F)));
                     end if;
                  end;
               end loop;
            else
               for K of Item.Kids loop
                  Fields_Of (K, Done);
               end loop;
            end if;
         end Fields_Of;

         procedure Item_Node (Item : HBNF_IR.Node_Access; Depth : Natural; Ind2, Open, Close : String) is
            X : constant Positive := Next;

            procedure Steps_Of (Seq : HBNF_IR.Node_Access) is
            begin
               if not Seq.Kids.Is_Empty then
                  Lower_Sequence (Idx, Seq, Acc, Buf, Ind2 & "    ", Offset (X) + Depth);
               end if;
            end Steps_Of;
         begin
            Append (Buf, Ind2 & Open & "|| -> Result<(), ParseError> {");
            Append (Buf, LF);
            if HBNF_IR.Op (Item) = "branch" then
               Steps_Of (Item.Kids (1));
               if Tagged_Alt then
                  Append (Buf, Ind2 & "    " & Acc & "_alt = " & HBNF_IR.Text (Item, 1) & ";");
                  Append (Buf, LF);
               end if;
               Append (Buf, Ind2 & "    Ok(())");
               Append (Buf, LF);
               Next := Next + 1;
            else
               Steps_Of (Item.Kids (1));
               Append (Buf, Ind2 & "    let pf_ = p.pos;");
               Append (Buf, LF);
               if Ctx_On then
                  Append (Buf, Ind2 & "    let cp_ = p.cx_mark();");
                  Append (Buf, LF);
               end if;
               for K in 2 .. Natural (Item.Kids.Length) loop
                  if K < Natural (Item.Kids.Length) then
                     Item_Node (Item.Kids (K), Depth + Reads (Item.Kids (1)), Ind2 & "    ", "if (",
                                ")().is_ok() { return Ok(()); }");
                     Append (Buf, Ind2 & "    p.pos = pf_;" & (if Ctx_On then " p.cx_reset(&cp_);" else ""));
                     declare
                        Done : String_Vectors.Vector;
                     begin
                        Fields_Of (Item.Kids (K), Done);
                        for F of Done loop
                           Append (Buf, " " & Acc & To_String (F) & " = Default::default();");
                        end loop;
                     end;
                     Append (Buf, LF);
                  else
                     Item_Node (Item.Kids (K), Depth + Reads (Item.Kids (1)), Ind2 & "    ", "(", ")()");
                  end if;
               end loop;
            end if;
            Append (Buf, Ind2 & "}" & Close);
            Append (Buf, LF);
         end Item_Node;

         First : Boolean := True;
      begin
         if Ctx_On then
            Append (Buf, Ind & "let cm_ = p.cx_mark();");
            Append (Buf, LF);
         end if;
         for Item of Node.Kids loop
            if not First then
               Append (Buf, Ind & "p.pos = save;" & (if Ctx_On then " p.cx_reset(&cm_);" else "")
                 & (if Reset = "" then "" else " " & Reset & ";"));
               Append (Buf, LF);
            end if;
            First := False;
            Item_Node (Item, 0, Ind, "if (", ")().is_ok() { break 'alt; }");
         end loop;
      end Lower_Choice;

      procedure Emit_Rule_Parser (Idx : Natural; Buf : in out U) is
         R  : constant Rule := Rules (Idx);
         P  : constant Element_Vectors.Vector := R.Pattern;
         NM : constant String := To_String (R.Name);
         RT : constant String := Rust_Type (NM);
         Is_List : constant Boolean := Natural (P.Length) = 1
           and then (P (1).Min /= 1 or else P (1).Max /= 1);
         Is_Enum : constant Boolean := not Is_List and then Is_Pure_Literal_Alt (P);
         SU : constant String :=
           (if not Is_List then Scalar_Union_Type (Rules, P) else "");

         --  True when the sequence assigns any field of `r`.  Only a rule
         --  reference does: a literal, a character range and an empty rule
         --  assign nothing (a group is assigned through, as Emit_Seq does).
         --  `r` must not be `mut` when nothing is assigned: rustc rejects it
         --  under `-D unused-mut`, which tests/portable.sh passes.
         function Assigns (Els : Element_Vectors.Vector) return Boolean is
         begin
            for E of Els loop
               if E.Kind = Name and then not Is_Hidden (To_String (E.Name)) then
                  return True;
               elsif E.Kind = Block and then E.Op = B_Tree then
                  return True;     --  `-> template` replaces the whole of `r`
               elsif E.Kind = Group and then Assigns (E.Items) then
                  return True;
               end if;
            end loop;
            return False;
         end Assigns;
      begin
         declare
            --  The IR's `native` or `token`, lowered: run the scanner here and capture the text.  `native` is its built-in
            --  scanner, or the stub for hand-written C.
            use type HBNF_IR.Node_Access;
            Node : constant HBNF_IR.Node_Access := HBNF_IR.Scanner (Rules, Idx, Can_Be_Empty (NM));
         begin
            if Node /= null then
               declare
                  Native : constant Boolean := HBNF_IR.Op (Node) = "native";
               begin
                  Append (Buf, "    let n = "
                    & (if Native then Jet_Fn (NM) else Scan_Sel (Rules, NM))
                    & "(p.text.as_bytes(), p.pos, p.text.len());");
                  Append (Buf, LF);
                  if not HBNF_IR.Has (Node, "may-be-empty") then
                     Append (Buf, "    if n == 0 { return Err(p.fail("""
                       & (if Native then "a " else "") & NM & """)); }");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "    let r = p.text[p.pos..p.pos + n].to_string(); p.pos += n;");
                  Append (Buf, LF);
                  Append (Buf, "    Ok(r)");
                  Append (Buf, LF);
                  return;
               end;
            end if;
         end;
         if Is_List then
            --  The IR's `list`, lowered; a repetition it does not yet hold is read from the element.
            declare
               use type HBNF_IR.Node_Access;
               E : constant Element_Access := P (1);
               List : constant HBNF_IR.Node_Access := HBNF_IR.Plain_List (Rules, HBNF_Lookahead.Analyze (Rules), Idx);
               Item : constant HBNF_IR.Node_Access := (if List = null then null else List.Kids (1));
               One : constant HBNF_IR.Node_Access :=
                 (if Item /= null and then HBNF_IR.Op (Item) = "seq" then Item.Kids.Last_Element else null);
               One_Name : constant String :=
                 (if One /= null then HBNF_IR.Text (One, 1) elsif E.Kind = Name then To_String (E.Name) else "");
               Empty_Ok : constant Boolean :=
                 (if List = null then Repeated_Body_Nullable (Rules, E) else HBNF_IR.Has (List, "empty-ok"));
               Min : constant Natural := (if List = null then E.Min else Natural'Value (HBNF_IR.Text (List, 1)));
               Max : constant Integer :=
                 (if List = null then E.Max
                  elsif HBNF_IR.Text (List, 2) = "inf" then -1
                  else Integer'Value (HBNF_IR.Text (List, 2)));
               --  Repetition bounds, as the C backend enforces them.
               Max_Stop : constant String :=
                 (if Max >= 0
                  then (if Max = 0
                        --  `0x`: none at all.  `r.len() >= 0` is always true,
                        --  and rustc's -D warnings refuses the comparison.
                        then "if true { break"
                        else "if r.len() >= " & Img (Natural (Max))
                             & " { break")
                  else "");
            begin
               Append (Buf, "    let mut r = Vec::new();");
               Append (Buf, LF);
               if Min > 0 then
                  Append (Buf, "    let start = p.pos;");
                  Append (Buf, LF);
               end if;
               if E.Kind = Name then
                  --  PEG's `*`: stop at the end of input and at the first
                  --  element that fails, with the position restored, as C
                  --  does; the caller decides.
                  Append (Buf, "    loop {");
                  Append (Buf, LF);
                  if Max_Stop /= "" then
                     Append (Buf, "        " & Max_Stop & "; }");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "        let save = p.pos;");
                  Append (Buf, LF);
                  if (if One /= null then HBNF_IR.Op (Item.Kids (1)) = "skip" else R.Whitespace /= Null_Unbounded_String) then
                     Append (Buf, "        p.skip_ws();");
                     Append (Buf, LF);
                  end if;
                  if not Empty_Ok then
                     Append (Buf, "        if p.pos >= p.text.len() { p.pos = save; break; }");
                     Append (Buf, LF);
                  end if;
                  if Is_Core (One_Name) then
                     --  A list of a core type (`*word`): read the text in
                     --  place; there is no parse_ function for a core type.
                     Append (Buf, "        let n = " & Scan_Call (One_Name) & ";");
                     Append (Buf, LF);
                     Append (Buf, "        if n == 0" & Scalar_Reject (One_Name)
                       & " { p.pos = save; break; }");
                     Append (Buf, LF);
                     Append (Buf, "        r.push(" & Scalar_Value (One_Name)
                       & "); p.pos += n;");
                     Append (Buf, LF);
                  else
                     Append (Buf, "        match "
                       & (if One = null then Rule_Call (To_String (R.Name), E, Rule_Fn (Rust_Snake (One_Name)) & "(p)")
                           else Rule_Call_Named (To_String (R.Name), One_Name, HBNF_IR.Quoted_Text (One),
                                                 Rule_Fn (Rust_Snake (One_Name)) & "(p)"))
                       & " { Ok(v) => r.push(v), Err(_) => { p.pos = save; break; } }");
                     Append (Buf, LF);
                  end if;
                  --  What is repeated can match nothing: an iteration that
                  --  did not advance would match the same nothing again.
                  if Empty_Ok then
                     Append (Buf, "        if p.pos == save { break; }");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "    }");
                  Append (Buf, LF);
               elsif E.Kind = Group then
                  Append (Buf, "    'list: loop {");
                  Append (Buf, LF);
                  if Max_Stop /= "" then
                     Append (Buf, "        " & Max_Stop & " 'list; }");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "        let save = p.pos;");
                  Append (Buf, LF);
                  Append (Buf, (if Lit_Only (E.Items)
                                then "        let e = String::new();"
                                else "        let mut e = " & RT & "Entry::default();"));
                  Append (Buf, LF);
                  Append (Buf, "        'alt: {");
                  Append (Buf, LF);
                  if R.Left_Bases > 0 and then Item /= null then
                     declare
                        Reset : constant String := (if Lit_Only (E.Items) then "" else "e = " & RT & "Entry::default()");
                     begin
                        Append (Buf, "            if r.is_empty() {");
                        Append (Buf, LF);
                        Lower_Choice (Idx, Item.Kids (1), Reset, Buf, "                ", Acc => "e.");
                        Append (Buf, "                p.pos = save;" & (if Ctx_On then " p.cx_reset(&cm_);" else "")
                          & " break 'list;");
                        Append (Buf, LF);
                        Append (Buf, "            }");
                        Append (Buf, LF);
                        Lower_Choice (Idx, Item.Kids (2), Reset, Buf, "            ", Acc => "e.");
                     end;
                  elsif R.Left_Bases > 0 then
                     --  Left recursion, as a loop: the first entry is a
                     --  base, each later one a tail.
                     Append (Buf, "            if r.is_empty() {");
                     Append (Buf, LF);
                     Emit_Alternation (Idx, Base_Branches (R), "e.",
                                       (if Lit_Only (E.Items) then ""
                                        else "e = " & RT & "Entry::default()"), Buf,
                                       "                ");
                     Append (Buf, "                p.pos = save;" & (if Ctx_On then " p.cx_reset(&cm_);" else "") & " break 'list;");
                     Append (Buf, LF);
                     Append (Buf, "            }");
                     Append (Buf, LF);
                     Emit_Alternation (Idx, Tail_Branches (R), "e.",
                                       (if Lit_Only (E.Items) then ""
                                        else "e = " & RT & "Entry::default()"), Buf,
                                       "            ",
                                       Natural (Alt_Labels_Count (Base_Branches (R))));
                  elsif Item /= null then
                     Lower_Choice (Idx, Item,
                                   (if Lit_Only (E.Items) then "" else "e = " & RT & "Entry::default()"), Buf,
                                   "            ", Acc => "e.");
                  else
                     Emit_Alternation (Idx, E.Items, "e.",
                                       (if Lit_Only (E.Items) then ""
                                        else "e = " & RT & "Entry::default()"), Buf,
                                       "            ");
                  end if;
                  Append (Buf, "            p.pos = save;" & (if Ctx_On then " p.cx_reset(&cm_);" else "") & " break 'list;");
                  Append (Buf, LF);
                  Append (Buf, "        }");
                  Append (Buf, LF);
                  if Has_Span (Analyze (Rules, Idx)) and then not Lit_Only (E.Items) then
                     if R.Whitespace /= Null_Unbounded_String then
                        Append (Buf, "        { let k = p.pos; p.pos = save; p.skip_ws(); e._pos = p.pos; p.pos = k; }");
                     else
                        Append (Buf, "        e._pos = save;");
                     end if;
                     Append (Buf, LF);
                     Append (Buf, "        e._end = p.pos;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "        r.push(e);");
                  Append (Buf, LF);
                  if Empty_Ok then
                     Append (Buf, "        if p.pos == save { break; }");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "    }");
                  Append (Buf, LF);
               end if;
               if Min > 0 then
                  Append (Buf, "    if r.len() < " & Img (Min)
                    & " { p.pos = start; return Err(p.fail(""a " & NM & """)); }");
                  Append (Buf, LF);
               end if;
               Append (Buf, "    Ok(r)");
               Append (Buf, LF);
            end;
         elsif Is_Enum then
            --  The IR's `literals`, lowered: one test each, in order, and the value is the place of the one that matched.
            declare
               Node  : constant HBNF_IR.Node_Access := HBNF_IR.Literal_Choice (Rules, Idx);
               Lits  : String_Vectors.Vector;
               Names : String_Vectors.Vector;
               Expected : U;

               function Lit_At (K : HBNF_IR.Node_Access) return String is
                  S  : constant String := HBNF_IR.Text (K, 1);
                  NL : constant String := Img (S'Length);
                  B  : constant String := "p.text.as_bytes()";
                  Sl : constant String := B & "[p.pos..p.pos + " & NL & "]";
                  Eq : constant String :=
                    (if HBNF_IR.Has (K, "nocase")
                     then Sl & ".eq_ignore_ascii_case(""" & Rust_Escape (S)
                          & """.as_bytes())"
                     else Sl & " == *""" & Rust_Escape (S) & """.as_bytes()");
               begin
                  if HBNF_IR.Has (K, "word") then
                     return "scan_word(" & B & ", p.pos, p.text.len()) == "
                       & NL & " && " & Eq;
                  end if;
                  return "p.pos + " & NL & " <= p.text.len() && " & Eq
                    & (if HBNF_IR.Has (K, "boundary") then " && p.lit_end(" & NL & ")" else "");
               end Lit_At;
            begin
               for L of Node.Kids loop
                  Lits.Append (To_Unbounded_String (HBNF_IR.Text (L, 1)));
               end loop;
               Names := Enum_Names (Lits);

               Append (Buf, "    if p.pos >= p.text.len() { return Err(p.fail(""a "
                 & RT & """)); }");
               Append (Buf, LF);
               Append (Buf, "    let r = ");
               for Branch in 1 .. Natural (Node.Kids.Length) loop
                  declare
                     K : constant HBNF_IR.Node_Access := Node.Kids (Branch);
                  begin
                     Append (Buf, (if Branch = 1 then "if " else " else if ")
                       & Lit_At (K) & " { p.pos += "
                       & Img (HBNF_IR.Text (K, 1)'Length) & "; "
                       & RT & "::" & RT & "_"
                       & To_String (Names (Branch)) & " }");
                     Append (Expected, (if Branch = 1 then "" else " or ") & "`" & Rust_Escape (HBNF_IR.Text (K, 1)) & "`");
                  end;
               end loop;
               Append (Buf, " else { return Err(p.fail(""" & To_String (Expected) & """)); };");
            end;
            Append (Buf, LF);
            Append (Buf, "    Ok(r)");
            Append (Buf, LF);
         elsif Natural (P.Length) = 1 and then P (1).Kind = Name then
            --  The IR's `alias`, lowered.
            declare
               Node   : constant HBNF_IR.Node_Access := HBNF_IR.Alias_Of (Rules, Idx);
               Target : constant String := HBNF_IR.Text (Node, 1);
               Except : constant String := HBNF_IR.Word_After (Node, "except");
            begin
            if HBNF_IR.Has (Node, "core") then
               Append (Buf, "    let n = " & Scan_Call (Target) & ";");
               Append (Buf, LF);
               Append (Buf, "    if n == 0" & Scalar_Reject (Target)
                 & " { return Err(p.fail(""" & Core_Desc (Target)
                 & """)); }");
               Append (Buf, LF);
               Append (Buf, "    let r = " & Scalar_Value (Target)
                 & "; p.pos += n;");
               Append (Buf, LF);
               Append (Buf, "    Ok(r)");
               Append (Buf, LF);
            elsif Except /= "" then
               --  `X = A - B` with a phrase on a side: parse A; then try B on
               --  exactly the text A matched (the input ends where A did, and
               --  B must end there too).  If it does, X does not match.
               declare
                  A : constant String := Target;
                  B : constant String := Except;
               begin
                  Append (Buf, "    let save = p.pos;" & LF);
                  Append (Buf, "    let r = " & Rule_Fn (Rust_Snake (A)) & "(p)?;" & LF);
                  Append (Buf, "    let end = p.pos;" & LF);
                  Append (Buf, "    let full = p.text;" & LF);
                  Append (Buf, "    let (keep_pos, keep_err) = (p.err_pos, (p.err.clone(), p.ex.clone()));" & LF);
                  Append (Buf, (if Is_Hosted
                                then "    p.text = full.cut(end); p.pos = save;"
                                else "    p.text = &full[..end]; p.pos = save;") & LF);
                  Append (Buf, "    let same = " & Rule_Fn (Rust_Snake (B))
                    & "(p).is_ok() && p.pos == end;" & LF);
                  Append (Buf, "    p.text = full; p.pos = end;" & LF);
                  Append (Buf, "    p.err_pos = keep_pos; p.err = keep_err.0; { let d = p.ex.depth; p.ex = keep_err.1; p.ex.depth = d; }" & LF);
                  Append (Buf, "    if same { p.pos = save; return Err(p.fail(""`" & A
                    & "` that is not `" & B & """)); }" & LF);
                  Append (Buf, "    Ok(r)" & LF);
               end;
            else
               Append (Buf, "    "
                 & Rule_Call_Named (To_String (R.Name), Target, HBNF_IR.Quoted_Text (Node),
                                    Rule_Fn (Rust_Snake (Target)) & "(p)"));
               Append (Buf, LF);
            end if;
            end;
         elsif SU /= "" then
            --  A scalar union (str | word, ipv4 | ipv6): try each branch as a
            --  single scalar read; the first that matches yields the value.
            declare
               use type HBNF_IR.Node_Access;
               Node : constant HBNF_IR.Node_Access := HBNF_IR.Plain_Choice (Rules, HBNF_Lookahead.Analyze (Rules), Idx);

               --  One branch: the value of a core type scanned, or another rule's, the first that matches.
               procedure Branch (Core : Boolean; Name : String) is
               begin
                  if Core then
                     Append (Buf, "    { let n = " & Scan_Call (Name) & "; if n > 0" & Scalar_Guard (Name)
                       & " { let r = " & Scalar_Value (Name) & "; p.pos += n; return Ok(r); } }");
                  else
                     Append (Buf, "    if let Ok(r) = parse_" & Rust_Snake (Name) & "(p) { return Ok(r); }");
                  end if;
                  Append (Buf, LF);
               end Branch;
            begin
               if Node /= null then
                  for Br of HBNF_IR.Flattened (Node).Kids loop
                     declare
                        Step : constant HBNF_IR.Node_Access := Br.Kids (1).Kids.Last_Element;
                     begin
                        Branch (HBNF_IR.Op (Step) = "scan", HBNF_IR.Text (Step, 1));
                     end;
                  end loop;
               else
                  declare
                     St : Natural := 1;
                  begin
                  for K in 1 .. Natural (P.Length) + 1 loop
                     if K > Natural (P.Length) or else P (K).Kind = Alt then
                        if St <= K - 1 then
                           declare
                              E : constant Element_Access := P (St);
                           begin
                              if E.Kind = Name
                                and then Is_Core (To_String (E.Name))
                              then
                                 Append (Buf, "    { let n = " & Scan_Call (To_String (E.Name))
                                   & "; if n > 0" & Scalar_Guard (To_String (E.Name))
                                   & " { let r = " & Scalar_Value (To_String (E.Name))
                                   & "; p.pos += n; return Ok(r); } }");
                                 Append (Buf, LF);
                              elsif E.Kind = Name then
                                 Append (Buf, "    if let Ok(r) = parse_"
                                   & Rust_Snake (To_String (E.Name))
                                   & "(p) { return Ok(r); }");
                                 Append (Buf, LF);
                              end if;
                           end;
                        end if;
                        St := K + 1;
                     end if;
                  end loop;
                  end;
               end if;
            end;
            Append (Buf, "    return Err(p.fail(""a " & NM & """));");
            Append (Buf, LF);
         elsif Has_Alt (P) then
            --  A struct alternation: try each branch with backtracking.
            Append (Buf, "    let save = p.pos;");
            Append (Buf, LF);
            Append (Buf, "    let mut r = " & RT & "::default();");
            Append (Buf, LF);
            Append (Buf, "    'alt: {");
            Append (Buf, LF);
            declare
               use type HBNF_IR.Node_Access;
               Node : constant HBNF_IR.Node_Access := HBNF_IR.Plain_Choice (Rules, HBNF_Lookahead.Analyze (Rules), Idx);
            begin
               if Node /= null then
                  Lower_Choice (Idx, Node, "r = " & RT & "::default()", Buf, "        ");
               else
                  Emit_Alternation (Idx, P, "r.", "r = " & RT & "::default()", Buf,
                                    "        ");
               end if;
            end;
            Append (Buf, "        p.pos = save;");
            Append (Buf, LF);
            Append (Buf, "        return Err(p.fail(""a " & NM & """));");
            Append (Buf, LF);
            Append (Buf, "    }");
            Append (Buf, LF);
            Append (Buf, "    Ok(r)");
            Append (Buf, LF);
         else
            --  A struct sequence: match literals and references in order.
            --  `mut` only when a reference assigns a field (see Assigns).
            Append (Buf, (if Assigns (P)
                          then "    let mut r = " else "    let r = ")
              & RT & "::default();");
            Append (Buf, LF);
            declare
               use type HBNF_IR.Node_Access;
               Node : constant HBNF_IR.Node_Access := HBNF_IR.Plain_Sequence (Rules, Idx);
            begin
               if Node /= null then
                  Lower_Sequence (Idx, Node, "r.", Buf);
               else
                  Emit_Seq (Idx, P, 1, Natural (P.Length), "r.", Buf);
               end if;
            end;
            Append (Buf, "    Ok(r)");
            Append (Buf, LF);
         end if;
      end Emit_Rule_Parser;

      Res : U;

      --  Emit the greedy loop for a repetition: match one full branch of the
      --  DNF (the longest one) as many times as Max allows (0 = unbounded),
      --  then require Min.  A branch is a sequence of decoded code points.
      procedure Emit_Repeat (A : Cp_Atom; Ind : String; Fail : String) is
         procedure Emit_Branch (B : Cp_Range_Vectors.Vector) is
         begin
            Append (Res, Ind & "        { let mut o = 0usize; let mut ok = true;");
            Append (Res, LF);
            for Rg of B loop
               Append (Res, Ind & "          if ok { let (n, c) = decode_utf8(s, pos + off + o, len);"
                 & " if n == 0 || !" & Range_Cond (Rg.Lo, Rg.Hi, Rg.Lo2, Rg.Hi2)
                 & " { ok = false; } else { o += n; } }");
               Append (Res, LF);
            end loop;
            Append (Res, Ind & "          if ok && o > br { br = o; } }");
            Append (Res, LF);
         end Emit_Branch;
      begin
         --  `cnt` is read only by the upper-bound test and by the minimum
         --  test.  An unbounded repetition with no minimum reads it never, and
         --  rustc rejects a variable that is only assigned (`-D
         --  unused-variables`, which tests/portable.sh passes).
         declare
            Cnt_Used : constant Boolean := A.Max /= 0 or else A.Min > 0;
         begin
            Append (Res, Ind & (if Cnt_Used
                                then "{ let mut cnt = 0usize;" else "{"));
            Append (Res, LF);
            if A.Max = 0 then
               Append (Res, Ind & "    loop {");
            else
               Append (Res, Ind & "    while cnt < " & Img (A.Max) & " {");
            end if;
            Append (Res, LF);
            Append (Res, Ind & "        let mut br = 0usize;");
            Append (Res, LF);
            for B of A.Sub loop
               Emit_Branch (B);
            end loop;
            Append (Res, Ind & "        if br == 0 { break; }");
            Append (Res, LF);
            Append (Res, Ind & (if Cnt_Used
                                then "        off += br; cnt += 1;"
                                else "        off += br;"));
            Append (Res, LF);
            Append (Res, Ind & "    }");
            Append (Res, LF);
            if A.Min > 0 then
               Append (Res, Ind & "    if cnt < " & Img (A.Min) & " { " & Fail
                 & "; }");
               Append (Res, LF);
            end if;
            Append (Res, Ind & "}");
            Append (Res, LF);
         end;
      end Emit_Repeat;

      --  A lookahead: the function written for it (Emit_Look_Fn) says whether
      --  what it looks at matches here; nothing is consumed.
      procedure Emit_Look (A : Cp_Atom; Ind : String; Fail : String) is
      begin
         Append (Res, Ind & "if " & (if A.Negative then "" else "!") & "look_"
           & Rust_Snake (To_String (A.Fn)) & "(s, pos + off, len) { " & Fail & "; }");
         Append (Res, LF);
      end Emit_Look;

      --  bol and eol: tests of the position, in the scanner; nothing is consumed.
      procedure Emit_Bol (Ind : String; Fail : String) is
      begin
         Append (Res, Ind & "if !(pos + off == 0 || s[pos + off - 1] == b'\n') { " & Fail & "; }");
         Append (Res, LF);
      end Emit_Bol;

      procedure Emit_Eol (Ind : String; Fail : String) is
      begin
         Append (Res, Ind & "if !(pos + off >= len || s[pos + off] == b'\n' || s[pos + off] == b'\r') { "
           & Fail & "; }");
         Append (Res, LF);
      end Emit_Eol;

      --  `x where (col = 6)`: the column, code points since the line began, is c_ in the condition.
      procedure Emit_Col (A : Cp_Atom; Ind : String; Fail : String) is
      begin
         Append (Res, Ind & "{ let mut q_ = pos + off; let mut c_: i64 = 0; "
           & "while q_ > 0 && s[q_ - 1] != b'\n' && s[q_ - 1] != b'\r' { q_ -= 1; if (s[q_] & 0xC0) != 0x80 { c_ += 1; } } "
           & "if !(" & HBNF_Grammar.Col_Condition_Text (Col_Cond (A.Lo), "rust") & ") { " & Fail & "; } }");
         Append (Res, LF);
      end Emit_Col;

      --  An Iter: a rule or a group that holds a lookahead or a position test, repeated.  One time of it is the function
      --  written for it (Emit_Loop_Fn), which says how many bytes the longest of its branches takes (0: none matches);
      --  take as many times as match, then require the least.
      procedure Emit_Loop (A : Cp_Atom; Ind : String; Fail : String) is
         Needs_Cnt : constant Boolean := A.Hi /= 0 or else A.Lo > 0;
      begin
         Append (Res, Ind & "{" & (if Needs_Cnt then " let mut cnt = 0usize;" else ""));
         Append (Res, LF);
         Append (Res, Ind & (if A.Hi = 0 then "    loop {" else "    while cnt < " & Img (A.Hi) & " {"));
         Append (Res, LF);
         Append (Res, Ind & "        let n_ = loop_" & Rust_Snake (To_String (A.Fn)) & "(s, pos + off, len);");
         Append (Res, LF);
         Append (Res, Ind & "        if n_ == 0 { break; }");
         Append (Res, LF);
         Append (Res, Ind & "        off += n_;" & (if Needs_Cnt then " cnt += 1;" else ""));
         Append (Res, LF);
         Append (Res, Ind & "    }");
         Append (Res, LF);
         if A.Lo > 0 then
            Append (Res, Ind & "    if cnt < " & Img (A.Lo) & " { " & Fail & "; }");
            Append (Res, LF);
         end if;
         Append (Res, Ind & "}");
         Append (Res, LF);
      end Emit_Loop;

      --  The function a lookahead calls: true when some branch matches at pos
      --  (the empty one too).
      procedure Emit_Look_Fn (H : Look_Helper) is
         Br     : Natural := 0;
         Always : Boolean := False;      --  a branch that cannot fail ends the choice
      begin
         Append (Res, "fn look_" & Rust_Snake (To_String (H.Name))
           & "(s: &[u8], pos: usize, len: usize) -> bool {");
         Append (Res, LF);
         for B of H.Branches loop
            exit when Always;
            Br := Br + 1;
            declare
               Mark  : constant Natural := Length (Res);
               Moves : constant Boolean := (for some A of B => A.Kind not in Look | Bol | Eol | Col_Test);
               Branch_Text : Unbounded_String;
            begin
               if Br = 1 and then B.Is_Empty then
                  Append (Res, "        let _ = (s, pos, len);");
                  Append (Res, LF);
               end if;
               Append (Res, "        " & (if Moves then "let mut off" else "let off") & " = 0usize;");
               Append (Res, LF);
               for A of B loop
                  case A.Kind is
                     when Single =>
                        Append (Res, "        let (n, c) = decode_utf8(s, pos + off, len);"
                          & " if n == 0 || !" & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2)
                          & " { break 'br" & Img (Br) & "; } off += n;");
                        Append (Res, LF);
                     when Repeat =>
                        Emit_Repeat (A, "        ", "break 'br" & Img (Br));
                     when Iter =>
                        Emit_Loop (A, "        ", "break 'br" & Img (Br));
                     when Look =>
                        Emit_Look (A, "        ", "break 'br" & Img (Br));
                     when Col_Test =>
                        Emit_Col (A, "        ", "break 'br" & Img (Br));
                     when Bol =>
                        Emit_Bol ("        ", "break 'br" & Img (Br));
                     when Eol =>
                        Emit_Eol ("        ", "break 'br" & Img (Br));
                  end case;
               end loop;
               if Moves then
                  Append (Res, "        let _ = off;");
                  Append (Res, LF);
               end if;
               Append (Res, "        return true;");
               Append (Res, LF);
               Branch_Text := To_Unbounded_String (Slice (Res, Mark + 1, Length (Res)));
               Delete (Res, Mark + 1, Length (Res));
               Always := not (Index (Branch_Text, "break 'br" & Img (Br) & ";") > 0
                              or else Index (Branch_Text, "break 'br" & Img (Br) & " ") > 0
                              or else Index (Branch_Text, "break 'br" & Img (Br) & "}") > 0);
               Append (Res, "    " & (if Always then "" else "'br" & Img (Br) & ": ") & "{");
               Append (Res, LF);
               Append (Res, Branch_Text);
               Append (Res, "    }");
               Append (Res, LF);
            end;
         end loop;
         if not Always then
            Append (Res, "    false");
            Append (Res, LF);
         end if;
         Append (Res, "}");
         Append (Res, LF);
         Append (Res, LF);
      end Emit_Look_Fn;

      --  The function one time of an Iter calls: how many bytes the longest branch takes at pos (0: none matches).
      procedure Emit_Loop_Fn (H : Look_Helper) is
         Br : Natural := 0;
      begin
         Append (Res, "#[allow(unused_labels, unused_mut, unused_assignments, unused_variables)]");
         Append (Res, LF);
         Append (Res, "fn loop_" & Rust_Snake (To_String (H.Name))
           & "(s: &[u8], pos: usize, len: usize) -> usize {");
         Append (Res, LF);
         Append (Res, "    let mut best = 0usize;");
         Append (Res, LF);
         for B of H.Branches loop
            Br := Br + 1;
            Append (Res, "    'br" & Img (Br) & ": {");
            Append (Res, LF);
            Append (Res, "        let mut off = 0usize;");
            Append (Res, LF);
            for A of B loop
               case A.Kind is
                  when Single =>
                     Append (Res, "        let (n, c) = decode_utf8(s, pos + off, len);"
                       & " if n == 0 || !" & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2)
                       & " { break 'br" & Img (Br) & "; } off += n;");
                     Append (Res, LF);
                  when Repeat =>
                     Emit_Repeat (A, "        ", "break 'br" & Img (Br));
                  when Iter =>
                     Emit_Loop (A, "        ", "break 'br" & Img (Br));
                  when Look =>
                     Emit_Look (A, "        ", "break 'br" & Img (Br));
                  when Col_Test =>
                     Emit_Col (A, "        ", "break 'br" & Img (Br));
                  when Bol =>
                     Emit_Bol ("        ", "break 'br" & Img (Br));
                  when Eol =>
                     Emit_Eol ("        ", "break 'br" & Img (Br));
               end case;
            end loop;
            Append (Res, "        if off > best { best = off; }");
            Append (Res, LF);
            Append (Res, "    }");
            Append (Res, LF);
         end loop;
         Append (Res, "    best");
         Append (Res, LF);
         Append (Res, "}");
         Append (Res, LF);
         Append (Res, LF);
      end Emit_Loop_Fn;
   begin
      if Preamble ("Rust") /= "" then
         Append (Res, Preamble ("Rust"));
         Append (Res, LF);
         Append (Res, LF);
      end if;
      declare
         Nocase  : U;
         Skip_Ws : U;
      begin
         --  The guards `/` sets where a union needs backtracking (first match
         --  wins, as RFC 3986 section 3.2.2 settles `host`): is the next code
         --  point one that can follow the choice?
         for G in 1 .. HBNF_Grammar.Guard_Count loop
            declare
               Rs  : constant HBNF_Grammar.Guard_Range_Array :=
                 HBNF_Grammar.Guard_Ranges (G);
               Gid : constant String := Natural'Image (G);
            begin
               Append (Nocase, "    #[allow(dead_code)]" & LF);
               Append (Nocase, "    fn guard_" & Gid (Gid'First + 1 .. Gid'Last)
                 & "(&self) -> bool {" & LF);
               if Rs'Length = 0 then
                  Append (Nocase, "        " & (if HBNF_Grammar.Guard_Eoi (G)
                    then "self.pos >= self.text.len()" else "false") & LF
                    & "    }" & LF);
                  goto Next_Guard_R;
               end if;
               Append (Nocase, "        let c = match self.text[self.pos..].chars().next() {"
                 & " Some(c) => c as u32, None => return "
                 & (if HBNF_Grammar.Guard_Eoi (G) then "true" else "false")
                 & " };" & LF);
               Append (Nocase, "        false");
               for R of Rs loop
                  Append (Nocase, " || (c >= " & Natural'Image (R.Lo) & " && c <= "
                    & Natural'Image (R.Hi) & ")");
               end loop;
               Append (Nocase, LF & "    }" & LF);
               <<Next_Guard_R>> null;
            end;
         end loop;
         if Has_No_Case (Rules) then
            Append (Nocase,
              "    fn expect_word_nocase(&mut self, lit: &str) -> Result<(), ParseError> {");
            Append (Nocase, LF);
            Append (Nocase,
              "        let n = scan_word(self.text.as_bytes(), self.pos, self.text.len());");
            Append (Nocase, LF);
            Append (Nocase,
              "        if n == lit.len() && self.text[self.pos..self.pos + n].eq_ignore_ascii_case(lit) { self.pos += n; return Ok(()); }");
            Append (Nocase, LF);
            Append (Nocase, "        Err(self.note(lit, true))");
            Append (Nocase, LF);
            Append (Nocase, "    }");
            Append (Nocase, LF);
            --  A case-insensitive literal that is not a keyword: its characters.
            Append (Nocase,
              "    fn expect_lit_nocase(&mut self, lit: &str) -> Result<(), ParseError> {");
            Append (Nocase, LF);
            Append (Nocase,
              "        if let Some(b) = self.text.as_bytes().get(self.pos..self.pos + lit.len()) {");
            Append (Nocase, LF);
            Append (Nocase,
              "            if b.eq_ignore_ascii_case(lit.as_bytes()) { self.pos += lit.len(); return Ok(()); }");
            Append (Nocase, LF);
            Append (Nocase, "        }");
            Append (Nocase, LF);
            Append (Nocase, "        Err(self.note(lit, true))");
            Append (Nocase, LF);
            Append (Nocase, "    }");
            Append (Nocase, LF);
         end if;
         if HBNF_Grammar.Uses_Boundary (Rules) then
            --  a letter-led literal of a phrase rule is a whole word: no letter, digit or `_` follows it
            Append (Nocase, "    #[allow(dead_code)]" & LF);
            Append (Nocase, "    fn lit_end(&self, n: usize) -> bool {" & LF);
            Append (Nocase, "        match self.text.as_bytes().get(self.pos + n) { Some(c) => !(c.is_ascii_alphanumeric() || *c == b'_'), None => true }" & LF);
            Append (Nocase, "    }" & LF);
            Append (Nocase, "    #[allow(dead_code)]" & LF);
            Append (Nocase, "    fn expect_lit_b(&mut self, lit: &str) -> Result<(), ParseError> {" & LF);
            Append (Nocase, "        if self.text.as_bytes().get(self.pos..self.pos + lit.len()) == Some(lit.as_bytes()) && self.lit_end(lit.len()) {" & LF);
            Append (Nocase, "            self.pos += lit.len();" & LF);
            Append (Nocase, "            return Ok(());" & LF);
            Append (Nocase, "        }" & LF);
            Append (Nocase, "        Err(self.note(lit, true))" & LF);
            Append (Nocase, "    }" & LF);
            Append (Nocase, "    #[allow(dead_code)]" & LF);
            Append (Nocase, "    fn expect_lit_nocase_b(&mut self, lit: &str) -> Result<(), ParseError> {" & LF);
            Append (Nocase, "        if let Some(b) = self.text.as_bytes().get(self.pos..self.pos + lit.len()) {" & LF);
            Append (Nocase, "            if b.eq_ignore_ascii_case(lit.as_bytes()) && self.lit_end(lit.len()) { self.pos += lit.len(); return Ok(()); }" & LF);
            Append (Nocase, "        }" & LF);
            Append (Nocase, "        Err(self.note(lit, true))" & LF);
            Append (Nocase, "    }" & LF);
         end if;
         if HBNF_Grammar.Uses_Switch then
            --  one loop for each grammar; the current one is chosen where the white space is skipped
            Append (Skip_Ws, "        match self.g {" & LF);
            for Gx in 1 .. HBNF_Grammar.Switch_Count loop
               Append (Skip_Ws, "            " & Img (Gx) & " => {" & LF);
               declare
                  W : constant String := HBNF_Grammar.Switch_Ws (Rules, Gx);
               begin
                  if W /= "" then
                     Append (Skip_Ws, "                loop { let n = scan_" & Rust_Snake (W)
                       & "(self.text.as_bytes(), self.pos, self.text.len()); if n == 0 { break; } self.pos += n; }" & LF);
                  end if;
               end;
               Append (Skip_Ws, "            }" & LF);
            end loop;
            Append (Skip_Ws, "            _ => {" & LF);
            declare
               W : constant String := HBNF_Grammar.Switch_Ws (Rules, 0);
            begin
               if W /= "" then
                  Append (Skip_Ws, "                loop { let n = scan_" & Rust_Snake (W)
                    & "(self.text.as_bytes(), self.pos, self.text.len()); if n == 0 { break; } self.pos += n; }" & LF);
               end if;
            end;
            Append (Skip_Ws, "            }" & LF & "        }" & LF);
         elsif Ws_Name = "" then
            Append (Skip_Ws, "");
         else
            Append (Skip_Ws, "        loop {" & LF
              & "            let n = scan_" & Rust_Snake (Ws_Name)
              & "(self.text.as_bytes(), self.pos, self.text.len());" & LF
              & "            if n == 0 { break; }" & LF
              & "            self.pos += n;" & LF
              & "        }" & LF);
         end if;
         declare
            V : HBNF_Template.Context := HBNF_Template.View;
         begin
            HBNF_Template.Put (V, "nocase", To_String (Nocase));
            HBNF_Template.Put (V, "skip_ws", To_String (Skip_Ws));
            HBNF_Template.Put (V, "switch_field",
              (if HBNF_Grammar.Uses_Switch then ", g: usize, ev: Vec<(usize, usize)>" else ""));
            HBNF_Template.Put (V, "switch_methods", Switch_Methods);
            HBNF_Template.Put (V, "text_type", (if Is_Hosted then "Txt<'a>" else "&'a str"));
            HBNF_Template.Put (V, "bit_field",
              (if Is_Hosted then "bit: usize, " else ""));
            HBNF_Template.Put (V, "ctx_field",
              (if Ctx_On then ", cx: [Cx; NCTX], cx_log: Vec<CxEntry>" else "")
              & (if HBNF_Grammar.Uses_Reread then ", rr: Option<(usize, usize, String)>" else "")
              & (if HBNF_Grammar.Uses_Frames then ", fs: Vec<i64>, fb: usize" else "")
              & (if Any_Tree (Rules) then ", td: usize" else ""));
            HBNF_Template.Put (V, "first_char",
              (if Is_Hosted then "bnf_first_char(&b[self.pos..])"
               else "self.text[self.pos..].chars().next().unwrap().to_string()"));
            HBNF_Template.Put (V, "line_text",
              (if Is_Hosted then "bnf_lossy(&b[start..stop])"
               else "&self.text[start..stop]"));
            Append (Res, HBNF_Template.Render_File ("rust_parser", V));
         end;
         if Ctx_On then
            declare
               K : constant Natural := HBNF_Grammar.Context_Count;
            begin
               Append (Res, LF & "// ---- contexts: named sets of names the parser keeps while it reads ----" & LF
                 & "const NCTX: usize = " & Img (K) & ";" & LF);
               for Q in 1 .. K loop
                  Append (Res, "const " & Ctx_Const (HBNF_Grammar.Context_Name (Q))
                    & ": usize = " & Img (Q - 1) & ";" & LF);
               end loop;
               Append (Res,
                 "#[derive(Clone)]" & LF
                 & "struct CxEntry { c: usize, kind: u8, name: String, was: u32, prev_val: Option<String>, new_val: Option<String>, delta: i64, shadow: bool }" & LF
                 & "#[derive(Default)]" & LF
                 & "struct Cx { map: std::collections::HashMap<String, u32>, vals: std::collections::HashMap<String, String>, counts: std::collections::HashMap<String, i64> }" & LF
                 & "impl<'a> P<'a> {" & LF
                 & "    fn cx_mark(&self) -> usize { self.cx_log.len() }" & LF
                 & "    // put every context back to the mark: a branch or rule that gave up leaves nothing bound" & LF
                 & "    fn cx_reset(&mut self, m: &usize) {" & LF
                 & "        while self.cx_log.len() > *m {" & LF
                 & "            let e = self.cx_log.pop().unwrap();" & LF
                 & "            if e.kind == 2 {" & LF
                 & "                match e.prev_val { Some(v) => { self.cx[e.c].vals.insert(e.name.clone(), v); } None => { self.cx[e.c].vals.remove(&e.name); } }" & LF
                 & "                self.cx[e.c].map.insert(e.name, e.was);" & LF
                 & "            } else if e.kind == 3 {" & LF
                 & "                let prev = self.cx[e.c].counts.get(&e.name).copied().unwrap_or(0) - e.delta;" & LF
                 & "                if prev == 0 { self.cx[e.c].counts.remove(&e.name); } else { self.cx[e.c].counts.insert(e.name, prev); }" & LF
                 & "            } else {" & LF
                 & "                self.cx[e.c].map.insert(e.name, e.was);" & LF
                 & "            }" & LF
                 & "        }" & LF
                 & "    }" & LF
                 & "    fn cx_add(&mut self, c: usize, s: &str) {" & LF
                 & "        let was = self.cx[c].map.get(s).copied().unwrap_or(0);" & LF
                 & "        let sh = was > 0;" & LF
                 & "        self.cx_log.push(CxEntry { c, kind: 0, name: s.to_string(), was, prev_val: None, new_val: None, delta: 0, shadow: sh });" & LF
                 & "        self.cx[c].map.insert(s.to_string(), was + 1);" & LF
                 & "        if sh {" & LF
                 & "            for fc in 0..NCTX {" & LF
                 & "                if fc == c { continue; }" & LF
                 & "                if let Some(ov) = self.cx_fact_get(fc, s) {" & LF
                 & "                    let fwas = self.cx[fc].map.get(s).copied().unwrap_or(0);" & LF
                 & "                    self.cx_log.push(CxEntry { c: fc, kind: 2, name: s.to_string(), was: fwas, prev_val: Some(ov), new_val: None, delta: 0, shadow: false });" & LF
                 & "                    self.cx[fc].map.insert(s.to_string(), 0);" & LF
                 & "                    self.cx[fc].vals.remove(s);" & LF
                 & "                }" & LF
                 & "                let cur = self.cx_fact_count(fc, s);" & LF
                 & "                if cur != 0 { self.cx_fact_inc(fc, s, -cur); }" & LF
                 & "            }" & LF
                 & "        }" & LF
                 & "    }" & LF
                 & "    // taking a name out is an entry that says so, so a mark still undoes it (the newest entry of a name wins)" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_del(&mut self, c: usize, s: &str) {" & LF
                 & "        let was = self.cx[c].map.get(s).copied().unwrap_or(0);" & LF
                 & "        self.cx_log.push(CxEntry { c, kind: 1, name: s.to_string(), was, prev_val: None, new_val: None, delta: 0, shadow: false });" & LF
                 & "        self.cx[c].map.insert(s.to_string(), 0);" & LF
                 & "    }" & LF
                 & "    // a fact is an entry of its own context with a value: undone with the match, like an add; the newest entry of a name wins" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_fact_put(&mut self, c: usize, s: &str, v: &str) {" & LF
                 & "        let was = self.cx[c].map.get(s).copied().unwrap_or(0);" & LF
                 & "        let prev = self.cx[c].vals.get(s).cloned();" & LF
                 & "        self.cx_log.push(CxEntry { c, kind: 2, name: s.to_string(), was, prev_val: prev, new_val: Some(v.to_string()), delta: 0, shadow: false });" & LF
                 & "        self.cx[c].map.insert(s.to_string(), was + 1);" & LF
                 & "        self.cx[c].vals.insert(s.to_string(), v.to_string());" & LF
                 & "    }" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_fact_get(&self, c: usize, s: &str) -> Option<String> {" & LF
                 & "        if self.cx_has(c, s) { self.cx[c].vals.get(s).cloned() } else { None }" & LF
                 & "    }" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_fact_inc(&mut self, c: usize, s: &str, d: i64) {" & LF
                 & "        let nv = self.cx_fact_count(c, s) + d;" & LF
                 & "        self.cx_log.push(CxEntry { c, kind: 3, name: s.to_string(), was: 0, prev_val: None, new_val: None, delta: d, shadow: false });" & LF
                 & "        if nv == 0 { self.cx[c].counts.remove(s); } else { self.cx[c].counts.insert(s.to_string(), nv); }" & LF
                 & "    }" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_fact_count(&self, c: usize, s: &str) -> i64 {" & LF
                 & "        self.cx[c].counts.get(s).copied().unwrap_or(0)" & LF
                 & "    }" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_has(&self, c: usize, s: &str) -> bool {" & LF
                 & "        self.cx[c].map.get(s).map_or(false, |n| *n > 0)" & LF
                 & "    }" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_has_any(&self, s: &str) -> bool {" & LF
                 & "        (0..NCTX).any(|fc| self.cx_has(fc, s))" & LF
                 & "    }" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_scope_end(&mut self, m: &usize) {" & LF
                 & "        if self.cx_log.len() <= *m { return; }" & LF
                 & "        let tmp: Vec<CxEntry> = self.cx_log[*m..].to_vec();" & LF
                 & "        self.cx_reset(m);" & LF
                 & "        for k in 0..tmp.len() {" & LF
                 & "            if tmp[k].kind != 2 && tmp[k].kind != 3 { continue; }" & LF
                 & "            let local = (0..k).any(|j| tmp[j].kind == 0 && tmp[j].name == tmp[k].name" & LF
                 & "                && (tmp[j].shadow || !self.cx_has_any(&tmp[k].name)));" & LF
                 & "            if !local {" & LF
                 & "                if tmp[k].kind == 2 {" & LF
                 & "                    if let Some(ref nv) = tmp[k].new_val { self.cx_fact_put(tmp[k].c, &tmp[k].name, nv); }" & LF
                 & "                } else {" & LF
                 & "                    self.cx_fact_inc(tmp[k].c, &tmp[k].name, tmp[k].delta);" & LF
                 & "                }" & LF
                 & "            }" & LF
                 & "        }" & LF
                 & "    }" & LF
                 & "    #[allow(dead_code)]" & LF
                 & "    fn cx_scope_names(&self, c: usize, m: &usize) -> Vec<String> {" & LF
                 & "        let mut out = Vec::new();" & LF
                 & "        for i in *m..self.cx_log.len() {" & LF
                 & "            let e = &self.cx_log[i];" & LF
                 & "            if e.c == c && e.kind == 0 && self.cx_has(c, &e.name) && !out.iter().any(|x| x == &e.name) {" & LF
                 & "                out.push(e.name.clone());" & LF
                 & "            }" & LF
                 & "        }" & LF
                 & "        out" & LF
                 & "    }" & LF
                 & "}" & LF
                 & "" & LF & LF);
               if HBNF_Grammar.Uses_Reread then
                  Append (Res,
                    "" & LF
                    & "// `with tag.params = tag2`: in b, each name of the comma-separated list ps is replaced by the matching argument of the list" & LF
                    & "// as (split at the commas outside brackets and strings, blanks trimmed); both lists may be kept with their outer brackets." & LF
                    & "#[allow(dead_code)]" & LF
                    & "fn bnf_subst(b: &str, ps: &str, as_: &str) -> String {" & LF
                    & "    let mut ps = ps;" & LF
                    & "    let mut as_ = as_;" & LF
                    & "    if ps.len() >= 2 && ps.starts_with('(') && ps.ends_with(')') { ps = &ps[1..ps.len() - 1]; }" & LF
                    & "    if as_.len() >= 2 && as_.starts_with('(') && as_.ends_with(')') { as_ = &as_[1..as_.len() - 1]; }" & LF
                    & "    let pnames: Vec<&str> = ps.split(',').map(|x| x.trim()).filter(|x| !x.is_empty()).collect();" & LF
                    & "    let mut avals: Vec<&str> = Vec::new();" & LF
                    & "    let ab = as_.as_bytes();" & LF
                    & "    let (mut depth, mut q, mut st) = (0i32, 0u8, 0usize);" & LF
                    & "    for i in 0..=ab.len() {" & LF
                    & "        if i < ab.len() {" & LF
                    & "            let c = ab[i];" & LF
                    & "            if q != 0 { if c == q { q = 0; } }" & LF
                    & "            else if c == b'""' || c == b'\'' { q = c; }" & LF
                    & "            else if c == b'(' { depth += 1; }" & LF
                    & "            else if c == b')' { depth -= 1; }" & LF
                    & "        }" & LF
                    & "        if i == ab.len() || (ab[i] == b',' && depth == 0 && q == 0) {" & LF
                    & "            avals.push(as_[st..i].trim());" & LF
                    & "            st = i + 1;" & LF
                    & "        }" & LF
                    & "    }" & LF
                    & "    let bb = b.as_bytes();" & LF
                    & "    let mut out = String::new();" & LF
                    & "    let mut i = 0;" & LF
                    & "    while i < bb.len() {" & LF
                    & "        let c = bb[i];" & LF
                    & "        if c == b'_' || c.is_ascii_alphabetic() {" & LF
                    & "            let mut j = i;" & LF
                    & "            while j < bb.len() && (bb[j] == b'_' || bb[j].is_ascii_alphanumeric()) { j += 1; }" & LF
                    & "            let w = &b[i..j];" & LF
                    & "            match pnames.iter().position(|p| *p == w) {" & LF
                    & "                Some(k) if k < avals.len() => out.push_str(avals[k])," & LF
                    & "                _ => out.push_str(w)," & LF
                    & "            }" & LF
                    & "            i = j;" & LF
                    & "        } else {" & LF
                    & "            let ch = b[i..].chars().next().unwrap();" & LF
                    & "            out.push(ch);" & LF
                    & "            i += ch.len_utf8();" & LF
                    & "        }" & LF
                    & "    }" & LF
                    & "    out" & LF
                    & "}" & LF
                    & "" & LF & LF);
               end if;
            end;
         end if;
         if HBNF_Grammar.Uses_Frames then
            Append (Res, LF & "// ---- frames: the numbers of a rule with parameters worked out while parsing ----" & LF
              & "impl<'a> P<'a> {" & LF
              & "    fn fpush(&mut self, n: usize) -> usize {" & LF
              & "        let ob = self.fb;" & LF
              & "        self.fb = self.fs.len();" & LF
              & "        self.fs.resize(self.fb + n, 0);" & LF
              & "        ob" & LF
              & "    }" & LF
              & "    fn fpop(&mut self, ob: usize) { self.fs.truncate(self.fb); self.fb = ob; }" & LF
              & "}" & LF & LF);
         end if;
      end;
      Append (Res, LF);
      Append (Res, LF);

      for I in 1 .. N loop
         declare
            NM : constant String := To_String (Rules (I).Name);
         begin
            --  A core-type char rule (str/int/word) is read as a scalar in
            --  place, and a building block is inlined into a token's scanner;
            --  neither needs a parse function of its own.
            if not (Is_Char_Rule (Rules, NM)
                    and then (Is_Core_Name (NM)
                              or else not Is_Char_Token (Rules, NM)))
            then
               --  An empty rule's body never reads the parser, so its
               --  parameter is `_p`: rustc rejects an unused one under
               --  `-D unused-variables`, which tests/portable.sh passes.  A
               --  scanner action rule also has an empty pattern but does read `p`, so it
               --  keeps the name.
               declare
                  Param : constant String :=
                    (if Rules (I).Pattern.Is_Empty
                       and then Rules (I).Jet_Code = Null_Unbounded_String
                     then "_p" else "p");
               begin
                  if Param = "p" then
                     --  the rule is on the stack of rules being read while its body runs
                     Append (Res, "fn " & Rule_Fn (Rust_Snake (NM))
                       & "(p: &mut P) -> Result<" & Ret_Type (I)
                       & ", ParseError> {" & LF
                       & "    p.enter(" & Img (I) & ");" & LF
                       & (if Ctx_On then "    let cm = p.cx_mark();" & LF else "")
                       & (if Analyze (Rules, I).Kind = Struct and then Has_Span (Analyze (Rules, I))
                          then "    let save = p.pos;" & LF else "")
                       & "    let r = parse_body_" & Rust_Snake (NM) & "(p);" & LF
                       & "    p.ex.depth -= 1;" & LF
                       & (if Ctx_On then "    if r.is_err() { p.cx_reset(&cm); }" & LF else "")
                       & (if Analyze (Rules, I).Kind = Struct and then Has_Span (Analyze (Rules, I))
                          then "    r.map(|mut v| {" & LF
                            & (if Rules (I).Whitespace /= Null_Unbounded_String
                               then "        let k = p.pos; p.pos = save; p.skip_ws(); v._pos = p.pos; p.pos = k;" & LF
                               else "        v._pos = save;" & LF)
                            & "        v._end = p.pos;" & LF
                            & "        v" & LF & "    })" & LF
                          else "    r" & LF)
                       & "}" & LF & LF);
                     Append (Res, "fn parse_body_" & Rust_Snake (NM)
                       & "(p: &mut P) -> Result<" & Ret_Type (I)
                       & ", ParseError> {");
                  else
                     Append (Res, "fn " & Rule_Fn (Rust_Snake (NM))
                       & "(" & Param & ": &mut P) -> Result<" & Ret_Type (I)
                       & ", ParseError> {");
                  end if;
                  Append (Res, LF);
                  if Emit_Value_Type (Rules (I)) /= "" then
                     Emit_Valued (I, Res);
                  else
                     Emit_Rule_Parser (I, Res);
                  end if;
                  Append (Res, "}");
                  Append (Res, LF);
                  Append (Res, LF);
               end;
            end if;
         end;
      end loop;

      --  The rules an error names, by number (a rule the reader made up for a
      --  group or an option is left out).
      Append (Res, "const RN: [&str; " & Img (N + 1) & "] = [""""," & LF);
      for I in 1 .. N loop
         declare
            NM     : constant String := To_String (Rules (I).Name);
            Cut    : Natural := 0;
            Hidden : Boolean := False;
         begin
            for K in reverse NM'Range loop
               if NM (K) = '_' then
                  Cut := K;
                  exit;
               end if;
            end loop;
            if Cut > NM'First and then Cut < NM'Last
              and then (for all C of NM (Cut + 1 .. NM'Last) => C in '0' .. '9')
              and then Find (Rules, NM (NM'First .. Cut - 1)) /= 0
            then
               Hidden := True;
            end if;
            Append (Res, (if Hidden then """""" else """" & NM & """") & "," & LF);
         end;
      end loop;
      Append (Res, "];" & LF & LF);

      --  The scanners.  A core rule the grammar does not define (`word`,
      --  `int`, `str`, `ws`) is a built-in: hand-written Rust, the same scan
      --  the C backend's scanner actions make.  Any other scanner action is hand-written C, which
      --  this backend cannot run, so it is a stub that matches nothing.
      declare
         procedure Put (Text : String) is
         begin
            Append (Res, Text);
            Append (Res, LF);
         end Put;

         function Is_Jet (Nm : String) return Boolean is
            J : constant Natural := Find (Rules, Nm);
         begin
            return J > 0 and then Rules (J).Jet_Code /= Null_Unbounded_String;
         end Is_Jet;
      begin
         if Is_Jet ("word") and then Has_Rust_Body ("word") then
            --  the grammar gives Rust code for `word`: the scanner is that code
            Put ("fn scan_word(s: &[u8], pos: usize, len: usize) -> usize { jet_word(s, pos, len) }");
            Put ("");
         elsif Is_Jet ("word") or else Find (Rules, "word") = 0 then
            Put ("fn scan_word(s: &[u8], pos: usize, len: usize) -> usize {");
            Put ("    let mut i = pos;");
            Put ("    if i >= len || !(s[i].is_ascii_alphabetic() || s[i] == b'_' || s[i] == b'-') { return 0; }");
            Put ("    i += 1;");
            Put ("    while i < len && is_word_char(s[i]) { i += 1; }");
            Put ("    i - pos");
            Put ("}");
            Put ("");
         end if;
         if Is_Jet ("int") and then Has_Rust_Body ("int") then
            Put ("fn scan_int(s: &[u8], pos: usize, len: usize) -> usize { jet_int(s, pos, len) }");
            Put ("");
         elsif Is_Jet ("int") then
            Put ("fn scan_int(s: &[u8], pos: usize, len: usize) -> usize {");
            Put ("    let mut i = pos;");
            Put ("    if i + 1 < len && s[i] == b'-' && s[i + 1].is_ascii_digit() { i += 1; }");
            Put ("    let start = i;");
            Put ("    while i < len && s[i].is_ascii_digit() { i += 1; }");
            Put ("    if i > start { i - pos } else { 0 }");
            Put ("}");
            Put ("");
         end if;
         if Is_Jet ("str") and then Has_Rust_Body ("str") then
            Put ("fn scan_str(s: &[u8], pos: usize, len: usize) -> usize { jet_str(s, pos, len) }");
            Put ("");
         elsif Is_Jet ("str") then
            Put ("fn scan_str(s: &[u8], pos: usize, len: usize) -> usize {");
            Put ("    if pos >= len || s[pos] != b'""' { return 0; }");
            Put ("    let mut i = pos + 1;");
            Put ("    while i < len && s[i] != b'""' {");
            Put ("        if s[i] == b'\\' && i + 1 < len { i += 1; }");
            Put ("        i += 1;");
            Put ("    }");
            Put ("    if i >= len { return 0; }");
            Put ("    i + 1 - pos");
            Put ("}");
            Put ("");
         end if;
         if Is_Jet ("ws") and then Has_Rust_Body ("ws") then
            Put ("fn scan_ws(s: &[u8], pos: usize, len: usize) -> usize { jet_ws(s, pos, len) }");
            Put ("");
         elsif Is_Jet ("ws") then
            Put ("fn scan_ws(s: &[u8], pos: usize, len: usize) -> usize {");
            Put ("    if pos < len && matches!(s[pos], b' ' | b'\t' | b'\r' | b'\n') { 1 } else { 0 }");
            Put ("}");
            Put ("");
         end if;
         for I in 1 .. N loop
            if Rules (I).Jet_Code /= Null_Unbounded_String
              and then (not Is_Builtin_Jet (To_String (Rules (I).Name))
                        or else Has_Rust_Body (To_String (Rules (I).Name)))
            then
               declare
                  NM   : constant String := To_String (Rules (I).Name);
                  Code : constant String :=
                    HBNF_Grammar.Jet_Body (NM, HBNF_Grammar.Rust_Target);
               begin
                  --  `name = Rust { ... }` is the body.
                  Put ("fn jet_" & Rust_Snake (NM)
                    & "(s: &[u8], pos: usize, len: usize) -> usize {");
                  Put ("    let _ = (s, pos, len);");
                  if Code /= "" then
                     Put (Code);
                  else
                     Put ("    0  // no Rust code: write `" & NM
                       & " = Rust { ... }`");
                  end if;
                  Put ("}");
                  Put ("");
               end;
            end if;
         end loop;

         --  The content of a quoted string: strip the quotes, and drop a
         --  backslash (keeping the character after it) or a backslash-newline.
         Put ("fn str_value(s: &str) -> String {");
         Put ("    let b = s.as_bytes();");
         Put ("    let mut r: Vec<u8> = Vec::new();");
         Put ("    let mut i = 1usize;");
         Put ("    while i + 1 < b.len() {");
         Put ("        if b[i] == b'\\' && i + 2 < b.len() {");
         Put ("            i += 1;");
         Put ("            if b[i] != b'\n' { r.push(b[i]); }");
         Put ("        } else {");
         Put ("            r.push(b[i]);");
         Put ("        }");
         Put ("        i += 1;");
         Put ("    }");
         Put ("    String::from_utf8_lossy(&r).into_owned()");
         Put ("}");
         Put ("");

         --  The words `word` must not match.
         if Keywords.Is_Empty then
            Put ("fn is_keyword(_s: &str) -> bool { false }");
         else
            Append (Res, "fn is_keyword(s: &str) -> bool { matches!(s, ");
            for K in 1 .. Natural (Keywords.Length) loop
               Append (Res, (if K = 1 then "" else " | ") & """"
                 & Rust_Escape (To_String (Keywords (K))) & """");
            end loop;
            Put (") }");
         end if;
         Put ("");
      end;

      --  Character-layer scanners (code-point matching, mirroring the C and Ada
      --  backends): each char-level rule compiles to a scanner over decoded UTF-8
      --  code points, and a phrase rule runs it where it names the rule.
      declare
         Has_Char : constant Boolean :=
           (for some I in 1 .. N =>
              Is_Char_Rule (Rules, To_String (Rules (I).Name))
                and then (Is_Char_Token (Rules, To_String (Rules (I).Name))
                          or else To_String (Rules (I).Name) = Ws_Name
                          or else HBNF_Grammar.Is_Switch_Ws (Rules, To_String (Rules (I).Name))));
      begin
         if Has_Char then
            Append (Res, "fn decode_utf8(s: &[u8], pos: usize, len: usize) -> (usize, u32) {");
            Append (Res, LF);
            Append (Res, "    if pos >= len { return (0, 0); }");
            Append (Res, LF);
            Append (Res, "    let b0 = s[pos] as u32;");
            Append (Res, LF);
            Append (Res, "    if b0 < 0x80 { return (1, b0); }");
            Append (Res, LF);
            Append (Res, "    let (n, mut c) = if b0 & 0xE0 == 0xC0 { (2, b0 & 0x1F) }");
            Append (Res, LF);
            Append (Res, "        else if b0 & 0xF0 == 0xE0 { (3, b0 & 0x0F) }");
            Append (Res, LF);
            Append (Res, "        else if b0 & 0xF8 == 0xF0 { (4, b0 & 0x07) }");
            Append (Res, LF);
            Append (Res, "        else { return (0, 0); };");
            Append (Res, LF);
            Append (Res, "    if pos + n > len { return (0, 0); }");
            Append (Res, LF);
            Append (Res, "    for k in 1..n {");
            Append (Res, LF);
            Append (Res, "        let b = s[pos + k] as u32;");
            Append (Res, LF);
            Append (Res, "        if b & 0xC0 != 0x80 { return (0, 0); }");
            Append (Res, LF);
            Append (Res, "        c = (c << 6) | (b & 0x3F);");
            Append (Res, LF);
            Append (Res, "    }");
            Append (Res, LF);
            Append (Res, "    (n, c)");
            Append (Res, LF);
            Append (Res, "}");
            Append (Res, LF);
            Append (Res, LF);
         end if;

         for I in 1 .. N loop
            if Is_Char_Rule (Rules, To_String (Rules (I).Name))
              and then (Is_Char_Token (Rules, To_String (Rules (I).Name))
                        or else To_String (Rules (I).Name) = Ws_Name
                        or else HBNF_Grammar.Is_Switch_Ws (Rules, To_String (Rules (I).Name)))
            then
               declare
                  NM  : constant String := To_String (Rules (I).Name);
                  DNF : constant Cp_Branch_Atom_Vectors.Vector := (if Is_Dfa_Token (Rules, NM)
                       or else HBNF_Grammar.Except_Operand (NM) /= ""
                    then Cp_Branch_Atom_Vectors.Empty_Vector
                    else Char_DNF (Rules, NM));
               begin
                  if HBNF_Grammar.Except_Operand (NM) /= "" then
Append (Res, "fn scan_" & Rust_Snake (NM)
  & "(s: &[u8], pos: usize, len: usize) -> usize {" & LF);
Append (Res, "    let n = scan_" & Rust_Snake (HBNF_Grammar.Except_Base (NM))
  & "(s, pos, len);" & LF);
Append (Res, "    if n == 0 || scan_" & Rust_Snake (HBNF_Grammar.Except_Operand (NM))
  & "(s, pos, pos + n) == n { return 0; }" & LF);
Append (Res, "    n" & LF & "}" & LF & LF);
elsif Is_Dfa_Token (Rules, NM) then
declare
   D   : HBNF_Lookahead.Dfa_State_Vectors.Vector;
   Ok  : Boolean;
   Why : Unbounded_String;
   Lo, Hi, To, First, Acc : Unbounded_String;
begin
   HBNF_Lookahead.Token_Dfa (Rules, NM, D, Ok, Why);
   HBNF_Lookahead.Dfa_Tables (D, Lo, Hi, To, First, Acc);
   Append (Res, "fn scan_" & Rust_Snake (NM)
     & "(s: &[u8], pos: usize, len: usize) -> usize {" & LF);
   Append (Res, "    const LO: &[u32] = &[" & To_String (Lo) & "];" & LF);
   Append (Res, "    const HI: &[u32] = &[" & To_String (Hi) & "];" & LF);
   Append (Res, "    const TO: &[u16] = &[" & To_String (To) & "];" & LF);
   Append (Res, "    const FIRST: &[u16] = &[" & To_String (First) & "];" & LF);
   Append (Res, "    const ACC: &[u8] = &[" & To_String (Acc) & "];" & LF);
   Append (Res, "    let (mut i, mut best, mut st) = (pos, 0usize, 0usize);" & LF);
   Append (Res, "    loop {" & LF);
   Append (Res, "        if ACC[st] != 0 { best = i - pos; }" & LF);
   Append (Res, "        if i >= len { break; }" & LF);
   Append (Res, "        let (n, c) = decode_utf8(s, i, len);" & LF);
   Append (Res, "        if n == 0 { break; }" & LF);
   Append (Res, "        let mut k = FIRST[st] as usize;" & LF);
   Append (Res, "        let end = FIRST[st + 1] as usize;" & LF);
   Append (Res, "        while k < end && !(c >= LO[k] && c <= HI[k]) { k += 1; }" & LF);
   Append (Res, "        if k == end { break; }" & LF);
   Append (Res, "        st = TO[k] as usize; i += n;" & LF);
   Append (Res, "    }" & LF);
   Append (Res, "    best" & LF & "}" & LF & LF);
end;
else
for H of Look_Helpers (DNF) loop
   if H.Is_Iter then
      Emit_Loop_Fn (H);
   else
      Emit_Look_Fn (H);
   end if;
end loop;
Append (Res, "fn scan_" & Rust_Snake (NM)
                    & "(s: &[u8], pos: usize, len: usize) -> usize {");
                  Append (Res, LF);
                  if Natural (DNF.Length) = 1 then
                     --  One branch: a sequence of code points, decoded in turn,
                     --  ending at most in one repetition.
                     Append (Res, "    let mut off = 0usize;");
                     Append (Res, LF);
                     for A of DNF (1) loop
                        case A.Kind is
                           when Single =>
                              Append (Res, "    { let (n, c) = decode_utf8(s, pos + off, len);"
                                & " if n == 0 || !" & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2)
                                & " { return 0; } off += n; }");
                              Append (Res, LF);
                           when Repeat =>
                              Emit_Repeat (A, "    ", "return 0");
                           when Iter =>
                              Emit_Loop (A, "    ", "return 0");
                           when Look =>
                              Emit_Look (A, "    ", "return 0");
                           when Col_Test =>
                              Emit_Col (A, "    ", "return 0");
                           when Bol =>
                              Emit_Bol ("    ", "return 0");
                           when Eol =>
                              Emit_Eol ("    ", "return 0");
                        end case;
                     end loop;
                     Append (Res, "    off");
                     Append (Res, LF);
                  else
                     --  Alternation: try each branch, keep the longest match.
                     Append (Res, "    let mut best = 0usize;");
                     Append (Res, LF);
                     declare
                        Br : Natural := 0;
                     begin
                        for B of DNF loop
                           Br := Br + 1;
                           --  The branch is a labelled block that its failures
                           --  leave; one that cannot fail (`*x`) has no label, which
                           --  Rust would say is unused.
                           declare
                              Mark : constant Natural := Length (Res);
                              Branch_Text : Unbounded_String;
                           begin
                              Append (Res, "        let mut off = 0usize;");
                              Append (Res, LF);
                              for A of B loop
                                 case A.Kind is
                                    when Single =>
                                       Append (Res, "        let (n, c) = decode_utf8(s, pos + off, len);"
                                         & " if n == 0 || !" & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2)
                                         & " { break 'br" & Img (Br) & "; } off += n;");
                                       Append (Res, LF);
                                    when Repeat =>
                                       Emit_Repeat (A, "        ", "break 'br" & Img (Br));
                                    when Iter =>
                                       Emit_Loop (A, "        ", "break 'br" & Img (Br));
                                    when Look =>
                                       Emit_Look (A, "        ", "break 'br" & Img (Br));
                                    when Col_Test =>
                                       Emit_Col (A, "        ", "break 'br" & Img (Br));
                                    when Bol =>
                                       Emit_Bol ("        ", "break 'br" & Img (Br));
                                    when Eol =>
                                       Emit_Eol ("        ", "break 'br" & Img (Br));
                                 end case;
                              end loop;
                              Append (Res, "        if off > best { best = off; }");
                              Append (Res, LF);
                              Branch_Text := To_Unbounded_String (Slice (Res, Mark + 1, Length (Res)));
                              Delete (Res, Mark + 1, Length (Res));
                              Append (Res, "    "
                                & (if Index (Branch_Text, "break 'br" & Img (Br) & ";") > 0
                                     or else Index (Branch_Text, "break 'br" & Img (Br) & " ") > 0
                                     or else Index (Branch_Text, "break 'br" & Img (Br) & "}") > 0
                                   then "'br" & Img (Br) & ": " else "")
                                & "{");
                              Append (Res, LF);
                              Append (Res, Branch_Text);
                              Append (Res, "    }");
                              Append (Res, LF);
                           end;
                        end loop;
                     end;
                     Append (Res, "    best");
                     Append (Res, LF);
                  end if;
                  Append (Res, "}");
                  Append (Res, LF);
                  Append (Res, LF);
                  end if;
               end;
            end if;
         end loop;

      end;

      return (if HBNF_Grammar.Uses_Switch
              then HBNF_Grammar.Hook_Restores (To_String (Res), "p.pos = ", "p.set_pos(", ");")
              else To_String (Res));
   end Emit_Parser;

   function Emit_Lexer (Rules : HBNF_Grammar.Rule_Vectors.Vector) return String is
      Spans_Forced : constant Boolean := Force_Spans (Rules);
      pragma Unreferenced (Spans_Forced);
      R  : constant HBNF_Grammar.Rule := Rules (1);
      P  : constant HBNF_Grammar.Element_Vectors.Vector := R.Pattern;
      Root_T : constant String :=
        (if Is_Char_Rule (Rules, To_String (R.Name))
         then Rust_Type (To_String (R.Name))
         elsif Natural (P.Length) = 1
           and then (P (1).Min /= 1 or else P (1).Max /= 1)
         then
            (if P (1).Kind = HBNF_Grammar.Name then
               "Vec<" & (if Scalar_Rust_Type (To_String (P (1).Name)) /= "" then
                           Scalar_Rust_Type (To_String (P (1).Name))
                         else Rust_Type (To_String (P (1).Name))) & ">"
             else "Vec<" & Rust_Type (To_String (R.Name)) & "Entry>")
         else Rust_Type (To_String (R.Name)));
      --  parse_text: the whole text through the root rule.
      function Parse_Text_Src return String is
         V : HBNF_Template.Context := HBNF_Template.View;
      begin
         HBNF_Template.Put (V, "root_type", Root_T);
         HBNF_Template.Put (V, "text_param", (if Is_Hosted then "&[u8]" else "&str"));
         HBNF_Template.Put (V, "text_init", (if Is_Hosted then ": Txt(text)" else ""));
         HBNF_Template.Put (V, "bit_init", (if Is_Hosted then "bit: 0, " else ""));
         HBNF_Template.Put (V, "ctx_init", (if Ctx_On then ", cx: Default::default(), cx_log: Vec::new()" else "")
                       & (if HBNF_Grammar.Uses_Reread then ", rr: None" else "")
                       & (if HBNF_Grammar.Uses_Frames
                          then (if HBNF_Grammar.Frame_Size (To_String (Rules (1).Name)) > 0
                                then ", fs: vec![0; " & Img (HBNF_Grammar.Frame_Size (To_String (Rules (1).Name))) & "], fb: 0"
                                else ", fs: Vec::new(), fb: 0")
                          else "")
                       & (if Any_Tree (Rules) then ", td: 0" else ""));
         HBNF_Template.Put (V, "switch_init",
           (if HBNF_Grammar.Uses_Switch then ", g: 0, ev: Vec::new()" else ""));
         HBNF_Template.Put (V, "reset",
           (if Is_Hosted and then Hosted_Acts
            then "    BNF_WARNINGS.with(|w| w.borrow_mut().clear());" & LF else ""));
         HBNF_Template.Put (V, "actions",
           (if not Is_Hosted and then Any_Text_Action (Rules) then
              "    let mut h_ = Hooks { text: p.text, line: 0, errors: Vec::new() };" & LF
              & "    let _ = bnf_act_root(&out, &mut h_);" & LF
              & "    if let Some((l_, m_)) = h_.errors.first() { return Err(ParseError { line: *l_, col: 0, msg: m_.clone() }); }" & LF
            elsif Is_Hosted and then Hosted_Acts then
              "    let mut h_ = Hooks { warnings: Vec::new() };" & LF
              & "    let r_ = bnf_act_root(&out, &mut h_);" & LF
              & "    BNF_WARNINGS.with(|w| *w.borrow_mut() = h_.warnings);" & LF
              & "    if let Err(m) = r_ { return Err(ParseError { line: 0, col: 0, msg: m }); }" & LF
            else ""));
         HBNF_Template.Put (V, "root_fn",
           Rule_Fn (Rust_Snake (To_String (R.Name))));
         --  The root skips whitespace around itself if its file does.
         HBNF_Template.Put (V, "lead_ws",
           (if R.Whitespace /= Null_Unbounded_String
              and then not (not R.Pattern.Is_Empty
                            and then HBNF_Grammar.Is_Blanks_Element (R, R.Pattern.First_Element))
            then "    p.skip_ws();" & LF else ""));
         HBNF_Template.Put (V, "trail_ws",
           (if R.Whitespace /= Null_Unbounded_String
            then "    p.skip_ws();" & LF else ""));
         return HBNF_Template.Render_File ((if HBNF_Grammar.Uses_Reread then "rust_parse_text_rr" else "rust_parse_text"), V);
      end Parse_Text_Src;

      Lexer  : constant String := Parse_Text_Src;
   begin
      if Epilogue ("Rust") = "" then
         return Lexer & To_String (Hosted_Code);
      else
         return Lexer & To_String (Hosted_Code) & LF & Epilogue ("Rust");
      end if;
   end Emit_Lexer;

end HBNF_Rust;
