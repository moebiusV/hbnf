pragma Ada_2022;

with Ada.Characters.Handling;
with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with HBNF_IR;
with HBNF_Lang;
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
               --  Rust has no type of 7 or 18 bits: the next wider one, and the parser checks the range
               declare
                  W : constant String := Positive'Image (HBNF_Grammar.Std_Width (HBNF_Grammar.Int_Bits (Name)));
               begin
                  return (if P = 'u' then "u" else "i") & W (W'First + 1 .. W'Last);
               end;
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

   --  The user's choices that change what is written, from the `(options ...)` of the program (HBNF_IR.Option): --writer, --ast, --spans,
   --  --parents.  A text action needs the spans as if --spans were given (Force_Spans).
   Spans_Forced_By_Action : Boolean := False;
   function Writer_On return Boolean is (HBNF_IR.Option ("writer"));
   function Ast_On return Boolean is (HBNF_IR.Option ("ast"));
   function Spans_On return Boolean is (HBNF_IR.Option ("spans") or else Spans_Forced_By_Action);
   function Parents_On return Boolean is (HBNF_IR.Option ("parents"));
   Bref_Seq     : Natural := 0;       --  numbers the sequences that have `as` / `$K`
   Hosted_Types : U;
   Hosted_Code  : U;
   Hosted_Walks : U;                --  the bit rules with a walk_<rule>, space-separated
   Hosted_Acts  : Boolean := False; --  some %action to run after the text is read
   Is_Hosted    : Boolean := False;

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

   --  True when some rule has a `->> template` (the tree rewrite): the parser then keeps a depth counter, `td`,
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
      use type HBNF_IR.Node_Access;
      Frame : constant HBNF_IR.Node_Access := HBNF_IR.Frame_Call (Owner, Name, Arguments);
      Args  : Unbounded_String;
      Set   : Unbounded_String;
      N     : Natural := 0;
   begin
      if Frame = null then
         return Call;
      end if;
      for Arg of Frame.Kids loop
         Append (Args, "let a" & Img (N) & "_: i64 = ");
         for Part of Arg.Kids loop
            Append (Args, (if HBNF_IR.Op (Part) = "var" then "p.fs[p.fb + " & HBNF_IR.Text (Part, 1) & "]"
                           else HBNF_IR.Text (Part, 1)));
         end loop;
         Append (Args, "; ");
         Append (Set, " p.fs[p.fb + " & Img (N) & "] = a" & Img (N) & "_;");
         N := N + 1;
      end loop;
      return "{ " & To_String (Args) & "let ob_ = p.fpush(" & HBNF_IR.Text (Frame, 1) & ");"
        & To_String (Set) & " let r_ = " & Call & "; p.fpop(ob_); r_ }";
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
      declare
         use type HBNF_IR.Node_Access;
         Sw : constant HBNF_IR.Node_Access := HBNF_IR.Switched (Rules, Rule);
      begin
         if Sw /= null then
            for I in 0 .. Natural (Sw.Atoms.Length) / 2 - 1 loop
               Res := To_Unbounded_String
                 ("(if p.g == " & HBNF_IR.Text (Sw, 2 * I + 1) & " { " & Scan_Fn (HBNF_IR.Text (Sw, 2 * I + 2))
                  & " } else { " & To_String (Res) & " })");
            end loop;
         end if;
      end;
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
      for N of HBNF_IR.Union_Refs (Els) loop
         declare
            R : constant String := Resolve_Type (Rules, To_String (N));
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
         Has_Alt := True;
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
      --  a rule with a `->` yields text: always a struct, never an alias, a list or an enum, so that it has the member `str`
      if (for some E of P => E.Kind = Block and then E.Op = B_Yield) then
         if Emit_Value_Type (R) /= "" then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has a `->`, which is not built for a rule with a value of its own "
              & "(`::`, %emit)";
         end if;
         declare
            Members : Member_Vectors.Vector;
            Lits    : String_Vectors.Vector;
            Has_Alt : Boolean := False;
         begin
            HBNF_IR.Collect_Fields (Rules, Idx, P, Members, Lits, Has_Alt);
            return (Kind => Struct, Members => Members);
         end;
      end if;
      if Emit_Value_Type (R) /= "" then
         --  a rule that makes a value (`name :: Type = ...`, or holds an `%emit`) has no node: its type is the value's
         return (Kind        => Scalar,
                 Inline_Type => To_Unbounded_String (Emit_Value_Type (R)));
      end if;
      declare
         Ty : constant HBNF_IR.Node_Access := HBNF_IR.Scalar_Type (Rules, Idx);
      begin
         if HBNF_IR."/=" (Ty, null) then
            if HBNF_IR.Op (Ty) = "ref" then
               return (Kind => Scalar,
                       Inline_Type => To_Unbounded_String (Rust_Type_Of (Rules, HBNF_IR.Text (Ty, 1))));
            else
               return (Kind        => Scalar,
                       Inline_Type => To_Unbounded_String ("String"));
            end if;
         end if;
      end;
      if Natural (P.Length) = 1 then
         declare
            E : constant Element_Access := P (1);
            L : constant HBNF_IR.Node_Access := HBNF_IR.List_Type (Rules, Idx);
         begin
            --  Repetition => a list.
            if HBNF_IR."/=" (L, null) then
               if HBNF_IR.Item_Op (L) = "ref" then
                  return (Kind        => List,
                          Elem_Name    => E.Name,
                          Elem_Members => Member_Vectors.Empty_Vector);
               elsif HBNF_IR.Item_Op (L) = "struct" then
                  declare
                     Members : Member_Vectors.Vector;
                     Lits    : String_Vectors.Vector;
                     Has_Alt : Boolean := False;
                  begin
                     HBNF_IR.Collect_Fields (Rules, Idx, E.Items, Members, Lits, Has_Alt);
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
            if E.Kind = Group then
               declare
                  Members : Member_Vectors.Vector;
                  Lits    : String_Vectors.Vector;
                  Has_Alt : Boolean := False;
               begin
                  HBNF_IR.Collect_Fields (Rules, Idx, E.Items, Members, Lits, Has_Alt);
                  return (Kind => Struct, Members => Members);
               end;
            end if;
         end;
      end if;

      declare
         Members : Member_Vectors.Vector;
         Lits    : String_Vectors.Vector;
         Has_Alt : Boolean := False;
      begin
         HBNF_IR.Collect_Fields (Rules, Idx, P, Members, Lits, Has_Alt);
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
         for I in 1 .. N loop
            if Infos (I).Kind = Struct then
               declare
                  Info : constant Rule_Info := Infos (I);
               begin
                  for M of Info.Members loop
                     if not M.Is_List and then Resolve (M.Name) > 0
                       and then M.Partial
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
         Spans_Forced_By_Action := True;
      end if;
      return Spans_On;
   end Force_Spans;

   --  Whether there are %actions to walk the tree for after the read.
   function Walks_Actions (Rules : Rule_Vectors.Vector) return Boolean is
     ((Is_Hosted and then Hosted_Acts) or else (not Is_Hosted and then Any_Text_Action (Rules)));

   --  The type the root's parse gives.
   function Root_Type (Rules : Rule_Vectors.Vector) return String is
      R : constant Rule := Rules (1);
      P : constant Element_Vectors.Vector := R.Pattern;
   begin
      if Is_Char_Rule (Rules, To_String (R.Name)) then
         return Rust_Type (To_String (R.Name));
      elsif Natural (P.Length) = 1 and then (P (1).Min /= 1 or else P (1).Max /= 1) then
         if P (1).Kind /= Name then
            return "Vec<" & Rust_Type (To_String (R.Name)) & "Entry>";
         end if;
         return "Vec<" & (if Scalar_Rust_Type (To_String (P (1).Name)) /= "" then Scalar_Rust_Type (To_String (P (1).Name))
                          else Rust_Type (To_String (P (1).Name))) & ">";
      end if;
      return Rust_Type (To_String (R.Name));
   end Root_Type;

   --  What languages/rust needs for --writer and cannot tell from the types: of each name a pattern holds, the type of its value,
   --  whether it is a character rule or a wire rule; which rules have a scanner of their own; and then every rule's pattern.
   procedure Writer_Facts (Program : HBNF_IR.Node_Access; Rules : Rule_Vectors.Vector) is
      Names : String_Vectors.Vector;

      function Fact (Op, Name : String) return HBNF_IR.Node_Access is
         F : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
      begin
         HBNF_IR.Sym (F, Name);
         HBNF_IR.Add (Program, F);
         return F;
      end Fact;

      procedure Gather (Els : Element_Vectors.Vector) is
      begin
         for E of Els loop
            if E.Kind = Group then
               Gather (E.Items);
            elsif E.Kind = Name and then (for all N of Names => N /= E.Name) then
               Names.Append (E.Name);
            end if;
         end loop;
      end Gather;
   begin
      for R of Rules loop
         Gather (R.Pattern);
         if R.Jet_Code /= Null_Unbounded_String then
            declare
               Unused : constant HBNF_IR.Node_Access := Fact ("jet", To_String (R.Name));
            begin
               null;
            end;
         end if;
      end loop;
      for U of Names loop
         declare
            Name : constant String := To_String (U);
            T    : constant String := Value_Type (Rules, Name);
         begin
            if T /= "" then
               HBNF_IR.Str (Fact ("vtype", Name), T);
            end if;
            if Is_Char_Rule (Rules, Name) then
               HBNF_IR.Sym (Fact ("charrule", Name), "yes");
            end if;
            if Find (Rules, Name) = 0 and then Scalar_Rust_Type (Name) = "" and then HBNF_Grammar.Is_Wire_Rule (Name) then
               HBNF_IR.Sym (Fact ("wire", Name), "yes");
            end if;
         end;
      end loop;
      if HBNF_Grammar.Statements then
         declare
            Unused : constant HBNF_IR.Node_Access := Fact ("statements", "yes");
         begin
            null;
         end;
      end if;
      HBNF_IR.Add (Program, HBNF_IR.Patterns (Rules));
   end Writer_Facts;

   --  What languages/rust cannot tell from the types for --ast, ahead of `(walk-ast root)`: the name a member has in a dump,
   --  the type of its value, whether it is text, the literals of an enum and the names of a rule's alternatives (strings, each
   --  as a Rust literal).
   procedure Ast_Facts (Program : HBNF_IR.Node_Access; Rules : Rule_Vectors.Vector; Infos : Info_Vectors.Vector) is
      function Q (S : String) return String is ("""" & Rust_Escape (S) & """");

      function Fact (Op, Name : String) return HBNF_IR.Node_Access is
         F : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
      begin
         HBNF_IR.Sym (F, Name);
         HBNF_IR.Add (Program, F);
         return F;
      end Fact;

      Done : String_Vectors.Vector;

      procedure Member (Name : String) is
      begin
         if (for some D of Done => To_String (D) = Name) then
            return;
         end if;
         Done.Append (To_Unbounded_String (Name));
         HBNF_IR.Str (Fact ("label", Name), Q (Member_Label (Name)));
         declare
            T : constant String := Value_Type (Rules, Name);
         begin
            if T /= "" then
               HBNF_IR.Str (Fact ("prim", Name), T);
            end if;
         end;
         if Resolve_Type (Rules, Name) = "String" then
            declare
               Unused : constant HBNF_IR.Node_Access := Fact ("text-name", Name);
               pragma Unreferenced (Unused);
            begin
               null;
            end;
         end if;
      end Member;
   begin
      for I in 1 .. Natural (Rules.Length) loop
         declare
            R    : constant Rule := Rules (I);
            Info : constant Rule_Info := Infos (I);
            Name : constant String := To_String (R.Name);
         begin
            case Info.Kind is
               when Struct =>
                  for M of Info.Members loop
                     Member (To_String (M.Name));
                  end loop;
               when List =>
                  for M of Info.Elem_Members loop
                     Member (To_String (M.Name));
                  end loop;
                  if Info.Elem_Name /= Null_Unbounded_String then
                     Member (To_String (Info.Elem_Name));
                  end if;
               when Enum =>
                  declare
                     F : constant HBNF_IR.Node_Access := Fact ("lits", Name);
                  begin
                     for L of Info.Literals loop
                        HBNF_IR.Str (F, Q (To_String (L)));
                     end loop;
                  end;
               when Scalar =>
                  null;
            end case;
            --  a left-recursive entry records no alternative that a dump could name
            if Struct_Alt (R, Info) or else (Entry_Alt (R, Info) and then R.Left_Bases = 0) then
               declare
                  Els : constant Element_Vectors.Vector := (if Info.Kind = Struct then R.Pattern else R.Pattern (1).Items);
                  F   : constant HBNF_IR.Node_Access := Fact ("altnames", Name);
                  Nb  : Natural := 1;
               begin
                  for X of Els loop
                     if X.Kind = Alt then
                        Nb := Nb + 1;
                     end if;
                  end loop;
                  for B in 1 .. Nb loop
                     HBNF_IR.Str (F, Q (Alt_Label (Els, B)));
                  end loop;
               end;
            end if;
         end;
      end loop;
      declare
         Unused : constant HBNF_IR.Node_Access := Fact ("walk-ast", To_String (Rules (1).Name));
         pragma Unreferenced (Unused);
      begin
         null;
      end;
   end Ast_Facts;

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

         --  written by the language (languages/rust); empty for an alias of a type by its own name, which is left out (a
         --  self-alias `type String = String` would shadow std)
         if Info.Kind /= List then    --  a list: Emit_List
            declare
               Text : constant String := HBNF_Lang.Text (To_String (R.Name));
            begin
               if Text /= "" then
                  Append (Buf, Text);
                  Append (Buf, LF);
               end if;
            end;
         end if;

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

         Append (Buf, HBNF_Lang.Text (To_String (R.Name)));    --  languages/rust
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
         Append (Buf, HBNF_Lang.Text ("*walk"));    --  the visit and fold functions: languages/rust

         --  The %actions, run after the whole text has been read: bnf_act_<rule> walks a node, children first, and calls the
         --  walk_<bit rule> of each bit rule it holds.  Written by languages/rust.
         if Walks_Actions (Rules) and then not Is_Hosted then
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
         end if;
         if Walks_Actions (Rules) then
            Append (Buf, HBNF_Lang.Text ("*acts"));
         end if;
      end Emit_Walk;


      --  The tree as nodes (--ast): `Node` is any struct or list element of the
      --  tree, `node_walk` visits them (enter, leave, skip, stop), `node_kids`
      --  lists a node's members, and `node_dump` writes the S-expression C's
      --  node_dump writes, so a tree dumps the same in every language.  Plain
      --  Rust over the types above; the walker knows nothing of the grammar.

      Res : U;
   begin
      for I in 1 .. N loop
         Infos.Append (Analyze (Rules, I));
      end loop;
      --  The declarations of the types are written by the language (languages/rust), all in one run, here so that a caller of the
      --  library has them too.  It is given the types, and ahead of them what the parser code below must agree with and so is
      --  decided here: the fields that break a cycle, and the type of a rule that the types do not tell (a value, a union of
      --  one type).
      declare
         Program : constant HBNF_IR.Node_Access := HBNF_IR.Make ("types");

         function Fact (Op : String) return HBNF_IR.Node_Access is
            F : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
         begin
            HBNF_IR.Add (Program, F);
            return F;
         end Fact;

         --  The type of rule I as the program has it, or null.
         function Body_Of (I : Positive) return HBNF_IR.Node_Access is
            use type HBNF_IR.Node_Access;
            T : HBNF_IR.Node_Access := HBNF_IR.Enum_Type (Rules, I);
         begin
            if T = null then
               T := HBNF_IR.Scalar_Type (Rules, I);
            end if;
            if T = null then
               T := HBNF_IR.Struct_Type (Rules, I);
            end if;
            if T = null then
               T := HBNF_IR.List_Type (Rules, I);
            end if;
            if T = null then
               T := HBNF_IR.Union_Type (Rules, I);
            end if;
            return T;
         end Body_Of;
      begin
         declare
            F : constant HBNF_IR.Node_Access := Fact ("flags");
         begin
            if Spans_On then
               HBNF_IR.Sym (F, "spans");
            end if;
            if Writer_On or else Ast_On then
               HBNF_IR.Sym (F, "alt");
            end if;
            if Parents_On then
               HBNF_IR.Sym (F, "parents");
            end if;
         end;
         HBNF_IR.Str (Fact ("prefix"), HBNF_Grammar.Dialect_Prefix);
         for E of Backs loop
            if E.Member /= Null_Unbounded_String then
               declare
                  F : constant HBNF_IR.Node_Access := Fact ("boxed");
               begin
                  HBNF_IR.Sym (F, To_String (Rules (E.Owner).Name));
                  HBNF_IR.Sym (F, To_String (E.Member));
                  HBNF_IR.Sym (F, To_String (Rules (E.Target).Name));
               end;
            end if;
         end loop;
         for I in 1 .. N loop
            declare
               use type HBNF_IR.Node_Access;
               Name : constant String := To_String (Rules (I).Name);
            begin
               if HBNF_Grammar.Is_Hidden (Name) then
                  HBNF_IR.Sym (Fact ("hidden"), Name);
               end if;
               if Infos (I).Kind = Scalar
                 and then (Emit_Value_Type (Rules (I)) /= "" or else HBNF_IR.Union_Type (Rules, I) /= null)
               then
                  declare
                     F : constant HBNF_IR.Node_Access := Fact ("inline");
                  begin
                     HBNF_IR.Sym (F, Name);
                     HBNF_IR.Str (F, To_String (Infos (I).Inline_Type));
                  end;
               end if;
            end;
         end loop;
         --  the scalar rules that are one name, for what goes through them: the walk of the actions and --ast
         if Walks_Actions (Rules) or else Ast_On then
            for I in 1 .. N loop
               declare
                  P : constant Element_Vectors.Vector := Rules (I).Pattern;
               begin
                  if Infos (I).Kind = Scalar and then Natural (P.Length) = 1 and then P (1).Kind = Name
                    and then P (1).Min = 1 and then P (1).Max = 1
                  then
                     declare
                        F : constant HBNF_IR.Node_Access := Fact ("chain");
                     begin
                        HBNF_IR.Sym (F, To_String (Rules (I).Name));
                        HBNF_IR.Sym (F, To_String (P (1).Name));
                     end;
                  end if;
               end;
            end loop;
         end if;
         --  for the walk of the actions: the bit rules that have a walk_<rule> and the code
         if Walks_Actions (Rules) then
            declare
               W     : constant String := To_String (Hosted_Walks);
               First : Natural := W'First;
            begin
               for I in W'Range loop
                  if W (I) = ' ' then
                     if I > First and then Find (Rules, W (First .. I - 1)) = 0 then
                        HBNF_IR.Sym (Fact ("walked"), W (First .. I - 1));
                     end if;
                     First := I + 1;
                  end if;
               end loop;
            end;
            for I in 1 .. N loop
               if Rules (I).Action_Code /= Null_Unbounded_String and then not Is_Hosted then
                  declare
                     F : constant HBNF_IR.Node_Access := Fact ("action");
                  begin
                     HBNF_IR.Sym (F, To_String (Rules (I).Name));
                     HBNF_IR.Str (F, To_String (Rules (I).Action_Code));
                  end;
               end if;
            end loop;
         end if;
         for I in 1 .. N loop
            declare
               use type HBNF_IR.Node_Access;
               T    : constant HBNF_IR.Node_Access := HBNF_IR.Make ("type");
               Kind : constant HBNF_IR.Node_Access := Body_Of (I);
            begin
               HBNF_IR.Sym (T, To_String (Rules (I).Name));
               if Kind /= null then
                  HBNF_IR.Add (T, Kind);
               end if;
               HBNF_IR.Add (Program, T);
            end;
         end loop;
         HBNF_IR.Sym (Fact ("walk"), "all");    --  after the types: the visit and fold functions
         if Walks_Actions (Rules) then
            declare
               F : constant HBNF_IR.Node_Access := Fact ("walk-acts");
            begin
               HBNF_IR.Sym (F, (if Is_Hosted then "hosted" else "own"));
               HBNF_IR.Str (F, Root_Type (Rules));
               HBNF_IR.Sym (F, To_String (Rules (1).Name));
            end;
         end if;
         if Writer_On then
            Writer_Facts (Program, Rules);
         end if;
         if Ast_On then
            Ast_Facts (Program, Rules, Infos);
         end if;
         HBNF_Lang.Run ("rust", Rules, Program);
      end;

      Append (Res, "// generated by hbnf -- do not edit");
      Append (Res, LF);
      --  what generated code does that a hand would not (a variable a grammar never reads, an island's `g__name`); a user's own
      --  build may ask for -D warnings, and the tests do
      Append (Res, "#![allow(non_camel_case_types, dead_code, non_snake_case, unused_variables, unused_assignments,");
      Append (Res, LF);
      Append (Res, "         unused_mut, unused_parens, unreachable_code)]");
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
         Append (Res, HBNF_Lang.Text ("*writer"));    --  languages/rust
      end if;
      if Ast_On then
         Append (Res, HBNF_Lang.Text ("*ast"));    --  languages/rust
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

      --  The text a language wrote: a mark opens a numbered run of steps and another ends it, one writes the number of the run
      --  around it; the same for a `%scope`'s number; and one stands for a line break in the grammar's own code.
      function Numbered (Text : String) return String is
         Res  : U;
         Runs, Open : String_Vectors.Vector;   --  the runs and the scopes not yet ended, the last one ended first
      begin
         for C of Text loop
            if C = ASCII.ENQ then
               Bref_Seq := Bref_Seq + 1;
               Runs.Append (To_Unbounded_String (Img (Bref_Seq)));
            elsif C = ASCII.DC1 then
               Runs.Delete_Last;
            elsif C = ASCII.EOT then
               Append (Res, To_String (Runs.Last_Element));
            elsif C = ASCII.ACK then
               Scope_Seq := Scope_Seq + 1;
               Open.Append (To_Unbounded_String (Img (Scope_Seq)));
               Append (Res, Img (Scope_Seq));
            elsif C = ASCII.BEL then
               Append (Res, To_String (Open.Last_Element));
               Open.Delete_Last;
            elsif C = ASCII.DC2 then
               Append (Res, To_String (Open.Last_Element));
            elsif C = ASCII.DLE then
               Append (Res, LF);
            else
               Append (Res, C);
            end if;
         end loop;
         return To_String (Res);
      end Numbered;

      function Lit_Fn_Of (X : HBNF_IR.Node_Access) return String is
        ((if HBNF_IR.Has (X, "word") then "p.expect_word" else "p.expect_lit")
         & (if HBNF_IR.Has (X, "nocase") then "_nocase" else "")
         & (if not HBNF_IR.Has (X, "word") and then HBNF_IR.Has (X, "boundary") then "_b" else ""));

      --  A text of the grammar's own (code, a condition) on one line for the language, which indents at line breaks.
      function One_Line (Text : String) return String is
         Res : String := Text;
      begin
         for C of Res loop
            if C = ASCII.LF then
               C := ASCII.DLE;
            end if;
         end loop;
         return Res;
      end One_Line;

      --  A node with up to six strings.
      function Node_With (Op : String; A, B, C, D, E, F : String := ASCII.NUL & "") return HBNF_IR.Node_Access is
         N : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
      begin
         for S of String_Vectors.Vector'([To_Unbounded_String (A), To_Unbounded_String (B), To_Unbounded_String (C),
                                          To_Unbounded_String (D), To_Unbounded_String (E), To_Unbounded_String (F)]) loop
            exit when To_String (S) = ASCII.NUL & "";
            HBNF_IR.Str (N, To_String (S));
         end loop;
         return N;
      end Node_With;

      function Flag_Node (Op : String; On : Boolean) return HBNF_IR.Node_Access is
         N : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
      begin
         HBNF_IR.Sym (N, (if On then "yes" else "no"));
         return N;
      end Flag_Node;

      --  One reference (the IR's `scan` or `call` step), from the rule Idx.  Dst: what takes the fields.  languages/rust/ir.hbnf
      --  makes the Rust.
      function Name_Step (Idx : Positive; Step : HBNF_IR.Node_Access; Dst : String) return HBNF_IR.Node_Access is
         N : constant HBNF_IR.Node_Access := HBNF_IR.Make ("rref");
      begin
         HBNF_IR.Sym (N, To_String (Rules (Idx).Name));
         HBNF_IR.Str (N, Dst);
         HBNF_IR.Add (N, Step);
         return N;
      end Name_Step;

      --  `!x` / `&x`: the alternatives looked at, each the things it reads, and what a failure calls them.
      function Look_Step (Idx : Positive; Look : HBNF_IR.Node_Access; Skips : Boolean) return HBNF_IR.Node_Access is
         NM    : constant String := To_String (Rules (Idx).Name);
         V     : constant HBNF_IR.Node_Access := HBNF_IR.Make (if HBNF_IR.Op (Look) = "not" then "qnot" else "qahead");
         Desc  : Unbounded_String;
         First : Boolean := True;
      begin
         HBNF_IR.Add (V, HBNF_IR.Make (if Skips then "qover" else "qhere"));
         for Alt of Look.Kids loop
            declare
               A    : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qlalt");
               Read : Boolean := False;   --  the alternative reads something: it opens a block
            begin
               if not First then
                  Append (Desc, " or ");
               end if;
               First := False;
               for X of Alt.Kids loop
                  if HBNF_IR.Op (X) = "skip" then
                     HBNF_IR.Add (A, HBNF_IR.Make ("qlskip"));
                  else
                     if not Read then
                        HBNF_IR.Add (A, HBNF_IR.Make ("qlopen"));
                        Read := True;
                     end if;
                     if HBNF_IR.Op (X) = "lit" then
                        Append (Desc, "`" & HBNF_IR.Text (X, 1) & "`");
                        HBNF_IR.Add (A, Node_With ("qllit", Lit_Fn_Of (X), Rust_Escape (HBNF_IR.Text (X, 1))));
                     else
                        declare
                           Name : constant String := HBNF_IR.Text (X, 1);
                           Scanned : constant Boolean := HBNF_IR.Op (X) = "scan" or else Is_Char_Rule (Rules, Name);
                        begin
                           Append (Desc, Name);
                           if Scanned then
                              declare
                                 C : constant HBNF_IR.Node_Access := HBNF_IR.Make ("rlscan");
                              begin
                                 HBNF_IR.Add (C, X);
                                 HBNF_IR.Add (A, C);
                              end;
                           elsif Find (Rules, Name) = 0 then
                              raise Parse_Error with
                                "a lookahead (`!` or `&`) looks at a literal, a rule or "
                                & "alternatives of those, and `" & Name & "` is not defined";
                           else
                              --  a phrase rule: parsed and thrown away
                              HBNF_IR.Add (A, Node_With ((if Ctx_On then "qlctx" else "qlcall"),
                                Rule_Call_Named (NM, Name, HBNF_IR.Quoted_Text (X), Rule_Fn (Rust_Snake (Name)) & "(p)")));
                           end if;
                        end;
                     end if;
                  end if;
               end loop;
               if Read then
                  HBNF_IR.Add (A, HBNF_IR.Make ("qlclose"));
               end if;
               HBNF_IR.Add (V, A);
            end;
         end loop;
         HBNF_IR.Add (V, Node_With ("qlend", Rust_Escape (To_String (Desc))));
         return V;
      end Look_Step;

      --  `$K`, the IR's `same`: the text kept as Tag again, here, after the front text Pre if there is one (Word: as one word).  Cp
      --  and Cl are where the kept text began and how long it is.
      function Same_Step (Cp, Cl, Tag, Pre : String; Word, No_Case : Boolean) return HBNF_IR.Node_Access is
         NC : constant String := (if No_Case then "i" else "");
      begin
         if Pre = "" then
            return Node_With ("qsame" & NC, Cp, Cl, Rust_Escape (Tag));
         end if;
         return Node_With ((if Word then "qword" else "qfront") & NC, Cp, Cl, Rust_Escape (Tag), Rust_Escape (Pre));
      end Same_Step;

      function Tag_Var (Pfx : String; Tag : String) return String is (Pfx & "_" & Rust_Snake (Tag) & "_" & ASCII.EOT);
      function Tag_Slice (Tag : String) return String is
        ("&full_[" & Tag_Var ("cp", Tag) & " .. " & Tag_Var ("cp", Tag) & " + " & Tag_Var ("cl", Tag) & "]");

      --  What a nested rewrite records: the string made, over what was matched from At_Start.
      function Keep_Rewrite (At_Start : String; Skips : Boolean) return String is
        ("{ let k_ = p.pos; p.pos = " & At_Start & ";" & (if Skips then " p.skip_ws();" else "")
         & " let st_ = p.pos; p.pos = k_; p.cx_rw_put(st_, k_ - st_, &sb_); } ");

      --  `(tree ...)` and `(yield ...)`.  Kept: the tags the same sequence keeps with `as`; Keep: what a nested rewrite
      --  records, "" where none nest.  `->>` makes the tree the rule would have made of the text; `->` makes the text the
      --  member `str` of the node, the other members cleared (bytes above 127 stay as they are in the literals).
      function Template_Node
        (Step : HBNF_IR.Node_Access; Idx : Positive; Kept : String_Vectors.Vector; Dst, Keep : String) return HBNF_IR.Node_Access
      is
         RN    : constant String := To_String (Rules (Idx).Name);
         Tree  : constant Boolean := HBNF_IR.Op (Step) = "tree";
         Arrow : constant String := (if Tree then "->>" else "->");
         Nests : constant Boolean := Keep /= "";
         Parts : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qparts");
         Resets : U;

         function Lit (S : String) return String is
            R : U;
         begin
            if Tree then
               return Rust_Escape (S);
            end if;
            for C of S loop
               if Character'Pos (C) > 127 then
                  Append (R, C);
               else
                  Append (R, Rust_Escape ([1 => C]));
               end if;
            end loop;
            return To_String (R);
         end Lit;

         procedure Need (Tag : String) is
         begin
            if not (for some K of Kept => To_String (K) = Tag) then
               raise HBNF_Grammar.Parse_Error with
                 "rule `" & RN & "` has a `" & Arrow & "` whose tag `" & Tag & "` is not kept by an `as` at the top level of "
                 & "the same sequence (not inside a group, and not in a part shared with another alternative): the Rust "
                 & "backend cannot read it here";
            end if;
         end Need;
      begin
         if Dst /= "r." or else Is_Hosted or else (Tree and then Length (HBNF_Grammar.Frame_Of (RN).Slots) > 0) then
            raise HBNF_Grammar.Parse_Error with
              (if Tree then "rule `" & RN & "` has a `->>` and its node is not a struct the Rust backend can rewrite: `->>` is "
                 & "not built here for a list entry, a hosted parser or a rule with numeric parameters"
               else "rule `" & RN & "` has a `->` and its node is not a struct the Rust backend can give a text: `->` is not "
                 & "built here for a list entry or a hosted parser");
         end if;
         for N of Step.Kids loop
            declare
               Kind : constant String := HBNF_IR.Op (N);
               W    : constant String := HBNF_IR.Text (N, 1);
               Own  : constant Boolean := not Tree and then HBNF_IR.Has (N, "own-line");
               Line : constant Boolean := not HBNF_IR.Has (N, "no-newline");
               Ind  : constant String := (if Own then HBNF_IR.Text (N, 4) else "");
               V    : HBNF_IR.Node_Access;
            begin
               if Kind = "text" then
                  HBNF_IR.Add (Parts, Node_With ("qpush", Lit (W)));
               elsif Kind = "param" and then not Tree then
                  if Own then
                     HBNF_IR.Add (Parts, Node_With ("qpush", Lit (Ind)));
                  end if;
                  V := HBNF_IR.Make ("qpushnum");
                  HBNF_IR.Sym (V, HBNF_IR.Text (N, 2));
                  HBNF_IR.Add (Parts, V);
                  if Own and then Line then
                     HBNF_IR.Add (Parts, Node_With ("qpush", Lit ([1 => ASCII.LF])));
                  end if;
               else
                  Need (if Kind = "tag" then W else W & "." & HBNF_IR.Text (N, 2));
                  if Own and then Nests then
                     HBNF_IR.Add (Parts, Node_With ("qpushslice", "&p.cx_rw_ind(" & Tag_Var ("cp", W) & ", " & Tag_Var ("cl", W)
                       & ", """ & Lit (Ind) & """, " & (if Line then "true" else "false") & ")"));
                  elsif Own then
                     V := HBNF_IR.Make ("qpushind");
                     HBNF_IR.Str (V, Tag_Var ("cp", W));
                     HBNF_IR.Str (V, Tag_Var ("cl", W));
                     HBNF_IR.Str (V, Lit (Ind));
                     HBNF_IR.Sym (V, (if Line then "true" else "false"));
                     HBNF_IR.Add (Parts, V);
                  elsif Nests then
                     HBNF_IR.Add (Parts, Node_With ("qpushslice", "&p.cx_rw(" & Tag_Var ("cp", W) & ", " & Tag_Var ("cl", W) & ")"));
                  else
                     HBNF_IR.Add (Parts, Node_With ("qpushcap", Tag_Var ("cp", W), Tag_Var ("cl", W)));
                  end if;
               end if;
            end;
         end loop;
         declare
            V : constant HBNF_IR.Node_Access := HBNF_IR.Make (if not Tree then "qyield" elsif Nests then "qtreen" else "qtree");
         begin
            if Tree then
               HBNF_IR.Sym (V, Img (Max_Tree_Depth));
               HBNF_IR.Str (V, Rule_Fn (Rust_Snake (RN)));
               HBNF_IR.Str (V, RN);
               HBNF_IR.Add (V, Parts);
               if Nests then
                  HBNF_IR.Str (V, Keep);
               end if;
            else
               for M of Analyze (Rules, Idx).Members loop
                  if To_String (M.Name) /= "str" then
                     Append (Resets, "r." & Rust_Field (To_String (M.Name)) & " = Default::default(); ");
                  end if;
               end loop;
               HBNF_IR.Add (V, Parts);
               HBNF_IR.Str (V, Keep & To_String (Resets) & "r." & Rust_Field ("str") & " = sb_;");
            end if;
            return V;
         end;
      end Template_Node;

      --  `all of ( a [b] c )`, `some of`, `any of`, `choose`, `permute`: each member at most once (CONTEXTS section 29).
      --  Mems: what each member reads; Resets: the statements that empty what a failed one set; `1` in Mask: not to be left out.
      function Any_Order_Node
        (Gid : String; Pk : Character; PMin, PMax : Natural; Mask : String; Some_Of : Boolean;
         Mems : HBNF_IR.Node_Vectors.Vector; Resets : String_Vectors.Vector) return HBNF_IR.Node_Access
      is
         N     : constant Natural := Natural (Mems.Length);
         Cmb   : constant Boolean := Pk = 'C';
         Req   : Natural := 0;
         Req_C : Unbounded_String;   --  the test that the members that may not be left out were all taken
         V     : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Cmb then "qcombine" else "qanyorder");
         Members : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qmembers");
      begin
         HBNF_IR.Str (V, Gid);
         HBNF_IR.Sym (V, Img (N));
         if not Cmb then
            HBNF_IR.Add (V, (if Pk /= ' ' then Node_With ("qatmost", Gid, Img (PMax)) else HBNF_IR.Make ("qnomost")));
         end if;
         for J in 1 .. N loop
            declare
               M : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qmember");
            begin
               if Mask (Mask'First + J - 1) = '1' then
                  Req := Req + 1;
                  Append (Req_C, (if Length (Req_C) = 0 then "" else " && ") & "ao" & Gid & "[" & Img (J - 1) & "]");
               end if;
               HBNF_IR.Str (M, Gid & "_" & Img (J));
               HBNF_IR.Sym (M, Img (J - 1));
               HBNF_IR.Str (M, To_String (Resets (J)));
               HBNF_IR.Add (M, (if Cmb then Node_With ("qupto", Gid, Img (PMax)) else Node_With ("qunused", Gid, Img (J - 1))));
               HBNF_IR.Add (M, (if Ctx_On then Node_With ("qcpsave", Gid & "_" & Img (J)) else HBNF_IR.Make ("qnocp")));
               HBNF_IR.Add (M, (if Ctx_On then Node_With ("qcpback", Gid & "_" & Img (J)) else HBNF_IR.Make ("qnocp")));
               HBNF_IR.Add (M, Flag_Node ("qagain", not Cmb));
               HBNF_IR.Add (M, Mems (J));
               HBNF_IR.Add (Members, M);
            end;
         end loop;
         HBNF_IR.Add (V, Members);
         if Pk /= ' ' then
            HBNF_IR.Add (V, (if PMin > 0 then Node_With ("qatleast", Gid, Img (PMin)) else HBNF_IR.Make ("qanynumber")));
         elsif Req > 0 then
            HBNF_IR.Add (V, Node_With ("qneeds", To_String (Req_C)));
         elsif Some_Of then
            HBNF_IR.Add (V, Node_With ("qsome", Gid));
         else
            HBNF_IR.Add (V, HBNF_IR.Make ("qanynumber"));
         end if;
         return V;
      end Any_Order_Node;

      --  `(exit ...)`: at the committed end of a `%scope`, each name it added is tested, or given to the author's code.
      function Exit_Node (Step : HBNF_IR.Node_Access; Scoped : Boolean; RN : String) return HBNF_IR.Node_Access is
         V      : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qexit");
         Filter : HBNF_IR.Node_Access := HBNF_IR.Make ("qnofilter");
         Mode   : HBNF_IR.Node_Access;
         Fail   : constant String := "a valid " & RN;
      begin
         HBNF_IR.Add (V, HBNF_IR.Make (if Scoped then "qinscope" else "qnoscope"));
         HBNF_IR.Add (V, Node_With ("qof", Ctx_Const (HBNF_IR.Text (Step, 1))));
         for T of Step.Kids loop
            if HBNF_IR.Op (T) = "filter" then
               Filter := Node_With ("qfilter", Ctx_Const (HBNF_IR.Text (T, 1)), HBNF_IR.Text (T, 2), HBNF_IR.Text (T, 3));
            elsif HBNF_IR.Op (T) = "does" then
               Mode := Node_With ("qdoes", One_Line (HBNF_IR.Text (T, 2)));
            elsif HBNF_IR.Op (T) = "holds" then
               Mode := Node_With ("qholds", One_Line (HBNF_IR.Text (T, 2)), Fail);
            else
               Mode := Node_With ("qcounts", Ctx_Const (HBNF_IR.Text (T, 1)), HBNF_IR.Text (T, 2), HBNF_IR.Text (T, 3), Fail);
            end if;
         end loop;
         HBNF_IR.Add (V, Filter);
         HBNF_IR.Add (V, Mode);
         return V;
      end Exit_Node;

      --  `(switch ...)`, `(switch-tag ...)`, `(grammar-is ...)`, and `(intersect ...)` or `(one-of ...)` over the text that
      --  From says begins (RN: the rule they are in).
      function Switch_Node (Step, From : HBNF_IR.Node_Access; RN : String) return HBNF_IR.Node_Access is
         Kind : constant String := HBNF_IR.Op (Step);
         Name : constant String := HBNF_IR.Quoted_Text (Step);
         V    : HBNF_IR.Node_Access;

         function Call (X : HBNF_IR.Node_Access) return String is
           (Rule_Call_Named (RN, HBNF_IR.Text (X, 1), HBNF_IR.Text (X, 2), "parse_" & Rust_Snake (HBNF_IR.Text (X, 1)) & "(p)"));
      begin
         if Kind = "switch" then
            V := HBNF_IR.Make ("qswitch");
            HBNF_IR.Sym (V, Img (HBNF_Grammar.Switch_Index (Name)));
         elsif Kind = "switch-tag" then
            V := Node_With ("qswitchtag", Tag_Var ("cp", Name), Tag_Var ("cl", Name), Rust_Escape (Switch_Names));
         elsif Kind = "grammar-is" then
            declare
               Cond : Unbounded_String;
               Fst  : Positive := Name'First;
            begin
               for I in Name'Range loop
                  if Name (I) = ',' or else I = Name'Last then
                     if Cond /= Null_Unbounded_String then
                        Append (Cond, " || ");
                     end if;
                     Append (Cond, "p.g == "
                       & Img (HBNF_Grammar.Switch_Index (Name (Fst .. (if Name (I) = ',' then I - 1 else I)))));
                     Fst := I + 1;
                  end if;
               end loop;
               V := Node_With ("qgrammar", (if HBNF_IR.Has (Step, "not") then "(" else "!("), To_String (Cond));
            end;
         else
            V := HBNF_IR.Make (if Kind = "one-of" then "qanyof" else "qalso");
            HBNF_IR.Add (V, From);
            if Kind = "one-of" then
               for X of Step.Kids loop
                  if HBNF_IR.Op (X) = "lit" then
                     HBNF_IR.Add (V, Node_With ((if HBNF_IR.Has (X, "nocase") then "qinlit_i" else "qinlit"),
                                                Rust_Escape (HBNF_IR.Text (X, 1))));
                  else
                     HBNF_IR.Add (V, Node_With ("qincall", Call (X)));
                  end if;
               end loop;
            else
               HBNF_IR.Str (V, Call (Step.Kids.First_Element));
               HBNF_IR.Str (V, HBNF_IR.Text (Step.Kids.First_Element, 1));
            end if;
         end if;
         return V;
      end Switch_Node;

      --  A capture that crosses rules is kept in the frame: its offset ('p') and length ('l').
      function Up_Slot (RN, Tag : String; Part : Character) return String is
        ("p.fs[p.fb + " & Img (Natural'Max (0, HBNF_Grammar.Slot_Of (RN, HBNF_Grammar.Up_Slot_Of (Tag, Part)))) & "]");

      --  `(spaces ...)`, `(guard ...)`, `(column ...)`, `(number ...)` (Base: the step the number was) and `(column-test ...)`.
      function Frame_Node (Step : HBNF_IR.Node_Access; RN : String; Base : Natural) return HBNF_IR.Node_Access is
         Kind : constant String := HBNF_IR.Op (Step);
         T    : constant String := HBNF_IR.Text (Step, 1);
         function Slot return String is (Img (Natural'Max (0, HBNF_Grammar.Slot_Of (RN, T))));
      begin
         if Kind = "guard" then
            --  the clause of a rule with numeric parameters applies
            return Node_With ("qguarded", One_Line (HBNF_Grammar.Render_Guard (T, Guard_Slot'Access, "&&", "||", "!", "==", ">=", "<=")));
         elsif Kind = "spaces" then
            return Node_With ("qspaces", One_Line (Frame_Expr (RN, T)));
         elsif Kind = "column" then
            return Node_With ("qcol", Slot);
         elsif Kind = "column-test" then
            return Node_With ("qcoltest", One_Line (HBNF_Grammar.Col_Condition_Text (T, "rust")), One_Line (T));
         end if;
         declare
            V : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qnum");
         begin
            HBNF_IR.Sym (V, Img (Base));
            HBNF_IR.Str (V, Slot);
            return V;
         end;
      end Frame_Node;

      --  `(fact ...)`, `(fact-inc ...)`, `(fact-test ...)` (RN: the rule, named when the test fails) and `(value-test ...)`
      --  (From: where the text tested began).
      function Fact_Node (Step, From : HBNF_IR.Node_Access; RN : String) return HBNF_IR.Node_Access is
         Kind : constant String := HBNF_IR.Op (Step);
         function T (I : Positive) return String is (HBNF_IR.Text (Step, I));
      begin
         if Kind = "value-test" then
            declare
               V : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvaltest");
            begin
               HBNF_IR.Add (V, From);
               HBNF_IR.Add (V, Node_With ("qcond", One_Line (HBNF_Grammar.Col_Condition_Text (T (1), "rust")), One_Line (T (1))));
               return V;
            end;
         elsif Kind = "fact" then
            return Node_With ("qfact", Ctx_Const (T (1)), Tag_Slice (T (2)), Tag_Slice (T (3)));
         elsif Kind = "fact-inc" then
            return Node_With ("qfactinc", Ctx_Const (T (1)), Tag_Slice (T (2)), T (3));
         end if;
         return Node_With ("qfacttest", Ctx_Const (T (1)), Tag_Slice (T (2)), T (3), T (4), RN);
      end Fact_Node;

      --  `(reread ...)`: the template as the parts put, one after the other, in the string `sb_`: a string as written, a tag as
      --  the text it kept, `tag.attr` as the fact the context `attr` holds for that text.  A function of a tag (`f(tag)`) is
      --  not generated here.
      function Reread_Node (Step : HBNF_IR.Node_Access; Skips : Boolean; RN : String) return HBNF_IR.Node_Access is
         V     : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qreread");
         Parts : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qparts");
         Subst : HBNF_IR.Node_Access := HBNF_IR.Make ("qnosubst");
      begin
         HBNF_IR.Add (V, HBNF_IR.Make (if Skips then "qsgskip" else "qsgat"));
         for N of Step.Kids loop
            declare
               Kind : constant String := HBNF_IR.Op (N);
            begin
               if Kind = "text" then
                  HBNF_IR.Add (Parts, Node_With ("qpush", Rust_Escape (HBNF_IR.Text (N, 1))));
               elsif Kind in "tag" | "param" then
                  HBNF_IR.Add (Parts, Node_With ("qpushslice", Tag_Slice (HBNF_IR.Text (N, 1))));
               elsif Kind = "fact" then
                  HBNF_IR.Add (Parts, Node_With ("qpushfact", Ctx_Const (HBNF_IR.Text (N, 2)), Tag_Slice (HBNF_IR.Text (N, 1))));
               elsif Kind = "call" then
                  raise Parse_Error with
                    "rule `" & RN & "` has a rewrite whose template calls a function (`"
                    & HBNF_IR.Text (N, 1) & "(...)`), which only the C backend generates";
               elsif Kind = "with" then
                  Subst := Node_With ("qsubst", Ctx_Const (HBNF_IR.Text (N, 2)), Tag_Slice (HBNF_IR.Text (N, 1)),
                                      Tag_Slice (HBNF_IR.Text (N, 3)));
               end if;
            end;
         end loop;
         HBNF_IR.Add (V, Parts);
         HBNF_IR.Add (V, Subst);
         return V;
      end Reread_Node;

      --  `%where` (RN: the rule, named when it fails) and `%bind { }`: the author's Rust, over the text From tells.
      function Code_Node (Is_Where : Boolean; From : HBNF_IR.Node_Access; Code, RN : String) return HBNF_IR.Node_Access is
         V : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Is_Where then "qwhere" else "qdocode");
      begin
         HBNF_IR.Add (V, From);
         HBNF_IR.Str (V, One_Line (Code));
         if Is_Where then
            HBNF_IR.Str (V, RN);
         end if;
         return V;
      end Code_Node;

      --  Where the text of the element Base of the run began: past the white space when Past.
      function From_Node (Past : Boolean; Base : Natural) return HBNF_IR.Node_Access is
         N : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Past then "qws" else "qat");
      begin
         HBNF_IR.Sym (N, Img (Base));
         return N;
      end From_Node;

      --  The elements First .. Last of a sequence, as one numbered run of steps.  Dst: what takes the fields.  Scoped: a
      --  `%scope` of a run around this one is open.
      function Element_Run
        (Owner : Positive; Els : Element_Vectors.Vector; First, Last : Natural; Dst : String; Scoped : Boolean)
         return HBNF_IR.Node_Access
      is
         Run    : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qrun");
         Scopes : Natural := 0;
         Skips  : constant Boolean := Rules (Owner).Whitespace /= Null_Unbounded_String;
         Skip_To : Natural := 0;     --  the members of an `all of ( ... )` that its marker has written
         RN     : constant String := To_String (Rules (Owner).Name);

         function Is_Operation (K : Natural) return Boolean is
           (Els (K).Kind = Block and then Els (K).Op in B_Test | B_Not_Test | B_As | B_Num | B_Val_Test | B_Both | B_Where | B_Bind_Code);

         --  Several operations may follow one element (`x in S not in T`): each asks about the text of that element.
         function Base_Of (K : Natural) return Natural is
            J : Natural := K - 1;
         begin
            while J > First and then Is_Operation (J) loop
               J := J - 1;
            end loop;
            return J;
         end Base_Of;

         function Blanks_Before (K : Natural) return Boolean is
           (Skips and then HBNF_Grammar.Is_Blanks_Element (Rules (Owner), Els (Base_Of (K))));

         function From (K : Natural) return HBNF_IR.Node_Access is
           (From_Node (Skips and then not Blanks_Before (K), Base_Of (K)));

         --  A rule that is one repetition that may be empty (`*x`, `[ x ]`) skips white space before each item and
         --  puts the position back where none comes, so no skip is made before the call (see hbnf_c.adb).
         function Self_Skipping (E : Element_Access; K : Natural) return Boolean is
            J : Natural;
         begin
            if not Skips or else E.Kind /= Name or else Is_Core (To_String (E.Name))
              or else (K < Last and then Is_Operation (K + 1))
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

         --  Where a tag's text is kept: the run's own variables (the mark takes the run's number).
         --  A capture read through the frame (`$K^`): the number of the frame.
         function Up_Slot_Img (E : Element_Access; Part : Character) return String is
           (Up_Slot (RN, To_String (E.Ctx), Part));
         function Cap (Pfx : String; E : Element_Access) return String is
           (if HBNF_Grammar.Up_Level (To_String (E.Ctx)) >= 0
            then "(" & Up_Slot_Img (E, (if Pfx = "cp" then 'p' else 'l')) & " as usize)"
            else Tag_Var (Pfx, To_String (E.Ctx)));
         --  The text a tag kept, as a slice of the text `full_`
         function Local_Reader (Tag : String) return Boolean is
           (for some I in First .. Last =>
              Els (I).Kind = Block and then Els (I).Op = B_Same and then To_String (Els (I).Ctx) = Tag);
         function Slot_Img (Slot : String) return String is
           (Img (Natural'Max (0, HBNF_Grammar.Slot_Of (RN, Slot))));

         --  Where rewrites nest, a rewrite records the text it made for the span the run matched (`cx_rw` splices it in).
         Nests : constant Boolean := HBNF_Grammar.Nested_Rewrite_Rule /= "";
         --  Where the alternative of the run begins in Els.  A run that begins later is the tail of one that shares its
         --  first elements with others: the alternative began where the rule did (`save`).
         function Alt_First return Positive is
            J : Positive := First;
         begin
            while J > Els.First_Index and then Els (J - 1).Kind /= Alt loop
               J := J - 1;
            end loop;
            return J;
         end Alt_First;
         --  A rewrite's template (CONTEXTS.md section 30) as the parts put, one after the other, in the string `sb_`: a string
         --  as written, a tag as the text it kept, `tag.attr` as the fact the context `attr` holds for that text.  A function of
         --  a tag (`f(tag)`) is not generated here.
         --  `%exit`: the names a `%scope` bound, each tested or given to the author's code.

         --  The text the element before matched, read again by the rule (or one of the things) written.
         function Operation (E : Element_Access; K : Natural) return HBNF_IR.Node_Access is
         begin
            case E.Op is
               when B_As =>
                  declare
                     V : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qkeep");
                     Tag : constant String := To_String (E.Ctx);
                  begin
                     HBNF_IR.Add (V, From (K));
                     HBNF_IR.Add (V, (if E.Id /= 1 or else Local_Reader (Tag) then Node_With ("qlocalvar", Rust_Snake (Tag))
                                      else HBNF_IR.Make ("qnolocalvar")));
                     HBNF_IR.Add (V, (if E.Id = 1 then Node_With ("qup", Up_Slot_Img (E, 'p'), Up_Slot_Img (E, 'l'))
                                      else HBNF_IR.Make ("qnoup")));
                     return V;
                  end;
               when B_Guard | B_Spaces =>
                  return Frame_Node (HBNF_IR.Frame_Step (E), RN, 0);
               when B_Bol =>
                  return HBNF_IR.Make ("qbol");
               when B_Grammar_Is =>
                  return Switch_Node (HBNF_IR.Switch_Step (E), HBNF_IR.Make ("qnothing"), RN);
               when B_Eol =>
                  return HBNF_IR.Make ("qeol");
               when B_Col_Test | B_Col =>
                  return Frame_Node (HBNF_IR.Frame_Step (E), RN, 0);
               when B_Num =>
                  return Frame_Node (HBNF_IR.Frame_Step (E), RN, Base_Of (K));
               when B_Val_Test =>
                  return Fact_Node (HBNF_IR.Fact_Step (E), From (K), RN);
               when B_Both =>
                  return Switch_Node (HBNF_IR.Switch_Step (E), From (K), RN);
               when B_Test | B_Not_Test =>
                  declare
                     V : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qtest");
                     Is_Test : constant Boolean := E.Op = B_Test;
                  begin
                     HBNF_IR.Add (V, From (K));
                     HBNF_IR.Add (V, Node_With ("qwant", (if Is_Test then "!" else ""), Ctx_Const (To_String (E.Ctx)),
                                                (if Is_Test then "in `" else "not in `"), To_String (E.Ctx)));
                     return V;
                  end;
               when B_Fact | B_Fact_Inc | B_Fact_Test =>
                  return Fact_Node (HBNF_IR.Fact_Step (E), HBNF_IR.Make ("qnothing"), RN);
               when B_Exit =>
                  return Exit_Node (HBNF_IR.Exit_Step (E), Scopes > 0 or else Scoped, RN);
               when B_Reread =>
                  return Reread_Node (HBNF_IR.Reread_Step (E), Skips, RN);
               when B_Add | B_Remove =>
                  return Node_With ("qctxop", (if E.Op = B_Add then "add" else "del"), Ctx_Const (To_String (E.Path)),
                                    Rust_Snake (To_String (E.Ctx)));
               when B_Bind =>
                  declare
                     Path : constant String := To_String (E.Path);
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
                     return Node_With ("qbind", To_String (R), Ctx_Const (To_String (E.Ctx)));
                  end;
               when B_Switch =>
                  return Switch_Node (HBNF_IR.Switch_Step (E), HBNF_IR.Make ("qnothing"), RN);
               when B_Scope =>
                  Scopes := Scopes + 1;
                  return HBNF_IR.Make ("qscope");
               when B_Tree | B_Yield =>
                  declare
                     Kept : String_Vectors.Vector;
                  begin
                     for I in First .. Last loop
                        if Els (I).Kind = Block and then Els (I).Op = B_As then
                           Kept.Append (Els (I).Ctx);
                        end if;
                     end loop;
                     return Template_Node (HBNF_IR.Template_Step (E), Owner, Kept, Dst, (if Nests then Keep_Rewrite ((if Alt_First = First then "rw_" & ASCII.EOT else "save"),
                                                                   Skips and then not HBNF_Grammar.Is_Blanks_Element
                                                                                        (Rules (Owner), Els (Alt_First)))
                                           else ""));
                  end;
               when B_Where | B_Bind_Code =>
                  return Code_Node (E.Op = B_Where, From (K), To_String (E.Code), RN);
               when B_Not | B_And =>
                  return Look_Step (Owner, HBNF_IR.Look_Of (Rules, Rules (Owner), E), Skips);
               when B_Same =>
                  return Same_Step (Cap ("cp", E), Cap ("cl", E), To_String (E.Ctx), To_String (E.Path),
                                    E.Path /= Null_Unbounded_String and then Is_Keyword_Lit (To_String (E.Path)), E.Id = 2);
               when others =>
                  return HBNF_IR.Make ("qnothing");
            end case;
         end Operation;

      begin
         for K in First .. Last loop
            if Els (K).Kind = Block and then Els (K).Op = B_As
              and then (Els (K).Id /= 1 or else Local_Reader (To_String (Els (K).Ctx)))
            then
               HBNF_IR.Add (Run, Node_With ("qdecl", Rust_Snake (To_String (Els (K).Ctx))));
            end if;
         end loop;
         if (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op = B_Reread) then
            HBNF_IR.Add (Run, HBNF_IR.Make ("qsg"));   --  where this sequence began: a rewrite replaces what it matched
         end if;
         if Nests and then Alt_First = First
           and then (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op in B_Tree | B_Yield)
         then
            HBNF_IR.Add (Run, HBNF_IR.Make ("qrwat"));
         end if;
         for K in First .. Last loop
            if K <= Skip_To then
               null;
            elsif Els (K).Kind = Block and then Els (K).Op = B_Any_Order then
               if HBNF_Grammar.Pick_Kind (Els (K)) = 'S' then
                  raise Parse_Error with
                    "rule `" & RN & "` has `choose ... with replacement`, which only the C backend generates";
               end if;
               declare
                  N    : constant Natural := Els (K).Id;
                  Pk   : constant Character := HBNF_Grammar.Pick_Kind (Els (K));
                  --  built by a loop: GNAT 13 does not compile the container aggregate `[for J in 1 .. N => ...]`
                  function Members return HBNF_IR.Node_Vectors.Vector is
                  begin
                     return V : HBNF_IR.Node_Vectors.Vector do
                        for J in 1 .. N loop
                           V.Append (Element_Run
                             (Owner, Element_Vectors.To_Vector (Els (K + J), 1), 1, 1, Dst, Scopes > 0 or else Scoped));
                        end loop;
                     end return;
                  end Members;
                  Mems : constant HBNF_IR.Node_Vectors.Vector := Members;
                  Resets : String_Vectors.Vector;

                  procedure Reset_Fields (M : Element_Vectors.Vector; Text : in out U) is
                  begin
                     for X of M loop
                        if X.Kind = Name then
                           if not Is_Hidden (To_String (X.Name)) then
                              Append (Text, " " & Dst & Rust_Field (To_String (X.Name)) & " = Default::default();");
                           end if;
                        elsif X.Kind = Group then
                           Reset_Fields (X.Items, Text);
                        end if;
                     end loop;
                  end Reset_Fields;
               begin
                  for J in 1 .. N loop
                     declare
                        Text : U;
                     begin
                        Reset_Fields (Element_Vectors.To_Vector (Els (K + J), 1), Text);
                        Resets.Append (Text);
                     end;
                  end loop;
                  HBNF_IR.Add (Run, Any_Order_Node (ASCII.EOT & "_" & Img (K), Pk, HBNF_Grammar.Pick_Min (Els (K)),
                                                    HBNF_Grammar.Pick_Max (Els (K)), To_String (Els (K).Path),
                                                    Pk = ' ' and then Els (K).Code /= Null_Unbounded_String, Mems, Resets));
                  Skip_To := K + N;
               end;
            else
               declare
                  E    : constant Element_Access := Els (K);
                  Step : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qstep");
                  Mark : constant Boolean := K < Last and then Is_Operation (K + 1) and then not Is_Operation (K);
                  Keep : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Mark then "qes" else "qnoes");
                  Same_Skips : constant Boolean :=
                    Skips and then E.Kind = Block and then E.Op = B_Same
                    and then (E.Path /= Null_Unbounded_String
                              or else not HBNF_Grammar.Is_Blanks_Capture (Rules, To_String (E.Ctx)));
                  Before : constant HBNF_IR.Node_Access :=
                    HBNF_IR.Make (if Self_Skipping (E, K) then "qback"
                                  elsif Same_Skips
                                    or else (Skips and then (E.Kind = Literal or else E.Kind = Name)
                                             and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), E))
                                  then "qskip" else "qnone");
                  V : HBNF_IR.Node_Access;
               begin
                  if Mark then
                     HBNF_IR.Sym (Keep, Img (K));
                  end if;
                  HBNF_IR.Sym (Before, Img (K));
                  case E.Kind is
                     when Literal =>
                        V := Node_With ("qlit", Lit_Fn (Owner, E.No_Case, To_String (E.Lit)), Rust_Escape (To_String (E.Lit)));
                     when Name =>
                        V := Name_Step (Owner, HBNF_IR.Reference_Step
                                        (Rules, To_String (Rules (Owner).Name), To_String (E.Name), To_String (E.Args)), Dst);
                     when Group =>
                        V := HBNF_IR.Make ("qgroup");
                        HBNF_IR.Add (V, Element_Run (Owner, E.Items, 1, Natural (E.Items.Length), Dst, Scopes > 0 or else Scoped));
                     when Block =>
                        V := Operation (E, K);
                     when others =>
                        V := HBNF_IR.Make ("qnothing");
                  end case;
                  HBNF_IR.Add (Step, Keep);
                  HBNF_IR.Add (Step, Before);
                  HBNF_IR.Add (Step, V);
                  HBNF_IR.Add (Run, Step);
               end;
            end if;
         end loop;
         --  what a `%scope` bound ends with the segment
         for Q in 1 .. Scopes loop
            HBNF_IR.Add (Run, HBNF_IR.Make ("qscend"));
         end loop;
         return Run;
      end Element_Run;

      --  A backtracking alternation over the Alt-separated branches in Els, as Choice_Nodes gives an IR choice: each branch a
      --  closure, a failed one putting back the position and what it set.  Alternatives that begin alike read the shared
      --  elements once, then try their own rests in the order written (HBNF_Lookahead.Factor; a run may hold runs).
      procedure Alternation_Nodes
        (Owner : Positive; Els : Element_Vectors.Vector; Acc, Reset : String; Into : HBNF_IR.Node_Access; Alt_Off : Natural := 0)
      is
         N  : constant Natural := Natural (Els.Length);
         Bs : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (Els);
         Pl : constant HBNF_Lookahead.Plan := HBNF_Lookahead.Factor (Els);
         Tagged_Alt : constant Boolean :=
           (Writer_On or else Ast_On)
           and then ((Acc = "r." and then Struct_Alt (Rules (Owner), Analyze (Rules, Owner)))
                     or else (Acc = "e." and then Entry_Alt (Rules (Owner), Analyze (Rules, Owner))));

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

         function Item_Node (Un : Positive) return HBNF_IR.Node_Access is
            Nd   : constant HBNF_Lookahead.Unit := Pl.Units (Un);
            Leaf : constant Boolean := Nd.Kind in HBNF_Lookahead.Leaf;
            F    : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Leaf then "qbranch" else "qshared");
         begin
            if Leaf and then Nd.First > Nd.Last then
               HBNF_IR.Add (F, HBNF_IR.Make ("qnorun"));
            else
               HBNF_IR.Add (F, Element_Run (Owner, Els, Nd.First, Nd.Last, Acc, False));
            end if;
            if Leaf then
               --  First match wins: this branch is taken only if the next code point can follow the choice.
               if Bs (Nd.Br).Last < N and then Els (Bs (Nd.Br).Last + 1).Kind = Alt and then Els (Bs (Nd.Br).Last + 1).Guard /= 0 then
                  declare
                     G : constant HBNF_IR.Node_Access :=
                       HBNF_IR.Make (if Rules (Owner).Whitespace /= Null_Unbounded_String then "qfollowskip" else "qfollow");
                  begin
                     HBNF_IR.Sym (G, Img (Els (Bs (Nd.Br).Last + 1).Guard));
                     HBNF_IR.Add (F, G);
                  end;
               else
                  HBNF_IR.Add (F, HBNF_IR.Make ("qfree"));
               end if;
               declare
                  T : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qtag");
               begin
                  --  a branch that ends in `->>` does not number itself: the sub-parse's number stands
                  if Tagged_Alt and then not (Nd.First <= Nd.Last and then Els (Nd.Last).Kind = Block and then Els (Nd.Last).Op = B_Tree)
                  then
                     HBNF_IR.Str (T, Acc);
                     HBNF_IR.Sym (T, Img (Nd.Br + Alt_Off));
                  end if;
                  HBNF_IR.Add (F, T);
               end;
            else
               HBNF_IR.Add (F, Flag_Node ("qcp", Ctx_On));
               declare
                  --  the kids in turn, chained: each but the last with what a failed one puts back
                  function Chain (Q : Positive) return HBNF_IR.Node_Access is
                     Last : constant Boolean := Q = Natural (Nd.Kids.Length);
                     M    : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Last then "qlast" else "qmid");
                     Kid  : constant Positive := Nd.Kids (Nd.Kids.First_Index + Q - 1);
                     V    : constant HBNF_IR.Node_Access := Item_Node (Kid);
                  begin
                     if not Last then
                        declare
                           Rs : HBNF_Lookahead.Bounds_Vectors.Vector;
                           Fs : String_Vectors.Vector;
                           Text : U;
                        begin
                           HBNF_Lookahead.Unit_Ranges (Pl, Kid, Rs);
                           for Rg of Rs loop
                              if Rg.First <= Rg.Last then
                                 Add_Fields (Fs, Els, Rg.First, Rg.Last);
                              end if;
                           end loop;
                           for Fld of Fs loop
                              Append (Text, " " & Acc & To_String (Fld) & " = Default::default();");
                           end loop;
                           HBNF_IR.Str (M, To_String (Text));
                        end;
                        HBNF_IR.Add (M, Flag_Node ("qctx", Ctx_On));
                     end if;
                     HBNF_IR.Add (M, V);
                     if not Last then
                        HBNF_IR.Add (F, M);
                        return Chain (Q + 1);
                     end if;
                     return M;
                  end Chain;
               begin
                  HBNF_IR.Add (F, Chain (1));
               end;
            end if;
            return F;
         end Item_Node;

         First : Boolean := True;
      begin
         HBNF_IR.Add (Into, Flag_Node ("qcm", Ctx_On));
         for Tn of Pl.Top loop
            declare
               M : constant HBNF_IR.Node_Access := HBNF_IR.Make (if First then "qfirst" else "qnext");
            begin
               if not First then
                  HBNF_IR.Str (M, (if Reset = "" then "" else " " & Reset & ";"));
                  HBNF_IR.Add (M, Flag_Node ("qctx", Ctx_On));
               end if;
               HBNF_IR.Add (M, Item_Node (Tn));
               HBNF_IR.Add (Into, M);
               First := False;
            end;
         end loop;
      end Alternation_Nodes;

      --  A rule that declares a value (`name :: Type = ...`) or holds an `%emit`: a function that runs its pattern and returns the
      --  value, with no tree node.  `%emit{ code }` is the author's own Rust, run where its place in the sequence is reached, `$$` the
      --  value being made (`rv`), each element a local variable of its rule's name.  Rust has no goto, so a way that may fail is a
      --  closure that returns a Result; a choice tries each, giving back what it read and putting back what `rollback { place }`
      --  names (a place the emits change, saved and stored again).  A type of a value, a child or a local needs `Default`.
      --  A rule with a value of its own: what languages/rust wrote.
      procedure Emit_Valued (Idx : Natural; Buf : in out U) is
      begin
         Append (Buf, Numbered (HBNF_Lang.Text ("value:" & To_String (Rules (Idx).Name))));
      end Emit_Valued;

      La : constant HBNF_Lookahead.Analysis := HBNF_Lookahead.Analyze (Rules);

      procedure Add_Steps (Idx : Positive; Seq : HBNF_IR.Node_Access; Dst : String; Before : Natural; Into : HBNF_IR.Node_Access;
                           Prefix : HBNF_IR.Node_Access := null);

      --  The structure of a valued rule's body, for languages/rust: locals, then the elements, with the alternatives and the
      --  repetitions that put back the state a failed try changed.
      procedure Valued_Body (Idx : Positive; Program : HBNF_IR.Node_Access) is
         R   : constant Rule := Rules (Idx);
         RN  : constant String := To_String (R.Name);
         Lbl : Natural := 0;
         Rb  : String_Vectors.Vector;
         F   : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvalued");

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
            return One_Line (To_String (Res));
         end Code_Of;

         function Save (Tag : String) return String is
            S : U;
         begin
            for K in 1 .. Natural (Rb.Length) loop
               Append (S, " let rb" & Tag & "_" & Img (K) & " = unsafe { " & To_String (Rb (K)) & " };");
            end loop;
            return One_Line (To_String (S));
         end Save;

         function Restore (Tag : String) return String is
            S : U;
         begin
            for K in 1 .. Natural (Rb.Length) loop
               Append (S, "unsafe { " & To_String (Rb (K)) & " = rb" & Tag & "_" & Img (K) & "; } ");
            end loop;
            return One_Line (To_String (S));
         end Restore;

         Parts : Element_Vectors.Vector;   --  the elements the IR does not describe: none is generated here
         Tree  : constant HBNF_IR.Node_Access := HBNF_IR.Valued_Body (Rules, La, Idx, Parts);

         procedure Item (X : HBNF_IR.Node_Access; Into : HBNF_IR.Node_Access);

         --  (alts ...) as the branches in the order written, each with what it shares with its neighbours
         procedure Alts (A : HBNF_IR.Node_Access; Into : HBNF_IR.Node_Access) is
            Id    : constant String := Fresh;
            Node  : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvalts");

            function Leaves (C : HBNF_IR.Node_Access) return Natural is
               N : Natural := 0;
            begin
               if HBNF_IR.Op (C) = "branch" then
                  return 1;
               end if;
               for K in 2 .. Natural (C.Kids.Length) loop
                  N := N + Leaves (C.Kids (K));
               end loop;
               return N;
            end Leaves;

            Total : Natural := 0;
            N     : Natural := 0;

            procedure Walk (C : HBNF_IR.Node_Access; Before : HBNF_IR.Node_Vectors.Vector) is
               Here : HBNF_IR.Node_Vectors.Vector := Before;
            begin
               if HBNF_IR.Op (C) /= "branch" then
                  Here.Append (C.Kids (1));
                  for K in 2 .. Natural (C.Kids.Length) loop
                     Walk (C.Kids (K), Here);
                  end loop;
                  return;
               end if;
               Here.Append (C.Kids.Last_Element);
               N := N + 1;
               declare
                  B : constant HBNF_IR.Node_Access := HBNF_IR.Make (if N < Total then "qvtry" else "qvelse");
                  Seq : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvseq");
               begin
                  HBNF_IR.Sym (B, Id);
                  if N < Total then
                     HBNF_IR.Str (B, Restore ("a" & Id));
                  end if;
                  for S of Here loop
                     Item (S, Seq);
                  end loop;
                  HBNF_IR.Add (B, Seq);
                  HBNF_IR.Add (Node, B);
               end;
            end Walk;
         begin
            HBNF_IR.Sym (Node, Id);
            HBNF_IR.Str (Node, Save ("a" & Id));
            for C of A.Kids loop
               Total := Total + Leaves (C);
            end loop;
            for C of A.Kids loop
               Walk (C, HBNF_IR.Node_Vectors.Empty_Vector);
            end loop;
            HBNF_IR.Add (Into, Node);
         end Alts;

         procedure Item (X : HBNF_IR.Node_Access; Into : HBNF_IR.Node_Access) is
            Kind : constant String := HBNF_IR.Op (X);
         begin
            if Kind = "seq" then
               for K of X.Kids loop
                  Item (K, Into);
               end loop;
            elsif Kind = "alts" then
               Alts (X, Into);
            elsif Kind = "repeat" then
               declare
                  Id  : constant String := Fresh;
                  N   : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvrep");
                  Seq : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvseq");
               begin
                  HBNF_IR.Sym (N, Id);
                  HBNF_IR.Sym (N, HBNF_IR.Text (X, 2));
                  HBNF_IR.Sym (N, HBNF_IR.Text (X, 1));
                  HBNF_IR.Str (N, Save ("l" & Id));
                  HBNF_IR.Str (N, Restore ("l" & Id));
                  Item (X.Kids.Last_Element, Seq);
                  HBNF_IR.Add (N, Seq);
                  HBNF_IR.Add (Into, N);
               end;
            elsif Kind = "emit" then
               declare
                  C : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvemit");
               begin
                  HBNF_IR.Str (C, Code_Of (HBNF_IR.Text (X, 1)));
                  HBNF_IR.Add (Into, C);
               end;
            elsif Kind = "name" and then Find (Rules, HBNF_IR.Text (X, 1)) > 0
              and then Emit_Value_Type (Rules (Find (Rules, HBNF_IR.Text (X, 1)))) /= ""
            then
               declare
                  N : constant String := HBNF_IR.Text (X, 1);
                  C : constant HBNF_IR.Node_Access :=
                    HBNF_IR.Make (if R.Whitespace /= Null_Unbounded_String then "qvskipcall" else "qvcall");
               begin
                  if HBNF_IR.Text (X, 2) /= "" then
                     Unsupported ("a call with parameters");
                  end if;
                  HBNF_IR.Str (C, Rust_Field (N));
                  HBNF_IR.Str (C, Rule_Fn (Rust_Snake (N)));
                  HBNF_IR.Add (Into, C);
               end;
            elsif Kind in "lit" | "name" then
               --  read as a sequence of one step
               declare
                  N   : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvrun");
                  Run : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qrun");
               begin
                  Add_Steps (Idx, X.Kids.Last_Element, "", 0, Run);
                  HBNF_IR.Add (N, Run);
                  HBNF_IR.Add (Into, N);
               end;
            elsif Kind = "element" then
               declare
                  E : constant Element_Access :=
                    Parts (Natural'Value (HBNF_IR.Text (X, 1)) + Natural'Value (HBNF_IR.Text (X, 2)) - 1);
               begin
                  Unsupported (if E.Kind = Block then "a `" & HBNF_Grammar.Block_Op'Image (E.Op) & "` element"
                               else "this kind of element");
               end;
            else
               Unsupported (if Kind = "scope" then "a `B_SCOPE` element" else "a `B_ANY_ORDER` element");
            end if;
         end Item;

         Seq : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qvseq");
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
         HBNF_IR.Sym (F, RN);
         HBNF_IR.Str (F, Ret_Type (Idx));
         for L of Tree.Kids loop
            if HBNF_IR.Op (L) = "local" then
               declare
                  N : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qlocal");
               begin
                  HBNF_IR.Str (N, Rust_Field (HBNF_IR.Text (L, 1)));
                  HBNF_IR.Str (N, Rust_Type_Of (Rules, HBNF_IR.Text (L, 1)));
                  HBNF_IR.Add (F, N);
               end;
            end if;
         end loop;
         Item (Tree.Kids.Last_Element, Seq);
         HBNF_IR.Add (F, Seq);
         HBNF_IR.Add (Program, F);
      end Valued_Body;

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
               return True;     --  `->> template` replaces the whole of `r`
            elsif E.Kind = Block and then E.Op = B_Yield then
               return True;     --  `-> template` sets `str`
            elsif E.Kind = Group and then Assigns (E.Items) then
               return True;
            end if;
         end loop;
         return False;
      end Assigns;

      --  The nodes of one run of simple steps, each with what stands before it and the names the backend made for it.  Dst is
      --  what takes the fields; Before, the number of elements of the rule that come before the run.
      --  Prefix: what the alternative read before Seq, where the two were written as one; null when Seq is all of it
      procedure Add_Steps (Idx : Positive; Seq : HBNF_IR.Node_Access; Dst : String; Before : Natural; Into : HBNF_IR.Node_Access;
                           Prefix : HBNF_IR.Node_Access := null)
      is
         use type HBNF_IR.Node_Access;
         Skips : constant Boolean := Rules (Idx).Whitespace /= Null_Unbounded_String;
         Skip  : Boolean := False;
         K     : Natural := Before;
         Base  : Natural := 0;        --  the element an `as` or a context test is about: the last one that is neither
         Base_Blanks : Boolean := False;   --  it is the white space rule itself: those blanks are read where they stand
         Scopes : Natural := 0;       --  the `scope` steps, ended with the run
         Nests  : constant Boolean := HBNF_Grammar.Nested_Rewrite_Rule /= "";

         --  what a nested rewrite records over: from where the alternative began
         function Keep_Alternative return String is
           (if not Nests then ""
            elsif Prefix = null then
              Keep_Rewrite ("rw_" & ASCII.EOT, Skips and then HBNF_IR.Op (Seq.Kids.First_Element) = "skip")
            else Keep_Rewrite ("save", Skips and then not Prefix.Kids.Is_Empty
                                       and then HBNF_IR.Op (Prefix.Kids.First_Element) = "skip"));

      begin
         for Step of Seq.Kids loop
            --  one a rule below reads is kept in the frame only, unless this sequence reads it too
            if HBNF_IR.Op (Step) = "as"
              and then (not HBNF_IR.Has (Step, "shared")
                        or else (for some S of Seq.Kids => HBNF_IR.Op (S) = "same" and then HBNF_IR.Text (S, 1) = HBNF_IR.Text (Step, 1)))
            then
               HBNF_IR.Add (Into, Node_With ("qdecl", Rust_Snake (HBNF_IR.Text (Step, 1))));
            end if;
         end loop;
         if (for some Step of Seq.Kids => HBNF_IR.Op (Step) = "reread") then
            HBNF_IR.Add (Into, HBNF_IR.Make ("qsg"));   --  where this sequence began: a rewrite replaces what it matched
         end if;
         if Nests and then Prefix = null and then (for some Step of Seq.Kids => HBNF_IR.Op (Step) in "tree" | "yield") then
            HBNF_IR.Add (Into, HBNF_IR.Make ("qrwat"));
         end if;
         for Pos in Seq.Kids.First_Index .. Seq.Kids.Last_Index loop
            declare
               Step : constant HBNF_IR.Node_Access := Seq.Kids (Pos);
               Op   : constant String := HBNF_IR.Op (Step);
            begin
               if Op = "skip" then
                  Skip := True;
               else
                  declare
                     F : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qstep");
                     --  what stands before the step: nothing, a skip of white space, or one taken back if the step is empty
                     G : constant HBNF_IR.Node_Access :=
                       HBNF_IR.Make (if HBNF_IR.Has (Step, "skip-back-if-empty") then "qback"
                                     elsif Skip then "qskip" else "qnone");
                     --  whether the place before the step is kept, for an `as` or a test after it
                     Mark : Boolean := False;
                     E : HBNF_IR.Node_Access;
                     V : HBNF_IR.Node_Access;
                  begin
                     K := K + 1;
                     if Op not in "as" | "in-ctx" | "not-in-ctx" | "where" | "do" | "reread" | "tree" | "yield" | "value-test" | "number" | "spaces" | "guard" | "column" | "column-test" | "intersect" | "one-of" | "switch" | "switch-tag"
                       | "grammar-is" | "exit" then
                        Base := K;
                        --  only a reference can be the white space rule: a lookahead has no skip before it either
                        Base_Blanks := Skips and then not Skip and then Op not in "not" | "ahead" | "bol" | "eol";
                        declare
                           Nxt : Natural := Pos + 1;
                        begin
                           if Nxt <= Seq.Kids.Last_Index and then HBNF_IR.Op (Seq.Kids (Nxt)) = "skip" then
                              Nxt := Nxt + 1;
                           end if;
                           Mark := Nxt <= Seq.Kids.Last_Index
                             and then HBNF_IR.Op (Seq.Kids (Nxt)) in "as" | "in-ctx" | "not-in-ctx" | "where" | "do" | "value-test" | "number" | "intersect" | "one-of";
                        end;
                     end if;
                     Skip := False;
                     E := HBNF_IR.Make (if Mark then "qes" else "qnoes");
                     if Mark then
                        HBNF_IR.Sym (E, Img (K));
                     end if;
                     HBNF_IR.Add (F, E);
                     HBNF_IR.Sym (G, Img (K));
                     HBNF_IR.Add (F, G);
                     if Op in "bol" | "eol" then
                        V := HBNF_IR.Make ("q" & Op);
                     elsif Op = "lit" then
                        V := Node_With ("qlit", Lit_Fn_Of (Step), Rust_Escape (HBNF_IR.Text (Step, 1)));
                     elsif Op in "not" | "ahead" then
                        V := Look_Step (Idx, Step, Skips);
                     elsif Op in "where" | "do" then
                        V := Code_Node (Op = "where", From_Node (Skips and then not Base_Blanks, Base), HBNF_IR.Quoted_Text (Step),
                                        To_String (Rules (Idx).Name));
                     elsif Op in "fact" | "fact-inc" | "fact-test" then
                        V := Fact_Node (Step, HBNF_IR.Make ("qnothing"), To_String (Rules (Idx).Name));
                     elsif Op in "spaces" | "guard" | "column" | "column-test" then
                        V := Frame_Node (Step, To_String (Rules (Idx).Name), 0);
                     elsif Op = "exit" then
                        V := Exit_Node (Step, Scopes > 0, To_String (Rules (Idx).Name));
                     elsif Op in "switch" | "switch-tag" | "grammar-is" then
                        V := Switch_Node (Step, HBNF_IR.Make ("qnothing"), To_String (Rules (Idx).Name));
                     elsif Op in "intersect" | "one-of" then
                        V := Switch_Node (Step, From_Node (Skips and then not Base_Blanks, Base), To_String (Rules (Idx).Name));
                     elsif Op = "number" then
                        V := Frame_Node (Step, To_String (Rules (Idx).Name), Base);
                     elsif Op = "value-test" then
                        V := Fact_Node (Step, From_Node (Skips and then not Base_Blanks, Base), To_String (Rules (Idx).Name));
                     elsif Op = "any-order" then
                        declare
                           N      : constant Natural := Natural (Step.Kids.Length);
                           Word   : constant String := HBNF_IR.Text (Step, 1);
                           Mask   : String (1 .. N);
                           Mems   : HBNF_IR.Node_Vectors.Vector;
                           Resets : String_Vectors.Vector;
                        begin
                           for J in 1 .. N loop
                              declare
                                 Inner : constant HBNF_IR.Node_Access := Step.Kids (J).Kids (1);
                                 Sub   : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qrun");
                                 Text  : U;
                              begin
                                 Mask (J) := (if HBNF_IR.Has (Step.Kids (J), "required") then '1' else '0');
                                 Add_Steps (Idx, Inner, Dst, 0, Sub);
                                 Mems.Append (Sub);
                                 for S of Inner.Kids loop
                                    if HBNF_IR.Word_After (S, "into") /= "" then
                                       Append (Text, " " & Dst & Rust_Field (HBNF_IR.Word_After (S, "into")) & " = Default::default();");
                                    end if;
                                 end loop;
                                 Resets.Append (Text);
                              end;
                           end loop;
                           V := Any_Order_Node (ASCII.EOT & "_" & Img (K), (if Word = "choose" then 'C' elsif Word = "permute" then 'P' else ' '),
                                                Natural'Value (HBNF_IR.Text (Step, 2)), Natural'Value (HBNF_IR.Text (Step, 3)), Mask,
                                                Word = "some", Mems, Resets);
                           --  an any-order group is the step itself, not a step holding it
                           HBNF_IR.Add (Into, V);
                           K := K + N;
                        end;
                     elsif Op in "tree" | "yield" then
                        declare
                           Kept : String_Vectors.Vector;
                        begin
                           for S of Seq.Kids loop
                              if HBNF_IR.Op (S) = "as" then
                                 Kept.Append (To_Unbounded_String (HBNF_IR.Text (S, 1)));
                              end if;
                           end loop;
                           V := Template_Node (Step, Idx, Kept, Dst, Keep_Alternative);
                        end;
                     elsif Op = "reread" then
                        V := Reread_Node (Step, Skips, To_String (Rules (Idx).Name));
                     elsif Op = "scope" then
                        V := HBNF_IR.Make ("qscope");
                        Scopes := Scopes + 1;
                     elsif Op in "in-ctx" | "not-in-ctx" then
                        V := HBNF_IR.Make ("qtest");
                        HBNF_IR.Add (V, From_Node (Skips and then not Base_Blanks, Base));
                        HBNF_IR.Add (V, Node_With ("qwant", (if Op = "in-ctx" then "!" else ""), Ctx_Const (HBNF_IR.Text (Step, 1)),
                                                   (if Op = "in-ctx" then "in `" else "not in `"), HBNF_IR.Text (Step, 1)));
                     elsif Op = "as" and then HBNF_IR.Has (Step, "shared") then
                        declare
                           Tag : constant String := HBNF_IR.Text (Step, 1);
                           Local : constant Boolean :=
                             (for some S of Seq.Kids => HBNF_IR.Op (S) = "same" and then HBNF_IR.Text (S, 1) = Tag);
                        begin
                           V := HBNF_IR.Make ("qkeep");
                           HBNF_IR.Add (V, From_Node (Skips and then not Base_Blanks, Base));
                           HBNF_IR.Add (V, (if Local then Node_With ("qlocalvar", Rust_Snake (Tag)) else HBNF_IR.Make ("qnolocalvar")));
                           HBNF_IR.Add (V, Node_With ("qup", Up_Slot (To_String (Rules (Idx).Name), Tag, 'p'),
                                                      Up_Slot (To_String (Rules (Idx).Name), Tag, 'l')));
                        end;
                     elsif Op = "as" then
                        V := HBNF_IR.Make ("qas");
                        HBNF_IR.Add (V, From_Node (Skips and then not Base_Blanks, Base));
                        HBNF_IR.Add (V, Node_With ("qname", Rust_Snake (HBNF_IR.Text (Step, 1))));
                     elsif Op in "add" | "remove" then
                        V := Node_With ("qctxop", (if Op = "add" then "add" else "del"), Ctx_Const (HBNF_IR.Text (Step, 1)),
                                        Rust_Snake (HBNF_IR.Text (Step, 2)));
                     elsif Op = "bind" then
                        declare
                           Path : constant String := HBNF_IR.Quoted_Text (Step);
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
                           V := Node_With ("qbind", To_String (R), Ctx_Const (HBNF_IR.Text (Step, 1)));
                        end;
                     elsif Op = "same" then
                        declare
                           Tag : constant String := HBNF_IR.Text (Step, 1);
                           RN  : constant String := To_String (Rules (Idx).Name);
                        begin
                           V := Same_Step ((if HBNF_IR.Has (Step, "up") then "(" & Up_Slot (RN, Tag, 'p') & " as usize)"
                                            else Tag_Var ("cp", Tag)),
                                           (if HBNF_IR.Has (Step, "up") then "(" & Up_Slot (RN, Tag, 'l') & " as usize)"
                                            else Tag_Var ("cl", Tag)),
                                           Tag, HBNF_IR.Word_After (Step, "front"), HBNF_IR.Has (Step, "word"), HBNF_IR.Has (Step, "nocase"));
                        end;
                     else
                        V := Name_Step (Idx, Step, Dst);
                     end if;
                     if Op /= "any-order" then
                        HBNF_IR.Add (F, V);
                        HBNF_IR.Add (Into, F);
                     end if;
                  end;
               end if;
            end;
         end loop;
         --  what a `scope` bound ends with the run
         for Q in 1 .. Scopes loop
            HBNF_IR.Add (Into, HBNF_IR.Make ("qscend"));
         end loop;
      end Add_Steps;

      --  A struct sequence the IR describes.
      procedure Sequence_Body (Idx : Positive; Program : HBNF_IR.Node_Access) is
         use type HBNF_IR.Node_Access;
         R    : constant Rule := Rules (Idx);
         NM   : constant String := To_String (R.Name);
         Node : constant HBNF_IR.Node_Access := HBNF_IR.Plain_Sequence (Rules, Idx);
         Body_Node : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qseq");
      begin
         HBNF_IR.Sym (Body_Node, NM);
         HBNF_IR.Str (Body_Node, (if Assigns (R.Pattern) then "let mut" else "let"));
         HBNF_IR.Str (Body_Node, Rust_Type (NM));
         if (for some E of R.Pattern => E.Kind = Block and then E.Op = B_Any_Order and then HBNF_Grammar.Pick_Kind (E) = 'S') then
            raise Parse_Error with "rule `" & NM & "` has `choose ... with replacement`, which only the C backend generates";
         end if;
         if Node = null then
            HBNF_IR.Add (Body_Node, Element_Run (Idx, R.Pattern, 1, Natural (R.Pattern.Length), "r.", False));
         else
            declare
               Run : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qrun");
            begin
               Add_Steps (Idx, Node, "r.", 0, Run);
               HBNF_IR.Add (Body_Node, Run);
            end;
         end if;
         HBNF_IR.Add (Program, Body_Node);
      end Sequence_Body;

      --  An IR `choose`: each item a closure that returns whether it matched, tried in order; a failed one puts back what it
      --  took.  A `shared` item reads its steps, then tries its items in turn, each from just after them.  The whole body of a
      --  struct alternation (Acc "r."), or a choice inside a repeated group (Acc "e.").
      procedure Choice_Nodes
        (Idx : Positive; Node : HBNF_IR.Node_Access; Acc, Reset : String; Into : HBNF_IR.Node_Access)
      is
         use type HBNF_IR.Node_Access;
         Flat       : constant HBNF_IR.Node_Access := HBNF_IR.Flattened (Node);
         Tagged_Alt : constant Boolean :=
           (Writer_On or else Ast_On)
           and then (if Acc = "r." then Struct_Alt (Rules (Idx), Analyze (Rules, Idx))
                     else Entry_Alt (Rules (Idx), Analyze (Rules, Idx)));
         Next       : Positive := 1;    --  the number of the next branch in the order written

         function Reads (Seq : HBNF_IR.Node_Access) return Natural is (Natural (HBNF_IR.Elements (Seq).Length));

         function Offset (X : Positive) return Natural is
            N : Natural := 0;
         begin
            for Y in 1 .. X - 1 loop
               N := N + Reads (Flat.Kids (Y).Kids (1)) + 1;
            end loop;
            return N;
         end Offset;

         procedure Fields_Of (Item : HBNF_IR.Node_Access; Done : in out String_Vectors.Vector) is
         begin
            if HBNF_IR.Op (Item) = "seq" then
               for S of HBNF_IR.Elements (Item) loop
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

         function Flag (Op : String; On : Boolean) return HBNF_IR.Node_Access is
            F : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
         begin
            HBNF_IR.Sym (F, (if On then "yes" else "no"));
            return F;
         end Flag;

         function Item_Node (Item : HBNF_IR.Node_Access; Depth : Natural; Prefix : HBNF_IR.Node_Access := null)
                             return HBNF_IR.Node_Access
         is
            use type HBNF_IR.Node_Access;
            X : constant Positive := Next;
            F : constant HBNF_IR.Node_Access :=
              HBNF_IR.Make (if HBNF_IR.Op (Item) = "branch" then "qbranch" else "qshared");

            --  A run that holds nothing at all is not numbered; one that only skips is.
            procedure Run (Seq : HBNF_IR.Node_Access) is
               V : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Seq.Kids.Is_Empty then "qnorun" else "qrun");
            begin
               if not Seq.Kids.Is_Empty then
                  Add_Steps (Idx, Seq, Acc, Offset (X) + Depth, V, Prefix);
               end if;
               HBNF_IR.Add (F, V);
            end Run;
         begin
            Run (Item.Kids (1));
            if HBNF_IR.Op (Item) = "branch" then
               declare
                  T : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qtag");
               begin
                  --  a branch that ends in `->>` has the choice of the tree it became
                  if Tagged_Alt and then (Item.Kids (1).Kids.Is_Empty or else HBNF_IR.Op (Item.Kids (1).Kids.Last_Element) /= "tree")
                  then
                     HBNF_IR.Str (T, Acc);
                     HBNF_IR.Sym (T, HBNF_IR.Text (Item, 1));
                  end if;
                  if HBNF_IR.Has (Item, "follow") then
                     --  taken only if what follows can follow the choice
                     declare
                        G : constant HBNF_IR.Node_Access :=
                          HBNF_IR.Make (if Rules (Idx).Whitespace /= Null_Unbounded_String then "qfollowskip" else "qfollow");
                     begin
                        HBNF_IR.Sym (G, HBNF_IR.Word_After (Item, "follow"));
                        HBNF_IR.Add (F, G);
                     end;
                  else
                     HBNF_IR.Add (F, HBNF_IR.Make ("qfree"));
                  end if;
                  HBNF_IR.Add (F, T);
                  Next := Next + 1;
               end;
            else
               HBNF_IR.Add (F, Flag ("qcp", Ctx_On));
               declare
                  --  the items in turn, chained: each but the last with what a failed one puts back
                  function Chain (K : Positive) return HBNF_IR.Node_Access is
                     Last : constant Boolean := K = Natural (Item.Kids.Length);
                     M    : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Last then "qlast" else "qmid");
                     V    : constant HBNF_IR.Node_Access :=
                       Item_Node (Item.Kids (K), Depth + Reads (Item.Kids (1)), (if Prefix = null then Item.Kids (1) else Prefix));
                  begin
                     if not Last then
                        declare
                           Done : String_Vectors.Vector;
                           Text : U;
                        begin
                           Fields_Of (Item.Kids (K), Done);
                           for Fld of Done loop
                              Append (Text, " " & Acc & To_String (Fld) & " = Default::default();");
                           end loop;
                           HBNF_IR.Str (M, To_String (Text));
                        end;
                        HBNF_IR.Add (M, Flag ("qctx", Ctx_On));
                     end if;
                     HBNF_IR.Add (M, V);
                     if not Last then
                        HBNF_IR.Add (F, M);
                        return Chain (K + 1);
                     end if;
                     return M;
                  end Chain;
               begin
                  HBNF_IR.Add (F, Chain (2));
               end;
            end if;
            return F;
         end Item_Node;

         First : Boolean := True;
      begin
         HBNF_IR.Add (Into, Flag ("qcm", Ctx_On));
         for Item of Node.Kids loop
            declare
               M : constant HBNF_IR.Node_Access := HBNF_IR.Make (if First then "qfirst" else "qnext");
            begin
               if not First then
                  HBNF_IR.Str (M, (if Reset = "" then "" else " " & Reset & ";"));
                  HBNF_IR.Add (M, Flag ("qctx", Ctx_On));
               end if;
               HBNF_IR.Add (M, Item_Node (Item, 0));
               HBNF_IR.Add (Into, M);
               First := False;
            end;
         end loop;
      end Choice_Nodes;

      --  A struct alternation the IR describes.
      procedure Choice_Body (Idx : Positive; Program : HBNF_IR.Node_Access) is
         use type HBNF_IR.Node_Access;
         NM   : constant String := To_String (Rules (Idx).Name);
         Node : constant HBNF_IR.Node_Access := HBNF_IR.Plain_Choice (Rules, La, Idx);
         F    : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qalt-body");
      begin
         HBNF_IR.Sym (F, NM);
         HBNF_IR.Str (F, Rust_Type (NM));
         if Node = null then
            Alternation_Nodes (Idx, Rules (Idx).Pattern, "r.", "r = " & Rust_Type (NM) & "::default()", F);
         else
            Choice_Nodes (Idx, Node, "r.", "r = " & Rust_Type (NM) & "::default()", F);
         end if;
         HBNF_IR.Add (Program, F);
      end Choice_Body;

      --  A repetition, for languages/rust: the bounds, and either the whole loop over a referenced rule or what stands
      --  before and after the choice of a repeated group.
      procedure List_Body (Idx : Positive; Program : HBNF_IR.Node_Access) is
         use type HBNF_IR.Node_Access;
         R    : constant Rule := Rules (Idx);
         NM   : constant String := To_String (R.Name);
         RT   : constant String := Rust_Type (NM);
         E    : constant Element_Access := R.Pattern (1);
         List : constant HBNF_IR.Node_Access := HBNF_IR.Plain_List (Rules, La, Idx);
         Item : constant HBNF_IR.Node_Access := (if List = null then null else List.Kids (1));
         One  : constant HBNF_IR.Node_Access :=
           (if Item /= null and then HBNF_IR.Op (Item) = "seq" then Item.Kids.Last_Element else null);
         Empty_Ok : constant Boolean :=
           (if List = null then Repeated_Body_Nullable (Rules, E) else HBNF_IR.Has (List, "empty-ok"));
         Min : constant Natural := (if List = null then E.Min else Natural'Value (HBNF_IR.Text (List, 1)));
         Max : constant Integer :=
           (if List = null then E.Max
            elsif HBNF_IR.Text (List, 2) = "inf" then -1
            else Integer'Value (HBNF_IR.Text (List, 2)));

         function Node (Op : String) return HBNF_IR.Node_Access is
            F : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
         begin
            HBNF_IR.Sym (F, NM);
            HBNF_IR.Sym (F, Img (Min));
            return F;
         end Node;

         procedure Flag (F : HBNF_IR.Node_Access; Op : String; On : Boolean) is
            K : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
         begin
            HBNF_IR.Sym (K, (if On then "yes" else "no"));
            HBNF_IR.Add (F, K);
         end Flag;

         procedure Bound (F : HBNF_IR.Node_Access) is
         begin
            HBNF_IR.Sym (F, (if Max < 0 then "inf" else Img (Natural (Max))));
         end Bound;
      begin
         if E.Kind = Name then
            declare
               F        : constant HBNF_IR.Node_Access := Node ("list-body");
               One_Name : constant String := (if One /= null then HBNF_IR.Text (One, 1) else To_String (E.Name));
               Step     : constant HBNF_IR.Node_Access := HBNF_IR.Make ((if Is_Core (One_Name) then "rlist" else "call"));
            begin
               Bound (F);
               Flag (F, "skip", (if One /= null then HBNF_IR.Op (Item.Kids (1)) = "skip"
                                 else R.Whitespace /= Null_Unbounded_String));
               Flag (F, "eof", not Empty_Ok);
               if Is_Core (One_Name) then
                  HBNF_IR.Add (Step, HBNF_IR.Reference_Step (Rules, NM, One_Name, "", Kept => False));
               else
                  HBNF_IR.Str (Step,
                    (if One = null then Rule_Call (NM, E, Rule_Fn (Rust_Snake (One_Name)) & "(p)")
                     else Rule_Call_Named (NM, One_Name, HBNF_IR.Quoted_Text (One),
                                           Rule_Fn (Rust_Snake (One_Name)) & "(p)")));
               end if;
               HBNF_IR.Add (F, Step);
               Flag (F, "progress", Empty_Ok);
               HBNF_IR.Add (Program, F);
            end;
         elsif E.Kind = Group then
            declare
               Head  : constant HBNF_IR.Node_Access := Node ("list-head");
               Tail  : constant HBNF_IR.Node_Access := Node ("list-tail");
               Entry_Is : constant HBNF_IR.Node_Access := HBNF_IR.Make ("entry");
               Span  : constant HBNF_IR.Node_Access := HBNF_IR.Make ("span");
            begin
               Bound (Head);
               if Lit_Only (E.Items) then
                  HBNF_IR.Sym (Entry_Is, "lit");
               else
                  HBNF_IR.Str (Entry_Is, RT);
               end if;
               HBNF_IR.Add (Head, Entry_Is);
               Flag (Tail, "ctx", Ctx_On);
               HBNF_IR.Sym (Span, (if not Has_Span (Analyze (Rules, Idx)) or else Lit_Only (E.Items) then "none"
                                   elsif R.Whitespace /= Null_Unbounded_String then "ws" else "exact"));
               HBNF_IR.Add (Tail, Span);
               Flag (Tail, "progress", Empty_Ok);
               HBNF_IR.Add (Program, Head);
               HBNF_IR.Add (Program, Tail);
               declare
                  Left  : constant Boolean := R.Left_Bases > 0;
                  F     : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Left then "qleft-body" else "qin-body");
                  Reset : constant String := (if Lit_Only (E.Items) then "" else "e = " & RT & "Entry::default()");

                  --  Left recursion, as a loop: the first entry is a base, each later one a tail.
                  procedure Half (Op : String; Choice : HBNF_IR.Node_Access; Els : Element_Vectors.Vector; Off : Natural) is
                     H : constant HBNF_IR.Node_Access := HBNF_IR.Make (Op);
                  begin
                     if Item = null then
                        Alternation_Nodes (Idx, Els, "e.", Reset, H, Off);
                     else
                        Choice_Nodes (Idx, Choice, "e.", Reset, H);
                     end if;
                     HBNF_IR.Add (F, H);
                  end Half;
               begin
                  HBNF_IR.Sym (F, NM);
                  if Left then
                     Half ("qbase", (if Item = null then null else Item.Kids (1)), Base_Branches (R), 0);
                     Half ("qrest", (if Item = null then null else Item.Kids (2)), Tail_Branches (R),
                           Natural (Alt_Labels_Count (Base_Branches (R))));
                     Flag (F, "qctx", Ctx_On);
                  elsif Item = null then
                     Alternation_Nodes (Idx, E.Items, "e.", Reset, F);
                  else
                     Choice_Nodes (Idx, Item, "e.", Reset, F);
                  end if;
                  HBNF_IR.Add (Program, F);
               end;
            end;
         else
            HBNF_IR.Add (Program, Node ("list-none"));
         end if;
      end List_Body;


      --  `x = y`, for languages/rust: a core scalar, another rule's value, or one that is not also something else.
      procedure Alias_Body (Idx : Positive; Program : HBNF_IR.Node_Access) is
         NM     : constant String := To_String (Rules (Idx).Name);
         Node   : constant HBNF_IR.Node_Access := HBNF_IR.Alias_Of (Rules, Idx);
         Target : constant String := HBNF_IR.Text (Node, 1);
         Except : constant String := HBNF_IR.Word_After (Node, "except");
         F      : constant HBNF_IR.Node_Access :=
           HBNF_IR.Make (if HBNF_IR.Has (Node, "core") then "ralias" elsif Except /= "" then "qaexcept" else "qacall");
      begin
         HBNF_IR.Sym (F, NM);
         if HBNF_IR.Has (Node, "core") then
            HBNF_IR.Add (F, HBNF_IR.Reference_Step (Rules, NM, Target, "", Kept => False));
         elsif Except /= "" then
            HBNF_IR.Str (F, Rule_Fn (Rust_Snake (Target)));
            HBNF_IR.Str (F, Rule_Fn (Rust_Snake (Except)));
            HBNF_IR.Str (F, Target);
            HBNF_IR.Str (F, Except);
            --  how the input is made to end where the first one did
            HBNF_IR.Str (F, (if Is_Hosted then "full.cut(end)" else "&full[..end]"));
         else
            HBNF_IR.Str (F, Rule_Call_Named (NM, Target, HBNF_IR.Quoted_Text (Node), Rule_Fn (Rust_Snake (Target)) & "(p)"));
         end if;
         HBNF_IR.Add (Program, F);
      end Alias_Body;

      --  A scalar union (str | word, ipv4 | ipv6): each branch as one scalar read, or another rule's; the first that
      --  matches yields the value.
      procedure Union_Body (Idx : Positive; Program : HBNF_IR.Node_Access) is
         use type HBNF_IR.Node_Access;
         NM   : constant String := To_String (Rules (Idx).Name);
         P    : constant Element_Vectors.Vector := Rules (Idx).Pattern;
         Node : constant HBNF_IR.Node_Access := HBNF_IR.Plain_Choice (Rules, La, Idx);
         F    : constant HBNF_IR.Node_Access := HBNF_IR.Make ("qunion");

         procedure Branch (Core : Boolean; Name : String) is
            B : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Core then "runion" else "qucall");
         begin
            if Core then
               HBNF_IR.Add (B, HBNF_IR.Reference_Step (Rules, NM, Name, "", Kept => False));
            else
               HBNF_IR.Str (B, "parse_" & Rust_Snake (Name));
            end if;
            HBNF_IR.Add (F, B);
         end Branch;
      begin
         HBNF_IR.Sym (F, NM);
         if Node /= null then
            for Br of HBNF_IR.Flattened (Node).Kids loop
               declare
                  Step : constant HBNF_IR.Node_Access := Br.Kids (1).Kids.Last_Element;
               begin
                  Branch (HBNF_IR.Op (Step) = "scan", HBNF_IR.Text (Step, 1));
               end;
            end loop;
         else
            --  a union the IR does not hold as a choice: the first element of each alternative
            declare
               St : Natural := 1;
            begin
               for K in 1 .. Natural (P.Length) + 1 loop
                  if K > Natural (P.Length) or else P (K).Kind = Alt then
                     if St <= K - 1 and then P (St).Kind = Name then
                        Branch (Is_Core (To_String (P (St).Name)), To_String (P (St).Name));
                     end if;
                     St := K + 1;
                  end if;
               end loop;
            end;
         end if;
         HBNF_IR.Add (Program, F);
      end Union_Body;

      procedure Emit_Rule_Parser (Idx : Natural; Buf : in out U) is
         R  : constant Rule := Rules (Idx);
         P  : constant Element_Vectors.Vector := R.Pattern;
         NM : constant String := To_String (R.Name);
         Is_List : constant Boolean := Natural (P.Length) = 1
           and then (P (1).Min /= 1 or else P (1).Max /= 1);
         SU : constant String :=
           (if not Is_List then Scalar_Union_Type (Rules, P) else "");

      begin
         --  the bodies languages/rust writes: a scanner's, and a choice of literals
         if HBNF_Lang.Has ("body:" & NM) then
            Append (Buf, HBNF_Lang.Text ("body:" & NM));
            return;
         end if;
         if Is_List then
            --  Only a repeated group is left here: languages/rust writes the loop, and the choice inside it.
            Append (Buf, HBNF_Lang.Text ("head:" & NM));
            Append (Buf, Numbered (HBNF_Lang.Text ("inner:" & NM)));
            Append (Buf, HBNF_Lang.Text ("tail:" & NM));
         elsif (Natural (P.Length) = 1 and then P (1).Kind = Name) or else SU /= "" then
            Append (Buf, HBNF_Lang.Text ("body:" & NM));      --  an alias or a scalar union: languages/rust writes it
         elsif Has_Alt (P) then
            Append (Buf, Numbered (HBNF_Lang.Text ("alt:" & NM)));
         else
            Append (Buf, Numbered (HBNF_Lang.Text ("seq:" & NM)));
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
      --  what languages/rust writes of the parser: a program of its own, the IR nodes of the rules it has a form for
      declare
         use type HBNF_IR.Node_Access;
         Program : constant HBNF_IR.Node_Access := HBNF_IR.Make ("program");
      begin
         for I in 1 .. N loop
            declare
               NM      : constant String := To_String (Rules (I).Name);
               P       : constant Element_Vectors.Vector := Rules (I).Pattern;
               Scanner : constant HBNF_IR.Node_Access := HBNF_IR.Scanner (Rules, I, Can_Be_Empty (NM));
            begin
               if Emit_Value_Type (Rules (I)) /= "" then
                  --  a rule with a value of its own, where it has a parse function
                  if not (Is_Char_Rule (Rules, NM) and then (Is_Core_Name (NM) or else not Is_Char_Token (Rules, NM))) then
                     Valued_Body (I, Program);
                  end if;
               elsif Scanner /= null then
                  declare
                     F : constant HBNF_IR.Node_Access := HBNF_IR.Make ("scanner-body");
                  begin
                     HBNF_IR.Sym (F, NM);
                     HBNF_IR.Str (F, (if HBNF_IR.Op (Scanner) = "native" then Jet_Fn (NM) else Scan_Sel (Rules, NM)));
                     if not HBNF_IR.Has (Scanner, "may-be-empty") then
                        HBNF_IR.Str (F, (if HBNF_IR.Op (Scanner) = "native" then "a " else "") & NM);
                     end if;
                     HBNF_IR.Add (Program, F);
                  end;
               elsif Natural (P.Length) = 1 and then (P (1).Min /= 1 or else P (1).Max /= 1) then
                  List_Body (I, Program);
               elsif Is_Pure_Literal_Alt (P) then
                  declare
                     F : constant HBNF_IR.Node_Access := HBNF_IR.Make ("literal-body");
                  begin
                     HBNF_IR.Sym (F, NM);
                     HBNF_IR.Add (F, HBNF_IR.Literal_Choice (Rules, I));
                     HBNF_IR.Add (Program, F);
                  end;
               elsif Natural (P.Length) = 1 and then P (1).Kind = Name then
                  Alias_Body (I, Program);
               elsif Scalar_Union_Type (Rules, P) /= "" then
                  Union_Body (I, Program);
               elsif Has_Alt (P) then
                  Choice_Body (I, Program);
               else
                  Sequence_Body (I, Program);
               end if;
            end;
         end loop;
         --  what a parser has beside its rules
         declare
            S  : constant HBNF_IR.Node_Access := HBNF_IR.Make ("support");
            Gs : constant HBNF_IR.Node_Access := HBNF_IR.Make ("guards");
            W  : HBNF_IR.Node_Access;

            --  the scanner that skips the white space of grammar Gx, if it has one
            procedure Loop_Of (Into : HBNF_IR.Node_Access; Name : String) is
            begin
               if Name /= "" then
                  HBNF_IR.Add (Into, Node_With ("wsloop", Rust_Snake (Name)));
               end if;
            end Loop_Of;
         begin
            --  The guards `/` sets where a union needs backtracking (first match wins, as RFC 3986 section 3.2.2 settles
            --  `host`): is the next code point one that can follow the choice?
            for G in 1 .. HBNF_Grammar.Guard_Count loop
               declare
                  Rs  : constant HBNF_Grammar.Guard_Range_Array := HBNF_Grammar.Guard_Ranges (G);
                  Eoi : constant Boolean := HBNF_Grammar.Guard_Eoi (G);
                  V   : constant HBNF_IR.Node_Access := HBNF_IR.Make (if Rs'Length = 0 then "gend" else "gset");
                  Rg  : constant HBNF_IR.Node_Access := HBNF_IR.Make ("granges");
               begin
                  HBNF_IR.Sym (V, Img (G));
                  if Rs'Length = 0 then
                     HBNF_IR.Str (V, (if Eoi then "self.pos >= self.text.len()" else "false"));
                  else
                     HBNF_IR.Str (V, (if Eoi then "true" else "false"));
                     for R of Rs loop
                        HBNF_IR.Add (Rg, Node_With ("grange", Natural'Image (R.Lo), Natural'Image (R.Hi)));
                     end loop;
                     HBNF_IR.Add (V, Rg);
                  end if;
                  HBNF_IR.Add (Gs, V);
               end;
            end loop;
            HBNF_IR.Add (S, Gs);
            HBNF_IR.Add (S, Flag_Node ("nocase", Has_No_Case (Rules)));
            HBNF_IR.Add (S, Flag_Node ("boundary", HBNF_Grammar.Uses_Boundary (Rules)));
            if HBNF_Grammar.Uses_Switch then
               W := HBNF_IR.Make ("wsswitch");
               declare
                  Ks : constant HBNF_IR.Node_Access := HBNF_IR.Make ("wsarms");
               begin
                  for Gx in 1 .. HBNF_Grammar.Switch_Count loop
                     declare
                        Arm : constant HBNF_IR.Node_Access := HBNF_IR.Make ("wsarm");
                     begin
                        HBNF_IR.Sym (Arm, Img (Gx));
                        Loop_Of (Arm, HBNF_Grammar.Switch_Ws (Rules, Gx));
                        HBNF_IR.Add (Ks, Arm);
                     end;
                  end loop;
                  HBNF_IR.Add (W, Ks);
                  Loop_Of (W, HBNF_Grammar.Switch_Ws (Rules, 0));
               end;
            elsif Ws_Name = "" then
               W := HBNF_IR.Make ("wsnone");
            else
               W := Node_With ("wsone", Rust_Snake (Ws_Name));
            end if;
            HBNF_IR.Add (S, W);
            HBNF_IR.Add (S, Flag_Node ("frames", HBNF_Grammar.Uses_Frames));
            HBNF_IR.Add (Program, S);
         end;
         --  the function of each rule that has a body to run, around it
         for I in 1 .. N loop
            declare
               NM : constant String := To_String (Rules (I).Name);
            begin
               if not (Is_Char_Rule (Rules, NM) and then (Is_Core_Name (NM) or else not Is_Char_Token (Rules, NM)))
                 and then not (Rules (I).Pattern.Is_Empty and then Rules (I).Jet_Code = Null_Unbounded_String)
               then
                  declare
                     W    : constant HBNF_IR.Node_Access := HBNF_IR.Make ("wrap");
                     Span : constant Boolean := Analyze (Rules, I).Kind = Struct and then Has_Span (Analyze (Rules, I));
                  begin
                     HBNF_IR.Sym (W, NM);
                     HBNF_IR.Str (W, Rule_Fn (Rust_Snake (NM)));
                     HBNF_IR.Str (W, Ret_Type (I));
                     HBNF_IR.Sym (W, Img (I));
                     HBNF_IR.Str (W, Rust_Snake (NM));
                     HBNF_IR.Add (W, Flag_Node ("qctx", Ctx_On));
                     HBNF_IR.Add (W, HBNF_IR.Make (if not Span then "nospan"
                                                   elsif Rules (I).Whitespace /= Null_Unbounded_String then "spanskip"
                                                   else "spanat"));
                     HBNF_IR.Add (Program, W);
                  end;
               end if;
            end;
         end loop;
         --  the rules an error names, by number (a rule the reader made up for a group or an option is left out)
         declare
            T : constant HBNF_IR.Node_Access := HBNF_IR.Make ("names");
         begin
            HBNF_IR.Sym (T, Img (N + 1));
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
                  HBNF_IR.Add (T, Node_With ("rn", (if Hidden then "" else NM)));
               end;
            end loop;
            HBNF_IR.Add (Program, T);
         end;
         HBNF_Lang.Run ("rust", Rules, Program);
      end;
      declare
         Nocase  : U;
         Skip_Ws : U;
      begin
         Append (Nocase, HBNF_Lang.Text ("support:methods"));
         Append (Skip_Ws, HBNF_Lang.Text ("support:skip"));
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
                 & (if HBNF_Grammar.Nested_Rewrite_Rule /= "" then "            if e.kind == 4 { continue; }" & LF else "")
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
                 & (if HBNF_Grammar.Nested_Rewrite_Rule = "" then "" else
                      "    // what a rewrite made of the bytes at..at+n, at this depth of rewrites: an entry, undone with the match" & LF
                    & "    fn cx_rw_put(&mut self, at: usize, n: usize, v: &str) {" & LF
                    & "        self.cx_log.push(CxEntry { c: " & (if Any_Tree (Rules) then "self.td" else "0")
                    & ", kind: 4, name: v.to_string(), was: n as u32, prev_val: None, new_val: None, delta: at as i64, shadow: false });" & LF
                    & "    }" & LF
                    & "    // the text of at..at+n, with what the rewrites inside it made in place of what they matched" & LF
                    & "    fn cx_rw(&self, at: usize, n: usize) -> String {" & LF
                    & "        let end = at + n;" & LF
                    & "        let mut low = end;" & LF
                    & "        let mut inner: Vec<&CxEntry> = Vec::new();" & LF
                    & "        for e in self.cx_log.iter().rev() {" & LF
                    & "            if e.kind != 4 || e.c != " & (if Any_Tree (Rules) then "self.td" else "0") & " { continue; }" & LF
                    & "            let (es, ee) = (e.delta as usize, e.delta as usize + e.was as usize);" & LF
                    & "            if ee <= at && e.was != 0 { break; }" & LF
                    & "            if es < at || ee > low { continue; }" & LF
                    & "            inner.push(e);" & LF
                    & "            low = es;" & LF
                    & "        }" & LF
                    & "        let mut out = String::new();" & LF
                    & "        let mut done = at;" & LF
                    & "        for e in inner.iter().rev() {" & LF
                    & "            out.push_str(&self.text[done..e.delta as usize]);" & LF
                    & "            out.push_str(&e.name);" & LF
                    & "            done = e.delta as usize + e.was as usize;" & LF
                    & "        }" & LF
                    & "        out.push_str(&self.text[done..end]);" & LF
                    & "        out" & LF
                    & "    }" & LF
                    & "    // the same, indented line by line, for a splice alone on its line" & LF
                    & "    #[allow(dead_code)]" & LF
                    & "    fn cx_rw_ind(&self, at: usize, n: usize, indent: &str, newline: bool) -> String {" & LF
                    & "        let v = self.cx_rw(at, n);" & LF
                    & "        let mut out = String::new();" & LF
                    & "        for l in v.split_inclusive('\n') { if l != ""\n"" { out.push_str(indent); } out.push_str(l); }" & LF
                    & "        if newline && !v.is_empty() && !v.ends_with('\n') { out.push('\n'); }" & LF
                    & "        out" & LF
                    & "    }" & LF
                    & (if not Any_Tree (Rules) then "" else
                         "    // a text a `->>` made is gone: what was recorded of it goes too" & LF
                       & "    fn cx_rw_drop(&mut self, m: usize, depth: usize) {" & LF
                       & "        let mut i = m;" & LF
                       & "        while i < self.cx_log.len() {" & LF
                       & "            if self.cx_log[i].kind == 4 && self.cx_log[i].c > depth { self.cx_log.remove(i); } else { i += 1; }" & LF
                       & "        }" & LF
                       & "    }" & LF))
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
                 & (if HBNF_Grammar.Nested_Rewrite_Rule /= ""
                    then "            if tmp[k].kind == 4 { self.cx_log.push(tmp[k].clone()); continue; }" & LF else "")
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
         Append (Res, HBNF_Lang.Text ("support:frames"));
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
                     Append (Res, HBNF_Lang.Text ("wrap:" & NM));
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
      Append (Res, HBNF_Lang.Text ("support:names"));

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
