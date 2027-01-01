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

package body HBNF_Zig is

   use Ada.Strings.Unbounded;
   use HBNF_Grammar;
   use HBNF_Compilable;
   use HBNF_Shape;

   subtype U is Unbounded_String;

   LF : constant Character := ASCII.LF;

   --  A whole-file template whose one hole is the root rule's type.  The
   --  `@ROOT_TYPE@` substitution these two templates used is now
   --  `{{&root_type}}` like every other hole (RFCPLAN.md step 3b).
   function Render_Root (Name, Root_T : String) return String is
      V : HBNF_Template.Context := HBNF_Template.View;
   begin
      HBNF_Template.Put (V, "root_type", Root_T);
      return HBNF_Template.Render_File (Name, V);
   end Render_Root;


   --  The Zig type for a built-in core rule, or "" if not a core scalar.
   function Scalar_Zig_Type (Name : String) return String is
   begin
      if Name = "str" or else Name = "atom" or else Name = "word" then
         return "[]const u8";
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
               if HBNF_Grammar.Int_Bits (Name) > 0 then   --  1 to 64, or a diagnostic
                  return (if P = 'u' then "u" else "i") & R;
               end if;
            end if;
         end;
      end if;
      return "";
   end Scalar_Zig_Type;

   --  A labeled block nothing breaks out of is an error in Zig ("unused block
   --  label"): a branch whose every element cannot fail, as a token that can
   --  match the empty text cannot, has no break.  Drop the label then.
   --  Header is the text that opened the block, at Start in Buf; Brk is the
   --  statement that would leave it.
   procedure Drop_Unused_Label
     (Buf : in out Unbounded_String; Start : Natural;
      Header, Brk, Replacement : String)
   is
      Seg  : constant String :=
        Slice (Buf, Start + 1 + Header'Length, Length (Buf));
      Used : Boolean := False;
   begin
      for I in Seg'Range loop
         if I + Brk'Length - 1 <= Seg'Last
           and then Seg (I .. I + Brk'Length - 1) = Brk
           and then (I + Brk'Length > Seg'Last
                     or else Seg (I + Brk'Length) not in
                       'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_')
         then
            Used := True;
            exit;
         end if;
      end loop;
      if not Used then
         Replace_Slice (Buf, Start + 1, Start + Header'Length, Replacement);
      end if;
   end Drop_Unused_Label;

   --  A snake_case identifier from a schema name ('-' -> '_', upper -> lower).
   function Zig_Snake (S : String) return String is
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
   end Zig_Snake;

   --  A PascalCase type name from a schema name ('-' / '_' split a word).
   function Zig_Type (S : String) return String is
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
            --  separator keeps an `_` (as in the Rust backend)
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
      return To_String (Buf);
   end Zig_Type;

   function Type_Key (S : String) return String is (Zig_Type (S));

   --  A field name: snake_case, with the dialect prefix if it is a Zig keyword.
   function Zig_Field (S : String) return String is
      N : constant String := Zig_Snake (S);
   begin
      if N = "align" or else N = "allowzero" or else N = "and"
        or else N = "anyframe" or else N = "anytype" or else N = "asm"
        or else N = "async" or else N = "await" or else N = "break"
        or else N = "callconv" or else N = "catch" or else N = "comptime"
        or else N = "const" or else N = "continue" or else N = "defer"
        or else N = "else" or else N = "enum" or else N = "errdefer"
        or else N = "error" or else N = "export" or else N = "extern"
        or else N = "fn" or else N = "for" or else N = "if"
        or else N = "inline" or else N = "linksection" or else N = "noalias"
        or else N = "nosuspend" or else N = "opaque" or else N = "or"
        or else N = "orelse" or else N = "packed" or else N = "pub"
        or else N = "resume" or else N = "return" or else N = "struct"
        or else N = "suspend" or else N = "switch" or else N = "test"
        or else N = "threadlocal" or else N = "try" or else N = "union"
        or else N = "unreachable" or else N = "usingnamespace"
        or else N = "var" or else N = "volatile" or else N = "while"
        or else N = "true" or else N = "false" or else N = "null"
        or else N = "undefined" or else N = "void" or else N = "noreturn"
        or else N = "type" or else N = "anyerror"
      then
         return HBNF_Grammar.Dialect_Prefix & N;     --  `fn` is `hyper_fn`
      end if;
      return N;
   end Zig_Field;

   --  Escape a literal for a Zig string literal.  Zig's `\x` takes exactly
   --  two hex digits, so `\xNN` is safe for any non-printable byte; the named
   --  controls use their short forms.
   function Zig_Escape (S : String) return String is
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
   end Zig_Escape;

   --  Unique enumerator names for a literal list.  Each literal is mapped
   --  through Zig_Field and then any non-alphanumeric folded to '_', so
   --  "tlsv1.0" -> "tlsv1_0".  A name that is empty, all '_', or begins with
   --  a digit (pure punctuation like "*" or "!=") becomes `op<pos>`; and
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
            Base : constant String := Fold (Zig_Field (To_String (Lits (I))));
            N    : U;
         begin
            if Base = "" or else (for all C of Base => C = '_')
              or else Base (Base'First) in '0' .. '9'
            then
               N := To_Unbounded_String ("op" & Img (I));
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
   --  Where each tag a `->>` template may name was declared in the alternative being written: the tag and the
   --  number of the sequence that holds its variables (a tag bound in a group is in the group's sequence).
   Tree_Tag_Name : String_Vectors.Vector;
   Tree_Tag_Sid  : String_Vectors.Vector;

   --  Whether the `->>` template T names the tag Tag (a word outside its strings).
   function Template_Mentions (T, Tag : String) return Boolean is
      K : Natural := T'First;
   begin
      while K <= T'Last loop
         if T (K) = '"' then
            K := K + 1;
            while K <= T'Last and then T (K) /= '"' loop
               if T (K) = '\' then
                  K := K + 1;
               end if;
               K := K + 1;
            end loop;
            K := K + 1;
         elsif T (K) in ' ' | ASCII.HT then
            K := K + 1;
         else
            declare
               S0 : constant Natural := K;
            begin
               while K <= T'Last and then T (K) not in ' ' | ASCII.HT | '"' loop
                  K := K + 1;
               end loop;
               if T (S0 .. K - 1) = Tag then
                  return True;
               end if;
            end;
         end if;
      end loop;
      return False;
   end Template_Mentions;

   --  Whether a `->>` anywhere in the elements (groups too) names the tag.
   function Tree_Mentions
     (V : HBNF_Grammar.Element_Vectors.Vector; Tag : String) return Boolean is
   begin
      for E of V loop
         if E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Tree
           and then Template_Mentions (To_String (E.Code), Tag)
         then
            return True;
         elsif E.Kind = HBNF_Grammar.Group and then Tree_Mentions (E.Items, Tag) then
            return True;
         end if;
      end loop;
      return False;
   end Tree_Mentions;

   --  Whether a `->` anywhere in the elements (groups too) splices the tag; with Tag "", whether one has a splice alone
   --  on its line (the parser then has hbnf_ind).
   function Yield_Mentions
     (V : HBNF_Grammar.Element_Vectors.Vector; Tag : String) return Boolean is
   begin
      for E of V loop
         if E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Yield
           and then (for some P of E.Parts =>
                       (if Tag = "" then P.Standalone
                        else P.Kind = HBNF_Grammar.Part_Tag and then To_String (P.Text) = Tag))
         then
            return True;
         elsif E.Kind = HBNF_Grammar.Group and then Yield_Mentions (E.Items, Tag) then
            return True;
         end if;
      end loop;
      return False;
   end Yield_Mentions;

   function Has_Yield_Top (V : HBNF_Grammar.Element_Vectors.Vector) return Boolean is
     (for some E of V => E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Yield);

   --  Whether the rule's own alternatives hold a `->>`.
   function Has_Tree_Top (V : HBNF_Grammar.Element_Vectors.Vector) return Boolean is
     (for some E of V => E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Tree);
   Hosted_Types : U;
   Hosted_Walks : U;                --  the bit rules with a walk_<rule>, space-separated
   Hosted_Acts  : Boolean := False; --  some %action to run after the text is read
   Hosted_Code  : U;
   Is_Hosted    : Boolean := False;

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

   function Guard_Slot (K : Natural) return String is ("p.fs.items[p.fb + " & Img (K) & "]");

   --  A number expression of a rule with a frame (`k + 1`) as Zig: the names are
   --  slots of the frame, which is the top of p.fs from p.fb.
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
               Append (R, "p.fs.items[p.fb + "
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

   --  The Zig expression that parses a reference to a rule (Call is the call of
   --  the rule's function, an error union).  A rule with parameters that are
   --  numbers runs in a frame the reference makes from its arguments, worked out
   --  in the frame it stands in.
   function Rule_Call
     (Owner : String; E : Element_Access; Call : String) return String
   is
      Callee : constant HBNF_Grammar.Frame_Info :=
        HBNF_Grammar.Frame_Of (To_String (E.Name));
      Args   : Unbounded_String;
      Set    : Unbounded_String;
      N      : Natural := 0;
      Text   : constant String := To_String (E.Args);
      Start  : Natural := Text'First;
      Depth  : Natural := 0;

      procedure One (A : String) is
      begin
         Append (Args, "const a" & Img (N) & "_: i64 = " & Frame_Expr (Owner, A) & "; ");
         Append (Set, " p.fs.items[p.fb + " & Img (N) & "] = a" & Img (N) & "_;");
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
         return "(blk: { " & To_String (Args) & "const ob_ = try p.fpush(" & Img (Slots) & ");"
           & To_String (Set) & " const r_ = " & Call & "; p.fpop(ob_); break :blk r_; })";
      end;
   end Rule_Call;

   function Scan_Fn (Rule : String) return String is
     ("scan_" & Zig_Snake (Rule));

   --  The scanner a phrase rule calls for a token rule: the host's, or the one of a grammar the parser switches to that replaces it,
   --  while that grammar is in force (`(if (p.g == 1) &scan_x_n else &scan_n)`: a function is a comptime value, its address is not).
   function Scan_Sel (Rules : HBNF_Grammar.Rule_Vectors.Vector; Rule : String) return String is
      Res : Unbounded_String := To_Unbounded_String (Scan_Fn (Rule));
      Alt : Boolean := False;
   begin
      if HBNF_Grammar.Uses_Switch and then HBNF_Grammar.Grammar_Of (Rule) = 0 then
         for K in 1 .. HBNF_Grammar.Switch_Count loop
            if HBNF_Grammar.Is_Switch_Target (K) then
               declare
                  Full : constant String := HBNF_Grammar.Switch_Prefix (K) & "--" & Rule;
               begin
                  if HBNF_Grammar.Is_Token_Override (Rules, Full) then
                     Res := To_Unbounded_String
                       ("(if (p.g == " & Img (K) & ") &" & Scan_Fn (Full) & " else "
                        & (if Alt then To_String (Res) else "&" & To_String (Res)) & ")");
                     Alt := True;
                  end if;
               end;
            end if;
         end loop;
      end if;
      return To_String (Res);
   end Scan_Sel;

   function Parse_Fn (Rule : String) return String is
     (Rule_Fn (Zig_Snake (Rule)));

   --  The Zig type a rule reference denotes: a core scalar inlines; any
   --  other reference resolves to the referenced rule's own type name.
   function Zig_Type_Of (Rules : Rule_Vectors.Vector; Ref : String)
     return String is
      S : constant String := Scalar_Zig_Type (Ref);
   begin
      if S /= "" then
         return S;
      end if;
      if Find (Rules, Ref) = 0 and then not HBNF_Grammar.Is_Wire_Rule (Ref) then
         raise Parse_Error with "undefined rule: " & HBNF_Grammar.Spelled (Ref)
           & (if HBNF_Grammar.Spelled (Ref) /= Ref then ", which no `::=` defines" else "");
      end if;
      return Zig_Type (Ref);
   end Zig_Type_Of;

   --  The underlying scalar Zig type a rule name resolves to, chasing
   --  single-name aliases and scanner actions to their target (so `str | word` and
   --  `ipv4 | ipv6` both collapse to `[]const u8`).  "" if not scalar.
   function Resolve_Type
     (Rules : Rule_Vectors.Vector; N : String; Depth : Natural := 0)
     return String is
      C : constant String := Scalar_Zig_Type (N);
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
               return "[]const u8";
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
   --  the same scalar Zig type, that type (a scalar union); else "".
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

   --  The Zig type of the value a rule makes: the one it declares (`name :: u32 = ...`), or `u8` for a rule that only holds an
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
      --  a rule with a `->` yields text: always a struct, so that it has the member `str`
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
                       Inline_Type => To_Unbounded_String (Zig_Type_Of (Rules, HBNF_IR.Text (Ty, 1))));
            else
               return (Kind        => Scalar,
                       Inline_Type => To_Unbounded_String ("[]const u8"));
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

   --  Structs and lists both name a type.  Zig's lazy analysis lets a
   --  declaration refer to a type declared later, so only a genuine
   --  by-value embedding imposes an ordering constraint (and, transitively,
   --  the infinite-type cycle the sort below guards against).
   function Is_Type (Info : Rule_Info) return Boolean is
     (Info.Kind = Struct or else Info.Kind = List);

   --  A struct member embedded by value; a list is a `[]T` slice (and a
   --  reference to a list is its slice alias), so neither embeds by value.
   function Is_By_Value (Info : Rule_Info) return Boolean is
     (Info.Kind = Struct);

   --  Contexts (RFCPLAN.md decision 13): named sets of names the parser keeps while it
   --  reads, which a `%bind` adds to, a `?` asks, and a failed branch, rule or `%scope`
   --  puts back to what they were.
   function Ctx_On return Boolean is (HBNF_Grammar.Context_Count > 0);

   --  The grammar wrote this scanner in Zig (`ws = Zig { ... }`): a core scanner
   --  (`word`, `int`, `str`, `ws`) with such a body runs it instead of the built-in one.
   function Has_Zig_Body (Nm : String) return Boolean is
     (HBNF_Grammar.Jet_Body (Nm, HBNF_Grammar.Zig_Target) /= "");
   function Ctx_Const (Name : String) return String is
     ("CTX_" & Ada.Characters.Handling.To_Upper (Zig_Snake (Name)));
   Cx_Seq : Natural := 0;   --  a name for each mark, since a Zig scope may not shadow

   --  The by-value edges of the tree-type graph, for the one cycle detector
   --  in HBNF_Compilable; the edges it picks to make indirect come back.
   function Back_Edges_Zig (Rules : Rule_Vectors.Vector)
     return HBNF_Compilable.Edge_Vectors.Vector
   is
      N     : constant Natural := Natural (Rules.Length);
      Infos : Info_Vectors.Vector;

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

      --  Whether only some alternatives of the choice that owns this member hold it (the IR's `partial`).
      function Is_Partial (Owner : Natural; Member : U) return Boolean is
         Info : constant Rule_Info := Infos (Owner);
      begin
         return Info.Kind = Struct and then (for some M of Info.Members => M.Name = Member and then M.Partial);
      end Is_Partial;

      --  The by-value edges of the tree-type graph, for the one cycle
      --  detector in HBNF_Compilable.  Only a struct's non-list member and a
      --  scalar's alias are edges: a list field holds a `[]T` slice, which is
      --  indirect, so it imposes no order.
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
         E_All : constant HBNF_Compilable.Edge_Vectors.Vector := By_Value_Edges;
         R : HBNF_Compilable.Edge_Vectors.Vector :=
           HBNF_Compilable.Back_Edges (N, E_All);
      begin
         --  Compact nodes: a struct-valued field that only some of a choice's
         --  alternatives hold is held behind a pointer too (as in C and Rust).
         for X of E_All loop
            if X.Member /= Null_Unbounded_String
              and then Is_Partial (X.Owner, X.Member)
            then
               declare
                  Have : Boolean := False;
               begin
                  for Y of R loop
                     if Y.Owner = X.Owner and then Y.Member = X.Member then
                        Have := True;
                     end if;
                  end loop;
                  if not Have then
                     R.Append (X);
                  end if;
               end;
            end if;
         end loop;
         return R;
      end;
   end Back_Edges_Zig;

   --  The rule a back edge points at, or 0 when (Owner, Member) is not one.
   --  A member name is unique within its struct, so the pair names the edge.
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

   --  True when Owner has a field that breaks a cycle, so that its struct
   --  holds something to release and a failed branch must release it.
   function Has_Back (Backs : HBNF_Compilable.Edge_Vectors.Vector;
                      Owner : Natural) return Boolean is
     (for some E of Backs => E.Owner = Owner);


   --  The Rust/Zig/Ada type a value of rule N is written as: a core scalar, a token, a
   --  rule that is one name (chased), or a choice of names that all come to the same type;
   --  "" if it is none of these.
   function Value_Type
     (Rules : Rule_Vectors.Vector; N : String; Depth : Natural := 0) return String
   is
      C : constant String := Scalar_Zig_Type (N);
   begin
      if C /= "" then
         return C;
      elsif Is_Char_Rule (Rules, N) then
         return "[]const u8";
      elsif Depth > 8 then
         return "";
      end if;
      declare
         J : constant Natural := Find (Rules, N);
      begin
         if J = 0 then
            return "";
         elsif Rules (J).Jet_Code /= Null_Unbounded_String then
            return "[]const u8";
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

   --  Whether the enum of rule J is open (`_`): it starts above 0, so a value
   --  can be none of its names, and a switch on it needs an `else`.
   function Enum_Open (Rules : Rule_Vectors.Vector; J : Natural) return Boolean is
      Info  : constant Rule_Info := Analyze (Rules, J);
      Count : constant Natural := Natural (Info.Literals.Length);
      Vals  : constant Value_Array (1 .. Count) :=
        [for K in 1 .. Count =>
           Enum_Value (To_String (Rules (J).Name), To_String (Info.Literals (K)))];
      Ord   : constant Order_Array := Enum_Order (Vals);
   begin
      return Count > 0 and then Vals (Ord (1)) > 0;
   end Enum_Open;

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

   function Emit (Rules : Rule_Vectors.Vector) return String is
      Spans_Forced : constant Boolean := Force_Spans (Rules);
      pragma Unreferenced (Spans_Forced);

      N : constant Natural := Natural (Rules.Length);

      Infos : Info_Vectors.Vector;

      --  The fields that break a cycle, emitted `?*T`.
      Backs : constant HBNF_Compilable.Edge_Vectors.Vector :=
        Back_Edges_Zig (Rules);

      --  The rule indices this rule must be emitted after: only the structs it
      --  embeds by value.  List members and list references are slices, which
      --  break the cycle.
      function Deps (Idx : Natural) return Natural_Vectors.Vector is
         D : Natural_Vectors.Vector;

         procedure Add (J : Natural) is
            Present : Boolean := False;
         begin
            if J = 0 then
               return;
            end if;
            for X of D loop
               if X = J then
                  Present := True;
               end if;
            end loop;
            if not Present then
               D.Append (J);
            end if;
         end Add;

         procedure Add_Ref (Name : U) is
            J : constant Natural := Find (Rules, To_String (Name));
         begin
            if J > 0 and then Is_By_Value (Infos (J)) then
               Add (J);
            end if;
         end Add_Ref;
      begin
         declare
            Info : constant Rule_Info := Infos (Idx);
         begin
            case Info.Kind is
               when Struct =>
                  for M of Info.Members loop
                     if not M.Is_List
                       and then Back_Target (Backs, Idx, To_String (M.Name)) = 0
                     then
                        Add_Ref (M.Name);
                     end if;
                  end loop;
               when List =>
                  null;  --  a slice; its element type is not embedded by value
               when others =>
                  null;
            end case;
         end;
         return D;
      end Deps;

      function Emit_Rule (Idx : Natural; Info : Rule_Info) return String is
         R    : constant Rule := Rules (Idx);
         Base : constant String := Zig_Type (To_String (R.Name));
         Buf  : U;
      begin
         if R.Leading_Comment /= Null_Unbounded_String then
            Append_Comment (Buf, To_String (R.Leading_Comment));
         end if;

         case Info.Kind is
            when Scalar =>
               declare
                  V : HBNF_Template.Context := HBNF_Template.View;
               begin
                  HBNF_Template.Put (V, "name", Base);
                  HBNF_Template.Put (V, "type", To_String (Info.Inline_Type));
                  Append (Buf, HBNF_Template.Render_File ("zig_scalar", V));
               end;
               Append (Buf, LF);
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
                       (Row, "item",
                        HBNF_Template.New_Scalar (To_String (Names (I))));
                     HBNF_Template.Insert
                       (Row, "init",
                        HBNF_Template.New_Scalar (Enum_Init (Vals, Ord, J)));
                     HBNF_Template.Append (Items, Row);
                     end;
                  end loop;
                  --  A struct is started from zeroes, which needs an enum to
                  --  have a tag for 0.  One that starts higher (`"icmp"@1`) is
                  --  open, `_`: 0 is then "none of them", and nothing in the
                  --  parser switches on an enum.
                  if Count > 0 and then Vals (Ord (1)) > 0 then
                     Row := HBNF_Template.New_Map;
                     HBNF_Template.Insert (Row, "item", HBNF_Template.New_Scalar ("_"));
                     HBNF_Template.Insert (Row, "init", HBNF_Template.New_Scalar (""));
                     HBNF_Template.Append (Items, Row);
                  end if;
                  --  Zig gives an enum numbers only with a type for them.
                  HBNF_Template.Put
                    (V, "backing",
                     (if not Enum_Sparse (Vals, Ord)
                         and then not (Count > 0 and then Vals (Ord (1)) > 0)
                      then ""
                      elsif Enum_Max (Vals) < 256 then "(u8)"
                      elsif Enum_Max (Vals) < 65536 then "(u16)"
                      else "(u32)"));
                  HBNF_Template.Put (V, "name", Base);
                  HBNF_Template.Put (V, "items", Items);
                  Append (Buf, HBNF_Template.Render_File ("zig_enum", V));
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
                        HBNF_Template.New_Scalar (Zig_Field (To_String (M.Name))));
                     HBNF_Template.Insert
                       (Row, "type",
                        HBNF_Template.New_Scalar
                          (if M.Is_List
                           then "[]" & Zig_Type_Of (Rules, To_String (M.Name))
                           elsif Back_Target (Backs, Idx, To_String (M.Name)) > 0
                           then "?*" & Zig_Type_Of (Rules, To_String (M.Name))
                           else Zig_Type_Of (Rules, To_String (M.Name))));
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
                  Append (Buf, HBNF_Template.Render_File ("zig_struct", V));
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

      --  A top-level list rule: a `[]T` slice alias.  A group element becomes
      --  a named `BaseEntry` struct first.
      function Emit_List (Idx : Natural; Info : Rule_Info) return String is
         R    : constant Rule := Rules (Idx);
         Base : constant String := Zig_Type (To_String (R.Name));
         Buf  : U;
      begin
         if R.Leading_Comment /= Null_Unbounded_String then
            Append_Comment (Buf, To_String (R.Leading_Comment));
         end if;

         if Info.Elem_Members.Is_Empty then
            declare
               V : HBNF_Template.Context := HBNF_Template.View;
            begin
               HBNF_Template.Put (V, "name", Base);
               if Info.Elem_Name = Null_Unbounded_String then
                  Append (Buf, HBNF_Template.Render_File ("zig_list_bytes", V));
               else
                  HBNF_Template.Put
                    (V, "type", Zig_Type_Of (Rules, To_String (Info.Elem_Name)));
                  Append (Buf, HBNF_Template.Render_File ("zig_list_simple", V));
               end if;
            end;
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
                     HBNF_Template.New_Scalar (Zig_Field (To_String (M.Name))));
                  HBNF_Template.Insert
                    (Row, "type",
                     HBNF_Template.New_Scalar (Zig_Type_Of (Rules, To_String (M.Name))));
                  HBNF_Template.Append (Items, Row);
               end loop;
               if Entry_Alt (R, Info) then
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
               Append (Buf, HBNF_Template.Render_File ("zig_list_entry", V));
            end;
         end if;
         Append (Buf, LF);

         if R.Trailing_Comment /= Null_Unbounded_String then
            Append (Buf, " // " & To_String (R.Trailing_Comment));
            Append (Buf, LF);
         end if;
         return To_String (Buf);
      end Emit_List;

      --  Emit AST walk (visit) and transform (fold) helpers: visit_<rule>/
      --  fold_<rule> free functions that take an `anytype` visitor/folder and
      --  do the structural recursion.  visit_ is pre-order and read-only
      --  (`*const`); fold_ is bottom-up and mutates the node in place (`*`).
      --  A scalar or enum member (and a []scalar) is a leaf.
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
         --  or "" when the element is a scalar/enum leaf.
         function Elem_Fn (Name : String) return String is
            J    : constant Natural := Find (Rules, Name);
            Info : constant Rule_Info := Infos (J);
         begin
            if J = 0 then
               return "";
            end if;
            if not Info.Elem_Members.Is_Empty then
               return Zig_Snake (Name) & "_entry";
            elsif Info.Elem_Name /= Null_Unbounded_String
              and then Ref_Kind (To_String (Info.Elem_Name)) = Struct
            then
               return Zig_Snake (To_String (Info.Elem_Name));
            else
               return "";
            end if;
         end Elem_Fn;

         --  Back is the rule a back edge points at, or 0.  The box holds that
         --  rule whatever the member names, so it is walked through `Back`
         --  rather than through the member's own kind (which, for a member
         --  naming a scalar alias, is not Struct and would not be walked).
         procedure Visit_Field
           (Name : String; Back : Natural; Buf : in out U; Ind : String) is
            F : constant String := Zig_Field (Name);
         begin
            if Back > 0 then
               Append (Buf, Ind & "if (n." & F & ") |c| visit_"
                 & Zig_Snake (To_String (Rules (Back).Name)) & "(c, v);");
               Append (Buf, LF);
               return;
            end if;
            case Ref_Kind (Name) is
               when Struct =>
                  Append (Buf, Ind & "visit_" & Zig_Snake (Name)
                    & "(&n." & F & ", v);");
                  Append (Buf, LF);
               when List =>
                  declare
                     E : constant String := Elem_Fn (Name);
                  begin
                     if E /= "" then
                        Append (Buf, Ind & "for (n." & F & ") |*e| visit_" & E
                          & "(e, v);");
                        Append (Buf, LF);
                     end if;
                  end;
               when others =>
                  null;
            end case;
         end Visit_Field;

         procedure Fold_Field
           (Name : String; Back : Natural; Buf : in out U; Ind : String) is
            F : constant String := Zig_Field (Name);
         begin
            if Back > 0 then
               Append (Buf, Ind & "if (n." & F & ") |c| fold_"
                 & Zig_Snake (To_String (Rules (Back).Name)) & "(c, f);");
               Append (Buf, LF);
               return;
            end if;
            case Ref_Kind (Name) is
               when Struct =>
                  Append (Buf, Ind & "fold_" & Zig_Snake (Name)
                    & "(&n." & F & ", f);");
                  Append (Buf, LF);
               when List =>
                  declare
                     E : constant String := Elem_Fn (Name);
                  begin
                     if E /= "" then
                        Append (Buf, Ind & "for (n." & F & ") |*e| fold_" & E
                          & "(e, f);");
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
         begin
            Append (Buf, "pub fn visit_" & Fn & "(n: *const " & Type_Name
              & ", v: anytype) void {");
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

            Append (Buf, "pub fn fold_" & Fn & "(n: *" & Type_Name
              & ", f: anytype) void {");
            Append (Buf, LF);
            for M of Members loop
               Fold_Field
                 (To_String (M.Name),
                  Back_Target (Backs, Owner, To_String (M.Name)), Buf, "    ");
            end loop;
            Append (Buf, "    f.fold_" & Fn & "(n);");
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
            Base : constant String := Zig_Type (To_String (Rules (Idx).Name));
         begin
            if Info.Kind = Struct then
               return Base;
            else
               return Base & "Entry";
            end if;
         end Node_Type;

         function Node_Fn (Idx : Natural) return String is
            Info : constant Rule_Info := Infos (Idx);
            Base : constant String := Zig_Snake (To_String (Rules (Idx).Name));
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

         --  The composite rule a reference ends at, chasing scalar aliases
         --  (`expr = prim`): a struct or a list, the two that own something
         --  to release.  0 for a core scalar, an enum or an undefined name.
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

         --  deinit_<rule>(n, alloc) releases what the parser allocated under
         --  a node: the box a back edge made, the slice a list returned, and
         --  whatever those hold, and never the node itself.  It is for a tree
         --  parsed with the same allocator.  Strings are slices of the token
         --  text and are not the tree's to free.  Rep is whether a repeated
         --  member is a slice of its own (a struct's) or not (an entry's).
         procedure Deinit_Member
           (Owner : Natural; M : Member; Rep : Boolean; Any : in out Boolean;
            Buf : in out U) is
            Name : constant String := To_String (M.Name);
            F    : constant String := Zig_Field (Name);
            Back : constant Natural := Back_Target (Backs, Owner, Name);
            L    : constant Natural := Leaf (Name);
         begin
            if Back > 0 then
               Append (Buf, "    if (n." & F & ") |c| { deinit_"
                 & Zig_Snake (To_String (Rules (Back).Name))
                 & "(c, alloc); alloc.destroy(c); }");
               Append (Buf, LF);
               Any := True;
            elsif Rep and then M.Is_List then
               if L > 0 then
                  Append (Buf, "    for (n." & F & ") |*e| deinit_"
                    & Zig_Snake (To_String (Rules (L).Name)) & "(e, alloc);");
                  Append (Buf, LF);
               end if;
               Append (Buf, "    alloc.free(n." & F & ");");
               Append (Buf, LF);
               Any := True;
            elsif L > 0 then
               Append (Buf, "    deinit_" & Zig_Snake (To_String (Rules (L).Name))
                 & "(&n." & F & ", alloc);");
               Append (Buf, LF);
               Any := True;
            end if;
         end Deinit_Member;

         procedure Deinit_Node
           (Owner : Natural; Type_Name, Fn : String; Rep : Boolean;
            Members : Member_Vectors.Vector; Buf : in out U) is
            Body_Buf : U;
            Any      : Boolean := False;
         begin
            for M of Members loop
               Deinit_Member (Owner, M, Rep, Any, Body_Buf);
            end loop;
            Append (Buf, "pub fn deinit_" & Fn & "(n: *" & Type_Name
              & ", alloc: std.mem.Allocator) void {");
            Append (Buf, LF);
            if Any then
               Append (Buf, To_String (Body_Buf));
            else
               Append (Buf, "    _ = n;");
               Append (Buf, LF);
               Append (Buf, "    _ = alloc;");
               Append (Buf, LF);
            end if;
            Append (Buf, "}");
            Append (Buf, LF);
            Append (Buf, LF);
         end Deinit_Node;

         --  A list rule's own release: each composite element, then the slice.
         procedure Deinit_List (Idx : Natural; Buf : in out U) is
            Info : constant Rule_Info := Infos (Idx);
            Base : constant String := Zig_Type (To_String (Rules (Idx).Name));
            Fn   : constant String := Zig_Snake (To_String (Rules (Idx).Name));
            E    : constant Natural :=
              (if Info.Elem_Name /= Null_Unbounded_String
               then Leaf (To_String (Info.Elem_Name)) else 0);
         begin
            Append (Buf, "pub fn deinit_" & Fn & "(n: *" & Base
              & ", alloc: std.mem.Allocator) void {");
            Append (Buf, LF);
            if not Info.Elem_Members.Is_Empty then
               Append (Buf, "    for (n.*) |*e| deinit_" & Fn & "_entry(e, alloc);");
               Append (Buf, LF);
            elsif E > 0 then
               Append (Buf, "    for (n.*) |*e| deinit_"
                 & Zig_Snake (To_String (Rules (E).Name)) & "(e, alloc);");
               Append (Buf, LF);
            end if;
            Append (Buf, "    alloc.free(n.*);");
            Append (Buf, LF);
            Append (Buf, "}");
            Append (Buf, LF);
            Append (Buf, LF);
         end Deinit_List;

         procedure Emit_Deinit (Buf : in out U) is
         begin
            Append (Buf, "// ---- release (deinit) ----");
            Append (Buf, LF);
            for I in 1 .. N loop
               case Infos (I).Kind is
                  when Struct =>
                     Deinit_Node
                       (I, Node_Type (I), Node_Fn (I), True,
                        Node_Members (I), Buf);
                  when List =>
                     if not Infos (I).Elem_Members.Is_Empty then
                        --  An entry's members are typed bare, not as slices.
                        Deinit_Node
                          (I, Node_Type (I), Node_Fn (I), False,
                           Node_Members (I), Buf);
                     end if;
                     Deinit_List (I, Buf);
                  when others =>
                     null;
               end case;
            end loop;
         end Emit_Deinit;

      begin
         Append (Buf, "// ---- AST traversal (visit) and transform (fold) ----");
         Append (Buf, LF);
         for I in 1 .. N loop
            if Is_Node (I) then
               Emit_Node
                 (I, Node_Type (I), Node_Fn (I), Node_Members (I), Buf);
               Append (Buf, LF);
            end if;
         end loop;

         Emit_Deinit (Buf);

         --  The %actions of the bit rules a text rule holds, run after the whole
         --  text has been read: bnf_act_<rule> walks a node, children first, and
         --  calls the walk_<bit rule> of each bit rule it holds.
         if (Is_Hosted and then Hosted_Acts) or else (not Is_Hosted and then Any_Text_Action (Rules)) then
            declare
               function Walked (Name : String) return Boolean is
                 (Find (Rules, Name) = 0
                  and then Index (Hosted_Walks, " " & Name & " ") > 0);

               procedure Act_Stmt
                 (Name : String; Is_List : Boolean; Back : Natural;
                  Expr : String; Buf : in out U; Ind : String)
               is
                  L : constant Natural := Leaf (Name);

                  procedure Elems (E : String; Idx : Natural) is
                     Info : constant Rule_Info := Infos (Idx);
                  begin
                     if not Info.Elem_Members.Is_Empty then
                        Append (Buf, Ind & "for (" & E & ") |*e| try bnf_act_"
                          & Zig_Snake (To_String (Rules (Idx).Name))
                          & "_entry(e, h);" & LF);
                     elsif Info.Elem_Name /= Null_Unbounded_String then
                        declare
                           EN : constant String := To_String (Info.Elem_Name);
                           EL : constant Natural := Leaf (EN);
                        begin
                           if Walked (EN) then
                              Append (Buf, Ind & "for (" & E & ") |*e| try walk_"
                                & EN & "(e, h);" & LF);
                           elsif EL > 0 and then Infos (EL).Kind = Struct then
                              Append (Buf, Ind & "for (" & E & ") |*e| try bnf_act_"
                                & Zig_Snake (To_String (Rules (EL).Name))
                                & "(e, h);" & LF);
                           end if;
                        end;
                     end if;
                  end Elems;
               begin
                  if Back > 0 then
                     Append (Buf, Ind & "if (" & Expr & ") |c| try bnf_act_"
                       & Zig_Snake (To_String (Rules (Back).Name)) & "(c, h);" & LF);
                  elsif Walked (Name) then
                     if Is_List then
                        Append (Buf, Ind & "for (" & Expr & ") |*e| try walk_"
                          & Name & "(e, h);" & LF);
                     else
                        Append (Buf, Ind & "try walk_" & Name & "(&" & Expr
                          & ", h);" & LF);
                     end if;
                  elsif L > 0 and then Infos (L).Kind = Struct then
                     if Is_List then
                        Append (Buf, Ind & "for (" & Expr & ") |*e| try bnf_act_"
                          & Zig_Snake (To_String (Rules (L).Name)) & "(e, h);" & LF);
                     else
                        Append (Buf, Ind & "try bnf_act_"
                          & Zig_Snake (To_String (Rules (L).Name)) & "(&" & Expr
                          & ", h);" & LF);
                     end if;
                  elsif L > 0 and then Infos (L).Kind = List then
                     Elems (Expr, L);
                  end if;
               end Act_Stmt;

               procedure Act_Node
                 (Owner : Natural; Type_Name, Fn : String; Rep : Boolean;
                  Members : Member_Vectors.Vector; Buf : in out U) is
               begin
                  Append (Buf, "fn bnf_act_" & Fn & "(n: *const " & Type_Name
                    & ", h: *Hooks) error{HbnfFail}!void {" & LF);
                  Append (Buf, "    _ = &n;" & LF & "    _ = &h;" & LF);
                  for M of Members loop
                     Act_Stmt (To_String (M.Name), Rep and then M.Is_List,
                               Back_Target (Backs, Owner, To_String (M.Name)),
                               "n." & Zig_Field (To_String (M.Name)), Buf, "    ");
                  end loop;
                  if Rules (Owner).Action_Code /= Null_Unbounded_String and then not Is_Hosted then
                     --  the author's Zig, over the node `n` once its children are done (as C's is): `h.line` is the line the node began
                     --  on and `h.bind_error("fmt", .{ args })` reports a mistake without stopping the walk; the read fails when it ends
                     if Has_Span (Infos (Owner)) then
                        Append (Buf, "    h.line = bnf_line(h.text, n._pos);" & LF);
                     end if;
                     Append (Buf, "    {" & To_String (Rules (Owner).Action_Code) & "}" & LF);
                  end if;
                  Append (Buf, "}" & LF & LF);
               end Act_Node;
            begin
               if not Is_Hosted then
                  for I in 1 .. N loop
                     if Rules (I).Action_Code /= Null_Unbounded_String
                       and then Infos (I).Kind not in Struct | List
                     then
                        raise HBNF_Grammar.Parse_Error with
                          To_String (Rules (I).Name) & ": an action runs on a node (a sequence, alternation or list rule); this rule is "
                          & (if Infos (I).Kind = Enum then "an enum" else "a scalar") & ", so put the action on the rule that uses it";
                     end if;
                  end loop;
                  Append (Buf, "// ---- the %actions of the rules, after the read: children first, then the rule's own ----" & LF
                    & "const Hooks = struct {" & LF
                    & "    text: []const u8," & LF
                    & "    line: usize = 0," & LF
                    & "    nerr: usize = 0," & LF
                    & "    err_line: usize = 0," & LF
                    & "    msg: [512]u8 = undefined," & LF
                    & "    msg_len: usize = 0," & LF
                    & "    pub fn bind_error(h: *Hooks, comptime fmt: []const u8, args: anytype) void {" & LF
                    & "        if (h.nerr == 0) {" & LF
                    & "            const s = std.fmt.bufPrint(&h.msg, fmt, args) catch h.msg[0..0];" & LF
                    & "            h.msg_len = s.len;" & LF
                    & "            h.err_line = h.line;" & LF
                    & "        }" & LF
                    & "        h.nerr += 1;" & LF
                    & "    }" & LF
                    & "};" & LF
                    & "fn bnf_line(text: []const u8, pos: usize) usize {" & LF
                    & "    var n: usize = 1;" & LF
                    & "    for (text[0..@min(pos, text.len)]) |c| { if (c == 10) n += 1; }" & LF
                    & "    return n;" & LF
                    & "}" & LF & LF);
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
               Append (Buf, "fn bnf_act_root(n: anytype, h: *Hooks) error{HbnfFail}!void {" & LF);
               Append (Buf, "    _ = &n;" & LF & "    _ = &h;" & LF);
               Act_Stmt (To_String (Rules (1).Name), False, 0, "n.*", Buf, "    ");
               Append (Buf, "}" & LF & LF);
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

         function Img (X : Natural) return String is
            S : constant String := Natural'Image (X);
         begin
            return S (S'First + 1 .. S'Last);
         end Img;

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
           ("w.badw(""" & Zig_Escape (Why) & """);");

         --  The scanner that reads a token of this rule, "null" if none is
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
               return (if Core_Ok ("str") then "scan_str" else "null");
            elsif Nm = "int" or else (Scalar_Zig_Type (Nm) /= ""
                                      and then Nm /= "word" and then Nm /= "atom"
                                      and then Nm /= "bool" and then Nm /= "flag")
            then
               return (if Core_Ok ("int") then "scan_int" else "null");
            elsif Nm = "word" or else Nm = "atom" or else Nm = "bool"
              or else Nm = "flag"
            then
               return (if Core_Ok ("word") then "scan_word" else "null");
            end if;
            if J = 0 or else Depth > 8 then
               return "null";
            end if;
            if Is_Char_Rule (Rules, Nm) then
               return "scan_" & Zig_Snake (Nm);
            end if;
            if Rules (J).Jet_Code /= Null_Unbounded_String then
               return "jet_" & Zig_Snake (Nm);
            end if;
            if Natural (Rules (J).Pattern.Length) = 1
              and then Rules (J).Pattern (1).Kind = Name
              and then Rules (J).Pattern (1).Min = 1
              and then Rules (J).Pattern (1).Max = 1
            then
               return Scan_Of (To_String (Rules (J).Pattern (1).Name), Depth + 1);
            end if;
            return "null";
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

         --  Write the value Expr (an lvalue) of a name.
         procedure Value (Idx : Natural; Nm, Expr, Gap : String; Back : Boolean;
                          Ind : Natural) is
            J : constant Natural := Find (Rules, Nm);
            T : constant String :=
              Value_Type (Rules, Nm);
         begin
            if J = 0 and then Scalar_Zig_Type (Nm) = ""
              and then HBNF_Grammar.Is_Wire_Rule (Nm)
            then
               P (Ind, "{");
               P (Ind + 1, "var m_: []const u8 = """";");
               P (Ind + 1, "if (emit_bits_" & Nm & "(w.alloc, " & Expr
                  & ", &m_)) |eb_| {");
               P (Ind + 2, "if (eb_.nbits % 8 != 0) w.badw(""`" & Nm
                  & "` does not end on an octet, so it cannot be written as text"")");
               P (Ind + 2, "else w.put(eb_.bytes[0 .. eb_.nbits / 8]);");
               P (Ind + 1, "} else |_| w.badw(m_);");
               P (Ind, "}");
            elsif J > 0 and then Infos (J).Kind = Scalar
              and then not Rules (J).Pattern.Is_Empty
              and then (for all X of Rules (J).Pattern =>
                          X.Kind = Literal and then X.Min = 1 and then X.Max = 1)
            then
               --  a rule that is one literal: the literal is its value
               P (Ind, "w.lit(" & Gap & ", """
                  & Zig_Escape (Lit_Text (J)) & """);");
            elsif Alias_Leaf (Nm) > 0 and then Infos (J).Kind = Scalar
              and then Scalar_Zig_Type (Nm) = ""
            then
               --  a rule that is only another (`hostfrom = hostatom`): that rule writes it
               P (Ind, "wr_" & Zig_Snake (To_String (Rules (Alias_Leaf (Nm)).Name))
                  & "(w, " & (if Back then Expr else "&" & Expr) & ");");
            elsif J > 0 and then Infos (J).Kind = Struct and then Scalar_Zig_Type (Nm) = "" then
               P (Ind, "wr_" & Zig_Snake (Nm) & "(w, "
                  & (if Back then Expr else "&" & Expr) & ");");
            elsif J > 0 and then Infos (J).Kind = List and then Scalar_Zig_Type (Nm) = "" then
               P (Ind, "wr_" & Zig_Snake (Nm) & "(w, &" & Expr & ");");
            elsif J > 0 and then Infos (J).Kind = Enum and then Scalar_Zig_Type (Nm) = "" then
               P (Ind, "wr_" & Zig_Snake (Nm) & "(w, " & Expr & ");");
            elsif T = "[]const u8" then
               P (Ind, "w." & (if Has_Str (Nm) then "str" else "tok") & "("
                  & Gap & ", " & Expr & ", " & Scan_Of (Nm) & ");");
            elsif T = "bool" then
               P (Ind, "w.tok(" & Gap & ", if (" & Expr & ") ""yes"" else ""no"", " & Scan_Of ("word") & ");");
            elsif T'Length > 1 and then T (T'First) in 'i' | 'u' then
               P (Ind, "w.num(" & Gap & ", " & Expr & ", " & Scan_Of ("int") & ");");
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
                  P (Ind, Bad ("an alternation inside a group is not recorded in a Zig tree, so it is not written yet"));
                  return;
               end if;
               --  one branch per alternative, chosen by the one the parser took
               declare
                  St : Natural := 1;
                  Br : Natural := 0;
                  Nn : constant Natural := Natural (Els.Length);
               begin
                  P (Ind, "switch (" & Acc & "_alt) {");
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
                           P (Ind + 1, "},");
                        end;
                        St := K + 1;
                     end if;
                  end loop;
                  P (Ind + 1, "else => { " & Bad ("no alternative was recorded (generate with --writer)") & " },");
                  P (Ind, "}");
               end;
               return;
            end if;
            for E of Els loop
               case E.Kind is
                  when Literal =>
                     P (Ind, "w.lit(" & Gap & ", """ & Zig_Escape (To_String (E.Lit)) & """);");
                  when Name =>
                     declare
                        Nm : constant String := To_String (E.Name);
                        F  : constant String := Acc & Zig_Field (Nm);
                        Bk : constant Boolean :=
                          Back_Target (Backs, Idx, Nm) > 0;
                     begin
                        if E.Min /= 1 or else E.Max /= 1 then
                           P (Ind, "for (" & F & ") |*e_| {");
                           Value (Idx, Nm, "e_.*", Gap, False, Ind + 1);
                           P (Ind, "}");
                        elsif Bk then
                           P (Ind, "if (" & F & ") |c_| {");
                           Value (Idx, Nm, "c_", Gap, True, Ind + 1);
                           P (Ind, "}");
                        else
                           Value (Idx, Nm, F, Gap, False, Ind);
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
                              P (Ind, "w.lit(" & Gap & ", """ & Zig_Escape (To_String (E.Path)) & """);");
                              Value (Idx, To_String (Tag_Nm (T)), To_String (Tag_Ex (T)),
                                     "false", False, Ind);
                           end if;
                        end loop;
                     elsif E.Op = B_Same then
                        for T in 1 .. Natural (Tag_Name.Length) loop
                           if Tag_Name (T) = E.Ctx then
                              Value (Idx, To_String (Tag_Nm (T)), To_String (Tag_Ex (T)),
                                     Gap, False, Ind);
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
           (Zig_Snake (To_String (Rules (Idx).Name)));
      begin
         P (0, "// ---- write (the tree as text, canonical) ----");
         P (0, "/// A pretty-printer's say in how the tree is written.  `before` is asked before each token or");
         P (0, "/// literal and returns what goes before it (null: the writer's own spacing); `replace` may");
         P (0, "/// give other text for it; `enter` and `leave` are called on entering and leaving each node,");
         P (0, "/// with its rule's name.  Each gets `ctx` first.");
         P (0, "pub const Layout = struct {");
         P (1, "ctx: ?*anyopaque = null,");
         P (1, "before: ?*const fn (?*anyopaque, []const u8) ?[]const u8 = null,");
         P (1, "replace: ?*const fn (?*anyopaque, []const u8) ?[]const u8 = null,");
         P (1, "enter: ?*const fn (?*anyopaque, []const u8) void = null,");
         P (1, "leave: ?*const fn (?*anyopaque, []const u8) void = null,");
         P (0, "};");
         P (0, "");
         P (0, "const BnfW = struct {");
         P (1, "alloc: std.mem.Allocator,");
         P (1, "lay: Layout = .{},");
         P (1, "buf: std.ArrayList(u8) = .empty,");
         P (1, "last: u8 = 0,");
         P (1, "bad: ?[]const u8 = null,");
         P (1, "pscan: ?*const fn ([]const u8, usize, usize) usize = null,");
         P (1, "ptxt: std.ArrayList(u8) = .empty,");
         P (0, "");
         P (1, "fn enter(self: *BnfW, rule: []const u8) void {");
         P (2, "if (self.lay.enter) |f| f(self.lay.ctx, rule);");
         P (1, "}");
         P (0, "");
         P (1, "fn leave(self: *BnfW, rule: []const u8) void {");
         P (2, "if (self.lay.leave) |f| f(self.lay.ctx, rule);");
         P (1, "}");
         P (0, "");
         P (1, "fn badw(self: *BnfW, why: []const u8) void {");
         P (2, "if (self.bad == null) self.bad = why;");
         P (1, "}");
         P (0, "");
         P (1, "fn put(self: *BnfW, s: []const u8) void {");
         P (2, "self.buf.appendSlice(self.alloc, s) catch {");
         P (3, "self.badw(""out of memory"");");
         P (3, "return;");
         P (2, "};");
         P (2, "if (s.len > 0) self.last = s[s.len - 1];");
         P (1, "}");
         P (0, "");
         P (1, "fn delim(c: u8) bool {");
         P (2, "return c != 0 and std.mem.indexOfScalar(u8, ""()[],;"", c) != null;");
         P (1, "}");
         P (0, "");
         P (1, "// Would the item just written, with sep and s after it, still end where it");
         P (1, "// did when the grammar's own scanner reads it?");
         P (1, "fn fits(self: *BnfW, mid: []const u8, s: []const u8) bool {");
         P (2, "var t: std.ArrayList(u8) = .empty;");
         P (2, "defer t.deinit(self.alloc);");
         P (2, "t.appendSlice(self.alloc, self.ptxt.items) catch return false;");
         P (2, "t.appendSlice(self.alloc, mid) catch return false;");
         P (2, "t.appendSlice(self.alloc, s) catch return false;");
         P (2, "return self.pscan.?(t.items, 0, t.items.len) == self.ptxt.items.len;");
         P (1, "}");
         P (0, "");
         P (1, "// What goes between the last item and s: nothing, a blank or a newline, the");
         P (1, "// first that keeps the last item from reading on into s.");
         P (1, "fn between(self: *BnfW, gap: bool, s: []const u8) void {");
         P (2, "if (self.buf.items.len == 0 or s.len == 0) return;");
         P (2, "const a = self.last;");
         P (2, "const b = s[0];");
         P (2, "const pref: []const u8 = if (gap and a > ' ' and b > ' ' and !delim(a) and !delim(b)) "" "" else """";");
         P (2, "if (self.pscan != null and a > ' ') {");
         P (3, "const c = [_][]const u8{ pref, "" "", ""\n"" };");
         P (3, "const n: usize = if (gap) 3 else 1;");
         P (3, "for (c[0..n]) |x| {");
         P (4, "if (self.fits(x, s)) {");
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
         P (1, "fn text(self: *BnfW, gap: bool, s: []const u8, scan: ?*const fn ([]const u8, usize, usize) usize) void {");
         P (2, "const sep: ?[]const u8 = if (s.len > 0 and self.lay.before != null) self.lay.before.?(self.lay.ctx, s) else null;");
         P (2, "if (sep) |x| self.put(x) else self.between(gap, s);");
         P (2, "var out = s;");
         P (2, "if (s.len > 0 and self.lay.replace != null) {");
         P (3, "if (self.lay.replace.?(self.lay.ctx, s)) |r| out = r;");
         P (2, "}");
         P (2, "self.put(out);");
         P (2, "self.pscan = scan;");
         P (2, "if (scan != null) {");
         P (3, "self.ptxt.clearRetainingCapacity();");
         P (3, "self.ptxt.appendSlice(self.alloc, out) catch {");
         P (4, "self.pscan = null;");
         P (3, "};");
         P (2, "}");
         P (1, "}");
         P (0, "");
         P (1, "fn lit(self: *BnfW, gap: bool, s: []const u8) void {");
         P (2, "self.text(gap, s, null);");
         P (1, "}");
         P (0, "");
         P (1, "fn tok(self: *BnfW, gap: bool, s: []const u8, scan: ?*const fn ([]const u8, usize, usize) usize) void {");
         P (2, "self.text(gap, s, scan);");
         P (1, "}");
         P (0, "");
         P (1, "fn str(self: *BnfW, gap: bool, s: []const u8, scan: ?*const fn ([]const u8, usize, usize) usize) void {");
         P (2, "var t: std.ArrayList(u8) = .empty;");
         P (2, "defer t.deinit(self.alloc);");
         P (2, "t.append(self.alloc, '""') catch return self.badw(""out of memory"");");
         P (2, "for (s) |c| {");
         P (3, "if (c == '""' or c == '\\') t.append(self.alloc, '\\') catch return self.badw(""out of memory"");");
         P (3, "t.append(self.alloc, c) catch return self.badw(""out of memory"");");
         P (2, "}");
         P (2, "t.append(self.alloc, '""') catch return self.badw(""out of memory"");");
         P (2, "self.text(gap, t.items, scan);");
         P (1, "}");
         P (0, "");
         P (1, "fn num(self: *BnfW, gap: bool, v: anytype, scan: ?*const fn ([]const u8, usize, usize) usize) void {");
         P (2, "var t: [32]u8 = undefined;");
         P (2, "const s = std.fmt.bufPrint(&t, ""{d}"", .{v}) catch return self.badw(""a number too long to write"");");
         P (2, "self.text(gap, s, scan);");
         P (1, "}");
         P (0, "};");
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
                     P (0, "fn wr_" & Fn & "(w: *BnfW, n: *const "
                        & Zig_Type (NM) & ") void {");
                     P (1, "_ = &n;");
                     P (1, "w.enter(" & """" & Zig_Escape (NM) & """" & ");");
                     P (1, "defer w.leave(" & """" & Zig_Escape (NM) & """" & ");");
                     if Natural (R.Pattern.Length) = 1
                       and then R.Pattern (1).Kind = Group
                     then
                        Elements (I, R.Pattern (1).Items, "n.", Gap, 1);
                     else
                        Elements (I, R.Pattern, "n.", Gap, 1, Struct_Alt (R, Info));
                     end if;
                     P (0, "}");
                     P (0, "");
                  when List =>
                     P (0, "fn wr_" & Fn & "(w: *BnfW, n: *const " & Zig_Type (NM)
                        & ") void {");
                     P (1, "_ = &n;");
                     P (1, "w.enter(" & """" & Zig_Escape (NM) & """" & ");");
                     P (1, "defer w.leave(" & """" & Zig_Escape (NM) & """" & ");");
                     declare
                        Nl : constant String :=
                          (if I = 1 and then HBNF_Grammar.Statements
                           then " w.lit(false, ""\n"");" else "");
                     begin
                        if Info.Elem_Members.Is_Empty and then Info.Elem_Name = Null_Unbounded_String then
                           --  repeated literals: each element is the text it matched
                           P (1, "for (n.*) |e_| {");
                           P (2, "w.lit(" & Gap & ", e_);" & Nl);
                           P (1, "}");
                        elsif not Info.Elem_Members.Is_Empty and then R.Left_Bases > 0 then
                           P (1, "for (n.*, 0..) |*e_, i_| {");
                           P (2, "if (i_ == 0) {");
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
                           P (1, "for (n.*) |*e_| {");
                           Elements (I, R.Pattern (1).Items, "e_.", Gap, 2, Entry_Alt (R, Info));
                           if Nl /= "" then
                              P (2, Nl);
                           end if;
                           P (1, "}");
                        else
                           P (1, "for (n.*) |*e_| {");
                           Value (I, To_String (Info.Elem_Name), "e_.*", Gap, False, 2);
                           if Nl /= "" then
                              P (2, Nl);
                           end if;
                           P (1, "}");
                        end if;
                     end;
                     P (0, "}");
                     P (0, "");
                  when Enum =>
                     declare
                        Names : constant String_Vectors.Vector :=
                          Enum_Names (Info.Literals);
                     begin
                        P (0, "fn wr_" & Fn & "(w: *BnfW, v: " & Zig_Type (NM) & ") void {");
                        P (1, "switch (v) {");
                        for K in 1 .. Natural (Info.Literals.Length) loop
                           P (2, "." & To_String (Names (K)) & " => w.lit(" & Gap & ", """
                              & Zig_Escape (To_String (Info.Literals (K))) & """),");
                        end loop;
                        if Enum_Open (Rules, I) then
                           P (2, "else => {},");
                        end if;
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
                 (if Infos (1).Kind = Struct then Zig_Type (To_String (R.Name))
                  elsif Natural (R.Pattern.Length) = 1
                    and then R.Pattern (1).Kind = Name
                    and then (R.Pattern (1).Min /= 1 or else R.Pattern (1).Max /= 1)
                  then
                     "[]" & (if Scalar_Zig_Type (To_String (R.Pattern (1).Name)) /= ""
                             then Scalar_Zig_Type (To_String (R.Pattern (1).Name))
                             else Zig_Type (To_String (R.Pattern (1).Name)))
                  else Zig_Type (To_String (R.Name)));
            begin
               P (0, "/// The tree as text, or error.Write and why in msg when a node cannot be written.");
               P (0, "pub fn write_" & Ref_Name (1) & "(alloc: std.mem.Allocator, root: *const "
                  & Root_T & ", msg: *[]const u8) error{Write}![]u8 {");
               P (1, "return write_" & Ref_Name (1) & "_with(alloc, root, .{}, msg);");
               P (0, "}");
               P (0, "");
               P (0, "/// The same, with a pretty-printer's say (Layout).");
               P (0, "pub fn write_" & Ref_Name (1) & "_with(alloc: std.mem.Allocator, root: *const "
                  & Root_T & ", lay: Layout, msg: *[]const u8) error{Write}![]u8 {");
               P (1, "var w = BnfW{ .alloc = alloc, .lay = lay };");
               P (1, "wr_" & Ref_Name (1) & "(&w, root);");
               P (1, "if (w.bad) |b| {");
               P (2, "msg.* = b;");
               P (2, "return error.Write;");
               P (1, "}");
               P (1, "return w.buf.items;");
               P (0, "}");
               P (0, "");
            end;
         elsif Alias_Leaf (To_String (Rules (1).Name)) > 0 then
            --  a root that is only another rule (`json = value`) is written by that rule
            declare
               T : constant Natural := Alias_Leaf (To_String (Rules (1).Name));
            begin
               P (0, "/// The tree as text, or error.Write and why in msg when a node cannot be written.");
               P (0, "pub fn write_" & Ref_Name (1) & "(alloc: std.mem.Allocator, root: *const "
                  & Zig_Type (To_String (Rules (1).Name)) & ", msg: *[]const u8) error{Write}![]u8 {");
               P (1, "return write_" & Ref_Name (1) & "_with(alloc, root, .{}, msg);");
               P (0, "}");
               P (0, "");
               P (0, "/// The same, with a pretty-printer's say (Layout).");
               P (0, "pub fn write_" & Ref_Name (1) & "_with(alloc: std.mem.Allocator, root: *const "
                  & Zig_Type (To_String (Rules (1).Name)) & ", lay: Layout, msg: *[]const u8) error{Write}![]u8 {");
               P (1, "var w = BnfW{ .alloc = alloc, .lay = lay };");
               P (1, "wr_" & Ref_Name (T) & "(&w, root);");
               P (1, "if (w.bad) |b| {");
               P (2, "msg.* = b;");
               P (2, "return error.Write;");
               P (1, "}");
               P (1, "return w.buf.items;");
               P (0, "}");
               P (0, "");
            end;
         end if;
      end Emit_Writer;

      --  The tree as nodes (--ast): `Node` is any struct or list element of the
      --  tree, `node_walk` visits them (enter, leave, skip, stop), `node_kids`
      --  lists a node's members, and `node_dump` writes the S-expression C's
      --  node_dump writes, so a tree dumps the same in every language.  Plain
      --  Zig over the types above; the walker knows nothing of the grammar.
      procedure Emit_Ast (Buf : in out U) is

         Used : Boolean := False;   --  the node being written uses its payload `x`
         Some_Without : Boolean := False;   --  some node kind has no span

         procedure P (Ind : Natural; S : String) is
         begin
            Append (Buf, [1 .. 4 * Ind => ' ']);
            Append (Buf, S);
            Append (Buf, LF);
         end P;

         function Q (S : String) return String is ("""" & Zig_Escape (S) & """");

         function Walked_Kind (I : Natural) return Boolean is
           (Infos (I).Kind in Struct | List);

         function Elem_Type (I : Natural) return String is
            Info : constant Rule_Info := Infos (I);
         begin
            if not Info.Elem_Members.Is_Empty then
               return Zig_Type (To_String (Rules (I).Name)) & "Entry";
            elsif Info.Elem_Name /= Null_Unbounded_String then
               return Zig_Type_Of (Rules, To_String (Info.Elem_Name));
            end if;
            return "[]const u8";
         end Elem_Type;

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
           (Zig_Field (To_String (Rules (I).Name)));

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
               Used := True;
               P (Ind, "try v.append(al, .{ .name = " & Lbl & ", .index = " & Index
                  & ", .value = " & Val & " });");
            end Push;
         begin
            if Back_Target (Backs, Idx, Nm) > 0 then
               Used := True;
               P (Ind, "if (" & Expr & ") |c| {");
               Push ("null", ".{ .node = .{ ." & Variant (Back_Target (Backs, Idx, Nm)) & " = c } }");
               P (Ind, "}");
            elsif L > 0 and then Infos (L).Kind = Struct and then Scalar_Zig_Type (Nm) = "" then
               if Is_List then
                  P (Ind, "for (" & Expr & ", 0..) |*e, i| {");
                  Push ("i", ".{ .node = .{ ." & Variant (L) & " = e } }");
                  P (Ind, "}");
                  Used := True;
               else
                  Push ("null", ".{ .node = .{ ." & Variant (L) & " = &" & Expr & " } }");
               end if;
            elsif L > 0 and then Infos (L).Kind = List and then Scalar_Zig_Type (Nm) = "" then
               P (Ind, "for (" & Expr & ", 0..) |*e, i| {");
               Push ("i", ".{ .node = .{ ." & Variant (L) & " = e } }");
               P (Ind, "}");
            elsif J > 0 and then Infos (J).Kind = Enum and then Scalar_Zig_Type (Nm) = "" then
               declare
                  Names : constant String_Vectors.Vector :=
                    Enum_Names (Infos (J).Literals);
               begin
                  P (Ind, "{");
                  P (Ind + 1, "const s: []const u8 = switch (" & Expr & ") {");
                  for K in 1 .. Natural (Infos (J).Literals.Length) loop
                     P (Ind + 2, "." & To_String (Names (K)) & " => "
                        & Q (To_String (Infos (J).Literals (K))) & ",");
                  end loop;
                  if Enum_Open (Rules, J) then
                     P (Ind + 2, "else => ""?"",");
                  end if;
                  P (Ind + 1, "};");
                  Push ("null", ".{ .enum_ = s }");
                  P (Ind, "}");
               end;
            elsif T = "[]const u8" then
               if Is_List then
                  P (Ind, "for (" & Expr & ", 0..) |e, i| {");
                  Push ("i", ".{ .str = e }");
                  P (Ind, "}");
               else
                  Push ("null", ".{ .str = " & Expr & " }");
               end if;
            elsif T = "bool" then
               Push ("null", ".{ .bool_ = " & Expr & " }");
            elsif T'Length > 1 and then T (T'First) = 'i' then
               Push ("null", ".{ .int = @as(i64, @intCast(" & Expr & ")) }");
            elsif T'Length > 1 and then T (T'First) = 'u' then
               Push ("null", ".{ .uint = @as(u64, @intCast(" & Expr & ")) }");
            end if;
         end Kid;

         procedure Members
           (Idx : Natural; Alts_Of : Element_Vectors.Vector; Has_Alts : Boolean;
            All_Members : Member_Vectors.Vector; Bare : Boolean; Ind : Natural)
         is
         begin
            if not Has_Alts then
               for M of All_Members loop
                  Kid (Idx, To_String (M.Name), M.Is_List and then not Bare,
                       "x." & Zig_Field (To_String (M.Name)), Ind);
               end loop;
               return;
            end if;
            Used := True;
            P (Ind, "switch (x._alt) {");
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
                                "x." & Zig_Field (To_String (M.Name)), Ind + 2);
                        end loop;
                        P (Ind + 1, "},");
                     end;
                     St := K + 1;
                  end if;
               end loop;
            end;
            P (Ind + 1, "else => {},");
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
         P (0, "pub const Node = union(enum) {");
         for I in 1 .. N loop
            if Walked_Kind (I) then
               P (1, Variant (I) & ": *const " & (if Infos (I).Kind = Struct
                                                    then Zig_Type (To_String (Rules (I).Name))
                                                    else Elem_Type (I)) & ",");
            end if;
         end loop;
         P (0, "};");
         P (0, "");
         P (0, "pub const Val = union(enum) { node: Node, str: []const u8, int: i64, uint: u64, bool_: bool, enum_: []const u8 };");
         P (0, "/// A member of a node: its name, the place in a list if it is an element, and what it holds.");
         P (0, "pub const Kid = struct { name: []const u8, index: ?usize, value: Val };");
         P (0, "pub const Walk = enum { cont, skip, stop };");
         P (0, "");
         P (0, "pub fn node_kind_name(n: Node) []const u8 {");
         P (1, "return switch (n) {");
         for I in 1 .. N loop
            if Walked_Kind (I) then
               P (2, "." & Variant (I) & " => " & Q (To_String (Rules (I).Name)) & ",");
            end if;
         end loop;
         P (1, "};");
         P (0, "}");
         P (0, "");
         P (0, "/// Which alternative a node took, from 1; 0 for a node whose rule has none recorded.");
         P (0, "pub fn node_alt(n: Node) usize {");
         P (1, "return switch (n) {");
         for I in 1 .. N loop
            if Walked_Kind (I) and then Has_Alts (I) then
               P (2, "." & Variant (I) & " => |x| x._alt,");
            end if;
         end loop;
         P (2, "else => 0,");
         P (1, "};");
         P (0, "}");
         P (0, "");
         P (0, "pub fn node_alt_name(n: Node, " & (if (for some I in 1 .. N => Walked_Kind (I) and then Has_Alts (I)) then "alt" else "_") & ": usize) []const u8 {");
         P (1, "switch (n) {");
         for I in 1 .. N loop
            if Walked_Kind (I) and then Has_Alts (I) then
               P (2, "." & Variant (I) & " => return switch (alt) {");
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
               P (3, "else => """",");
               P (2, "},");
            end if;
         end loop;
         P (2, "else => return """",");
         P (1, "}");
         P (0, "}");
         P (0, "");
         P (0, "/// The members of a node, in the order the grammar has them (those of the alternative it took).");
         P (0, "pub fn node_kids(n: Node, v: *std.ArrayList(Kid), al: std.mem.Allocator) !void {");
         P (1, "switch (n) {");
         for I in 1 .. N loop
            if Walked_Kind (I) then
               declare
                  Info : constant Rule_Info := Infos (I);
               begin
                  Used := False;
                  P (2, "." & Variant (I) & " => |x| {");
                  declare
                     Body_At : constant Natural := Length (Buf);
                  begin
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
                              Used := True;
                              P (3, "try v.append(al, .{ .name = " & Q (Member_Label (EN))
                                 & ", .index = null, .value = .{ .node = .{ ." & Variant (L) & " = x } } });");
                           elsif Resolve_Type (Rules, EN) = "[]const u8" then
                              Used := True;
                              P (3, "try v.append(al, .{ .name = " & Q (Member_Label (EN))
                                 & ", .index = null, .value = .{ .str = x.* } });");
                           end if;
                        end;
                     else
                        Used := True;
                        P (3, "try v.append(al, .{ .name = ""value"", .index = null, .value = .{ .str = x.* } });");
                     end if;
                     if not Used then
                        --  nothing used x: say so, since Zig rejects an unused capture
                        declare
                           Cur : constant String := To_String (Buf);
                        begin
                           Buf := To_Unbounded_String
                             (Cur (Cur'First .. Cur'First + Body_At - 1)
                              & "            _ = x;" & LF
                              & Cur (Cur'First + Body_At .. Cur'Last));
                        end;
                     end if;
                  end;
                  P (2, "},");
               end;
            end if;
         end loop;
         P (1, "}");
         P (0, "}");
         P (0, "");
         P (0, "/// Enter and leave every node under n; enter answers .cont, .skip (no descent, no leave) or .stop.");
         P (0, "/// w has `fn enter(w, n: Node) Walk` and `fn leave(w, n: Node) Walk`.  False if the walk was stopped.");
         P (0, "pub fn node_walk(n: Node, w: anytype, al: std.mem.Allocator) !bool {");
         P (1, "switch (w.enter(n)) {");
         P (2, ".stop => return false,");
         P (2, ".skip => return true,");
         P (2, ".cont => {},");
         P (1, "}");
         P (1, "var kids: std.ArrayList(Kid) = .empty;");
         P (1, "defer kids.deinit(al);");
         P (1, "try node_kids(n, &kids, al);");
         P (1, "for (kids.items) |k| {");
         P (2, "switch (k.value) {");
         P (3, ".node => |c| if (!try node_walk(c, w, al)) return false,");
         P (3, "else => {},");
         P (2, "}");
         P (1, "}");
         P (1, "return w.leave(n) != .stop;");
         P (0, "}");
         P (0, "");
         P (0, "fn dump_into(out: *std.ArrayList(u8), al: std.mem.Allocator, n: Node) !void {");
         P (1, "try out.append(al, '(');");
         P (1, "try out.appendSlice(al, node_kind_name(n));");
         P (1, "const a = node_alt(n);");
         P (1, "if (a != 0) {");
         P (2, "try out.append(al, '[');");
         P (2, "try out.appendSlice(al, node_alt_name(n, a));");
         P (2, "try out.append(al, ']');");
         P (1, "}");
         P (1, "var kids: std.ArrayList(Kid) = .empty;");
         P (1, "defer kids.deinit(al);");
         P (1, "try node_kids(n, &kids, al);");
         P (1, "for (kids.items) |k| {");
         P (2, "try out.append(al, ' ');");
         P (2, "try out.appendSlice(al, k.name);");
         P (2, "if (k.index) |i| {");
         P (3, "var nb: [24]u8 = undefined;");
         P (3, "try out.appendSlice(al, try std.fmt.bufPrint(&nb, ""[{d}]"", .{i}));");
         P (2, "}");
         P (2, "try out.append(al, '=');");
         P (2, "switch (k.value) {");
         P (3, ".node => |c| try dump_into(out, al, c),");
         P (3, ".str => |t| {");
         P (4, "try out.append(al, '""');");
         P (4, "for (t) |c| {");
         P (5, "if (c == '""' or c == '\\') try out.append(al, '\\');");
         P (5, "if (c == '\n') try out.appendSlice(al, ""\\n"") else try out.append(al, c);");
         P (4, "}");
         P (4, "try out.append(al, '""');");
         P (3, "},");
         P (3, ".int => |i| { var nb: [24]u8 = undefined; try out.appendSlice(al, try std.fmt.bufPrint(&nb, ""{d}"", .{i})); },");
         P (3, ".uint => |u| { var nb: [24]u8 = undefined; try out.appendSlice(al, try std.fmt.bufPrint(&nb, ""{d}"", .{u})); },");
         P (3, ".bool_ => |b| try out.appendSlice(al, if (b) ""true"" else ""false""),");
         P (3, ".enum_ => |e| try out.appendSlice(al, e),");
         P (2, "}");
         P (1, "}");
         P (1, "try out.append(al, ')');");
         P (0, "}");
         P (0, "");
         P (0, "/// The S-expression of a node: (kind[alternative] member=value ...).");
         P (0, "pub fn node_dump(n: Node, al: std.mem.Allocator) ![]u8 {");
         P (1, "var out: std.ArrayList(u8) = .empty;");
         P (1, "try dump_into(&out, al, n);");
         P (1, "return out.items;");
         P (0, "}");
         P (0, "");
         P (0, "/// Two nodes are equal when their dumps are: same rules, alternatives, members and values.");
         P (0, "pub fn node_equal(a: Node, b: Node, al: std.mem.Allocator) !bool {");
         P (1, "return std.mem.eql(u8, try node_dump(a, al), try node_dump(b, al));");
         P (0, "}");
         P (0, "");
         if Spans_On then
            Some_Without := False;
            for I in 1 .. N loop
               if Walked_Kind (I) then
                  declare
                     Info : constant Rule_Info := Infos (I);
                     L    : constant Natural :=
                       (if Info.Kind = List and then Info.Elem_Members.Is_Empty
                             and then Info.Elem_Name /= Null_Unbounded_String
                        then Leaf (To_String (Info.Elem_Name)) else 0);
                  begin
                     if not (Has_Span (Info) or else (L > 0 and then Has_Span (Infos (L)))) then
                        Some_Without := True;
                     end if;
                  end;
               end if;
            end loop;
            P (0, "/// Where a node is in the text: its first byte and its last + 1 (the blanks before it are not in it).");
            P (0, "pub fn node_span(n: Node) ?[2]usize {");
            P (1, "return switch (n) {");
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
                        P (2, "." & Variant (I) & " => |x| .{ x._pos, x._end },");
                     end if;
                  end;
               end if;
            end loop;
            if Some_Without then
               P (2, "else => null,");
            end if;
            P (1, "};");
            P (0, "}");
            P (0, "");
            P (0, "/// The line and the column, both from 1, of a byte offset of text.");
            P (0, "pub fn node_where(text: []const u8, pos: usize) [2]usize {");
            P (1, "var l: usize = 1;");
            P (1, "var c: usize = 1;");
            P (1, "for (text, 0..) |ch, i| {");
            P (2, "if (i >= pos) break;");
            P (2, "if (ch == '\n') { l += 1; c = 1; } else c += 1;");
            P (1, "}");
            P (1, "return .{ l, c };");
            P (0, "}");
            P (0, "");
         end if;
         if Parents_On then
            P (0, "fn node_addr(n: Node) usize {");
            P (1, "return switch (n) {");
            P (2, "inline else => |x| @intFromPtr(x),");
            P (1, "};");
            P (0, "}");
            P (0, "");
            P (0, "/// Which node holds each node (--parents): built by `link_<root>`, read by `parent`.");
            P (0, "pub const Parents = struct {");
            P (1, "const Key = struct { addr: usize, kind: usize };");
            P (1, "map: std.AutoHashMapUnmanaged(Key, Node) = .empty,");
            P (1, "fn key(n: Node) Key { return .{ .addr = node_addr(n), .kind = @intFromEnum(std.meta.activeTag(n)) }; }");
            P (1, "/// The node that holds n, or null for a root.");
            P (1, "pub fn parent(self: *const Parents, n: Node) ?Node { return self.map.get(key(n)); }");
            P (0, "};");
            P (0, "");
            P (0, "fn link_into(m: *Parents, al: std.mem.Allocator, n: Node) !void {");
            P (1, "var kids: std.ArrayList(Kid) = .empty;");
            P (1, "defer kids.deinit(al);");
            P (1, "try node_kids(n, &kids, al);");
            P (1, "for (kids.items) |k| {");
            P (2, "switch (k.value) {");
            P (3, ".node => |c| {");
            P (4, "try m.map.put(al, Parents.key(c), n);");
            P (4, "try link_into(m, al, c);");
            P (3, "},");
            P (3, "else => {},");
            P (2, "}");
            P (1, "}");
            P (0, "}");
            P (0, "");
         end if;
         declare
            R  : constant Rule := Rules (1);
            RN : constant String := Zig_Snake (To_String (R.Name));
         begin
            if Infos (1).Kind = Struct then
               P (0, "pub fn walk_" & RN & "(root: *const " & Zig_Type (To_String (R.Name))
                  & ", w: anytype, al: std.mem.Allocator) !bool { return node_walk(.{ ." & Variant (1)
                  & " = root }, w, al); }");
               P (0, "pub fn dump_" & RN & "(root: *const " & Zig_Type (To_String (R.Name))
                  & ", al: std.mem.Allocator) ![]u8 { return node_dump(.{ ." & Variant (1)
                  & " = root }, al); }");
               if Parents_On then
                  P (0, "pub fn link_" & RN & "(root: *const " & Zig_Type (To_String (R.Name))
                     & ", al: std.mem.Allocator) !Parents {");
                  P (1, "var m = Parents{};");
                  P (1, "try link_into(&m, al, .{ ." & Variant (1) & " = root });");
                  P (1, "return m;");
                  P (0, "}");
               end if;
            elsif Leaf (To_String (R.Name)) > 0 and then Infos (Leaf (To_String (R.Name))).Kind = Struct then
               P (0, "pub fn walk_" & RN & "(root: *const " & Zig_Type (To_String (R.Name))
                  & ", w: anytype, al: std.mem.Allocator) !bool { return node_walk(.{ ."
                  & Variant (Leaf (To_String (R.Name))) & " = root }, w, al); }");
               P (0, "pub fn dump_" & RN & "(root: *const " & Zig_Type (To_String (R.Name))
                  & ", al: std.mem.Allocator) ![]u8 { return node_dump(.{ ."
                  & Variant (Leaf (To_String (R.Name))) & " = root }, al); }");
            elsif Infos (1).Kind = List then
               P (0, "pub fn walk_" & RN & "(root: []" & Elem_Type (1)
                  & ", w: anytype, al: std.mem.Allocator) !bool {");
               P (1, "for (root) |*e| { if (!try node_walk(.{ ." & Variant (1) & " = e }, w, al)) return false; }");
               P (1, "return true;");
               P (0, "}");
               if Parents_On then
                  P (0, "pub fn link_" & RN & "(root: []" & Elem_Type (1) & ", al: std.mem.Allocator) !Parents {");
                  P (1, "var m = Parents{};");
                  P (1, "for (root) |*e| try link_into(&m, al, .{ ." & Variant (1) & " = e });");
                  P (1, "return m;");
                  P (0, "}");
               end if;
               P (0, "pub fn dump_" & RN & "(root: []" & Elem_Type (1) & ", al: std.mem.Allocator) ![]u8 {");
               P (1, "var out: std.ArrayList(u8) = .empty;");
               P (1, "try out.appendSlice(al, ""(" & To_String (R.Name) & """);");
               P (1, "for (root) |*e| { try out.append(al, ' '); try dump_into(&out, al, .{ ." & Variant (1) & " = e }); }");
               P (1, "try out.append(al, ')');");
               P (1, "return out.items;");
               P (0, "}");
            end if;
         end;
      end Emit_Ast;

      Emitted   : array (1 .. N) of Boolean := [others => False];
      Remaining : Natural := 0;
      Res       : U;
   begin
      for I in 1 .. N loop
         Infos.Append (Analyze (Rules, I));
      end loop;

      Append (Res, "// generated by hbnf -- do not edit");
      Append (Res, LF);
      Append (Res, LF);

      --  Leaves first: scalars and enums carry no ordering constraints.
      for I in 1 .. N loop
         if Infos (I).Kind = Scalar or else Infos (I).Kind = Enum then
            Append (Res, Emit_Rule (I, Infos (I)));
            Append (Res, LF);
            Emitted (I) := True;
         end if;
      end loop;

      --  Structs and lists, in dependency order.  A cycle here means a type
      --  contains another by value, transitively, with no slice to break it.
      for I in 1 .. N loop
         if Is_Type (Infos (I)) then
            Remaining := Remaining + 1;
         end if;
      end loop;
      while Remaining > 0 loop
         declare
            Progress : Boolean := False;
         begin
            for I in 1 .. N loop
               if Is_Type (Infos (I)) and then not Emitted (I) then
                  declare
                     Ready : Boolean := True;
                  begin
                     for D of Deps (I) loop
                        if not Emitted (D) then
                           Ready := False;
                        end if;
                     end loop;
                     if Ready then
                        if Infos (I).Kind = List then
                           Append (Res, Emit_List (I, Infos (I)));
                        else
                           Append (Res, Emit_Rule (I, Infos (I)));
                        end if;
                        Append (Res, LF);
                        Emitted (I) := True;
                        Remaining := Remaining - 1;
                        Progress := True;
                     end if;
                  end;
               end if;
            end loop;
            if not Progress then
               raise Parse_Error with
                 "a rule's value cannot contain itself: the tree types are structs "
                 & "by value, so this one would be infinitely sized.  Routing "
                 & "the recursion through a list does not help (a list node "
                 & "holds its element by value too); RFCPLAN.md step 9 adds "
                 & "the pointer that breaks the cycle";
            end if;
         end;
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

      --  The fields Emit declared `?*T`: the commit point boxes what it
      --  parsed, and a rule that owns one releases it when a branch fails.
      Backs : constant HBNF_Compilable.Edge_Vectors.Vector :=
        Back_Edges_Zig (Rules);

      function Is_Core (Name : String) return Boolean is
        (Scalar_Zig_Type (Name) /= "");

      function Has_Alt (Els : Element_Vectors.Vector) return Boolean is
      begin
         for E of Els loop
            if E.Kind = Alt then
               return True;
            end if;
         end loop;
         return False;
      end Has_Alt;

      function Zig_Type_Of (Ref : String) return String is
         S : constant String := Scalar_Zig_Type (Ref);
      begin
         if S /= "" then
            return S;
         end if;
         return Zig_Type (Ref);
      end Zig_Type_Of;

      --  True when a pattern (or any nested group) names a rule reference.
      function Has_Name (Els : Element_Vectors.Vector) return Boolean is
      begin
         for E of Els loop
            if E.Kind = Name and then not Is_Hidden (To_String (E.Name)) then
               return True;
            elsif E.Kind = Group and then Has_Name (E.Items) then
               return True;
            end if;
         end loop;
         return False;
      end Has_Name;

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
        ("scan_" & Zig_Snake (Core_Base (Name))
         & "(p.text, p.pos, p.text.len)");

      --  The type a number of a core scalar (int / uN / iN) is read as, or
      --  "" for another scalar.
      function Number_Type (Name : String) return String is
        (if Name = "int" then "i64"
         elsif Core_Base (Name) = "int" then Name
         else "");

      --  Whether the matched number does not fit its type: parseInt refuses
      --  it.  An unsigned one takes no "-" at all (parseInt would take "-0").
      function Unfit (Name : String) return String is
        ("std.meta.isError(std.fmt.parseInt(" & Number_Type (Name)
         & ", p.text[p.pos .. p.pos + n], 10))"
         & (if Number_Type (Name) (Number_Type (Name)'First) = 'u'
            then " or p.text[p.pos] == '-'" else ""));

      --  The extra condition that rejects a matched bareword that is a
      --  keyword (`word` must not swallow a directive's keyword), or a number
      --  that does not fit its type, and its positive form.  n is the matched
      --  length, the text starts at p.pos.
      --  a boolean is one of these six words
      Is_Bool : constant String :=
        "std.mem.eql(u8, p.text[p.pos .. p.pos + n], ""yes"") or std.mem.eql(u8, p.text[p.pos .. p.pos + n], ""no"")"
        & " or std.mem.eql(u8, p.text[p.pos .. p.pos + n], ""on"") or std.mem.eql(u8, p.text[p.pos .. p.pos + n], ""off"")"
        & " or std.mem.eql(u8, p.text[p.pos .. p.pos + n], ""true"") or std.mem.eql(u8, p.text[p.pos .. p.pos + n], ""false"")";

      function Scalar_Reject (Name : String) return String is
        (if Name = "atom" or else Name = "word"
         then " or is_keyword(p.text[p.pos .. p.pos + n])"
         elsif Number_Type (Name) /= "" then " or " & Unfit (Name)
         elsif Name in "bool" | "flag" then " or !(" & Is_Bool & ")"
         else "");

      function Scalar_Guard (Name : String) return String is
        (if Name = "atom" or else Name = "word"
         then " and !is_keyword(p.text[p.pos .. p.pos + n])"
         elsif Number_Type (Name) /= "" then " and !(" & Unfit (Name) & ")"
         elsif Name in "bool" | "flag" then " and (" & Is_Bool & ")"
         else "");

      --  The Zig expression that converts the matched text into a core value.
      --  Pref and Cat make the `try` of str_value, which may allocate, into
      --  the `catch` of a branch that must not return.
      function Scalar_Value (Name : String; Pref, Cat : String := "")
        return String
      is
         Sl : constant String := "p.text[p.pos .. p.pos + n]";
      begin
         if Name = "str" then
            return Pref & "str_value(p.alloc, " & Sl & ")" & Cat;
         elsif Name = "bool" or else Name = "flag" then
            return "(std.mem.eql(u8, " & Sl & ", ""yes"") or "
              & "std.mem.eql(u8, " & Sl & ", ""on"") or "
              & "std.mem.eql(u8, " & Sl & ", ""true""))";
         elsif Name = "int" then
            return "std.fmt.parseInt(i64, " & Sl & ", 10) catch unreachable";
         elsif Name'Length >= 2 then
            declare
               P : constant Character := Name (Name'First);
               R : constant String := Name (Name'First + 1 .. Name'Last);
            begin
               if (P = 'u' or else P = 'i')
                 and then (for all C of R => C in '0' .. '9')
               then
                  return "std.fmt.parseInt(" & (if P = 'u' then "u" else "i")
                    & R & ", " & Sl & ", 10) catch unreachable";
               end if;
            end;
         end if;
         return Sl;
      end Scalar_Value;

      --  A letter-led literal is a keyword: matched by the `word` scanner, so
      --  `in` never matches the front of `input`.  Any other literal compares
      --  bytes.  (Same rule as the C backend's.)
      function Is_Keyword_Lit (S : String) return Boolean is
        (HBNF_Grammar.Keywords_Apply
         and then S'Length > 0
         and then (S (S'First) in 'a' .. 'z'
                   or else S (S'First) in 'A' .. 'Z'
                   or else S (S'First) = '_')
         and then (HBNF_Grammar.Keyword_Table.Is_Empty
                   or else HBNF_Grammar.Keyword_Table.Contains
                             (To_Unbounded_String (S))));

      --  A letter-led literal of a phrase rule is a whole word (`§26/34 & 51`): see HBNF_Grammar.Boundary_Literal.
      function Lit_Fn (Owner : Natural; No_Case : Boolean; Lit : String) return String is
      begin
         if Is_Keyword_Lit (Lit) then
            return (if No_Case then "p.expect_word_nocase" else "p.expect_word");
         elsif HBNF_Grammar.Boundary_Literal (Lit) and then Owner in 1 .. Natural (Rules.Length)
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
      --  injects each as a C scanner action, and this backend has its own Zig for them.
      function Is_Builtin_Jet (Nm : String) return Boolean is
        (Nm = "word" or else Nm = "int" or else Nm = "str" or else Nm = "ws");

      --  The scanner a scanner action rule runs: the built-in one, or the stub for
      --  hand-written C.
      function Jet_Fn (Nm : String) return String is
        ((if Is_Builtin_Jet (Nm) then "scan_" else "jet_") & Zig_Snake (Nm));

      --  A group of literals only, `0*1( "log" )`: its list entries carry
      --  no field, so each is a []const u8, as the list's type says.
      function Lit_Only (V : Element_Vectors.Vector) return Boolean is
        (for all X of V =>
           (X.Kind /= HBNF_Grammar.Name or else Is_Hidden (To_String (X.Name)))
           and then (X.Kind /= HBNF_Grammar.Group or else Lit_Only (X.Items)));

      function Ret_Type (Idx : Natural) return String is
         R : constant Rule := Rules (Idx);
         P : constant Element_Vectors.Vector := R.Pattern;
      begin
         if Is_Char_Rule (Rules, To_String (R.Name)) then
            return Zig_Type (To_String (R.Name));
         end if;
         if Natural (P.Length) = 1
           and then (P (1).Min /= 1 or else P (1).Max /= 1)
         then
            if P (1).Kind = HBNF_Grammar.Name then
               return "[]" & Zig_Type_Of (To_String (P (1).Name));
            elsif P (1).Kind = HBNF_Grammar.Group and then Lit_Only (P (1).Items)
            then
               return "[][]const u8";
            else
               return "[]" & Zig_Type (To_String (R.Name)) & "Entry";
            end if;
         end if;
         return Zig_Type (To_String (R.Name));
      end Ret_Type;

      --  The code-point match condition for one range, as a Zig boolean
      --  expression over the decoded code point `c` (a u32).  `c >= 0` is a
      --  useless comparison for an unsigned code point (Zig rejects it), so
      --  the lower bound is dropped when Lo = 0.
      function Range_Cond (Lo, Hi : Natural) return String is
      begin
         if Lo = 0 then
            return "(c <= " & Img (Hi) & ")";
         else
            return "(c >= " & Img (Lo) & " and c <= " & Img (Hi) & ")";
         end if;
      end Range_Cond;

      --  The same for a position that may be a second range too (a letter of a case-insensitive literal).
      function Range_Cond (Lo, Hi, Lo2, Hi2 : Natural) return String is
        (if Hi2 >= Lo2
         then "(" & Range_Cond (Lo, Hi) & " or " & Range_Cond (Lo2, Hi2) & ")"
         else Range_Cond (Lo, Hi));

      --  Where rewrites nest, a rewrite records the text it made for the span its run matched (`cx_rw` splices it in).
      function Keep_Rewrite (Text, Sid : String; Skips : Boolean) return String is
        ("    { const kr_ = p.pos; p.pos = rw_" & Sid & ";" & (if Skips then " p.skip_ws();" else "")
         & " const sr_ = p.pos; p.pos = kr_; try p.cx_rw_put(sr_, kr_ - sr_, " & Text & "); }" & ASCII.LF);

      procedure Emit_Seq
        (Owner : Natural;
         Els : Element_Vectors.Vector; First, Last : Natural;
         Dst  : String; Buf : in out U; Fail : String := ""; Ind : String := "    ";
         Active_Scope : String := "") is
         --  Whether this rule's file skips whitespace between elements
         --  (`whitespace none` says it does not).
         Skips : constant Boolean :=
           Rules (Owner).Whitespace /= Null_Unbounded_String;
         Pref : constant String := (if Fail = "" then "try " else "");
         Cat  : constant String := (if Fail = "" then "" else " catch " & Fail);
         Scopes : String_Vectors.Vector;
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

         --  `x as K` keeps where the text x matched is and how long; `$K`
         --  is that text again.  The pair is local to this sequence.
         Sid : constant String := Img (Bref_Seq + 1);
         function Tag_Var (Pfx : String; Tag : Unbounded_String) return String is
           (Pfx & "_" & Zig_Snake (To_String (Tag)) & "_" & Sid);
         --  A capture read through the frame (`$K^`): the number of the frame, as a usize.
         function Up_Slot_Img (E : Element_Access; Part : Character) return String is
           ("p.fs.items[p.fb + " & Img (Natural'Max (0, HBNF_Grammar.Slot_Of
              (To_String (Rules (Owner).Name),
               HBNF_Grammar.Up_Slot_Of (To_String (E.Ctx), Part)))) & "]");
         function Cap (Pfx : String; E : Element_Access) return String is
           (if HBNF_Grammar.Up_Level (To_String (E.Ctx)) >= 0
            then "@as(usize, @intCast(" & Up_Slot_Img (E, (if Pfx = "cp" then 'p' else 'l')) & "))"
            else Tag_Var (Pfx, E.Ctx));
         --  The text a tag kept
         function Tag_Slice (Tag : String) return String is
           ("p.text[" & Tag_Var ("cp", To_Unbounded_String (Tag)) & " .. " & Tag_Var ("cp", To_Unbounded_String (Tag))
            & " + " & Tag_Var ("cl", To_Unbounded_String (Tag)) & "]");
         --  A rewrite's template (CONTEXTS.md section 30) as the statements that put its parts, one after the other, in `sb_`
         function Tmpl_Zig (T : String) return String is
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
                     Append (R, Ind & "  " & Pref & "sb_.appendSlice(p.alloc, """ & T (S0 .. K - 1) & """)" & Cat & ";" & LF);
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
                           Append (R, Ind & "  if (p.cx_fact_get(" & Ctx_Const (W (D + 1 .. W'Last)) & ", "
                             & Tag_Slice (W (W'First .. D - 1)) & ")) |v_| " & Pref & "sb_.appendSlice(p.alloc, v_)" & Cat & ";" & LF);
                        else
                           Append (R, Ind & "  " & Pref & "sb_.appendSlice(p.alloc, " & Tag_Slice (W) & ")" & Cat & ";" & LF);
                        end if;
                     end;
                  end;
               end if;
            end loop;
            return To_String (R);
         end Tmpl_Zig;
         function Local_Reader (Tag : String) return Boolean is
           ((for some I in First .. Last =>
              (Els (I).Kind = Block and then Els (I).Op = B_Same
               and then To_String (Els (I).Ctx) = Tag))
           or else Tree_Mentions (Rules (Owner).Pattern, Tag)
           or else Yield_Mentions (Rules (Owner).Pattern, Tag));
      begin
         Bref_Seq := Bref_Seq + 1;
         for K in First .. Last loop
            if Els (K).Kind = Block and then Els (K).Op = B_As
              and then (Els (K).Id /= 1 or else Local_Reader (To_String (Els (K).Ctx)))
            then
               Append (Buf, Ind & "var " & Tag_Var ("cp", Els (K).Ctx) & ": usize = 0;");
               Append (Buf, LF);
               Append (Buf, Ind & "var " & Tag_Var ("cl", Els (K).Ctx) & ": usize = 0;");
               Append (Buf, LF);
               Append (Buf, Ind & "_ = &" & Tag_Var ("cp", Els (K).Ctx) & ";  _ = &"
                 & Tag_Var ("cl", Els (K).Ctx) & ";");
               Append (Buf, LF);
               Tree_Tag_Name.Append (Els (K).Ctx);
               Tree_Tag_Sid.Append (To_Unbounded_String (Sid));
            end if;
         end loop;
         if (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op = B_Reread) then
            Append (Buf, Ind & "const sg_" & Sid & " = p.pos;");   --  where this sequence began: a rewrite replaces what it matched
            Append (Buf, LF);
         end if;
         if HBNF_Grammar.Nested_Rewrite_Rule /= ""
           and then (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op in B_Tree | B_Yield)
         then
            Append (Buf, Ind & "const rw_" & Sid & " = p.pos;" & LF);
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
               --  pass tries the members not yet taken, in the order written, each as the sequence would write it, in a labelled
               --  block that a failure leaves; one that matched is marked and the pass starts again, and when none matches the
               --  group is over.  A member that failed gives back its input, its contexts and its fields.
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
                              Append (Buf, " " & Dst & Zig_Field (To_String (X.Name)) & " = std.mem.zeroes(@TypeOf("
                                & Dst & Zig_Field (To_String (X.Name)) & "));");
                           end if;
                        elsif X.Kind = Group then
                           Reset_Fields (X.Items);
                        end if;
                     end loop;
                  end Reset_Fields;
               begin
                  Append (Buf, Ind & "{ var ao" & Gid & " = [_]bool{false} ** " & Img (N) & "; var an" & Gid & ": u32 = 0; _ = &an" & Gid & ";");
                  Append (Buf, LF);
                  if not Cmb then
                     Append (Buf, Ind & "  while (true) {");
                     Append (Buf, LF);
                     if Pk /= ' ' then
                        Append (Buf, Ind & "    if (an" & Gid & " >= " & Img (PMax) & ") break;");
                        Append (Buf, LF);
                     end if;
                  end if;
                  for J in 1 .. N loop
                     declare
                        Mem : constant Element_Access := new HBNF_Grammar.Element'(Els (K + J).all);
                        Sj  : constant String := Gid & "_" & Img (J);
                        Rs0 : Natural;
                     begin
                        if Ada.Strings.Unbounded.Element (Els (K).Path, J) = '1' then
                           Req := Req + 1;
                           Append (Req_C, (if Length (Req_C) = 0 then "" else " and ") & "ao" & Gid & "[" & Img (J - 1) & "]");
                        end if;
                        Append (Buf, Ind & "    if (" & (if Cmb then "an" & Gid & " < " & Img (PMax)
                                                        else "!ao" & Gid & "[" & Img (J - 1) & "]") & ") {");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      const sv" & Sj & " = p.pos;" & (if Ctx_On then " const cp" & Sj & " = p.cx_mark();" else "")
                          & " var ok" & Sj & " = false;");
                        Append (Buf, LF);
                        Rs0 := Length (Buf);
                        Append (Buf, Ind & "      m" & Sj & ": {");
                        Append (Buf, LF);
                        Emit_Seq (Owner, Element_Vectors.To_Vector (Mem, 1), 1, 1, Dst, Buf, "break :m" & Sj, Ind & "        ",
                                  Active_Scope => (if not Scopes.Is_Empty then To_String (Scopes.Last_Element) else Active_Scope));
                        Append (Buf, Ind & "        ok" & Sj & " = true;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      }");
                        Append (Buf, LF);
                        Drop_Unused_Label (Buf, Rs0, Ind & "      m" & Sj & ": {", "break :m" & Sj, Ind & "      {");
                        Append (Buf, Ind & "      if (!ok" & Sj & ") { p.pos = sv" & Sj & ";"
                          & (if Ctx_On then " p.cx_reset(&cp" & Sj & ");" else ""));
                        Reset_Fields (Element_Vectors.To_Vector (Mem, 1));
                        Append (Buf, " } else if (p.pos > sv" & Sj & ") { ao" & Gid & "[" & Img (J - 1) & "] = true; an" & Gid & " += 1;"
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
                        Append (Buf, Ind & "  if (an" & Gid & " < " & Img (PMin) & ") { " & Pref
                          & "p.fail(""the members of the group"")" & Cat & "; }");
                        Append (Buf, LF);
                     end if;
                  elsif Req > 0 then
                     Append (Buf, Ind & "  if (!(" & To_String (Req_C) & ")) { " & Pref
                       & "p.fail(""all of the members of the group"")" & Cat & "; }");
                     Append (Buf, LF);
                  elsif Els (K).Code /= Null_Unbounded_String then
                     Append (Buf, Ind & "  if (an" & Gid & " == 0) { " & Pref
                       & "p.fail(""one of the members of the group"")" & Cat & "; }");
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
                  Append (Buf, Ind & "const es_" & Sid & "_" & Img (K) & " = p.pos;");
                  Append (Buf, LF);
               end if;
               --  A phrase rule skips whitespace before each element.
               if Self_Skipping (E, K) then
                  Append (Buf, Ind & "const sb_" & Sid & "_" & Img (K) & " = p.pos; p.skip_ws(); const sa_" & Sid & "_"
                    & Img (K) & " = p.pos;");
                  Pend := To_Unbounded_String
                    ("if (p.pos == sa_" & Sid & "_" & Img (K) & ") p.pos = sb_" & Sid & "_" & Img (K) & ";");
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
                        Append (Buf, Ind & Pref & Lit_Fn (Owner, E.No_Case, Lit)
                          & "(""" & Zig_Escape (Lit) & """, ""`"
                          & Zig_Escape (Lit) & "`"")" & Cat & ";");
                        Append (Buf, LF);
                     end;
                  when Name =>
                     if Is_Core (To_String (E.Name)) then
                        --  A core scalar: run its scanner at the position and
                        --  convert the matched text.
                        declare
                           NM : constant String := To_String (E.Name);
                        begin
                           Append (Buf, Ind & "{ const n = " & Scan_Call (NM)
                             & "; if (n == 0" & Scalar_Reject (NM) & ") { "
                             & Pref & "p.fail(""" & Core_Desc (NM) & """)"
                             & Cat & "; } " & Dst & Zig_Field (NM) & " = "
                             & Scalar_Value (NM, Pref, Cat)
                             & "; p.pos += n; }");
                           Append (Buf, LF);
                        end;
                     elsif Is_Hidden (To_String (E.Name)) then
                        --  Matched, and kept nowhere: the tree has no field for it.
                        declare
                           NM : constant String := To_String (E.Name);
                        begin
                           if Is_Char_Rule (Rules, NM) then
                              Append (Buf, Ind & "{ const n = " & Scan_Sel (Rules, NM)
                                & "(p.text, p.pos, p.text.len);"
                                & (if Can_Be_Empty (NM) then " "
                                   else " if (n == 0) { " & Pref & "p.fail("""
                                        & NM & """)" & Cat & "; } ")
                                & "p.pos += n; }");
                           else
                              Append (Buf, Ind & "_ = " & Pref
                                & Rule_Call (To_String (Rules (Owner).Name), E,
                                             "parse_" & Zig_Snake (NM) & "(p)")
                                & Cat & ";");
                           end if;
                           Append (Buf, LF);
                        end;
                     elsif Is_Char_Rule (Rules, To_String (E.Name)) then
                        --  A char-rule reference runs its scanner here and
                        --  yields the matched text.
                        declare
                           NM : constant String := To_String (E.Name);
                        begin
                           Append (Buf, Ind & "{ const n = " & Scan_Sel (Rules, NM)
                             & "(p.text, p.pos, p.text.len);"
                             & (if Can_Be_Empty (NM) then " "
                                else " if (n == 0) { " & Pref & "p.fail("""
                                     & NM & """)" & Cat & "; } ")
                             & Dst & Zig_Field (NM)
                             & " = p.text[p.pos .. p.pos + n]; p.pos += n; }");
                           Append (Buf, LF);
                        end;
                     elsif Back_Target (Backs, Owner, To_String (E.Name)) > 0
                     then
                        --  The back edge: parse the subtree, then box it.
                        --  Parsing first leaves nothing allocated to leak
                        --  when the subtree does not match.
                        Append (Buf, Ind & Dst
                          & Zig_Field (To_String (E.Name)) & " = "
                          & Pref & "p.box("
                          & Zig_Type_Of (To_String (E.Name)) & ", "
                          & Pref & Rule_Call (To_String (Rules (Owner).Name), E,
                                              Rule_Fn (Zig_Snake (To_String (E.Name))) & "(p)")
                          & Cat & ")" & Cat & ";");
                        Append (Buf, LF);
                     else
                        Append (Buf, Ind & Dst
                          & Zig_Field (To_String (E.Name)) & " = "
                          & Pref & Rule_Call (To_String (Rules (Owner).Name), E,
                                              "parse_" & Zig_Snake (To_String (E.Name)) & "(p)")
                          & Cat & ";");
                        Append (Buf, LF);
                     end if;
                  when Group =>
                     Emit_Seq (Owner, E.Items, 1, Natural (E.Items.Length), Dst, Buf,
                               Fail, Ind & "    ",
                               Active_Scope => (if not Scopes.Is_Empty then To_String (Scopes.Last_Element) else Active_Scope));
                  when Alt =>
                     null;
                  when Char_Range =>
                     null;
                  when Block =>
                     if E.Op = B_As then
                        --  where the text of the element before began, after the blanks
                        Append (Buf, Ind & "{ const k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "const st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_; "
                          & (if E.Id /= 1 or else Local_Reader (To_String (E.Ctx))
                             then Tag_Var ("cp", E.Ctx) & " = st_; " & Tag_Var ("cl", E.Ctx) & " = k_ - st_; "
                             else "")
                          & (if E.Id = 1
                             then Up_Slot_Img (E, 'p') & " = @as(i64, @intCast(st_)); "
                                  & Up_Slot_Img (E, 'l') & " = @as(i64, @intCast(k_ - st_)); "
                             else "")
                          & "}");
                        Append (Buf, LF);
                     elsif E.Op = B_Same and then E.Path /= Null_Unbounded_String then
                        --  `"END-" + $K`: the front and the text kept as K, one word
                        declare
                           Pre : constant String := To_String (E.Path);
                           Cp  : constant String := Cap ("cp", E);
                           Cl  : constant String := Cap ("cl", E);
                           function Same (A, B : String) return String is
                             (if E.Id = 2 then "std.ascii.eqlIgnoreCase(" & A & ", " & B & ")"
                              else "std.mem.eql(u8, " & A & ", " & B & ")");
                           Msg : constant String := "`" & Zig_Escape (Pre) & "` and the text kept as `"
                             & Zig_Escape (To_String (E.Ctx)) & "`";
                        begin
                           if Skips then
                              Append (Buf, Ind & "p.skip_ws();");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Ind & "{ const b_ = p.text; const pre_ = """ & Zig_Escape (Pre)
                             & """; const cl_ = " & Cl & ";");
                           Append (Buf, LF);
                           if Is_Keyword_Lit (Pre) then
                              Append (Buf, Ind & "  const n_ = scan_word(b_, p.pos, b_.len);");
                              Append (Buf, LF);
                              Append (Buf, Ind & "  if (n_ != pre_.len + cl_ or !"
                                & Same ("b_[p.pos .. p.pos + pre_.len]", "pre_") & " or !"
                                & Same ("b_[p.pos + pre_.len .. p.pos + n_]", "b_[" & Cp & " .. " & Cp & " + cl_]")
                                & ") { " & Pref & "p.fail(""" & Msg & """)" & Cat & "; }");
                              Append (Buf, LF);
                              Append (Buf, Ind & "  p.pos += n_; }");
                           else
                              Append (Buf, Ind & "  if (p.pos + pre_.len + cl_ > b_.len or !"
                                & Same ("b_[p.pos .. p.pos + pre_.len]", "pre_") & " or !"
                                & Same ("b_[p.pos + pre_.len .. p.pos + pre_.len + cl_]", "b_[" & Cp & " .. " & Cp & " + cl_]")
                                & ") { " & Pref & "p.fail(""" & Msg & """)" & Cat & "; }");
                              Append (Buf, LF);
                              Append (Buf, Ind & "  p.pos += pre_.len + cl_; }");
                           end if;
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Same then
                        if Skips and then not HBNF_Grammar.Is_Blanks_Capture (Rules, To_String (E.Ctx)) then
                           Append (Buf, Ind & "p.skip_ws();");
                           Append (Buf, LF);
                        end if;
                        if HBNF_Grammar.Up_Level (To_String (E.Ctx)) < 0 then
                        Append (Buf, Ind & "if (p.pos + " & Tag_Var ("cl", E.Ctx)
                          & " > p.text.len or !" & (if E.Id = 2 then "std.ascii.eqlIgnoreCase(" else "std.mem.eql(u8, ")
                          & "p.text[p.pos .. p.pos + "
                          & Tag_Var ("cl", E.Ctx) & "], p.text[" & Tag_Var ("cp", E.Ctx) & " .. "
                          & Tag_Var ("cp", E.Ctx) & " + " & Tag_Var ("cl", E.Ctx) & "])) { "
                          & Pref & "p.fail(""the same text again, `" & Zig_Escape (To_String (E.Ctx))
                          & "`"")" & Cat & "; }");
                        Append (Buf, LF);
                        Append (Buf, Ind & "p.pos += " & Tag_Var ("cl", E.Ctx) & ";");
                        Append (Buf, LF);
                        else
                        Append (Buf, Ind & "{ const cp_: usize = " & Cap ("cp", E) & "; const cl_: usize = "
                          & Cap ("cl", E) & ";");
                        Append (Buf, LF);
                        Append (Buf, Ind & "  if (p.pos + cl_ > p.text.len or !"
                          & (if E.Id = 2 then "std.ascii.eqlIgnoreCase(" else "std.mem.eql(u8, ")
                          & "p.text[p.pos .. p.pos + cl_], p.text[cp_ .. cp_ + cl_])) { "
                          & Pref & "p.fail(""the same text again, `" & Zig_Escape (To_String (E.Ctx))
                          & "`"")" & Cat & "; }");
                        Append (Buf, LF);
                        Append (Buf, Ind & "  p.pos += cl_; }");
                        Append (Buf, LF);
                        end if;
                     elsif E.Op = B_Guard then
                        --  the clause of a rule with numeric parameters applies
                        Append (Buf, Ind & "if (!" & HBNF_Grammar.Render_Guard
                          (To_String (E.Ctx), Guard_Slot'Access,
                           "and", "or", "!", "==", ">=", "<=")
                          & ") { " & Pref & "p.fail(""a number the rule takes"")" & Cat & "; }");
                        Append (Buf, LF);
                     elsif E.Op = B_Spaces then
                        --  exactly that many spaces
                        Append (Buf, Ind & "{ const n_: i64 = "
                          & Frame_Expr (To_String (Rules (Owner).Name), To_String (E.Ctx))
                          & "; var i_: i64 = 0;"
                          & " while (i_ < n_ and p.pos + @as(usize, @intCast(i_)) < p.text.len and p.text[p.pos + @as(usize, @intCast(i_))] == ' ') i_ += 1;"
                          & " if (i_ != n_) { " & Pref & "p.fail(""the indentation"")" & Cat
                          & "; } p.pos += @as(usize, @intCast(n_)); }");
                        Append (Buf, LF);
                     elsif E.Op = B_Bol then
                        --  the position is the start of a line; nothing is consumed
                        Append (Buf, Ind & "if (!(p.pos == 0 or p.text[p.pos - 1] == '\n')) { "
                          & Pref & "p.fail(""the beginning of a line"")" & Cat & "; }");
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
                                       Append (Cond, " or ");
                                    end if;
                                    Append (Cond, "p.g == " & Img (HBNF_Grammar.Switch_Index (Pre)));
                                    Fst := I + 1;
                                 end;
                              end if;
                           end loop;
                           Append (Buf, Ind & "if (" & (if E.Path = Null_Unbounded_String then "!(" else "(") & To_String (Cond)
                             & ")) { " & (if Fail = "" then "return error.Invalid;" else Fail & ";") & " }");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Eol then
                        --  a line feed, a carriage return or the end of the input follows
                        Append (Buf, Ind & "if (!(p.pos >= p.text.len or p.text[p.pos] == '\n' "
                          & "or p.text[p.pos] == '\r')) { "
                          & Pref & "p.fail(""the end of a line"")" & Cat & "; }");
                        Append (Buf, LF);
                     elsif E.Op = B_Col_Test then
                        --  `x where (col = 6)`: a test of the column at this position
                        Append (Buf, Ind & "{ var q_: usize = p.pos; var c_: i64 = 0;"
                          & " while (q_ > 0 and p.text[q_ - 1] != '\n' and p.text[q_ - 1] != '\r') { q_ -= 1; if ((p.text[q_] & 0xC0) != 0x80) c_ += 1; }"
                          & " if (!(" & HBNF_Grammar.Col_Condition_Text (To_String (E.Path), "zig") & ")) { "
                          & Pref & "p.fail(""a column where `" & To_String (E.Path) & "`"")" & Cat & "; } }");
                        Append (Buf, LF);
                     elsif E.Op = B_Col then
                        --  the column: the code points since the line began
                        Append (Buf, Ind & "{ var q_ = p.pos; var c_: i64 = 0;"
                          & " while (q_ > 0 and p.text[q_ - 1] != '\n' and p.text[q_ - 1] != '\r') { q_ -= 1; if ((p.text[q_] & 0xC0) != 0x80) c_ += 1; }"
                          & " p.fs.items[p.fb + "
                          & Img (Natural'Max (0, HBNF_Grammar.Slot_Of
                              (To_String (Rules (Owner).Name), To_String (E.Ctx))))
                          & "] = c_; }");
                        Append (Buf, LF);
                     elsif E.Op = B_Num then
                        --  the number the element before matched
                        Append (Buf, Ind & "{ var v_: i64 = 0;"
                          & " for (p.text[es_" & Sid & "_" & Img (Base_Of (K)) & " .. p.pos]) |ch_| { v_ = v_ * 10 + @as(i64, ch_ - '0'); }"
                          & " p.fs.items[p.fb + "
                          & Img (Natural'Max (0, HBNF_Grammar.Slot_Of
                              (To_String (Rules (Owner).Name), To_String (E.Ctx))))
                          & "] = v_; }");
                        Append (Buf, LF);
                     elsif E.Op = B_Yield then
                        --  `-> template`: the rule yields the text of the template, made in p.alloc (it lives as long
                        --  as the allocator does).  Nothing reads it: it is the member `str`, the other members cleared.
                        --  Bytes above 127 stay as they are in the literals.
                        declare
                           RN    : constant String := To_String (Rules (Owner).Name);
                           Parts : U;
                           Temps : U;
                           N_Tmp : Natural := 0;
                           function Lit (S : String) return String is
                              R : U;
                           begin
                              for C of S loop
                                 if Character'Pos (C) > 127 then
                                    Append (R, C);
                                 else
                                    Append (R, Zig_Escape ([1 => C]));
                                 end if;
                              end loop;
                              return To_String (R);
                           end Lit;
                           Nests : constant Boolean := HBNF_Grammar.Nested_Rewrite_Rule /= "";
                           function Slice_Of (Tag : String) return String is
                           begin
                              for X in reverse 1 .. Natural (Tree_Tag_Name.Length) loop
                                 if To_String (Tree_Tag_Name (X)) = Tag then
                                    declare
                                       Sd : constant String := To_String (Tree_Tag_Sid (X));
                                       V1 : constant String := "cp_" & Zig_Snake (Tag) & "_" & Sd;
                                       V2 : constant String := "cl_" & Zig_Snake (Tag) & "_" & Sd;
                                    begin
                                       if not Nests then
                                          return "p.text[" & V1 & " .. " & V1 & " + " & V2 & "]";
                                       end if;
                                       declare
                                          T : constant String := "rw" & Img (N_Tmp) & "_";
                                       begin
                                          N_Tmp := N_Tmp + 1;
                                          Append (Temps, Ind & "    const " & T & " = try p.cx_rw(" & V1 & ", " & V2 & ");" & LF
                                            & Ind & "    defer p.alloc.free(" & T & ");" & LF);
                                          return T;
                                       end;
                                    end;
                                 end if;
                              end loop;
                              raise HBNF_Grammar.Parse_Error with
                                "rule `" & RN & "` has a `->` whose tag `" & Tag & "` is not kept by an `as` in the same "
                                & "alternative before it: the Zig backend cannot read it here";
                           end Slice_Of;
                        begin
                           if Dst /= "r." or else Is_Hosted then
                              raise HBNF_Grammar.Parse_Error with
                                "rule `" & RN & "` has a `->` and its node is not a struct the Zig backend can give a "
                                & "text: `->` is not built here for a list entry or a hosted parser";
                           end if;
                           for Part of E.Parts loop
                              if Length (Parts) > 0 then
                                 Append (Parts, ", ");
                              end if;
                              if Part.Kind = HBNF_Grammar.Part_Lit then
                                 Append (Parts, """" & Lit (To_String (Part.Text)) & """");
                              elsif Part.Kind = HBNF_Grammar.Part_Param then
                                 declare
                                    T : constant String := "num" & Img (N_Tmp) & "_";
                                 begin
                                    Append (Temps, Ind & "    const " & T & " = try std.fmt.allocPrint(p.alloc, """
                                      & (if Part.Standalone then Lit (To_String (Part.Indent)) else "") & "{d}"
                                      & (if Part.Standalone and then Part.Newline then "\n" else "") & """, .{"
                                      & Guard_Slot (Natural'Value (To_String (Part.Arg))) & "});" & LF
                                      & Ind & "    defer p.alloc.free(" & T & ");" & LF);
                                    Append (Parts, T);
                                    N_Tmp := N_Tmp + 1;
                                 end;
                              elsif Part.Standalone then
                                 declare
                                    V : constant String := Slice_Of (To_String (Part.Text));
                                    T : constant String := "ind" & Img (N_Tmp) & "_";
                                 begin
                                    Append (Temps, Ind & "    const " & T & " = try hbnf_ind(p.alloc, "
                                      & V & ", """ & Lit (To_String (Part.Indent)) & """, "
                                      & (if Part.Newline then "true" else "false") & ");" & LF
                                      & Ind & "    defer p.alloc.free(" & T & ");" & LF);
                                    Append (Parts, T);
                                    N_Tmp := N_Tmp + 1;
                                 end;
                              else
                                 Append (Parts, Slice_Of (To_String (Part.Text)));
                              end if;
                           end loop;
                           Append (Buf, Ind & "{" & LF & To_String (Temps)
                             & Ind & "    const y_ = std.mem.concat(p.alloc, u8, &[_][]const u8{ " & To_String (Parts)
                             & " }) catch return error.OutOfMemory;" & LF
                             & Ind & "    deinit_" & Zig_Snake (RN) & "(&r, p.alloc);" & LF
                             & Ind & "    r = std.mem.zeroes(" & Zig_Type (RN) & ");" & LF
                             & Ind & "    r." & Zig_Field ("str") & " = y_;" & LF
                             & (if Nests then Keep_Rewrite ("y_", Sid, Skips and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), Els (First))) else "")
                             & Ind & "}" & LF);
                        end;
                     elsif E.Op = B_Tree then
                        --  `->> template`: the tree of the rule is as if the template, read by the rule itself,
                        --  had matched.  The input is not touched and the position stays after the pattern.  The
                        --  template's text is made in p.alloc (the strings of the tree point into it: it lives
                        --  as long as the allocator does), read by the rule from its first alternative, and must
                        --  be read whole.  td counts the rewrites inside one another.
                        declare
                           RN    : constant String := To_String (Rules (Owner).Name);
                           T     : constant String := To_String (E.Code);
                           Parts : U;
                           Q     : Natural := T'First;
                           Rel   : constant String := Zig_Snake (RN);
                           Temps : U;
                           N_Tmp : Natural := 0;
                           function Fl (Msg : String) return String is
                             (Pref & "p.fail(""" & Msg & """)" & Cat & ";");
                        begin
                           if Dst /= "r." then
                              raise HBNF_Grammar.Parse_Error with
                                "rule `" & RN & "` has a `->>` that is not in its own alternative: "
                                & "this backend builds `->>` for a rule that is a struct, not for an entry of a list";
                           end if;
                           while Q <= T'Last loop
                              if T (Q) in ' ' | ASCII.HT then
                                 Q := Q + 1;
                              elsif T (Q) = '"' then
                                 declare
                                    S0 : constant Natural := Q + 1;
                                 begin
                                    Q := S0;
                                    while Q <= T'Last and then T (Q) /= '"' loop
                                       if T (Q) = '\' then
                                          Q := Q + 1;
                                       end if;
                                       Q := Q + 1;
                                    end loop;
                                    if Length (Parts) > 0 then
                                       Append (Parts, ", ");
                                    end if;
                                    Append (Parts, """" & T (S0 .. Q - 1) & """");
                                    Q := Q + 1;
                                 end;
                              else
                                 declare
                                    S0    : constant Natural := Q;
                                    Found : Natural := 0;
                                 begin
                                    while Q <= T'Last and then T (Q) not in ' ' | ASCII.HT | '"' loop
                                       Q := Q + 1;
                                    end loop;
                                    declare
                                       Tag : constant String := T (S0 .. Q - 1);
                                    begin
                                       for X in reverse 1 .. Natural (Tree_Tag_Name.Length) loop
                                          if To_String (Tree_Tag_Name (X)) = Tag then
                                             Found := X;
                                             exit;
                                          end if;
                                       end loop;
                                       if Found = 0 then
                                          raise HBNF_Grammar.Parse_Error with
                                            "rule `" & RN & "`: the `->>` template names `" & Tag
                                            & "`, which no `as " & Tag & "` binds in this alternative before it "
                                            & "(this backend: strings and tags)";
                                       end if;
                                       declare
                                          Sd : constant String := To_String (Tree_Tag_Sid (Found));
                                          V1 : constant String := "cp_" & Zig_Snake (Tag) & "_" & Sd;
                                          V2 : constant String := "cl_" & Zig_Snake (Tag) & "_" & Sd;
                                       begin
                                          if Length (Parts) > 0 then
                                             Append (Parts, ", ");
                                          end if;
                                          if HBNF_Grammar.Nested_Rewrite_Rule = "" then
                                             Append (Parts, "p.text[" & V1 & " .. " & V1 & " + " & V2 & "]");
                                          else
                                             declare
                                                W : constant String := "rw" & Img (N_Tmp) & "_";
                                             begin
                                                N_Tmp := N_Tmp + 1;
                                                Append (Temps, Ind & "    const " & W & " = try p.cx_rw(" & V1 & ", " & V2 & ");"
                                                  & LF & Ind & "    defer p.alloc.free(" & W & ");" & LF);
                                                Append (Parts, W);
                                             end;
                                          end if;
                                       end;
                                    end;
                                 end;
                              end if;
                           end loop;
                           Append (Buf, Ind & "{");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    if (p.td >= 200) { " & Fl ("a rewrite that ends") & " }");
                           Append (Buf, LF);
                           Append (Buf, To_String (Temps));
                           Append (Buf, Ind & "    const t_ = std.mem.concat(p.alloc, u8, &[_][]const u8{ "
                             & To_String (Parts) & " }) catch return error.OutOfMemory;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    var sp_ = p.*;");
                           Append (Buf, LF);
                           if Ctx_On then
                              --  the contexts are the same ones, inside and out: what was put while reading stays, unless
                              --  the reading fails; what was recorded of the text made here goes with it
                              Append (Buf, Ind & "    const m_ = p.cx_mark();" & LF);
                           end if;
                           Append (Buf, Ind & "    sp_.text = t_; sp_.pos = 0; sp_.e = .{}; sp_.td = p.td + 1;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    var sub_: " & Zig_Type (RN) & " = std.mem.zeroes(" & Zig_Type (RN) & ");");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    var ok_ = true;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    if (parse_" & Rel & "(&sp_)) |v_| { sub_ = v_; } else |err_| { if (err_ == error.OutOfMemory) return err_; ok_ = false; }");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    if (ok_ and sp_.pos != t_.len) { deinit_" & Rel & "(&sub_, p.alloc); ok_ = false; }");
                           Append (Buf, LF);
                           if Ctx_On then
                              Append (Buf, Ind & "    p.cx = sp_.cx; p.cx_log = sp_.cx_log;" & LF
                                & Ind & "    if (!ok_) p.cx_reset(&m_);" & LF);
                              if HBNF_Grammar.Nested_Rewrite_Rule /= "" then
                                 Append (Buf, Ind & "    p.cx_rw_drop(m_, p.td);" & LF);
                              end if;
                           end if;
                           Append (Buf, Ind & "    if (!ok_) { p.alloc.free(t_); " & Fl ("a tree that is as `" & RN & "`") & " }");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    deinit_" & Rel & "(&r, p.alloc);");
                           Append (Buf, LF);
                           Append (Buf, Ind & "    r = sub_;");
                           Append (Buf, LF);
                           if HBNF_Grammar.Nested_Rewrite_Rule /= "" then
                              Append (Buf, Keep_Rewrite ("t_", Sid, Skips and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), Els (First))));
                           end if;
                           Append (Buf, Ind & "}");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Val_Test then
                        --  `x where (v <= 65535)`: the number the element before matched, and the column it starts in
                        Append (Buf, Ind & "{ const k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "const st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_; var v_: i64 = 0; var c_: i64 = 0; var q_: usize = st_; var n_ = false;"
                          & " if (q_ < k_ and p.text[q_] == '-') { n_ = true; q_ += 1; }"
                          & " while (q_ < k_ and p.text[q_] >= '0' and p.text[q_] <= '9') : (q_ += 1) { v_ = v_ *% 10 +% @as(i64, p.text[q_] - '0'); }"
                          & " if (n_) v_ = -v_; var r_: usize = st_;"
                          & " while (r_ > 0 and p.text[r_ - 1] != '\n' and p.text[r_ - 1] != '\r') { r_ -= 1; if ((p.text[r_] & 0xC0) != 0x80) c_ += 1; }"
                          & " _ = .{ v_, c_ }; if (!(" & HBNF_Grammar.Col_Condition_Text (To_String (E.Path), "zig") & ")) { p.pos = st_; "
                          & Pref & "p.fail(""a value where `" & To_String (E.Path) & "`"")" & Cat & "; } }");
                        Append (Buf, LF);
                     elsif E.Op = B_Both then
                        --  `a intersect b` and `x in ( "a" "b" )`: the text the element before matched is read again by the rule b (or is
                        --  one of the literals and rules written), ending where it ended; the parser reads the text cut at k_ meanwhile
                        Append (Buf, Ind & "{ const k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "const st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_;");
                        Append (Buf, LF);
                        if E.Look.First_Element.Kind = Group then
                           Append (Buf, Ind & "  var in_ = false;");
                           Append (Buf, LF);
                           for X of E.Look.First_Element.Items loop
                              if X.Kind = Literal then
                                 Append (Buf, Ind & "  if (!in_ and "
                                   & (if X.No_Case then "std.ascii.eqlIgnoreCase(p.text[st_..k_], """ else "std.mem.eql(u8, p.text[st_..k_], """)
                                   & Zig_Escape (To_String (X.Lit)) & """)) in_ = true;");
                                 Append (Buf, LF);
                              elsif X.Kind = Name then
                                 Append (Buf, Ind & "  if (!in_) { const full_ = p.text; p.text = full_[0..k_]; p.pos = st_; var ok_ = true; _ = "
                                   & Rule_Call (To_String (Rules (Owner).Name), X, "parse_" & Zig_Snake (To_String (X.Name)) & "(p)")
                                   & " catch { ok_ = false; }; const end_ = p.pos; p.text = full_; p.pos = k_; if (ok_ and end_ == k_) in_ = true; }");
                                 Append (Buf, LF);
                              end if;
                           end loop;
                           Append (Buf, Ind & "  if (!in_) { " & Pref & "p.fail(""one of the words written"")" & Cat & "; } }");
                           Append (Buf, LF);
                        else
                           declare
                              X  : constant Element_Access := E.Look.First_Element;
                              NM : constant String := To_String (X.Name);
                           begin
                              Append (Buf, Ind & "  const full_ = p.text; p.text = full_[0..k_]; p.pos = st_; var ok_ = true; _ = "
                                & Rule_Call (To_String (Rules (Owner).Name), X, "parse_" & Zig_Snake (NM) & "(p)")
                                & " catch { ok_ = false; }; const end_ = p.pos; p.text = full_; p.pos = k_;");
                              Append (Buf, LF);
                              Append (Buf, Ind & "  if (!ok_ or end_ != k_) { " & Pref & "p.fail(""text that is also `" & NM & "`"")" & Cat & "; } }");
                              Append (Buf, LF);
                           end;
                        end if;
                     elsif E.Op in B_Test | B_Not_Test then
                        --  `x ? types` / `x ?! types`: the text x matched is (not) in the context
                        Append (Buf, Ind & "{ const k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "const st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "  if (" & (if E.Op = B_Test then "!" else "")
                          & "p.cx_has(" & Ctx_Const (To_String (E.Ctx)) & ", p.text[st_..k_])) { p.pos = st_; "
                          & Pref & "p.fail(""a name " & (if E.Op = B_Test then "in `" else "not in `")
                          & To_String (E.Ctx) & "`"")" & Cat & "; } }");
                        Append (Buf, LF);
                     elsif E.Op = B_Bind then
                        declare
                           Path : constant String := To_String (E.Path);
                           R    : Unbounded_String := To_Unbounded_String (Dst);
                           B    : Natural := Path'First;
                        begin
                           for Q in Path'Range loop
                              if Path (Q) = '.' then
                                 Append (R, Zig_Field (Path (B .. Q - 1)) & ".");
                                 B := Q + 1;
                              end if;
                           end loop;
                           Append (R, Zig_Field (Path (B .. Path'Last)));
                           Append (Buf, Ind & Pref & "p.cx_add(" & Ctx_Const (To_String (E.Ctx)) & ", "
                             & To_String (R) & ")" & Cat & ";");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Fact then
                        --  `=> tag.attr = tag2`: the text kept as tag2 is the attribute `attr` of the name kept as tag
                        Append (Buf, Ind & Pref & "p.cx_fact_put(" & Ctx_Const (To_String (E.Path)) & ", "
                          & Tag_Slice (To_String (E.Ctx)) & ", " & Tag_Slice (To_String (E.Code)) & ")" & Cat & ";");
                        Append (Buf, LF);
                     elsif E.Op = B_Fact_Inc then
                        Append (Buf, Ind & Pref & "p.cx_fact_inc(" & Ctx_Const (To_String (E.Path)) & ", "
                          & Tag_Slice (To_String (E.Ctx)) & ", " & To_String (E.Code) & ")" & Cat & ";");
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
                           Append (Buf, Ind & "if (!(p.cx_fact_count(" & Ctx_Const (To_String (E.Path)) & ", "
                             & Tag_Slice (To_String (E.Ctx)) & ") " & OpS & " " & To_String (E.Code)
                             & ")) { " & Pref & "p.fail(""a valid " & To_String (Rules (Owner).Name) & """)" & Cat & "; }");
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
                           Nd     : constant String := (if Dst = "n." then "&n" else "{}");
                           function Cmp_Z (Id : Natural) return String is
                             (case Id is when 0 => "==", when 1 => "!=", when 2 => "<",
                                         when 3 => "<=", when 4 => ">", when others => ">=");
                        begin
                           Append (Buf, Ind & "{ ");
                           if Sc_Use = "" then
                              Append (Buf, "const ex_m_: usize = 0; ");
                           end if;
                           Append (Buf, "var ex_ns_ = " & Pref & "p.cx_scope_names(" & Ctx_Const (To_String (E.Ctx))
                             & ", &" & (if Sc_Use /= "" then Sc_Use else "ex_m_") & ")" & Cat
                             & "; defer ex_ns_.deinit(p.alloc);");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  for (ex_ns_.items) |nm_| {");
                           Append (Buf, LF);
                           if Has_Fl then
                              declare
                                 Fl : constant Element_Access := E.Look (1);
                              begin
                                 Append (Buf, Ind & "    if (!(p.cx_fact_count(" & Ctx_Const (To_String (Fl.Path))
                                   & ", nm_) " & Cmp_Z (Fl.Id) & " " & To_String (Fl.Code) & ")) continue;");
                                 Append (Buf, LF);
                              end;
                           end if;
                           if Mode = 0 then
                              Append (Buf, Ind & "    const tx_: []const u8 = nm_; const ln_ = tx_.len; _ = .{ p, tx_, ln_ };" & LF);
                              Append (Buf, Ind & "    (struct { fn f(parser: anytype, text: []const u8, len: usize, node: anytype) void { _ = .{ parser, text, len, node };"
                                & To_String (E.Code) & " } }).f(p, tx_, ln_, " & Nd & ");");
                           elsif Mode = 1 then
                              Append (Buf, Ind & "    const tx_: []const u8 = nm_; const ln_ = tx_.len; _ = .{ p, tx_, ln_ };" & LF);
                              Append (Buf, Ind & "    const ok_: bool = (struct { fn f(parser: anytype, text: []const u8, len: usize, node: anytype) bool { _ = .{ parser, text, len, node };"
                                & To_String (E.Code) & " } }).f(p, tx_, ln_, " & Nd & ");" & LF);
                              Append (Buf, Ind & "    if (!ok_) { " & Pref & "p.fail(""a valid " & To_String (Rules (Owner).Name) & """)" & Cat & "; }");
                           else
                              declare
                                 Pr : constant Element_Access := E.Look (NLk);
                              begin
                                 Append (Buf, Ind & "    if (!(p.cx_fact_count(" & Ctx_Const (To_String (Pr.Path))
                                   & ", nm_) " & Cmp_Z (Pr.Id) & " " & To_String (Pr.Code) & ")) { "
                                   & Pref & "p.fail(""a valid " & To_String (Rules (Owner).Name) & """)" & Cat & "; }");
                              end;
                           end if;
                           Append (Buf, LF & Ind & "  } }");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Reread then
                        --  `=> template [with tag.attr = tag2]`: the match is replaced by the template, and the parse starts again
                        declare
                           W  : constant String := To_String (E.Path);
                           Eq : Natural := 0;
                        begin
                           Append (Buf, Ind & "{ const k_ = p.pos; "
                             & (if Skips then "p.pos = sg_" & Sid & "; p.skip_ws(); " else "")
                             & "const st_ = " & (if Skips then "p.pos" else "sg_" & Sid) & "; p.pos = k_;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "  var sb_: std.ArrayList(u8) = .empty;");
                           Append (Buf, LF);
                           Append (Buf, Tmpl_Zig (To_String (E.Code)));
                           --  only a `with` clause changes the text after it is made; Zig refuses a `var` nothing changes
                           Append (Buf, Ind & "  " & (if W = "" then "const" else "var") & " rt_: []const u8 = sb_.items;");
                           Append (Buf, LF);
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
                                 Append (Buf, Ind & "  if (p.cx_fact_get(" & Ctx_Const (L (D + 1 .. L'Last)) & ", "
                                   & Tag_Slice (L (L'First .. D - 1)) & ")) |ps_| rt_ = " & Pref & "bnf_subst(p.alloc, sb_.items, ps_, "
                                   & Tag_Slice (A) & ")" & Cat & ";");
                                 Append (Buf, LF);
                              end;
                           end if;
                           Append (Buf, Ind & "  if (!p.rr) { p.rr = true; p.rr_s = st_; p.rr_e = k_; p.rr_t = rt_; } "
                             & Pref & "p.fail(""a rewrite"")" & Cat & "; }");
                           Append (Buf, LF);
                        end;
                     elsif E.Op in B_Add | B_Remove then
                        --  `=> set += tag` and `set -= tag`: the text kept as the tag (Ctx) goes into the set (Path), or out of it
                        Append (Buf, Ind & Pref & "p." & (if E.Op = B_Add then "cx_add(" else "cx_del(")
                          & Ctx_Const (To_String (E.Path)) & ", p.text[" & Tag_Var ("cp", E.Ctx) & " .. "
                          & Tag_Var ("cp", E.Ctx) & " + " & Tag_Var ("cl", E.Ctx) & "])" & Cat & ";");
                        Append (Buf, LF);
                     elsif E.Op = B_Switch then
                        if E.Path = Null_Unbounded_String then
                           Append (Buf, Ind & "p.push_g("
                             & Img (HBNF_Grammar.Switch_Index (To_String (E.Ctx))) & ");");
                        else
                           Append (Buf, Ind & "if (P.grammar_named(p.text[" & Tag_Var ("cp", E.Ctx) & " .. "
                             & Tag_Var ("cp", E.Ctx) & " + " & Tag_Var ("cl", E.Ctx) & "])) |g_| p.push_g(g_) else { p.pos = "
                             & Tag_Var ("cp", E.Ctx) & "; " & Pref & "p.fail(""a grammar: "
                             & Zig_Escape (Switch_Names) & """)" & Cat & "; }");
                        end if;
                        Append (Buf, LF);
                     elsif E.Op = B_Scope then
                        Cx_Seq := Cx_Seq + 1;
                        Scopes.Append (To_Unbounded_String ("sc_" & Img (Cx_Seq)));
                        Append (Buf, Ind & "const sc_" & Img (Cx_Seq) & " = p.cx_mark();");
                        Append (Buf, LF);
                     elsif E.Op in B_Where | B_Bind_Code then
                        --  the author's Zig, over the text of the element before (as C's is): `p` the parser, `text` what that
                        --  element matched, `len` its length, `n` the node being made.  `%where` is a block that gives a bool
                        --  (false fails the alternative), `%bind { }` is statements.  (Zig does not let a parameter take the name of one
                        --  outside it, so the parser is `parser` and the node `node` here.)
                        Append (Buf, Ind & "{ const k_ = p.pos; "
                          & (if Skips and then not Blanks_Before (K) then "p.pos = es_" & Sid & "_" & Img (Base_Of (K))
                               & "; p.skip_ws(); " else "")
                          & "const st_ = " & (if Skips and then not Blanks_Before (K) then "p.pos" else "es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; p.pos = k_; const tx_: []const u8 = p.text[st_..k_]; const ln_ = tx_.len; _ = .{ p, tx_, ln_, st_ };");
                        Append (Buf, LF);
                        --  the code is a function body, as C's is (a `return` gives the bool): `n` is the node when the rule has one
                        declare
                           Nd : constant String := (if Dst = "n." then "&n" else "{}");
                        begin
                           if E.Op = B_Where then
                              Append (Buf, Ind & "  const ok_: bool = (struct { fn f(parser: anytype, text: []const u8, len: usize, node: anytype) bool { _ = .{ parser, text, len, node };"
                                & To_String (E.Code) & " } }).f(p, tx_, ln_, " & Nd & ");");
                              Append (Buf, LF);
                              Append (Buf, Ind & "  if (!ok_) { p.pos = st_; " & Pref & "p.fail(""a valid "
                                & To_String (Rules (Owner).Name) & """)" & Cat & "; } }");
                           else
                              Append (Buf, Ind & "  (struct { fn f(parser: anytype, text: []const u8, len: usize, node: anytype) void { _ = .{ parser, text, len, node };"
                                & To_String (E.Code) & " } }).f(p, tx_, ln_, " & Nd & "); }");
                           end if;
                        end;
                        Append (Buf, LF);
                     elsif E.Op in B_Not | B_And then
                        --  !x / &x: x is tried at this place and nothing is consumed
                        declare
                           Desc  : Unbounded_String;
                           First_El : Boolean := True;
                           Open  : Boolean := False;
                           procedure Close is
                           begin
                              if Open then
                                 Append (Buf, Ind & "    if (ok_) hit_ = true;");
                                 Append (Buf, LF);
                                 Append (Buf, Ind & "}");
                                 Append (Buf, LF);
                                 Open := False;
                              end if;
                           end Close;
                        begin
                           Append (Buf, Ind & "{ const sv_ = p.*; var hit_ = false;" & (if Skips
                                then " const sp_ = p.pos; p.skip_ws(); const hs_ = [2]usize{ sp_, p.pos };"
                                  & " var ps_: usize = 0; while (ps_ < 2) : (ps_ += 1) {"
                                  & " if (hit_ or (ps_ == 1 and hs_[1] == sp_)) break; const h0_ = hs_[ps_];"
                                else " const h0_ = p.pos;"));
                           Append (Buf, LF);
                           for X of E.Look loop
                              if X.Kind = Alt then
                                 Close;
                                 Append (Desc, " or ");
                              else
                                 if not Open then
                                    Append (Buf, Ind & "  if (!hit_) { var ok_ = true; p.pos = h0_;");
                                    Append (Buf, LF);
                                    Open := True;
                                    First_El := True;
                                 end if;
                                 if not First_El and then Skips then
                                    Append (Buf, Ind & "    if (ok_) p.skip_ws();");
                                    Append (Buf, LF);
                                 end if;
                                 First_El := False;
                                 if X.Kind = Literal then
                                    declare
                                       Lit : constant String := To_String (X.Lit);
                                    begin
                                       Append (Desc, "`" & Lit & "`");
                                       Append (Buf, Ind & "    if (ok_) " & Lit_Fn (Owner, X.No_Case, Lit)
                                         & "(""" & Zig_Escape (Lit) & """, ""`" & Zig_Escape (Lit)
                                         & "`"") catch { ok_ = false; };");
                                    end;
                                 else
                                    declare
                                       NM : constant String := To_String (X.Name);
                                       Scan : constant String :=
                                         (if Is_Core (NM) then Scan_Call (NM)
                                          elsif Is_Char_Rule (Rules, NM)
                                          then Scan_Sel (Rules, NM) & "(p.text, p.pos, p.text.len)"
                                          else "");
                                    begin
                                       Append (Desc, NM);
                                       if Scan /= "" then
                                          Append (Buf, Ind & "    if (ok_) { const n_ = " & Scan
                                            & "; if (n_ > 0) { p.pos += n_; } else { ok_ = false; } }");
                                       elsif Find (Rules, NM) = 0 then
                                          raise Parse_Error with
                                            "a lookahead (`!` or `&`) looks at a literal, a rule or "
                                            & "alternatives of those, and `" & NM & "` is not defined";
                                       else
                                          --  a phrase rule: parsed here and thrown away; the whole parser is put
                                          --  back below
                                          Append (Buf, Ind & "    if (ok_) { _ = "
                                            & Rule_Call (To_String (Rules (Owner).Name), X,
                                                         "parse_" & Zig_Snake (NM) & "(p)")
                                            & " catch { ok_ = false; }; }");
                                       end if;
                                    end;
                                 end if;
                                 Append (Buf, LF);
                              end if;
                           end loop;
                           Close;
                           if Skips then
                              Append (Buf, Ind & "  }");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Ind & "  p.* = sv_;");
                           Append (Buf, LF);
                           if E.Op = B_Not then
                              Append (Buf, Ind & "  if (hit_) { " & Pref & "p.fail(""something other than "
                                & Zig_Escape (To_String (Desc)) & """)" & Cat & "; } }");
                           else
                              Append (Buf, Ind & "  if (!hit_) { " & Pref & "p.fail("""
                                & Zig_Escape (To_String (Desc)) & """)" & Cat & "; } }");
                           end if;
                           Append (Buf, LF);
                        end;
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
            Append (Buf, Ind & Pref & "p.cx_scope_end(&" & To_String (Scopes (Q)) & ")" & Cat & ";");
            Append (Buf, LF);
         end loop;
      end Emit_Seq;

      --  Emit a backtracking alternation over the Alt-separated branches in
      --  Els.  Each branch runs inside a labelled block whose `catch` failures
      --  break out of it; a failed branch restores p.pos and resets the struct
      --  (Reset), a successful one sets `matched` and returns r.  After the
      --  last branch fails, control falls through for the caller's own failure
      --  handling.
      procedure Emit_Alternation
        (Owner : Natural;
         Els : Element_Vectors.Vector; Acc, Reset : String;
         Buf : in out U; Ind : String := "    ") is
         N  : constant Natural := Natural (Els.Length);
         Block_Start : Natural := 0;
         Cm_U : Unbounded_String;
         Bs : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (Els);

         function Img (X : Natural) return String is
            S : constant String := Natural'Image (X);
         begin
            if S'Length > 0 and then S (S'First) = ' ' then
               return S (S'First + 1 .. S'Last);
            end if;
            return S;
         end Img;

         --  Alternatives that begin alike read the shared elements once, then try their own rests in the
         --  order written (HBNF_Lookahead.Factor; a run may hold runs).  A rule that owns boxes too: what a failed rest
         --  boxed is freed one field at a time, the shared beginning stays (it used to be left unfactored, and a nested
         --  construct was then read twice at each level: `§26/52`, 2^depth in JavaScript's `conditional`).
         Pl : constant HBNF_Lookahead.Plan :=
           HBNF_Lookahead.Factor (Els, Enable => not Has_Tree_Top (Els) and then not Has_Yield_Top (Els));

         --  The fields a stretch of elements sets, for putting back what a failed alternative set.
         procedure Add_Fields (R : in out String_Vectors.Vector; V : Element_Vectors.Vector; F, L : Natural) is
         begin
            for K in F .. L loop
               if V (K).Kind = Name then
                  if not Is_Hidden (To_String (V (K).Name)) then
                     declare
                        --  a field behind a pointer is written `F|rule` (the rule whose deinit frees it)
                        Back : constant Natural := Back_Target (Backs, Owner, To_String (V (K).Name));
                        X    : constant Unbounded_String :=
                          To_Unbounded_String
                            (Zig_Field (To_String (V (K).Name))
                             & (if Back > 0 then "|" & Zig_Snake (To_String (Rules (Back).Name)) else ""));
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

         --  Node Un.
         procedure Node (Un : Positive; Ind2 : String) is
            Nd : constant HBNF_Lookahead.Unit := Pl.Units (Un);
         begin
            if Nd.Kind in HBNF_Lookahead.Leaf then
               declare
                  Label : constant String := "blk_" & Img (Un);
                  Br    : constant Natural := Nd.Br;
               begin
                  Block_Start := Length (Buf);
                  Append (Buf, Ind2 & Label & ": {");
                  Append (Buf, LF);
                  Tree_Tag_Name.Clear;
                  Tree_Tag_Sid.Clear;
                  if Nd.First <= Nd.Last then
                     Emit_Seq (Owner, Els, Nd.First, Nd.Last, Acc, Buf, "break :" & Label, Ind2 & "    ");
                  end if;
                  --  First match wins: this branch is taken only if the next
                  --  code point can follow the choice.
                  if Bs (Br).Last < N and then Els (Bs (Br).Last + 1).Kind = Alt
                    and then Els (Bs (Br).Last + 1).Guard /= 0
                  then
                     Append (Buf, Ind2 & "    { const sv = p.pos;"
                       & (if Rules (Owner).Whitespace /= Null_Unbounded_String
                          then " p.skip_ws();" else "")
                       & " const g = p.guard_" & Img (Els (Bs (Br).Last + 1).Guard)
                       & "(); p.pos = sv; if (!g) break :" & Label & "; }");
                     Append (Buf, LF);
                  end if;
                  if (Writer_On or else Ast_On)
                    and then Natural (Rules (Owner).Pattern.Length) > 1
                    and then not (Nd.First <= Nd.Last and then Els (Nd.Last).Kind = Block
                                  and then Els (Nd.Last).Op = B_Tree)
                  then
                     Append (Buf, Ind2 & "    r._alt = " & Img (Br) & ";");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, Ind2 & "    matched = true;");
                  Append (Buf, LF);
                  Append (Buf, Ind2 & "}");
                  Append (Buf, LF);
                  Drop_Unused_Label
                    (Buf, Block_Start, Ind2 & Label & ": {", "break :" & Label, Ind2 & "{");
                  Append (Buf, Ind2 & "if (matched) return r;");
                  Append (Buf, LF);
               end;
               return;
            end if;
            declare
               Pre : constant String := "run_" & Img (Un);
               Pf  : constant String := "pf_" & Img (Un);
               Cp  : constant String := "cp_" & Img (Un);
               Rs0 : constant Natural := Length (Buf);
               Q   : Natural := 0;
               NK  : constant Natural := Natural (Nd.Kids.Length);
            begin
               Append (Buf, Ind2 & Pre & ": {");
               Append (Buf, LF);
               Emit_Seq (Owner, Els, Nd.First, Nd.Last, Acc, Buf, "break :" & Pre, Ind2 & "    ");
               Append (Buf, Ind2 & "    const " & Pf & " = p.pos;");
               Append (Buf, LF);
               if Ctx_On then
                  Append (Buf, Ind2 & "    const " & Cp & " = p.cx_mark();");
                  Append (Buf, LF);
               end if;
               for Kid of Nd.Kids loop
                  Q := Q + 1;
                  Node (Kid, Ind2 & "    ");
                  if Q < NK then
                     Append (Buf, Ind2 & "    p.pos = " & Pf & ";" & " matched = false;"
                       & (if Ctx_On then " p.cx_reset(&" & Cp & ");" else ""));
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
                           declare
                              T : constant String := To_String (F);
                              Bar : constant Natural := Ada.Strings.Fixed.Index (T, "|");
                           begin
                              if Bar > 0 then
                                 --  boxed: free it, as the whole rule's deinit would, and clear it
                                 Append (Buf, " if (" & Acc & T (T'First .. Bar - 1) & ") |c_| { deinit_" & T (Bar + 1 .. T'Last)
                                   & "(c_, p.alloc); p.alloc.destroy(c_); } " & Acc & T (T'First .. Bar - 1) & " = null;");
                              else
                                 Append (Buf, " " & Acc & T & " = std.mem.zeroes(@TypeOf(" & Acc & T & "));");
                              end if;
                           end;
                        end loop;
                     end;
                     Append (Buf, LF);
                  end if;
               end loop;
               Append (Buf, Ind2 & "}");
               Append (Buf, LF);
               Drop_Unused_Label (Buf, Rs0, Ind2 & Pre & ": {", "break :" & Pre, Ind2 & "{");
            end;
         end Node;
      begin
         Cx_Seq := Cx_Seq + 1;
         Cm_U := To_Unbounded_String ("cm_" & Img (Cx_Seq));
         if Ctx_On then
            Append (Buf, Ind & "const " & To_String (Cm_U) & " = p.cx_mark();");
            Append (Buf, LF);
         end if;
         declare
            B : Natural := 0;
         begin
            for Tn of Pl.Top loop
               B := B + 1;
               if B > 1 then
                  Append (Buf, Ind & "p.pos = save; " & Reset & "; matched = false;"
                    & (if Ctx_On then " p.cx_reset(&" & To_String (Cm_U) & ");" else ""));
                  Append (Buf, LF);
               end if;
               Node (Tn, Ind);
            end loop;
         end;
      end Emit_Alternation;

      --  A rule that declares a value (`name :: Type = ...`) or holds an `%emit`: a function that runs its pattern and returns the
      --  value, with no tree node.  `%emit{ code }` is the author's own Zig, run where its place in the sequence is reached, `$$` the
      --  value being made (`rv`), each element a local variable of its rule's name.  A choice gives back what it read when a way
      --  fails, and puts back what `rollback { place }` names (a place the emits change, saved and stored again).
      procedure Emit_Valued (Idx : Natural; Buf : in out U) is
         R   : constant Rule := Rules (Idx);
         RN  : constant String := To_String (R.Name);
         Lbl : Natural := 0;
         Seen : String_Vectors.Vector;
         Rb  : String_Vectors.Vector;

         procedure Unsupported (What : String) is
         begin
            raise Parse_Error with "rule `" & RN & "` runs an %emit, and " & What & " is not generated for Zig in such a rule yet";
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
               Append (S, " const rb" & Tag & "_" & Img (K) & " = " & To_String (Rb (K)) & ";");
            end loop;
            return To_String (S);
         end Save;

         function Restore (Tag : String) return String is
            S : U;
         begin
            for K in 1 .. Natural (Rb.Length) loop
               Append (S, To_String (Rb (K)) & " = rb" & Tag & "_" & Img (K) & "; ");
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
                        Append (Buf, "    var " & Zig_Field (N) & ": " & Zig_Type_Of (Rules, N) & " = undefined;  _ = &" & Zig_Field (N) & ";" & LF);
                     end if;
                  end;
               end if;
            end loop;
         end Locals;

         procedure Gen (V : Element_Vectors.Vector; F, L : Natural; Fail, Ind : String);

         procedure One (E : Element_Access; Fail, Ind : String) is
            Single : constant Element_Vectors.Vector := Element_Vectors.To_Vector (E, 1);
         begin
            case E.Kind is
               when Group =>
                  Gen (E.Items, 1, Natural (E.Items.Length), Fail, Ind);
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
                        Append (Buf, Ind & Zig_Field (N) & " = " & Rule_Fn (Zig_Snake (N)) & "(p) catch { " & Fail & "; };" & LF);
                     else
                        Emit_Seq (Idx, Single, 1, 1, "", Buf, Fail, Ind);
                     end if;
                  end;
               when Block =>
                  if E.Op = B_Emit then
                     Append (Buf, Ind & "{" & LF & Ind & "    " & Code_Of (To_String (E.Code)) & LF & Ind & "}" & LF);
                  else
                     Unsupported ("a `" & HBNF_Grammar.Block_Op'Image (E.Op) & "` element");
                  end if;
               when Literal | Char_Range =>
                  Emit_Seq (Idx, Single, 1, 1, "", Buf, Fail, Ind);
               when others =>
                  Unsupported ("this kind of element");
            end case;
         end One;

         procedure Elem (E : Element_Access; Fail, Ind : String) is
         begin
            if E.Min = 1 and then E.Max = 1 then
               One (E, Fail, Ind);
               return;
            end if;
            declare
               Id : constant String := Fresh;
            begin
               Append (Buf, Ind & "{ var cnt" & Id & ": usize = 0;" & LF
                 & Ind & "  while (true) {" & LF
                 & Ind & "    const sv" & Id & " = p.pos;" & Save ("l" & Id) & LF);
               if E.Max >= 0 then
                  Append (Buf, Ind & "    if (cnt" & Id & " >= " & Img (Natural (E.Max)) & ") break;" & LF);
               end if;
               Append (Buf, Ind & "    rep" & Id & ": {" & LF);
               One (E, "break :rep" & Id, Ind & "        ");
               Append (Buf, Ind & "        cnt" & Id & " += 1;" & LF
                 & Ind & "        if (p.pos == sv" & Id & ") break;" & LF
                 & Ind & "        continue;" & LF
                 & Ind & "    }" & LF
                 & Ind & "    p.pos = sv" & Id & "; " & Restore ("l" & Id) & "break;" & LF
                 & Ind & "  }" & LF);
               if E.Min > 0 then
                  Append (Buf, Ind & "  if (cnt" & Id & " < " & Img (E.Min) & ") { " & Fail & "; }" & LF);
               end if;
               Append (Buf, Ind & "}" & LF);
            end;
         end Elem;

         procedure Seq_Range (V : Element_Vectors.Vector; St, En : Natural; Fail, Ind : String) is
         begin
            for K in St .. En loop
               Elem (V (K), Fail, Ind);
            end loop;
         end Seq_Range;

         procedure Gen (V : Element_Vectors.Vector; F, L : Natural; Fail, Ind : String) is
            Alts : Natural := 1;
         begin
            for K in F .. L loop
               if V (K).Kind = Alt then
                  Alts := Alts + 1;
               end if;
            end loop;
            if Alts = 1 then
               Seq_Range (V, F, L, Fail, Ind);
               return;
            end if;
            declare
               Id : constant String := Fresh;
               Bs : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (V);
               N  : Natural := 0;
            begin
               Append (Buf, Ind & "done" & Id & ": {" & LF
                 & Ind & "    const as" & Id & " = p.pos;" & Save ("a" & Id) & LF);
               for Br of Bs loop
                  N := N + 1;
                  if N < Natural (Bs.Length) then
                     Append (Buf, Ind & "    b" & Id & "_" & Img (N) & ": {" & LF);
                     Seq_Range (V, Br.First, Br.Last, "break :b" & Id & "_" & Img (N), Ind & "        ");
                     Append (Buf, Ind & "        break :done" & Id & ";" & LF
                       & Ind & "    }" & LF
                       & Ind & "    p.pos = as" & Id & "; " & Restore ("a" & Id) & LF);
                  else
                     Seq_Range (V, Br.First, Br.Last, Fail, Ind & "    ");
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
         Append (Buf, "    var rv: " & Ret_Type (Idx) & " = undefined;  _ = &rv;" & LF
           & "    const start = p.pos;" & LF);
         Locals (R.Pattern);
         Append (Buf, "    rf: {" & LF);
         Gen (R.Pattern, 1, Natural (R.Pattern.Length), "break :rf", "        ");
         Append (Buf, "        return rv;" & LF
           & "    }" & LF
           & "    p.pos = start;" & LF
           & "    return error.Invalid;" & LF);
      end Emit_Valued;

      procedure Emit_Rule_Parser (Idx : Natural; Buf : in out U) is
         R  : constant Rule := Rules (Idx);
         P  : constant Element_Vectors.Vector := R.Pattern;
         NM : constant String := To_String (R.Name);
         ZT : constant String := Zig_Type (NM);
         Is_List : constant Boolean := Natural (P.Length) = 1
           and then (P (1).Min /= 1 or else P (1).Max /= 1);
         Is_Enum : constant Boolean := not Is_List and then Is_Pure_Literal_Alt (P);
         SU : constant String :=
           (if not Is_List then Scalar_Union_Type (Rules, P) else "");

         --  A rule that owns a box releases it when it fails after the field
         --  was set: on a failed branch (before the next one runs) and on the
         --  error return (the last branch, or a plain sequence).
         Owns    : constant Boolean := Has_Back (Backs, Idx);
         Release : constant String :=
           "deinit_" & Zig_Snake (NM) & "(&r, p.alloc)";
         Reset   : constant String :=
           (if Owns then Release & "; " else "")
           & "r = std.mem.zeroes(" & ZT & ")";
      begin
         if Has_Tree_Top (P) then
            if Is_Char_Rule (Rules, NM) or else R.Jet_Code /= Null_Unbounded_String or else Is_List
              or else Is_Enum or else SU /= ""
            then
               raise HBNF_Grammar.Parse_Error with
                 "rule `" & NM & "` has a `->>` and is not a struct (a scanner, a list, an enum or a scalar): "
                 & "this backend builds `->>` for a rule of fields and alternatives";
            elsif HBNF_Grammar.Uses_Frames or else HBNF_Grammar.Uses_Switch or else Is_Hosted then
               raise HBNF_Grammar.Parse_Error with
                 "rule `" & NM & "` has a `->>` in a grammar with frames, grammar switches or bit rules: "
                 & "this backend reads the template with a copy of the parser's state and does not build that";
            end if;
         end if;
         if Is_Char_Rule (Rules, NM) or else R.Jet_Code /= Null_Unbounded_String
         then
            --  A char rule is a scanner: run it here and capture the text.  A
            --  scanner action is its built-in scanner, or the stub for hand-written C.
            Append (Buf, "    const n = "
              & (if R.Jet_Code /= Null_Unbounded_String
                 then Jet_Fn (NM) else Scan_Sel (Rules, NM))
              & "(p.text, p.pos, p.text.len);");
            Append (Buf, LF);
            if R.Jet_Code /= Null_Unbounded_String
              or else not Can_Be_Empty (NM)
            then
               Append (Buf, "    if (n == 0) try p.fail("""
                 & (if R.Jet_Code /= Null_Unbounded_String then "a " else "")
                 & NM & """);");
               Append (Buf, LF);
            end if;
            Append (Buf, "    const r = p.text[p.pos .. p.pos + n]; p.pos += n;");
            Append (Buf, LF);
            Append (Buf, "    return r;");
            Append (Buf, LF);
            return;
         end if;
         if Is_List then
            declare
               E    : constant Element_Access := P (1);
               Elem : constant String :=
                 (if E.Kind = HBNF_Grammar.Name
                  then Zig_Type_Of (To_String (E.Name))
                  elsif Lit_Only (E.Items) then "[]const u8"
                  else ZT & "Entry");
               --  An entry with no field is never written.
               No_Fields : constant Boolean :=
                 E.Kind = HBNF_Grammar.Group and then Lit_Only (E.Items);
               --  Repetition bounds, as the C backend enforces them.
               Max_Stop : constant String :=
                 (if E.Max >= 0
                  then "if (list.items.len >= " & Img (Natural (E.Max))
                       & ") break"
                  else "");

               --  The alternatives of V as labelled blocks: a branch that
               --  matches breaks out of blk_alt with e filled in; one that
               --  fails breaks out of its own block, and the next starts
               --  from save.
               Lm : Unbounded_String;

               procedure Alt_Blocks (V : Element_Vectors.Vector;
                                     Label, Ind : String; Alt_Off : Natural := 0) is
                  St     : Natural := 1;
                  Branch : Natural := 0;
                  Block_Start : Natural := 0;
               begin
                  for K in 1 .. Natural (V.Length) + 1 loop
                     if K > Natural (V.Length) or else V (K).Kind = Alt then
                        if St <= K - 1 then
                           Branch := Branch + 1;
                           if Branch > 1 then
                              Append (Buf, Ind & "p.pos = save;"
                                & (if Ctx_On then " p.cx_reset(&" & To_String (Lm) & ");" else "")
                                & (if No_Fields then ""
                                   else " e = std.mem.zeroes(" & Elem & ");"));
                              Append (Buf, LF);
                           end if;
                           Block_Start := Length (Buf);
                           Append (Buf, Ind & Label & "blk_" & Img (Branch) & ": {");
                           Append (Buf, LF);
                           Emit_Seq (Idx, V, St, K - 1, "e.", Buf,
                                     "break :" & Label & "blk_" & Img (Branch),
                                     Ind & "    ");
                           if Entry_Alt (R, Analyze (Rules, Idx)) then
                              Append (Buf, Ind & "    e._alt = " & Img (Branch + Alt_Off) & ";");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Ind & "    break :blk_alt;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "}");
                           Append (Buf, LF);
                           Drop_Unused_Label
                             (Buf, Block_Start,
                              Ind & Label & "blk_" & Img (Branch) & ": {",
                              "break :" & Label & "blk_" & Img (Branch),
                              Ind & "{");
                        end if;
                        St := K + 1;
                     end if;
                  end loop;
               end Alt_Blocks;
            begin
               Append (Buf, "    var list = std.ArrayList(" & Elem
                 & ").empty;");
               Append (Buf, LF);
               if E.Min > 0 then
                  Append (Buf, "    const start = p.pos;");
                  Append (Buf, LF);
               end if;
               if E.Kind = Name then
                  --  PEG's `*`: stop at the end of input and at the first
                  --  element that fails, with the position restored, as C
                  --  does; the caller decides.
                  Append (Buf, "    while (true) {");
                  Append (Buf, LF);
                  if Max_Stop /= "" then
                     Append (Buf, "        " & Max_Stop & ";");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "        const save = p.pos;");
                  Append (Buf, LF);
                  if R.Whitespace /= Null_Unbounded_String then
                     Append (Buf, "        p.skip_ws();");
                     Append (Buf, LF);
                  end if;
                  if not Repeated_Body_Nullable (Rules, E) then
                     Append (Buf, "        if (p.pos >= p.text.len) { p.pos = save; break; }");
                     Append (Buf, LF);
                  end if;
                  if Is_Core (To_String (E.Name)) then
                     --  A list of a core type (`*word`): read the text in
                     --  place; there is no parse_ function for a core type.
                     Append (Buf, "        const n = " & Scan_Call (To_String (E.Name)) & ";");
                     Append (Buf, LF);
                     Append (Buf, "        if (n == 0" & Scalar_Reject (To_String (E.Name))
                       & ") { p.pos = save; break; }");
                     Append (Buf, LF);
                     Append (Buf, "        try list.append(p.alloc, "
                       & Scalar_Value (To_String (E.Name), "try ", "") & ");");
                     Append (Buf, LF);
                     Append (Buf, "        p.pos += n;");
                     Append (Buf, LF);
                  else
                     Append (Buf, "        const v = "
                       & Rule_Call (To_String (R.Name), E,
                                    "parse_" & Zig_Snake (To_String (E.Name)) & "(p)")
                       & " catch |err| switch (err) {");
                     Append (Buf, LF);
                     Append (Buf, "            error.OutOfMemory => return err,");
                     Append (Buf, LF);
                     Append (Buf, "            else => { p.pos = save; break; },");
                     Append (Buf, LF);
                     Append (Buf, "        };");
                     Append (Buf, LF);
                     Append (Buf, "        try list.append(p.alloc, v);");
                     Append (Buf, LF);
                  end if;
                  --  What is repeated can match nothing: an iteration that
                  --  did not advance would match the same nothing again.
                  if Repeated_Body_Nullable (Rules, E) then
                     Append (Buf, "        if (p.pos == save) break;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "    }");
                  Append (Buf, LF);
               elsif E.Kind = Group then
                  Append (Buf, "    list: while ("
                    & (if Repeated_Body_Nullable (Rules, E) then "true"
                       else "p.pos < p.text.len") & ") {");
                  Append (Buf, LF);
                  if Max_Stop /= "" then
                     Append (Buf, "        " & Max_Stop & " :list;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "        const save = p.pos;");
                  Append (Buf, LF);
                  if Ctx_On then
                     Cx_Seq := Cx_Seq + 1;
                     Lm := To_Unbounded_String ("lm_" & Img (Cx_Seq));
                     Append (Buf, "        const " & To_String (Lm) & " = p.cx_mark();");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, (if No_Fields
                                then "        const e: []const u8 = """";"
                                else "        var e = std.mem.zeroes(" & Elem & ");"));
                  Append (Buf, LF);
                  Append (Buf, "        blk_alt: {");
                  Append (Buf, LF);
                  if R.Left_Bases > 0 then
                     --  Left recursion, as a loop: the first entry is a
                     --  base, each later one a tail.
                     Append (Buf, "            if (list.items.len == 0) {");
                     Append (Buf, LF);
                     Alt_Blocks (Base_Branches (R), "base_", "                ");
                     Append (Buf, "                p.pos = save;"
                       & (if Ctx_On then " p.cx_reset(&" & To_String (Lm) & ");" else "")
                       & " break :list;");
                     Append (Buf, LF);
                     Append (Buf, "            }");
                     Append (Buf, LF);
                     Alt_Blocks (Tail_Branches (R), "", "            ",
                                 Alt_Labels_Count (Base_Branches (R)));
                  else
                     Alt_Blocks (E.Items, "", "            ");
                  end if;
                  Append (Buf, "            p.pos = save;"
                    & (if Ctx_On then " p.cx_reset(&" & To_String (Lm) & ");" else "")
                    & " break :list;");
                  Append (Buf, LF);
                  Append (Buf, "        }");
                  Append (Buf, LF);
                  if Has_Span (Analyze (Rules, Idx)) and then not No_Fields then
                     if R.Whitespace /= Null_Unbounded_String then
                        Append (Buf, "        { const k = p.pos; p.pos = save; p.skip_ws(); e._pos = p.pos; p.pos = k; }");
                     else
                        Append (Buf, "        e._pos = save;");
                     end if;
                     Append (Buf, LF);
                     Append (Buf, "        e._end = p.pos;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "        try list.append(p.alloc, e);");
                  Append (Buf, LF);
                  if Repeated_Body_Nullable (Rules, E) then
                     Append (Buf, "        if (p.pos == save) break :list;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "    }");
                  Append (Buf, LF);
               end if;
               if E.Min > 0 then
                  Append (Buf, "    if (list.items.len < " & Img (E.Min)
                    & ") { p.pos = start; list.deinit(p.alloc); try p.fail(""a "
                    & NM & """); }");
                  Append (Buf, LF);
               end if;
               Append (Buf, "    return list.toOwnedSlice(p.alloc);");
               Append (Buf, LF);
            end;
         elsif Is_Enum then
            --  Each alternative matches its literal at the position, in order:
            --  a keyword by the `word` scanner, any other literal by its bytes.
            declare
               Lits   : String_Vectors.Vector;
               Names  : String_Vectors.Vector;
               St     : Natural := 1;
               Branch : Natural := 0;

               function Lit_At (L : Element_Access) return String is
                  S  : constant String := To_String (L.Lit);
                  NL : constant String := Img (S'Length);
                  Sl : constant String := "p.text[p.pos .. p.pos + " & NL & "]";
                  Eq : constant String :=
                    (if L.No_Case then "std.ascii.eqlIgnoreCase(" & Sl & ", """
                                       & Zig_Escape (S) & """)"
                     else "std.mem.eql(u8, " & Sl & ", """
                          & Zig_Escape (S) & """)");
               begin
                  if Is_Keyword_Lit (S) then
                     return "scan_word(p.text, p.pos, p.text.len) == " & NL
                       & " and " & Eq;
                  end if;
                  return "p.pos + " & NL & " <= p.text.len and " & Eq
                    & (if HBNF_Grammar.Boundary_Literal (S) and then Rules (Idx).Whitespace /= Null_Unbounded_String
                       then " and p.lit_end(" & NL & ")" else "");
               end Lit_At;
            begin
               for K in 1 .. Natural (P.Length) + 1 loop
                  if K > Natural (P.Length) or else P (K).Kind = Alt then
                     if St <= K - 1 and then P (St).Kind = Literal then
                        Lits.Append (P (St).Lit);
                     end if;
                     St := K + 1;
                  end if;
               end loop;
               Names := Enum_Names (Lits);

               Append (Buf, "    if (p.pos >= p.text.len) try p.fail(""a " & ZT & """);");
               Append (Buf, LF);
               Append (Buf, "    var r: " & ZT & " = undefined;");
               Append (Buf, LF);

               St := 1;
               Branch := 0;
               for K in 1 .. Natural (P.Length) + 1 loop
                  if K > Natural (P.Length) or else P (K).Kind = Alt then
                     if St <= K - 1 and then P (St).Kind = Literal then
                        Append (Buf, (if Branch = 0 then "    if (" else "    } else if (")
                          & Lit_At (P (St)) & ") {");
                        Append (Buf, LF);
                        Append (Buf, "        r = ." & To_String (Names (Branch + 1))
                          & "; p.pos += "
                          & Img (To_String (P (St).Lit)'Length) & ";");
                        Append (Buf, LF);
                        Branch := Branch + 1;
                     end if;
                     St := K + 1;
                  end if;
               end loop;
            end;
            Append (Buf, "    } else { try p.fail(""");
            declare
               St    : Natural := 1;
               First : Boolean := True;
            begin
               for K in 1 .. Natural (P.Length) + 1 loop
                  if K > Natural (P.Length) or else P (K).Kind = Alt then
                     if St <= K - 1 and then P (St).Kind = Literal then
                        if not First then
                           Append (Buf, " or ");
                        end if;
                        Append (Buf, "`" & Zig_Escape (To_String (P (St).Lit)) & "`");
                        First := False;
                     end if;
                     St := K + 1;
                  end if;
               end loop;
            end;
            Append (Buf, """); }");
            Append (Buf, LF);
            Append (Buf, "    return r;");
            Append (Buf, LF);
         elsif Natural (P.Length) = 1 and then P (1).Kind = Name then
            if Is_Core (To_String (P (1).Name)) then
               Append (Buf, "    const n = " & Scan_Call (To_String (P (1).Name)) & ";");
               Append (Buf, LF);
               Append (Buf, "    if (n == 0" & Scalar_Reject (To_String (P (1).Name))
                 & ") try p.fail(""" & Core_Desc (To_String (P (1).Name)) & """);");
               Append (Buf, LF);
               Append (Buf, "    const r = " & Scalar_Value (To_String (P (1).Name), "try ", "")
                 & "; p.pos += n;");
               Append (Buf, LF);
               Append (Buf, "    return r;");
               Append (Buf, LF);
            elsif HBNF_Grammar.Except_Operand (NM) /= "" then
               --  `X = A - B` with a phrase on a side: parse A; then try B on
               --  exactly the text A matched (the input ends where A did, and
               --  B must end there too).  If it does, X does not match.
               declare
                  A : constant String := To_String (P (1).Name);
                  B : constant String := HBNF_Grammar.Except_Operand (NM);

                  --  The rule a name stands for, through single-name aliases.
                  function Chase (Nm : String) return String is
                     N : Unbounded_String := To_Unbounded_String (Nm);
                  begin
                     for Hops in 1 .. 20 loop
                        declare
                           J : constant Natural := Find (Rules, To_String (N));
                        begin
                           exit when J = 0
                             or else Natural (Rules (J).Pattern.Length) /= 1
                             or else Rules (J).Pattern (1).Kind /= Name
                             or else Rules (J).Pattern (1).Min /= 1
                             or else Rules (J).Pattern (1).Max /= 1
                             or else Is_Core (To_String (Rules (J).Pattern (1).Name));
                           N := Rules (J).Pattern (1).Name;
                        end;
                     end loop;
                     return To_String (N);
                  end Chase;

                  --  Does a value of this rule own memory to release?
                  function Owns (Nm : String) return Boolean is
                     J : constant Natural := Find (Rules, Chase (Nm));
                  begin
                     return J /= 0
                       and then Analyze (Rules, J).Kind in Struct | List;
                  end Owns;
               begin
                  Append (Buf, "    const save = p.pos;" & LF);
                  Append (Buf, "    " & (if Owns (A) then "var" else "const")
                    & " r = try " & Rule_Fn (Zig_Snake (A)) & "(p);" & LF);
                  if Owns (A) then
                     Append (Buf, "    errdefer deinit_" & Zig_Snake (Chase (A))
                       & "(&r, p.alloc);" & LF);
                  end if;
                  Append (Buf, "    const end = p.pos;" & LF);
                  Append (Buf, "    const keep = p.*;" & LF);
                  Append (Buf, "    p.text = p.text[0..end]; p.pos = save;" & LF);
                  Append (Buf, "    var same = false;" & LF);
                  if Owns (B) then
                     Append (Buf, "    if (" & Rule_Fn (Zig_Snake (B)) & "(p)) |bv| {" & LF);
                     Append (Buf, "        var b = bv;" & LF);
                     Append (Buf, "        same = p.pos == end;" & LF);
                     Append (Buf, "        deinit_" & Zig_Snake (Chase (B))
                       & "(&b, p.alloc);" & LF);
                  else
                     Append (Buf, "    if (" & Rule_Fn (Zig_Snake (B)) & "(p)) |_| {" & LF);
                     Append (Buf, "        same = p.pos == end;" & LF);
                  end if;
                  Append (Buf, "    } else |e| {" & LF);
                  Append (Buf, "        if (e == error.OutOfMemory) { p.* = keep; return e; }" & LF);
                  Append (Buf, "    }" & LF);
                  Append (Buf, "    p.* = keep;" & LF);
                  Append (Buf, "    if (same) { p.pos = save; try p.fail(""`" & A
                    & "` that is not `" & B & """); }" & LF);
                  Append (Buf, "    return r;" & LF);
               end;
            else
               Append (Buf, "    return try "
                 & Rule_Call (To_String (R.Name), P (1),
                              Rule_Fn (Zig_Snake (To_String (P (1).Name))) & "(p)")
                 & ";");
               Append (Buf, LF);
            end if;
         elsif SU /= "" then
            --  A scalar union (str | word, ipv4 | ipv6): try each branch as a
            --  single scalar read; the first that matches yields the value.
            declare
               St : Natural := 1;
            begin
               for K in 1 .. Natural (P.Length) + 1 loop
                  if K > Natural (P.Length) or else P (K).Kind = Alt then
                     if St <= K - 1 then
                        declare
                           E : constant Element_Access := P (St);
                        begin
                           if E.Kind = Name and then Is_Core (To_String (E.Name)) then
                              Append (Buf, "    { const n = " & Scan_Call (To_String (E.Name))
                                & "; if (n > 0" & Scalar_Guard (To_String (E.Name))
                                & ") { const r = "
                                & Scalar_Value (To_String (E.Name), "try ", "")
                                & "; p.pos += n; return r; } }");
                              Append (Buf, LF);
                           elsif E.Kind = Name then
                              Append (Buf, "    if (" & Rule_Fn (Zig_Snake (To_String (E.Name)))
                                & "(p)) |r| { return r; } else |_| {}");
                              Append (Buf, LF);
                           end if;
                        end;
                     end if;
                     St := K + 1;
                  end if;
               end loop;
            end;
            Append (Buf, "    try p.fail(""a " & NM & """);");
            Append (Buf, LF);
            Append (Buf, "    unreachable;");
            Append (Buf, LF);
         elsif Has_Alt (P) then
            --  A struct alternation: try each branch with backtracking.
            Append (Buf, "    const save = p.pos;");
            Append (Buf, LF);
            Append (Buf, "    var r: " & ZT & " = std.mem.zeroes(" & ZT & ");");
            Append (Buf, LF);
            if Owns then
               Append (Buf, "    errdefer " & Release & ";");
               Append (Buf, LF);
            end if;
            Append (Buf, "    var matched = false;");
            Append (Buf, LF);
            declare
               Alt_Text : Unbounded_String;
            begin
               Emit_Alternation (Idx, P, "r.", Reset, Alt_Text);
               --  a node with no fields (the alternatives only switch grammar, say) never sets anything in `r`, and Zig refuses a
               --  `var` that is never mutated
               if Index (Alt_Text, " r.") = 0 and then Index (Alt_Text, "(r.") = 0 and then Index (Alt_Text, "&r") = 0 then
                  Append (Buf, "    _ = &r;");
                  Append (Buf, LF);
               end if;
               Append (Buf, Alt_Text);
            end;
            Append (Buf, "    p.pos = save;");
            Append (Buf, LF);
            Append (Buf, "    try p.fail(""a " & NM & """);");
            Append (Buf, LF);
            Append (Buf, "    unreachable;");
            Append (Buf, LF);
         else
            Tree_Tag_Name.Clear;
            Tree_Tag_Sid.Clear;
            if Has_Name (P) or else Has_Tree_Top (P) or else Has_Yield_Top (P) then
               Append (Buf, "    var r: " & ZT & " = std.mem.zeroes(" & ZT & ");");
               if Owns then
                  Append (Buf, LF);
                  Append (Buf, "    errdefer " & Release & ";");
               end if;
            else
               Append (Buf, "    const r: " & ZT & " = std.mem.zeroes(" & ZT & ");");
            end if;
            Append (Buf, LF);
            Emit_Seq (Idx, P, 1, Natural (P.Length), "r.", Buf);
            Append (Buf, "    return r;");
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
            Append (Res, Ind & "        { var o: usize = 0; var ok = true;");
            Append (Res, LF);
            for Rg of B loop
               Append (Res, Ind & "          if (ok) { var c: u32 = 0; const n = decode_utf8(s,"
                 & " pos + off + o, len, &c); if (n == 0 or !"
                 & Range_Cond (Rg.Lo, Rg.Hi, Rg.Lo2, Rg.Hi2) & ") { ok = false; } else { o += n; } }");
               Append (Res, LF);
            end loop;
            Append (Res, Ind & "          if (ok and o > br) { br = o; } }");
            Append (Res, LF);
         end Emit_Branch;
      begin
         Append (Res, Ind & "{ var cnt: usize = 0;");
         Append (Res, LF);
         if A.Max = 0 then
            Append (Res, Ind & "    while (true) {");
         else
            Append (Res, Ind & "    while (cnt < " & Img (A.Max) & ") {");
         end if;
         Append (Res, LF);
         Append (Res, Ind & "        var br: usize = 0;");
         Append (Res, LF);
         for B of A.Sub loop
            Emit_Branch (B);
         end loop;
         Append (Res, Ind & "        if (br == 0) break;");
         Append (Res, LF);
         Append (Res, Ind & "        off += br; cnt += 1;");
         Append (Res, LF);
         Append (Res, Ind & "    }");
         Append (Res, LF);
         if A.Min > 0 then
            Append (Res, Ind & "    if (cnt < " & Img (A.Min) & ") " & Fail & ";");
            Append (Res, LF);
         end if;
         Append (Res, Ind & "}");
         Append (Res, LF);
      end Emit_Repeat;

      --  A lookahead: the function written for it (Emit_Look_Fn) says whether
      --  what it looks at matches here; nothing is consumed.
      procedure Emit_Look (A : Cp_Atom; Ind : String; Fail : String) is
      begin
         Append (Res, Ind & "if (" & (if A.Negative then "" else "!") & "look_"
           & Zig_Snake (To_String (A.Fn)) & "(s, pos + off, len)) " & Fail & ";");
         Append (Res, LF);
      end Emit_Look;

      --  bol and eol: tests of the position, in the scanner; nothing is consumed.
      procedure Emit_Bol (Ind : String; Fail : String) is
      begin
         Append (Res, Ind & "if (!(pos + off == 0 or s[pos + off - 1] == '\n')) " & Fail & ";");
         Append (Res, LF);
      end Emit_Bol;

      procedure Emit_Eol (Ind : String; Fail : String) is
      begin
         Append (Res, Ind & "if (!(pos + off >= len or s[pos + off] == '\n' or s[pos + off] == '\r')) "
           & Fail & ";");
         Append (Res, LF);
      end Emit_Eol;

      --  `x where (col = 6)`: the column, code points since the line began, is c_ in the condition.
      procedure Emit_Col (A : Cp_Atom; Ind : String; Fail : String) is
      begin
         Append (Res, Ind & "{ var q_: usize = pos + off; var c_: i64 = 0; "
           & "while (q_ > 0 and s[q_ - 1] != '\n' and s[q_ - 1] != '\r') { q_ -= 1; if ((s[q_] & 0xC0) != 0x80) c_ += 1; } "
           & "if (!(" & HBNF_Grammar.Col_Condition_Text (Col_Cond (A.Lo), "zig") & ")) " & Fail & "; }");
         Append (Res, LF);
      end Emit_Col;

      --  An Iter: a rule or a group that holds a lookahead or a position test, repeated.  One time of it is the function
      --  written for it (Emit_Loop_Fn), which says how many bytes the longest of its branches takes (0: none matches);
      --  take as many times as match, then require the least.
      procedure Emit_Loop (A : Cp_Atom; Ind : String; Fail : String) is
         Needs_Cnt : constant Boolean := A.Hi /= 0 or else A.Lo > 0;
      begin
         Append (Res, Ind & "{" & (if Needs_Cnt then " var cnt: usize = 0;" else ""));
         Append (Res, LF);
         Append (Res, Ind & (if A.Hi = 0 then "    while (true) {" else "    while (cnt < " & Img (A.Hi) & ") {"));
         Append (Res, LF);
         Append (Res, Ind & "        const n_ = loop_" & Zig_Snake (To_String (A.Fn)) & "(s, pos + off, len);");
         Append (Res, LF);
         Append (Res, Ind & "        if (n_ == 0) break;");
         Append (Res, LF);
         Append (Res, Ind & "        off += n_;" & (if Needs_Cnt then " cnt += 1;" else ""));
         Append (Res, LF);
         Append (Res, Ind & "    }");
         Append (Res, LF);
         if A.Lo > 0 then
            Append (Res, Ind & "    if (cnt < " & Img (A.Lo) & ") " & Fail & ";");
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
         Append (Res, "fn look_" & Zig_Snake (To_String (H.Name))
           & "(s: []const u8, pos: usize, len: usize) bool {");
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
                  Append (Res, "    _ = s; _ = pos; _ = len;");
                  Append (Res, LF);
               end if;
               Append (Res, "        " & (if Moves then "var" else "const") & " off: usize = 0;");
               Append (Res, LF);
               for A of B loop
                  case A.Kind is
                     when Single =>
                        Append (Res, "        {");
                        Append (Res, LF);
                        Append (Res, "            var c: u32 = 0;");
                        Append (Res, LF);
                        Append (Res, "            const n = decode_utf8(s, pos + off, len, &c);");
                        Append (Res, LF);
                        Append (Res, "            if (n == 0 or !"
                          & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2) & ") break :br"
                          & Img (Br) & ";");
                        Append (Res, LF);
                        Append (Res, "            off += n;");
                        Append (Res, LF);
                        Append (Res, "        }");
                        Append (Res, LF);
                     when Repeat =>
                        Emit_Repeat (A, "        ", "break :br" & Img (Br));
                     when Iter =>
                        Emit_Loop (A, "        ", "break :br" & Img (Br));
                     when Look =>
                        Emit_Look (A, "        ", "break :br" & Img (Br));
                     when Col_Test =>
                        Emit_Col (A, "        ", "break :br" & Img (Br));
                     when Bol =>
                        Emit_Bol ("        ", "break :br" & Img (Br));
                     when Eol =>
                        Emit_Eol ("        ", "break :br" & Img (Br));
                  end case;
               end loop;
               Append (Res, "        return true;");
               Append (Res, LF);
               Branch_Text := To_Unbounded_String (Slice (Res, Mark + 1, Length (Res)));
               Delete (Res, Mark + 1, Length (Res));
               Always := not (Index (Branch_Text, "break :br" & Img (Br) & ";") > 0
                              or else Index (Branch_Text, "break :br" & Img (Br) & " ") > 0
                              or else Index (Branch_Text, "break :br" & Img (Br) & "}") > 0);
               Append (Res, "    " & (if Always then "" else "br" & Img (Br) & ": ") & "{");
               Append (Res, LF);
               Append (Res, Branch_Text);
               Append (Res, "    }");
               Append (Res, LF);
            end;
         end loop;
         if not Always then
            Append (Res, "    return false;");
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
         Append (Res, "fn loop_" & Zig_Snake (To_String (H.Name))
           & "(s: []const u8, pos: usize, len: usize) usize {");
         Append (Res, LF);
         if (for all B of H.Branches => B.Is_Empty) then
            Append (Res, "    _ = s; _ = pos; _ = len;");
            Append (Res, LF);
         end if;
         Append (Res, "    var best: usize = 0;");
         Append (Res, LF);
         for B of H.Branches loop
            Br := Br + 1;
            declare
               Mark  : constant Natural := Length (Res);
               Moves : constant Boolean := (for some A of B => A.Kind not in Look | Bol | Eol | Col_Test);
               Branch_Text : Unbounded_String;
            begin
               Append (Res, "        " & (if Moves then "var" else "const") & " off: usize = 0;");
               Append (Res, LF);
               for A of B loop
                  case A.Kind is
                     when Single =>
                        Append (Res, "        {");
                        Append (Res, LF);
                        Append (Res, "            var c: u32 = 0;");
                        Append (Res, LF);
                        Append (Res, "            const n = decode_utf8(s, pos + off, len, &c);");
                        Append (Res, LF);
                        Append (Res, "            if (n == 0 or !"
                          & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2) & ") break :br"
                          & Img (Br) & ";");
                        Append (Res, LF);
                        Append (Res, "            off += n;");
                        Append (Res, LF);
                        Append (Res, "        }");
                        Append (Res, LF);
                     when Repeat =>
                        Emit_Repeat (A, "        ", "break :br" & Img (Br));
                     when Iter =>
                        Emit_Loop (A, "        ", "break :br" & Img (Br));
                     when Look =>
                        Emit_Look (A, "        ", "break :br" & Img (Br));
                     when Col_Test =>
                        Emit_Col (A, "        ", "break :br" & Img (Br));
                     when Bol =>
                        Emit_Bol ("        ", "break :br" & Img (Br));
                     when Eol =>
                        Emit_Eol ("        ", "break :br" & Img (Br));
                  end case;
               end loop;
               Append (Res, "        if (off > best) best = off;");
               Append (Res, LF);
               Branch_Text := To_Unbounded_String (Slice (Res, Mark + 1, Length (Res)));
               Delete (Res, Mark + 1, Length (Res));
               Append (Res, "    "
                 & (if Index (Branch_Text, "break :br" & Img (Br) & ";") > 0
                      or else Index (Branch_Text, "break :br" & Img (Br) & " ") > 0
                      or else Index (Branch_Text, "break :br" & Img (Br) & "}") > 0
                    then "br" & Img (Br) & ": " else "") & "{");
               Append (Res, LF);
               Append (Res, Branch_Text);
               Append (Res, "    }");
               Append (Res, LF);
            end;
         end loop;
         Append (Res, "    return best;");
         Append (Res, LF);
         Append (Res, "}");
         Append (Res, LF);
         Append (Res, LF);
      end Emit_Loop_Fn;
   begin
      Append (Res, "// generated by hbnf -- do not edit");
      Append (Res, LF);
      Append (Res, "const std = @import(""std"");");
      Append (Res, LF);
      Append (Res, LF);
      if Preamble ("Zig") /= "" then
         Append (Res, Preamble ("Zig"));
         Append (Res, LF);
         Append (Res, LF);
      end if;
      Append (Res, "pub const ParseError = error{ Invalid, OutOfMemory };");
      Append (Res, LF);
      Append (Res, "const SPACES = ""                                                                "";");
      Append (Res, LF);
      Append (Res, "fn is_word_char(c: u8) bool {");
      Append (Res, LF);
      Append (Res, "    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.';");
      Append (Res, LF);
      Append (Res, "}");
      Append (Res, LF);
      Append (Res, LF);
      Append (Res, "// The parser reads the text itself: a byte position in it, no token array.");
      Append (Res, LF);
      Append (Res, "// The farthest failure: what could have stood there (each told once), the");
      Append (Res, LF);
      Append (Res, "// message made of them, and the rules being read, to say where an unfinished");
      Append (Res, LF);
      Append (Res, "// construct began.");
      Append (Res, LF);
      Append (Res, "const ErrState = struct {");
      Append (Res, LF);
      Append (Res, "    line: usize = 0,");
      Append (Res, LF);
      Append (Res, "    col: usize = 0,");
      Append (Res, LF);
      Append (Res, "    buf: [512]u8 = undefined,");
      Append (Res, LF);
      Append (Res, "    len: usize = 0,");
      Append (Res, LF);
      Append (Res, "    has: bool = false,   // a failure is noted; its message is made by err_out");
      Append (Res, LF);
      Append (Res, "    pos: usize = 0,");
      Append (Res, LF);
      Append (Res, "    alt_n: usize = 0,");
      Append (Res, LF);
      Append (Res, "    alt_exp: [16][]const u8 = undefined,");
      Append (Res, LF);
      Append (Res, "    alt_more: bool = false,");
      Append (Res, LF);
      Append (Res, "    text: []const u8 = """",");
      Append (Res, LF);
      Append (Res, "    depth: usize = 0,");
      Append (Res, LF);
      Append (Res, "    stk: [24]u16 = undefined,");
      Append (Res, LF);
      Append (Res, "    stkpos: [24]usize = undefined,");
      Append (Res, LF);
      Append (Res, "};");
      Append (Res, LF);
      Append (Res, LF);
      if Ctx_On then
         declare
            K : constant Natural := HBNF_Grammar.Context_Count;
         begin
            Append (Res, "// ---- contexts: named sets of names the parser keeps while it reads ----" & LF
              & "const NCTX = " & Img (K) & ";" & LF);
            for Q in 1 .. K loop
               Append (Res, "const " & Ctx_Const (HBNF_Grammar.Context_Name (Q))
                 & ": usize = " & Img (Q - 1) & ";" & LF);
            end loop;
            Append (Res,
              "// kind: 0 add, 1 del, 2 fact_str, 3 fact_inc" & LF
              & "const CxEntry = struct { c: usize, kind: u8, name: []const u8, was: u32, has_pv: bool = false, pv: []const u8 = """", has_nv: bool = false, nv: []const u8 = """", delta: i64 = 0, shadow: bool = false };" & LF
              & "const Cx = struct {" & LF
              & "    map: std.StringHashMapUnmanaged(u32) = .empty," & LF
              & "    vals: std.StringHashMapUnmanaged([]const u8) = .empty," & LF
              & "    counts: std.StringHashMapUnmanaged(i64) = .empty," & LF
              & "};" & LF & LF);
         end;
      end if;
      if HBNF_Grammar.Uses_Reread then
         Append (Res,
           "" & LF
           & "// `with tag.params = tag2`: in b, each name of the comma-separated list ps is replaced by the matching argument of the list as" & LF
           & "// (split at the commas outside brackets and strings, blanks trimmed); both lists may be kept with their outer brackets." & LF
           & "fn bnf_subst(alloc: std.mem.Allocator, b: []const u8, ps0: []const u8, as0: []const u8) ![]u8 {" & LF
           & "    var ps = ps0;" & LF
           & "    var as_ = as0;" & LF
           & "    if (ps.len >= 2 and ps[0] == '(' and ps[ps.len - 1] == ')') ps = ps[1 .. ps.len - 1];" & LF
           & "    if (as_.len >= 2 and as_[0] == '(' and as_[as_.len - 1] == ')') as_ = as_[1 .. as_.len - 1];" & LF
           & "    var pnames: [32][]const u8 = undefined;" & LF
           & "    var np: usize = 0;" & LF
           & "    var it = std.mem.splitScalar(u8, ps, ',');" & LF
           & "    while (it.next()) |x| {" & LF
           & "        const t = std.mem.trim(u8, x, "" \t"");" & LF
           & "        if (t.len > 0 and np < 32) { pnames[np] = t; np += 1; }" & LF
           & "    }" & LF
           & "    var avals: [32][]const u8 = undefined;" & LF
           & "    var na: usize = 0;" & LF
           & "    var depth: i32 = 0;" & LF
           & "    var q: u8 = 0;" & LF
           & "    var st: usize = 0;" & LF
           & "    var i: usize = 0;" & LF
           & "    while (i <= as_.len and na < 32) : (i += 1) {" & LF
           & "        if (i < as_.len) {" & LF
           & "            const c = as_[i];" & LF
           & "            if (q != 0) { if (c == q) q = 0; }" & LF
           & "            else if (c == '""' or c == '\'') q = c" & LF
           & "            else if (c == '(') depth += 1" & LF
           & "            else if (c == ')') depth -= 1;" & LF
           & "        }" & LF
           & "        if (i == as_.len or (as_[i] == ',' and depth == 0 and q == 0)) {" & LF
           & "            avals[na] = std.mem.trim(u8, as_[st..i], "" \t\n"");" & LF
           & "            na += 1;" & LF
           & "            st = i + 1;" & LF
           & "        }" & LF
           & "    }" & LF
           & "    var out: std.ArrayList(u8) = .empty;" & LF
           & "    errdefer out.deinit(alloc);" & LF
           & "    var k: usize = 0;" & LF
           & "    while (k < b.len) {" & LF
           & "        const c = b[k];" & LF
           & "        if (c == '_' or std.ascii.isAlphabetic(c)) {" & LF
           & "            var j = k;" & LF
           & "            while (j < b.len and (b[j] == '_' or std.ascii.isAlphanumeric(b[j]))) j += 1;" & LF
           & "            const w = b[k..j];" & LF
           & "            var hit: ?usize = null;" & LF
           & "            var n: usize = 0;" & LF
           & "            while (n < np and n < na) : (n += 1) {" & LF
           & "                if (std.mem.eql(u8, pnames[n], w)) { hit = n; break; }" & LF
           & "            }" & LF
           & "            if (hit) |h| try out.appendSlice(alloc, avals[h]) else try out.appendSlice(alloc, w);" & LF
           & "            k = j;" & LF
           & "        } else {" & LF
           & "            try out.append(alloc, c);" & LF
           & "            k += 1;" & LF
           & "        }" & LF
           & "    }" & LF
           & "    return out.toOwnedSlice(alloc);" & LF
           & "}" & LF
           & "" & LF & LF);
      end if;
      Append (Res, "const P = struct {");
      Append (Res, LF);
      Append (Res, "    text: []const u8,");
      Append (Res, LF);
      Append (Res, "    alloc: std.mem.Allocator,");
      Append (Res, LF);
      Append (Res, "    pos: usize = 0,");
      Append (Res, LF);
      if HBNF_Grammar.Uses_Tree then
         Append (Res, "    td: usize = 0,   // rewrites (`->>`) inside one another, bounded");
         Append (Res, LF);
      end if;
      if HBNF_Grammar.Uses_Switch then
         Append (Res, "    g: usize = 0,   // the current grammar: 0 the including one, k the kth included");
         Append (Res, LF);
         Append (Res, "    nev: usize = 0,   // how many switches are in force, in evp");
         Append (Res, LF);
         Append (Res, "    evp: *std.ArrayList([2]usize) = undefined,");
         Append (Res, LF);
      end if;
      Append (Res, "    e: ErrState = .{},   // the farthest failure, as the message");
      Append (Res, LF);
      Append (Res, "    depth: usize = 0,   // the rules being read, and where each began");
      Append (Res, LF);
      Append (Res, "    stk: [24]u16 = undefined,");
      Append (Res, LF);
      Append (Res, "    stkpos: [24]usize = undefined,");
      Append (Res, LF);
      if Ctx_On then
         Append (Res, "    cx: [NCTX]Cx = [_]Cx{.{}} ** NCTX,   // the contexts");
         Append (Res, LF);
         Append (Res, "    cx_log: std.ArrayList(CxEntry) = .empty,   // unified undo log");
         Append (Res, LF);
      end if;
      if HBNF_Grammar.Uses_Reread then
         Append (Res, "    rr: bool = false,   // a rewrite asked for: replace text[rr_s..rr_e] by rr_t and read again" & LF
           & "    rr_s: usize = 0," & LF & "    rr_e: usize = 0," & LF & "    rr_t: []const u8 = """"," & LF);
      end if;
      if HBNF_Grammar.Uses_Frames then
         Append (Res, "    fs: std.ArrayList(i64) = .empty,   // the frames of numbers");
         Append (Res, LF);
         Append (Res, "    fb: usize = 0,");
         Append (Res, LF);
      end if;
      if Is_Hosted then
         Append (Res, "    bit: u3 = 0,   // bits of the octet at pos already read by a bit rule");
         Append (Res, LF);
      end if;
      Append (Res, LF);
      if HBNF_Grammar.Uses_Frames then
         --  A reference to a rule with parameters that are numbers makes a frame
         --  of them (fpush) and ends it (fpop).
         Append (Res, "    fn fpush(self: *P, n: usize) ParseError!usize {" & LF
           & "        const ob = self.fb;" & LF
           & "        self.fb = self.fs.items.len;" & LF
           & "        try self.fs.appendNTimes(self.alloc, 0, n);" & LF
           & "        return ob;" & LF
           & "    }" & LF & LF
           & "    fn fpop(self: *P, ob: usize) void {" & LF
           & "        self.fs.shrinkRetainingCapacity(self.fb);" & LF
           & "        self.fb = ob;" & LF
           & "    }" & LF & LF);
      end if;
      if not Backs.Is_Empty then
         --  A back edge's subtree lives behind a pointer: move the parsed
         --  value onto the heap.
         Append (Res, "    fn box(self: *P, comptime T: type, v: T) ParseError!*T {");
         Append (Res, LF);
         Append (Res, "        const c = try self.alloc.create(T);");
         Append (Res, LF);
         Append (Res, "        c.* = v;");
         Append (Res, LF);
         Append (Res, "        return c;");
         Append (Res, LF);
         Append (Res, "    }");
         Append (Res, LF);
         Append (Res, LF);
      end if;
      declare
         procedure Put (Text : String) is
         begin
            Append (Res, Text);
            Append (Res, LF);
         end Put;
      begin
         if Ctx_On then
            Put ("    fn cx_mark(self: *P) usize {");
            Put ("        return self.cx_log.items.len;");
            Put ("    }");
            Put ("");
            Put ("    // put every context back to the mark: a branch or rule that gave up leaves nothing bound");
            Put ("    fn cx_reset(self: *P, m: *const usize) void {");
            Put ("        while (self.cx_log.items.len > m.*) {");
            Put ("            const e = self.cx_log.pop().?;");
            if HBNF_Grammar.Nested_Rewrite_Rule /= "" then
               Put ("            if (e.kind == 4) continue;");
            end if;
            Put ("            if (e.kind == 2) {");
            Put ("                if (e.has_pv) { self.cx[e.c].vals.putAssumeCapacity(e.name, e.pv); } else { _ = self.cx[e.c].vals.remove(e.name); }");
            Put ("                if (self.cx[e.c].map.getPtr(e.name)) |n| n.* = e.was;");
            Put ("            } else if (e.kind == 3) {");
            Put ("                if (self.cx[e.c].counts.getPtr(e.name)) |cp| cp.* -= e.delta;");
            Put ("            } else {");
            Put ("                if (self.cx[e.c].map.getPtr(e.name)) |n| n.* = e.was;");
            Put ("            }");
            Put ("        }");
            Put ("    }");
            Put ("");
            Put ("    fn cx_add(self: *P, c: usize, name: []const u8) ParseError!void {");
            Put ("        const g = try self.cx[c].map.getOrPut(self.alloc, name);");
            Put ("        const was: u32 = if (g.found_existing) g.value_ptr.* else 0;");
            Put ("        const sh = was > 0;");
            Put ("        try self.cx_log.append(self.alloc, .{ .c = c, .kind = 0, .name = name, .was = was, .shadow = sh });");
            Put ("        g.value_ptr.* = was + 1;");
            Put ("        if (sh) {");
            Put ("            for (0..NCTX) |fc| {");
            Put ("                if (fc == c) continue;");
            Put ("                if (self.cx_fact_get(fc, name)) |ov| {");
            Put ("                    const fg = try self.cx[fc].map.getOrPut(self.alloc, name);");
            Put ("                    const fwas: u32 = if (fg.found_existing) fg.value_ptr.* else 0;");
            Put ("                    try self.cx[fc].vals.ensureUnusedCapacity(self.alloc, 1);");
            Put ("                    try self.cx_log.append(self.alloc, .{ .c = fc, .kind = 2, .name = name, .was = fwas, .has_pv = true, .pv = ov });");
            Put ("                    fg.value_ptr.* = 0;");
            Put ("                    _ = self.cx[fc].vals.remove(name);");
            Put ("                }");
            Put ("                const cur = self.cx_fact_count(fc, name);");
            Put ("                if (cur != 0) try self.cx_fact_inc(fc, name, -cur);");
            Put ("            }");
            Put ("        }");
            Put ("    }");
            Put ("");
            Put ("    // taking a name out is an entry that says so, so a mark still undoes it (the newest entry of a name wins)");
            Put ("    fn cx_del(self: *P, c: usize, name: []const u8) ParseError!void {");
            Put ("        const g = try self.cx[c].map.getOrPut(self.alloc, name);");
            Put ("        const was: u32 = if (g.found_existing) g.value_ptr.* else 0;");
            Put ("        try self.cx_log.append(self.alloc, .{ .c = c, .kind = 1, .name = name, .was = was });");
            Put ("        g.value_ptr.* = 0;");
            Put ("    }");
            Put ("");
            Put ("    // a fact is an entry of its own context with a value: undone with the match, like an add; the newest entry of a name wins");
            Put ("    fn cx_fact_put(self: *P, c: usize, name: []const u8, v: []const u8) ParseError!void {");
            Put ("        const g = try self.cx[c].map.getOrPut(self.alloc, name);");
            Put ("        const was: u32 = if (g.found_existing) g.value_ptr.* else 0;");
            Put ("        const pv = self.cx[c].vals.get(name);");
            Put ("        try self.cx[c].vals.ensureUnusedCapacity(self.alloc, 1);");
            Put ("        try self.cx_log.append(self.alloc, .{ .c = c, .kind = 2, .name = name, .was = was, .has_pv = (pv != null), .pv = pv orelse """", .has_nv = true, .nv = v });");
            Put ("        g.value_ptr.* = was + 1;");
            Put ("        self.cx[c].vals.putAssumeCapacity(name, v);");
            Put ("    }");
            Put ("");
            if HBNF_Grammar.Nested_Rewrite_Rule /= "" then
               declare
                  D : constant String := (if HBNF_Grammar.Uses_Tree then "self.td" else "0");
               begin
                  Put ("    // what a rewrite made of the bytes at..at+n, at this depth of rewrites: an entry, undone with the match");
                  Put ("    fn cx_rw_put(self: *P, at: usize, n: usize, v: []const u8) ParseError!void {");
                  Put ("        const kept = try self.alloc.dupe(u8, v);");
                  Put ("        try self.cx_log.append(self.alloc, .{ .c = " & D
                       & ", .kind = 4, .name = kept, .was = @intCast(n), .delta = @intCast(at) });");
                  Put ("    }");
                  Put ("");
                  Put ("    // the text of at..at+n, with what the rewrites inside it made in place of what they matched");
                  Put ("    fn cx_rw(self: *P, at: usize, n: usize) ParseError![]u8 {");
                  Put ("        const end = at + n;");
                  Put ("        var low = end;");
                  Put ("        var inner: std.ArrayList(usize) = .empty;");
                  Put ("        defer inner.deinit(self.alloc);");
                  Put ("        var i = self.cx_log.items.len;");
                  Put ("        while (i > 0) {");
                  Put ("            i -= 1;");
                  Put ("            const e = self.cx_log.items[i];");
                  Put ("            if (e.kind != 4 or e.c != " & D & ") continue;");
                  Put ("            const es: usize = @intCast(e.delta);");
                  Put ("            const ee = es + e.was;");
                  Put ("            if (ee <= at and e.was != 0) break;");
                  Put ("            if (es < at or ee > low) continue;");
                  Put ("            try inner.append(self.alloc, i);");
                  Put ("            low = es;");
                  Put ("        }");
                  Put ("        var out: std.ArrayList(u8) = .empty;");
                  Put ("        errdefer out.deinit(self.alloc);");
                  Put ("        var done = at;");
                  Put ("        var k = inner.items.len;");
                  Put ("        while (k > 0) {");
                  Put ("            k -= 1;");
                  Put ("            const e = self.cx_log.items[inner.items[k]];");
                  Put ("            const es: usize = @intCast(e.delta);");
                  Put ("            try out.appendSlice(self.alloc, self.text[done..es]);");
                  Put ("            try out.appendSlice(self.alloc, e.name);");
                  Put ("            done = es + e.was;");
                  Put ("        }");
                  Put ("        try out.appendSlice(self.alloc, self.text[done..end]);");
                  Put ("        return out.toOwnedSlice(self.alloc);");
                  Put ("    }");
                  Put ("");
                  if HBNF_Grammar.Uses_Tree then
                     Put ("    // a text a `->>` made is finished with: what was recorded of it goes");
                     Put ("    fn cx_rw_drop(self: *P, m: usize, depth: usize) void {");
                     Put ("        var i = m;");
                     Put ("        while (i < self.cx_log.items.len) {");
                     Put ("            if (self.cx_log.items[i].kind == 4 and self.cx_log.items[i].c > depth) {");
                     Put ("                _ = self.cx_log.orderedRemove(i);");
                     Put ("            } else i += 1;");
                     Put ("        }");
                     Put ("    }");
                     Put ("");
                  end if;
               end;
            end if;
            Put ("    fn cx_fact_get(self: *P, c: usize, name: []const u8) ?[]const u8 {");
            Put ("        return if (self.cx_has(c, name)) self.cx[c].vals.get(name) else null;");
            Put ("    }");
            Put ("");
            Put ("    fn cx_fact_inc(self: *P, c: usize, name: []const u8, d: i64) ParseError!void {");
            Put ("        const g = try self.cx[c].counts.getOrPut(self.alloc, name);");
            Put ("        if (!g.found_existing) g.value_ptr.* = 0;");
            Put ("        try self.cx_log.append(self.alloc, .{ .c = c, .kind = 3, .name = name, .was = 0, .delta = d });");
            Put ("        g.value_ptr.* += d;");
            Put ("    }");
            Put ("");
            Put ("    fn cx_fact_count(self: *P, c: usize, name: []const u8) i64 {");
            Put ("        return self.cx[c].counts.get(name) orelse 0;");
            Put ("    }");
            Put ("");
            Put ("    fn cx_has(self: *P, c: usize, name: []const u8) bool {");
            Put ("        return if (self.cx[c].map.get(name)) |n| n > 0 else false;");
            Put ("    }");
            Put ("");
            Put ("    fn cx_has_any(self: *P, name: []const u8) bool {");
            Put ("        for (0..NCTX) |fc| {");
            Put ("            if (self.cx_has(fc, name)) return true;");
            Put ("        }");
            Put ("        return false;");
            Put ("    }");
            Put ("");
            Put ("    fn cx_scope_end(self: *P, m: *const usize) ParseError!void {");
            Put ("        if (self.cx_log.items.len <= m.*) return;");
            Put ("        var tmp: std.ArrayList(CxEntry) = .empty;");
            Put ("        defer tmp.deinit(self.alloc);");
            Put ("        try tmp.appendSlice(self.alloc, self.cx_log.items[m.*..]);");
            Put ("        self.cx_reset(m);");
            Put ("        for (tmp.items, 0..) |e, k| {");
            if HBNF_Grammar.Nested_Rewrite_Rule /= "" then
               Put ("            if (e.kind == 4) { try self.cx_log.append(self.alloc, e); continue; }");
            end if;
            Put ("            if (e.kind != 2 and e.kind != 3) continue;");
            Put ("            var local = false;");
            Put ("            for (tmp.items[0..k]) |p_| {");
            Put ("                if (p_.kind == 0 and std.mem.eql(u8, p_.name, e.name) and (p_.shadow or !self.cx_has_any(e.name))) {");
            Put ("                    local = true;");
            Put ("                    break;");
            Put ("                }");
            Put ("            }");
            Put ("            if (!local) {");
            Put ("                if (e.kind == 2) {");
            Put ("                    if (e.has_nv) try self.cx_fact_put(e.c, e.name, e.nv);");
            Put ("                } else {");
            Put ("                    try self.cx_fact_inc(e.c, e.name, e.delta);");
            Put ("                }");
            Put ("            }");
            Put ("        }");
            Put ("    }");
            Put ("");
            Put ("    fn cx_scope_names(self: *P, c: usize, m: *const usize) ParseError!std.ArrayList([]const u8) {");
            Put ("        var out: std.ArrayList([]const u8) = .empty;");
            Put ("        errdefer out.deinit(self.alloc);");
            Put ("        for (self.cx_log.items[m.*..]) |e| {");
            Put ("            if (e.c == c and e.kind == 0 and self.cx_has(c, e.name)) {");
            Put ("                var dup = false;");
            Put ("                for (out.items) |x| {");
            Put ("                    if (std.mem.eql(u8, x, e.name)) { dup = true; break; }");
            Put ("                }");
            Put ("                if (!dup) try out.append(self.alloc, e.name);");
            Put ("            }");
            Put ("        }");
            Put ("        return out;");
            Put ("    }");
            Put ("");
         end if;
         Put ("    fn emit(self: *P, s: []const u8) void {");
         Put ("        const n = @min(s.len, self.e.buf.len - 1 - self.e.len);");
         Put ("        @memcpy(self.e.buf[self.e.len..][0..n], s[0..n]);");
         Put ("        self.e.len += n;");
         Put ("    }");
         Put ("");
         Put ("    fn set_err(self: *P, expected: []const u8) void {");
         Put ("        // Only noted here: the message (a pass over the text for the line) is made once,");
         Put ("        // by err_out, if the parse fails.  Making it at every failure was quadratic.");
         Put ("        if (self.e.has and self.pos < self.e.pos) return;");
         Put ("        if (self.e.has and self.pos == self.e.pos) {");
         Put ("            // the same place: another thing that could have stood here; a full list");
         Put ("            // that has said and-more cannot change");
         Put ("            if (self.e.alt_n >= 16 and self.e.alt_more) return;");
         Put ("            for (self.e.alt_exp[0..self.e.alt_n]) |x| {");
         Put ("                if (std.mem.eql(u8, x, expected)) return;");
         Put ("            }");
         Put ("            if (self.e.alt_n < 16) {");
         Put ("                self.e.alt_exp[self.e.alt_n] = expected;");
         Put ("                self.e.alt_n += 1;");
         Put ("            } else self.e.alt_more = true;");
         Put ("            return;");
         Put ("        }");
         Put ("        self.e.pos = self.pos;");
         Put ("        self.e.alt_n = 1;");
         Put ("        self.e.alt_exp[0] = expected;");
         Put ("        self.e.alt_more = false;");
         Put ("        self.e.text = self.text;");
         Put ("        self.e.depth = @min(self.depth, 24);");
         Put ("        @memcpy(self.e.stk[0..self.e.depth], self.stk[0..self.e.depth]);");
         Put ("        @memcpy(self.e.stkpos[0..self.e.depth], self.stkpos[0..self.e.depth]);");
         Put ("        self.e.has = true;");
         Put ("    }");
         Put ("");
         Put ("    // The message: what was expected, what was found, the line and where in it;");
         Put ("    // and, for a failure far from where the rule it is in began, that rule's line.");
         Put ("    fn render(self: *P) void {");
         Put ("        const t = self.e.text;");
         Put ("        const at = self.e.pos;");
         Put ("        const end = if (at < t.len) at else t.len;");
         Put ("        var line: usize = 1;");
         Put ("        var start: usize = 0;");
         Put ("        var i: usize = 0;");
         Put ("        while (i < end) : (i += 1) {");
         Put ("            if (t[i] == '\n') { line += 1; start = i + 1; }");
         Put ("        }");
         Put ("        const col = end - start + 1;");
         Put ("        var stop = start;");
         Put ("        while (stop < t.len and t[stop] != '\n') stop += 1;");
         Put ("        self.e.line = line;");
         Put ("        self.e.col = col;");
         Put ("        // What stands there: the bareword that starts at the position,");
         Put ("        // else the one character, else the end of the text.");
         Put ("        var fend = at;");
         Put ("        const at_end = at >= t.len;");
         Put ("        const found = if (at_end) ""end of input"" else blk: {");
         Put ("            if (is_word_char(t[at])) {");
         Put ("                while (fend < t.len and is_word_char(t[fend])) fend += 1;");
         Put ("            } else {");
         Put ("                fend += 1;");
         Put ("                while (fend < t.len and (t[fend] & 0xC0) == 0x80) fend += 1;");
         Put ("            }");
         Put ("            break :blk t[at..fend];");
         Put ("        };");
         Put ("        const w = if (col - 1 > SPACES.len) SPACES.len else col - 1;");
         Put ("        self.e.len = 0;");
         Put ("        var pb: [72]u8 = undefined;");
         Put ("        self.emit(std.fmt.bufPrint(&pb, ""{d}:{d}:{d}: "", .{ line, col, at }) catch """");");
         Put ("        self.emit(""expected "");");
         Put ("        if (self.e.alt_n > 1) self.emit(""one of "");");
         Put ("        for (self.e.alt_exp[0..self.e.alt_n], 0..) |x, k| {");
         Put ("            if (k > 0) self.emit("", "");");
         Put ("            self.emit(x);");
         Put ("        }");
         Put ("        if (self.e.alt_more) self.emit("", ..."");");
         Put ("        self.emit("", found "");");
         Put ("        self.emit(found);");
         Put ("        self.emit(""\n  "");");
         Put ("        self.emit(t[start..stop]);");
         Put ("        self.emit(""\n  "");");
         Put ("        self.emit(SPACES[0..w]);");
         Put ("        self.emit(""^"");");
         Put ("        var k: usize = self.e.depth;");
         Put ("        while (k > 0) {");
         Put ("            k -= 1;");
         Put ("            const nm = RN[self.e.stk[k]];");
         Put ("            if (nm.len == 0) continue;");
         Put ("            var sp = self.e.stkpos[k];");
         Put ("            while (sp < t.len and (t[sp] == ' ' or t[sp] == '\t' or t[sp] == '\n' or t[sp] == '\r')) sp += 1;");
         Put ("            var l: usize = 1;");
         Put ("            var ls: usize = 0;");
         Put ("            for (t[0..sp], 0..) |c, j| {");
         Put ("                if (c == '\n') { l += 1; ls = j + 1; }");
         Put ("            }");
         Put ("            if (l + (if (at_end) @as(usize, 1) else 3) > line) continue;");
         Put ("            var le = sp;");
         Put ("            while (le < t.len and t[le] != '\n') le += 1;");
         Put ("            self.emit(""\n  "");");
         Put ("            self.emit(std.fmt.bufPrint(&pb, ""{d}:{d}:{d}..{d}:{d}:{d}: "", .{ l, sp - ls + 1, sp, line, col, at }) catch """");");
         Put ("            self.emit(if (at_end) ""the "" else ""inside the "");");
         Put ("            self.emit(nm);");
         Put ("            self.emit(if (at_end) "" that begins here is not finished:\n  "" else "" that begins here:\n  "");");
         Put ("            self.emit(t[ls..le]);");
         Put ("            self.emit(""\n  "");");
         Put ("            self.emit(SPACES[0..@min(sp - ls, SPACES.len)]);");
         Put ("            self.emit(""^"");");
         Put ("            break;");
         Put ("        }");
         Put ("    }");
         Put ("");
         Put ("    fn fail(self: *P, expected: []const u8) ParseError!void {");
         Put ("        self.set_err(expected);");
         Put ("        return error.Invalid;");
         Put ("    }");
         Put ("");
         Put ("    // A punctuation- or digit-led literal: compare bytes at the position (a");
         Put ("    // prefix is correct there, e.g. ""-"" in ""-5"", ""0x"" in ""0x1F"").");
         Put ("    fn expect_lit(self: *P, lit: []const u8, want: []const u8) ParseError!void {");
         Put ("        if (self.pos + lit.len <= self.text.len");
         Put ("            and std.mem.eql(u8, self.text[self.pos .. self.pos + lit.len], lit)) { self.pos += lit.len; return; }");
         Put ("        return self.fail(want);");
         Put ("    }");
         Put ("");
         if HBNF_Grammar.Uses_Boundary (Rules) then
            --  a letter-led literal of a phrase rule is a whole word: no letter, digit or `_` follows it
            Put ("    fn lit_end(self: *P, n: usize) bool {");
            Put ("        if (self.pos + n >= self.text.len) return true;");
            Put ("        const c = self.text[self.pos + n];");
            Put ("        return !((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_');");
            Put ("    }");
            Put ("    fn expect_lit_b(self: *P, lit: []const u8, want: []const u8) ParseError!void {");
            Put ("        if (self.pos + lit.len <= self.text.len");
            Put ("            and std.mem.eql(u8, self.text[self.pos .. self.pos + lit.len], lit) and self.lit_end(lit.len)) { self.pos += lit.len; return; }");
            Put ("        return self.fail(want);");
            Put ("    }");
            Put ("    fn expect_lit_nocase_b(self: *P, lit: []const u8, want: []const u8) ParseError!void {");
            Put ("        if (self.pos + lit.len <= self.text.len");
            Put ("            and std.ascii.eqlIgnoreCase(self.text[self.pos .. self.pos + lit.len], lit) and self.lit_end(lit.len)) { self.pos += lit.len; return; }");
            Put ("        return self.fail(want);");
            Put ("    }");
            Put ("");
         end if;
         --  The guards `/` sets where a union needs backtracking (first match
         --  wins, as RFC 3986 section 3.2.2 settles `host`).
         for G in 1 .. HBNF_Grammar.Guard_Count loop
            declare
               Rs  : constant HBNF_Grammar.Guard_Range_Array :=
                 HBNF_Grammar.Guard_Ranges (G);
               Gid : constant String := Natural'Image (G);
               Cond : Unbounded_String := To_Unbounded_String ("false");
            begin
               for R of Rs loop
                  Append (Cond, " or (c >= " & Natural'Image (R.Lo) & " and c <= "
                    & Natural'Image (R.Hi) & ")");
               end loop;
               Put ("    fn guard_" & Gid (Gid'First + 1 .. Gid'Last)
                 & "(self: *P) bool {");
               Put ("        if (self.pos >= self.text.len) return "
                 & (if HBNF_Grammar.Guard_Eoi (G) then "true" else "false") & ";");
               if Rs'Length = 0 then
                  Put ("        return false;");
                  Put ("    }");
                  Put ("");
                  goto Next_Guard_Z;
               end if;
               Put ("        const b = self.text[self.pos];");
               Put ("        const n: usize = if (b < 0x80) 1 else if (b < 0xE0) 2 else if (b < 0xF0) 3 else 4;");
               Put ("        if (self.pos + n > self.text.len) return false;");
               Put ("        var c: u32 = if (n == 1) b else if (n == 2) (b & 0x1F) else if (n == 3) (b & 0x0F) else (b & 0x07);");
               Put ("        var i: usize = 1;");
               Put ("        while (i < n) : (i += 1) c = (c << 6) | (self.text[self.pos + i] & 0x3F);");
               Put ("        return " & To_String (Cond) & ";");
               Put ("    }");
               Put ("");
               <<Next_Guard_Z>> null;
            end;
         end loop;
         Put ("    // A keyword: the whole bareword at the position must be the literal, so");
         Put ("    // `in` does not match the front of `input`.");
         Put ("    fn expect_word(self: *P, lit: []const u8, want: []const u8) ParseError!void {");
         Put ("        const n = scan_word(self.text, self.pos, self.text.len);");
         Put ("        if (n == lit.len and std.mem.eql(u8, self.text[self.pos .. self.pos + n], lit)) { self.pos += n; return; }");
         Put ("        return self.fail(want);");
         Put ("    }");
         Put ("");
         if Has_No_Case (Rules) then
            Put ("    fn expect_word_nocase(self: *P, lit: []const u8, want: []const u8) ParseError!void {");
            Put ("        const n = scan_word(self.text, self.pos, self.text.len);");
            Put ("        if (n == lit.len and std.ascii.eqlIgnoreCase(self.text[self.pos .. self.pos + n], lit)) { self.pos += n; return; }");
            Put ("        return self.fail(want);");
            Put ("    }");
            Put ("");
            Put ("    // A case-insensitive literal that is not a keyword: its characters.");
            Put ("    fn expect_lit_nocase(self: *P, lit: []const u8, want: []const u8) ParseError!void {");
            Put ("        if (self.pos + lit.len <= self.text.len");
            Put ("            and std.ascii.eqlIgnoreCase(self.text[self.pos .. self.pos + lit.len], lit)) { self.pos += lit.len; return; }");
            Put ("        return self.fail(want);");
            Put ("    }");
            Put ("");
         end if;
         Put ("    // Skip what the grammar calls whitespace, one match at a time.");
         Put ("    fn skip_ws(self: *P) void {");
         if HBNF_Grammar.Uses_Switch then
            Put ("        switch (self.g) {");
            for Gx in 1 .. HBNF_Grammar.Switch_Count loop
               declare
                  W : constant String := HBNF_Grammar.Switch_Ws (Rules, Gx);
               begin
                  if W = "" then
                     Put ("            " & Img (Gx) & " => {},");
                  else
                     Put ("            " & Img (Gx) & " => while (true) { const n = scan_" & Zig_Snake (W)
                       & "(self.text, self.pos, self.text.len); if (n == 0) break; self.pos += n; },");
                  end if;
               end;
            end loop;
            declare
               W : constant String := HBNF_Grammar.Switch_Ws (Rules, 0);
            begin
               if W = "" then
                  Put ("            else => {},");
               else
                  Put ("            else => while (true) { const n = scan_" & Zig_Snake (W)
                    & "(self.text, self.pos, self.text.len); if (n == 0) break; self.pos += n; },");
               end if;
            end;
            Put ("        }");
         elsif Ws_Name = "" then
            Put ("        _ = self;");
         else
            Put ("        while (true) {");
            Put ("            const n = scan_" & Zig_Snake (Ws_Name)
              & "(self.text, self.pos, self.text.len);");
            Put ("            if (n == 0) break;");
            Put ("            self.pos += n;");
            Put ("        }");
         end if;
         Put ("    }");
         Put ("");
         if HBNF_Grammar.Uses_Switch then
            Put ("    // A switch is an event at the position where its alternative ended; going back");
            Put ("    // before it undoes it.");
            Put ("    fn push_g(self: *P, g: usize) void {");
            Put ("        self.evp.shrinkRetainingCapacity(self.nev);");
            Put ("        self.evp.append(self.alloc, .{ self.pos, g }) catch @panic(""out of memory"");");
            Put ("        self.nev += 1;");
            Put ("        self.g = g;");
            Put ("    }");
            Put ("    fn set_pos(self: *P, pos: usize) void {");
            Put ("        self.pos = pos;");
            Put ("        if (self.nev > 0 and self.evp.items[self.nev - 1][0] > pos) {");
            Put ("            while (self.nev > 0 and self.evp.items[self.nev - 1][0] > pos) self.nev -= 1;");
            Put ("            self.g = if (self.nev > 0) self.evp.items[self.nev - 1][1] else 0;");
            Put ("        }");
            Put ("    }");
            Put ("    fn grammar_named(s: []const u8) ?usize {");
            for K in 1 .. HBNF_Grammar.Switch_Count loop
               if HBNF_Grammar.Is_Switch_Target (K) then
                  Put ("        if (std.mem.eql(u8, s, """ & Zig_Escape (HBNF_Grammar.Switch_Dotted (K))
                    & """)) return " & Img (K) & ";");
               end if;
            end loop;
            Put ("        return null;");
            Put ("    }");
            Put ("");
         end if;
      end;
      Append (Res, "    fn err_out(self: *P, out: *[512]u8, line: *usize, col: *usize) ParseError {");
      Append (Res, LF);
      Append (Res, "        if (self.e.has) self.render();");
      Append (Res, LF);
      Append (Res, "        @memcpy(out[0..self.e.len], self.e.buf[0..self.e.len]);");
      Append (Res, LF);
      Append (Res, "        out[self.e.len] = 0;");
      Append (Res, LF);
      Append (Res, "        line.* = self.e.line;");
      Append (Res, LF);
      Append (Res, "        col.* = self.e.col;");
      Append (Res, LF);
      Append (Res, "        return error.Invalid;");
      Append (Res, LF);
      Append (Res, "    }");
      Append (Res, LF);
      Append (Res, "};");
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
               --  parameter is anonymous: Zig rejects an unused function
               --  parameter outright, not just as a warning.  A scanner action rule also
               --  has an empty pattern but does read `p`, so it keeps the name.
               declare
                  Param : constant String :=
                    (if Rules (I).Pattern.Is_Empty
                       and then Rules (I).Jet_Code = Null_Unbounded_String
                     then "_" else "p");
               begin
                  if Param = "p" and then Analyze (Rules, I).Kind = Struct
                    and then Has_Span (Analyze (Rules, I))
                  then
                     --  the node says where it is: from the first thing in it to the end
                     Append (Res, "fn " & Rule_Fn (Zig_Snake (NM))
                       & "(p: *P) ParseError!" & Ret_Type (I) & " {" & LF
                       & "    const save = p.pos;" & LF
                       & "    var r = try parse_body_" & Zig_Snake (NM) & "(p);" & LF
                       & (if Rules (I).Whitespace /= Null_Unbounded_String
                          then "    { const k = p.pos; p.pos = save; p.skip_ws(); r._pos = p.pos; p.pos = k; }" & LF
                          else "    r._pos = save;" & LF)
                       & "    r._end = p.pos;" & LF
                       & "    return r;" & LF & "}" & LF & LF);
                  end if;
                  Append (Res, "fn "
                    & (if Param = "p" and then Analyze (Rules, I).Kind = Struct
                          and then Has_Span (Analyze (Rules, I))
                       then "parse_body_" & Zig_Snake (NM)
                       else Rule_Fn (Zig_Snake (NM)))
                    & "(" & Param & ": *P) ParseError!" & Ret_Type (I) & " {");
                  Append (Res, LF);
                  if Param = "p" then
                     Append (Res, "    if (p.depth < 24) { p.stk[p.depth] = " & Img (I)
                       & "; p.stkpos[p.depth] = p.pos; }");
                     Append (Res, LF);
                     Append (Res, "    p.depth += 1;");
                     Append (Res, LF);
                     Append (Res, "    defer p.depth -= 1;");
                     Append (Res, LF);
                     if Ctx_On then
                        Append (Res, "    const cm = p.cx_mark();");
                        Append (Res, LF);
                        Append (Res, "    errdefer p.cx_reset(&cm);");
                        Append (Res, LF);
                     end if;
                  end if;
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
      Append (Res, "const RN = [_][]const u8{ """"," & LF);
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
      Append (Res, "};" & LF & LF);

      --  The scanners.  A core rule the grammar does not define (`word`,
      --  `int`, `str`, `ws`) is a built-in: hand-written Zig, the same scan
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
         if Is_Jet ("word") and then Has_Zig_Body ("word") then
            Put ("fn scan_word(s: []const u8, pos: usize, len: usize) usize { return jet_word(s, pos, len); }");
            Put ("");
         elsif Is_Jet ("word") or else Find (Rules, "word") = 0 then
            Put ("fn scan_word(s: []const u8, pos: usize, len: usize) usize {");
            Put ("    var i = pos;");
            Put ("    if (i >= len or !(std.ascii.isAlphabetic(s[i]) or s[i] == '_' or s[i] == '-')) return 0;");
            Put ("    i += 1;");
            Put ("    while (i < len and is_word_char(s[i])) i += 1;");
            Put ("    return i - pos;");
            Put ("}");
            Put ("");
         end if;
         if Is_Jet ("int") and then Has_Zig_Body ("int") then
            Put ("fn scan_int(s: []const u8, pos: usize, len: usize) usize { return jet_int(s, pos, len); }");
            Put ("");
         elsif Is_Jet ("int") then
            Put ("fn scan_int(s: []const u8, pos: usize, len: usize) usize {");
            Put ("    var i = pos;");
            Put ("    if (i + 1 < len and s[i] == '-' and std.ascii.isDigit(s[i + 1])) i += 1;");
            Put ("    const start = i;");
            Put ("    while (i < len and std.ascii.isDigit(s[i])) i += 1;");
            Put ("    return if (i > start) i - pos else 0;");
            Put ("}");
            Put ("");
         end if;
         if Is_Jet ("str") and then Has_Zig_Body ("str") then
            Put ("fn scan_str(s: []const u8, pos: usize, len: usize) usize { return jet_str(s, pos, len); }");
            Put ("");
         elsif Is_Jet ("str") then
            Put ("fn scan_str(s: []const u8, pos: usize, len: usize) usize {");
            Put ("    if (pos >= len or s[pos] != '""') return 0;");
            Put ("    var i = pos + 1;");
            Put ("    while (i < len and s[i] != '""') {");
            Put ("        if (s[i] == '\\' and i + 1 < len) i += 1;");
            Put ("        i += 1;");
            Put ("    }");
            Put ("    if (i >= len) return 0;");
            Put ("    return i + 1 - pos;");
            Put ("}");
            Put ("");
         end if;
         if Is_Jet ("ws") and then Has_Zig_Body ("ws") then
            Put ("fn scan_ws(s: []const u8, pos: usize, len: usize) usize { return jet_ws(s, pos, len); }");
            Put ("");
         elsif Is_Jet ("ws") then
            Put ("fn scan_ws(s: []const u8, pos: usize, len: usize) usize {");
            Put ("    if (pos < len and (s[pos] == ' ' or s[pos] == '\t' or s[pos] == '\r' or s[pos] == '\n')) return 1;");
            Put ("    return 0;");
            Put ("}");
            Put ("");
         end if;
         for I in 1 .. N loop
            if Rules (I).Jet_Code /= Null_Unbounded_String
              and then (not Is_Builtin_Jet (To_String (Rules (I).Name))
                        or else Has_Zig_Body (To_String (Rules (I).Name)))
            then
               declare
                  NM   : constant String := To_String (Rules (I).Name);
                  Code : constant String :=
                    HBNF_Grammar.Jet_Body (NM, HBNF_Grammar.Zig_Target);
               begin
                  if Code /= "" then
                     Put ("fn jet_" & Zig_Snake (NM)
                       & "(s: []const u8, pos: usize, len: usize) usize {");
                     Put ("    _ = .{ s, pos, len };");
                     Put (Code);
                     Put ("}");
                     Put ("");
                  else
                     Put ("fn jet_" & Zig_Snake (NM)
                       & "(_: []const u8, _: usize, _: usize) usize {");
                     Put ("    return 0;  // no Zig code: write `" & NM
                       & " = Zig { ... }`");
                     Put ("}");
                     Put ("");
                  end if;
               end;
            end if;
         end loop;

         --  The content of a quoted string: strip the quotes, and drop a
         --  backslash (keeping the character after it) or a backslash-newline.
         --  With no backslash it is a slice of the text and needs no copy.
         Put ("fn str_value(alloc: std.mem.Allocator, s: []const u8) ParseError![]const u8 {");
         Put ("    const inner = s[1 .. s.len - 1];");
         Put ("    if (std.mem.indexOfScalar(u8, inner, '\\') == null) return inner;");
         Put ("    var r = std.ArrayList(u8).empty;");
         Put ("    errdefer r.deinit(alloc);");
         Put ("    var i: usize = 0;");
         Put ("    while (i < inner.len) : (i += 1) {");
         Put ("        if (inner[i] == '\\' and i + 1 < inner.len) {");
         Put ("            i += 1;");
         Put ("            if (inner[i] != '\n') try r.append(alloc, inner[i]);");
         Put ("        } else {");
         Put ("            try r.append(alloc, inner[i]);");
         Put ("        }");
         Put ("    }");
         Put ("    return r.toOwnedSlice(alloc);");
         Put ("}");
         Put ("");

         --  The words `word` must not match.
         if Keywords.Is_Empty then
            Put ("fn is_keyword(s: []const u8) bool {");
            Put ("    _ = s;");
            Put ("    return false;");
            Put ("}");
         else
            Put ("fn is_keyword(s: []const u8) bool {");
            Append (Res, "    return");
            for K in 1 .. Natural (Keywords.Length) loop
               Append (Res, (if K = 1 then " " else LF & "        or ")
                 & "std.mem.eql(u8, s, """ & Zig_Escape (To_String (Keywords (K))) & """)");
            end loop;
            Put (";");
            Put ("}");
         end if;
         Put ("");
      end;

      --  Character-level scanners: a code point matches a char rule, the
      --  longest branch wins -- maximal munch -- and a phrase rule runs the
      --  scanner where it names the rule.
      declare
         Has_Char : Boolean := False;
      begin
         for I in 1 .. N loop
            if Is_Char_Rule (Rules, To_String (Rules (I).Name))
              and then (Is_Char_Token (Rules, To_String (Rules (I).Name))
                        or else To_String (Rules (I).Name) = Ws_Name
                        or else HBNF_Grammar.Is_Switch_Ws (Rules, To_String (Rules (I).Name)))
            then
               Has_Char := True;
            end if;
         end loop;

         if Has_Char then
            Append (Res, "fn decode_utf8(s: []const u8, pos: usize, len: usize, cp: *u32) usize {");
            Append (Res, LF);
            Append (Res, "    if (pos >= len) return 0;");
            Append (Res, LF);
            Append (Res, "    const b0: u32 = s[pos];");
            Append (Res, LF);
            Append (Res, "    if (b0 < 0x80) { cp.* = b0; return 1; }");
            Append (Res, LF);
            Append (Res, "    var n: usize = 0;");
            Append (Res, LF);
            Append (Res, "    var c: u32 = 0;");
            Append (Res, LF);
            Append (Res, "    if (b0 & 0xE0 == 0xC0) { n = 2; c = b0 & 0x1F; }");
            Append (Res, LF);
            Append (Res, "    else if (b0 & 0xF0 == 0xE0) { n = 3; c = b0 & 0x0F; }");
            Append (Res, LF);
            Append (Res, "    else if (b0 & 0xF8 == 0xF0) { n = 4; c = b0 & 0x07; }");
            Append (Res, LF);
            Append (Res, "    else return 0;");
            Append (Res, LF);
            Append (Res, "    if (pos + n > len) return 0;");
            Append (Res, LF);
            Append (Res, "    var k: usize = 1;");
            Append (Res, LF);
            Append (Res, "    while (k < n) : (k += 1) {");
            Append (Res, LF);
            Append (Res, "        const b: u32 = s[pos + k];");
            Append (Res, LF);
            Append (Res, "        if (b & 0xC0 != 0x80) return 0;");
            Append (Res, LF);
            Append (Res, "        c = (c << 6) | (b & 0x3F);");
            Append (Res, LF);
            Append (Res, "    }");
            Append (Res, LF);
            Append (Res, "    cp.* = c;");
            Append (Res, LF);
            Append (Res, "    return n;");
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
Append (Res, "fn scan_" & Zig_Snake (NM)
  & "(s: []const u8, pos: usize, len: usize) usize {" & LF);
Append (Res, "    const n = scan_" & Zig_Snake (HBNF_Grammar.Except_Base (NM))
  & "(s, pos, len);" & LF);
Append (Res, "    if (n == 0 or scan_" & Zig_Snake (HBNF_Grammar.Except_Operand (NM))
  & "(s, pos, pos + n) == n) return 0;" & LF);
Append (Res, "    return n;" & LF & "}" & LF & LF);
elsif Is_Dfa_Token (Rules, NM) then
declare
   D   : HBNF_Lookahead.Dfa_State_Vectors.Vector;
   Ok  : Boolean;
   Why : Unbounded_String;
   Lo, Hi, To, First, Acc : Unbounded_String;
begin
   HBNF_Lookahead.Token_Dfa (Rules, NM, D, Ok, Why);
   HBNF_Lookahead.Dfa_Tables (D, Lo, Hi, To, First, Acc);
   Append (Res, "fn scan_" & Zig_Snake (NM)
     & "(s: []const u8, pos: usize, len: usize) usize {" & LF);
   Append (Res, "    const lo = [_]u32{" & To_String (Lo) & "};" & LF);
   Append (Res, "    const hi = [_]u32{" & To_String (Hi) & "};" & LF);
   Append (Res, "    const to = [_]u16{" & To_String (To) & "};" & LF);
   Append (Res, "    const first = [_]u16{" & To_String (First) & "};" & LF);
   Append (Res, "    const acc = [_]u8{" & To_String (Acc) & "};" & LF);
   Append (Res, "    var i: usize = pos;" & LF);
   Append (Res, "    var best: usize = 0;" & LF);
   Append (Res, "    var st: usize = 0;" & LF);
   Append (Res, "    while (true) {" & LF);
   Append (Res, "        if (acc[st] != 0) best = i - pos;" & LF);
   Append (Res, "        if (i >= len) break;" & LF);
   Append (Res, "        var c: u32 = 0;" & LF);
   Append (Res, "        const n = decode_utf8(s, i, len, &c);" & LF);
   Append (Res, "        if (n == 0) break;" & LF);
   Append (Res, "        var k: usize = first[st];" & LF);
   Append (Res, "        const end: usize = first[st + 1];" & LF);
   Append (Res, "        while (k < end and !(c >= lo[k] and c <= hi[k])) k += 1;" & LF);
   Append (Res, "        if (k == end) break;" & LF);
   Append (Res, "        st = to[k];" & LF);
   Append (Res, "        i += n;" & LF);
   Append (Res, "    }" & LF);
   Append (Res, "    return best;" & LF & "}" & LF & LF);
end;
else
for H of Look_Helpers (DNF) loop
   if H.Is_Iter then
      Emit_Loop_Fn (H);
   else
      Emit_Look_Fn (H);
   end if;
end loop;
Append (Res, "fn scan_" & Zig_Snake (NM)
                    & "(s: []const u8, pos: usize, len: usize) usize {");
                  Append (Res, LF);
                  if Natural (DNF.Length) = 1 then
                     --  One branch: a sequence of code points, decoded in turn,
                     --  ending at most in one repetition.
                     Append (Res, "    var off: usize = 0;");
                     Append (Res, LF);
                     for A of DNF (1) loop
                        case A.Kind is
                           when Single =>
                              Append (Res, "    {");
                              Append (Res, LF);
                              Append (Res, "        var c: u32 = 0;");
                              Append (Res, LF);
                              Append (Res, "        const n = decode_utf8(s, pos + off, len, &c);");
                              Append (Res, LF);
                              Append (Res, "        if (n == 0 or !" & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2)
                                & ") return 0;");
                              Append (Res, LF);
                              Append (Res, "        off += n;");
                              Append (Res, LF);
                              Append (Res, "    }");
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
                     Append (Res, "    return off;");
                     Append (Res, LF);
                  else
                     --  Alternation: try each branch, keep the longest match.
                     Append (Res, "    var best: usize = 0;");
                     Append (Res, LF);
                     declare
                        Br : Natural := 0;
                     begin
                        for B of DNF loop
                           Br := Br + 1;
                           --  The branch is a labelled block that its failures
                           --  leave; one that cannot fail (`*x`) has no label, which
                           --  Zig would say is unused.
                           declare
                              Mark : constant Natural := Length (Res);
                              Branch_Text : Unbounded_String;
                           begin
                              Append (Res, "        var off: usize = 0;");
                              Append (Res, LF);
                              for A of B loop
                                 case A.Kind is
                                    when Single =>
                                       Append (Res, "        {");
                                       Append (Res, LF);
                                       Append (Res, "            var c: u32 = 0;");
                                       Append (Res, LF);
                                       Append (Res, "            const n = decode_utf8(s, pos + off, len, &c);");
                                       Append (Res, LF);
                                       Append (Res, "            if (n == 0 or !"
                                         & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2) & ") break :br"
                                         & Img (Br) & ";");
                                       Append (Res, LF);
                                       Append (Res, "            off += n;");
                                       Append (Res, LF);
                                       Append (Res, "        }");
                                       Append (Res, LF);
                                    when Repeat =>
                                       Emit_Repeat (A, "        ", "break :br" & Img (Br));
                                    when Iter =>
                                       Emit_Loop (A, "        ", "break :br" & Img (Br));
                                    when Look =>
                                       Emit_Look (A, "        ", "break :br" & Img (Br));
                                    when Col_Test =>
                                       Emit_Col (A, "        ", "break :br" & Img (Br));
                                    when Bol =>
                                       Emit_Bol ("        ", "break :br" & Img (Br));
                                    when Eol =>
                                       Emit_Eol ("        ", "break :br" & Img (Br));
                                 end case;
                              end loop;
                              Append (Res, "        if (off > best) best = off;");
                              Append (Res, LF);
                              Branch_Text := To_Unbounded_String (Slice (Res, Mark + 1, Length (Res)));
                              Delete (Res, Mark + 1, Length (Res));
                              Append (Res, "    "
                                & (if Index (Branch_Text, "break :br" & Img (Br) & ";") > 0
                                     or else Index (Branch_Text, "break :br" & Img (Br) & " ") > 0
                                     or else Index (Branch_Text, "break :br" & Img (Br) & "}") > 0
                                   then "br" & Img (Br) & ": " else "")
                                & "{");
                              Append (Res, LF);
                              Append (Res, Branch_Text);
                              Append (Res, "    }");
                              Append (Res, LF);
                           end;
                        end loop;
                     end;
                     Append (Res, "    return best;");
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

      if (for some R of Rules => Yield_Mentions (R.Pattern, "")) then
         --  a `->` splice alone on its line: every line that is not empty indented, and the line feed the line had
         Append (Res,
           "fn hbnf_ind(alloc: std.mem.Allocator, v: []const u8, ind: []const u8, nl: bool) error{OutOfMemory}![]u8 {" & LF
           & "    var lines: usize = 0;" & LF
           & "    for (v, 0..) |c, i| { if (c != '\n' and (i == 0 or v[i - 1] == '\n')) lines += 1; }" & LF
           & "    const add = nl and v.len > 0 and v[v.len - 1] != '\n';" & LF
           & "    const out = try alloc.alloc(u8, v.len + lines * ind.len + @intFromBool(add));" & LF
           & "    var at: usize = 0;" & LF
           & "    for (v, 0..) |c, i| {" & LF
           & "        if (c != '\n' and (i == 0 or v[i - 1] == '\n')) { @memcpy(out[at..][0..ind.len], ind); at += ind.len; }" & LF
           & "        out[at] = c;" & LF
           & "        at += 1;" & LF
           & "    }" & LF
           & "    if (add) out[at] = '\n';" & LF
           & "    return out;" & LF
           & "}" & LF & LF);
      end if;
      Append (Res, Hosted_Code);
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
         then Zig_Type (To_String (R.Name))
         elsif Natural (P.Length) = 1
           and then (P (1).Min /= 1 or else P (1).Max /= 1)
         then
            (if P (1).Kind = HBNF_Grammar.Name then
               "[]" & (if Scalar_Zig_Type (To_String (P (1).Name)) /= "" then
                         Scalar_Zig_Type (To_String (P (1).Name))
                       else Zig_Type (To_String (P (1).Name)))
             else "[]" & Zig_Type (To_String (R.Name)) & "Entry")
         else Zig_Type (To_String (R.Name)));
      --  parse_text: the whole text through the root rule.
      function Parse_Text_Src return String is
         V : HBNF_Template.Context := HBNF_Template.View;
      begin
         HBNF_Template.Put (V, "root_type", Root_T);
         HBNF_Template.Put (V, "switch_decl",
           (if HBNF_Grammar.Uses_Switch
            then "    var evl: std.ArrayList([2]usize) = .empty;" & LF & "    defer evl.deinit(alloc);" & LF else ""));
         HBNF_Template.Put (V, "switch_init", (if HBNF_Grammar.Uses_Switch then ", .evp = &evl" else ""));
         HBNF_Template.Put (V, "reset",
           (if Is_Hosted and then Hosted_Acts
            then "    bnf_warning_list = &.{};" & LF else "")
           & (if HBNF_Grammar.Uses_Frames and then HBNF_Grammar.Frame_Size (To_String (Rules (1).Name)) > 0
              then "    p.fs.appendNTimes(alloc, 0, " & Img (HBNF_Grammar.Frame_Size (To_String (Rules (1).Name)))
                   & ") catch return p.err_out(err, err_line, err_col);" & LF else ""));
         HBNF_Template.Put (V, "actions",
           (if not Is_Hosted and then Any_Text_Action (Rules) then
              "    var h_ = Hooks{ .text = p.text };" & LF
              & "    bnf_act_root(&out, &h_) catch {};" & LF
              & "    if (h_.nerr > 0) {" & LF
              & "        const n = @min(h_.msg_len, err.len - 1);" & LF
              & "        @memcpy(err[0..n], h_.msg[0..n]);" & LF
              & "        err[n] = 0;" & LF
              & "        err_line.* = h_.err_line;" & LF
              & "        err_col.* = 0;" & LF
              & "        return error.Invalid;" & LF
              & "    }" & LF
            elsif Is_Hosted and then Hosted_Acts then
              "    var h_ = Hooks{ .alloc = alloc };" & LF
              & "    bnf_act_root(&out, &h_) catch {" & LF
              & "        const n = @min(h_.msg.len, err.len - 1);" & LF
              & "        @memcpy(err[0..n], h_.msg[0..n]);" & LF
              & "        err[n] = 0;" & LF
              & "        err_line.* = 0;" & LF
              & "        err_col.* = 0;" & LF
              & "        return error.Invalid;" & LF
              & "    };" & LF
              & "    bnf_warning_list = h_.warnings.items;" & LF
            else ""));
        HBNF_Template.Put (V, "root_fn",
           Rule_Fn (Zig_Snake (To_String (R.Name))));
         --  The root skips whitespace around itself if its file does.
         HBNF_Template.Put (V, "lead_ws",
           (if R.Whitespace /= Null_Unbounded_String
              and then not (not R.Pattern.Is_Empty
                            and then HBNF_Grammar.Is_Blanks_Element (R, R.Pattern.First_Element))
            then "    p.skip_ws();" & LF else ""));
         HBNF_Template.Put (V, "trail_ws",
           (if R.Whitespace /= Null_Unbounded_String
            then "    p.skip_ws();" & LF else ""));
         return HBNF_Template.Render_File ((if HBNF_Grammar.Uses_Reread then "zig_parse_text_rr" else "zig_parse_text"), V);
      end Parse_Text_Src;

      Lexer  : constant String := Parse_Text_Src;
   begin
      if Epilogue ("Zig") = "" then
         return Lexer;
      else
         return Lexer & LF & Epilogue ("Zig");
      end if;
   end Emit_Lexer;

end HBNF_Zig;
