pragma Ada_2022;

with Ada.Containers.Vectors;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with HBNF_IR;
with HBNF_Template;
with HBNF_Shape;
with HBNF_Compilable;
with HBNF_Lookahead;

package body HBNF_Ada is

   use Ada.Strings.Unbounded;
   use HBNF_Grammar;
   use HBNF_Compilable;
   use HBNF_Shape;

   subtype U is Unbounded_String;

   LF : constant Character := ASCII.LF;


   --  The Ada type for a built-in core rule, or "" if not a core scalar.
   function Scalar_Ada_Type (Name : String) return String is
   begin
      if Name = "str" or else Name = "atom" or else Name = "word" then
         return "Unbounded_String";
      elsif Name = "int" then
         return "Long_Long_Integer";
      elsif Name = "bool" or else Name = "flag" then
         return "Boolean";
      elsif Name'Length >= 2 then
         declare
            P : constant Character := Name (Name'First);
            R : constant String := Name (Name'First + 1 .. Name'Last);
         begin
            if (P = 'u' or else P = 'i')
              and then (for all C of R => C in '0' .. '9')
            then
               return (if P = 'u' then "Unsigned_" else "Integer_") & R;
            end if;
         end;
      end if;
      return "";
   end Scalar_Ada_Type;

   --  A valid Ada identifier from a schema name: capitalize the first letter
   --  (which also clears every lowercase reserved word) and turn '-' into '_'.
   function Ada_Ident (S : String) return String is
      Buf   : U;
      First : Boolean := True;
   begin
      for C of HBNF_Grammar.Prefixed (S) loop
         if C in '-' | '_' then
            --  `--` (a rule of a scope, `x--rule`) is one `_`, and so is a run of `-` and `_` (the instance of `t("--")`):
            --  Ada has no `__`.
            if Length (Buf) = 0 or else Ada.Strings.Unbounded.Element (Buf, Length (Buf)) /= '_' then
               Append (Buf, '_');
            end if;
         elsif First and then C in 'a' .. 'z' then
            Append (Buf, Character'Val (Character'Pos (C) - 32));
         else
            Append (Buf, C);
         end if;
         First := False;
      end loop;
      --  no `_` at the end either (`_Type` follows some names) or at the start
      if Length (Buf) > 0 and then Ada.Strings.Unbounded.Element (Buf, Length (Buf)) = '_' then
         Append (Buf, 'U');
      end if;
      if Length (Buf) > 0 and then Ada.Strings.Unbounded.Element (Buf, 1) = '_' then
         Insert (Buf, 1, "U");
      end if;
      return To_String (Buf);
   end Ada_Ident;

   function Type_Key (S : String) return String is (Ada_Ident (S));

   --  A record component name: Ada_Ident, with the dialect prefix if the bare
   --  identifier is an Ada reserved word (e.g. the rule `entry`).
   function Ada_Field (S : String) return String is
      N : constant String := Ada_Ident (S);
      Reserved : constant Boolean :=
        N = "Abort" or else N = "Abs" or else N = "Abstract"
        or else N = "Accept" or else N = "Access" or else N = "Aliased"
        or else N = "All" or else N = "And" or else N = "Array"
        or else N = "At" or else N = "Begin" or else N = "Body"
        or else N = "Case" or else N = "Constant" or else N = "Declare"
        or else N = "Delay" or else N = "Delta" or else N = "Digits"
        or else N = "Do" or else N = "Else" or else N = "Elsif"
        or else N = "End" or else N = "Entry" or else N = "Exception"
        or else N = "Exit" or else N = "For" or else N = "Function"
        or else N = "Generic" or else N = "Goto" or else N = "If"
        or else N = "In" or else N = "Interface" or else N = "Is"
        or else N = "Limited" or else N = "Loop" or else N = "Mod"
        or else N = "New" or else N = "Not" or else N = "Null"
        or else N = "Of" or else N = "Or" or else N = "Others"
        or else N = "Out" or else N = "Overriding" or else N = "Package"
        or else N = "Pragma" or else N = "Private" or else N = "Procedure"
        or else N = "Protected" or else N = "Raise" or else N = "Range"
        or else N = "Record" or else N = "Rem" or else N = "Renames"
        or else N = "Requeue" or else N = "Return" or else N = "Reverse"
        or else N = "Select" or else N = "Separate" or else N = "Some"
        or else N = "Subtype" or else N = "Synchronized"
        or else N = "Tagged" or else N = "Task" or else N = "Terminate"
        or else N = "Then" or else N = "Type" or else N = "Until"
        or else N = "Use" or else N = "When" or else N = "While"
        or else N = "With" or else N = "Xor";
   begin
      if Reserved then
         return HBNF_Grammar.Dialect_Prefix & N;     --  `entry` is `hyper_entry`
      end if;
      return N;
   end Ada_Field;

   --  Escape a literal for an Ada string literal: Ada doubles its quote
   --  delimiter, and every other byte is left alone (backslash is an ordinary
   --  character in Ada, and a control byte — which cannot appear in an Ada
   --  literal — does not occur in any current grammar).
   function Ada_Escape (S : String) return String is
      Buf : U;
   begin
      for C of S loop
         if Character'Pos (C) < 32 or else Character'Pos (C) = 127 then
            --  Ada has no escape inside a string: a control character (a newline in "\n") is joined on, as a character of that code
            Append (Buf, """ & Character'Val (" & Ada.Strings.Fixed.Trim (Natural'Image (Character'Pos (C)), Ada.Strings.Both) & ") & """);
         else
            Append (Buf, C);
            if C = '"' then
               --  Ada doubles the quote delimiter; append it once more.
               Append (Buf, C);
            end if;
         end if;
      end loop;
      return To_String (Buf);
   end Ada_Escape;

   --  Unique enumerator names for a literal list.  Each literal is mapped
   --  through Ada_Ident and then any non-alphanumeric folded to '_', so
   --  "tlsv1.0" -> "Tlsv1_0".  A name that is empty, all '_', or begins with
   --  a digit (pure punctuation like "*" or "!=") becomes `Op_<pos>`; and
   --  collisions — Ada identifiers are case-insensitive, so "dot"/"DoT" clash
   --  — are deduped with _2, _3, ...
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

      --  no two underscores in a row, none at either end
      function Collapse (S : String) return String is
         Buf : U;
      begin
         for C of S loop
            if C /= '_' or else (Length (Buf) > 0 and then Ada.Strings.Unbounded.Element (Buf, Length (Buf)) /= '_') then
               Append (Buf, C);
            end if;
         end loop;
         if Length (Buf) > 0 and then Ada.Strings.Unbounded.Element (Buf, Length (Buf)) = '_' then
            Delete (Buf, Length (Buf), Length (Buf));
         end if;
         return To_String (Buf);
      end Collapse;

      function Up (S : String) return String is
         Buf : U;
      begin
         for C of S loop
            if C in 'a' .. 'z' then
               Append (Buf, Character'Val (Character'Pos (C) - 32));
            else
               Append (Buf, C);
            end if;
         end loop;
         return To_String (Buf);
      end Up;

      function Used (S : String) return Boolean is
      begin
         for X of Names loop
            if Up (To_String (X)) = Up (S) then
               return True;
            end if;
         end loop;
         return False;
      end Used;
   begin
      for I in 1 .. Natural (Lits.Length) loop
         declare
            Lit  : constant String := To_String (Lits (I));
            Raw  : constant String := Fold (Ada_Ident (Lit));
            --  an Ada identifier has no two underscores in a row and does not end with one: `"a--b"` is `A_b`; a literal
            --  of punctuation alone (`"-="`, which Ada_Ident turns into `U_`) is an `Op_<pos>`
            Base : constant String := Collapse (Raw);
            Alnum : constant Boolean :=
              (for some C of Lit => C in 'a' .. 'z' or else C in 'A' .. 'Z' or else C in '0' .. '9');
            N    : U;
         begin
            if Base = "" or else not Alnum or else (for all C of Base => C = '_')
              or else Base (Base'First) in '0' .. '9'
            then
               N := To_Unbounded_String ("Op_" & Img (I));
            elsif Up (Base) = "TYPE" then
               --  `<Rule>_Type` is the type: a literal `"type"` would be a value of the same name (CONTEXTS section 26, item 9)
               N := To_Unbounded_String (Base & "_Value");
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

   --  =====================================================================
   --  Rule classification, and the by-value graph the one cycle detector in
   --  HBNF_Compilable runs on.
   --
   --  These live at package level, parameterised by Rules, because Emit (the
   --  type package) and Emit_Parser (the child parser package) are separate
   --  functions with separate local state, and both need the same answers --
   --  Emit for the record, alias and access declarations, Emit_Parser for the
   --  commit point and the free walk.  This is not a unification of the four
   --  backends' analyzers, which is a separate job; it only stops Ada keeping
   --  two copies of its own classification.

   function Find (Rules : Rule_Vectors.Vector; Name : String)
     return Natural
   is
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
   --  `->>` (the tree rewrite): the tags a rewriting alternative reads, as the sequence that declared them
   --  numbers them (a tag bound inside a group is read by the template at the end of the alternative), and
   --  how many rewrites were emitted (a rule whose shape this backend does not generate is refused).
   Ovr_Tag      : array (1 .. 32) of Unbounded_String;
   Ovr_Sid      : array (1 .. 32) of Unbounded_String;
   Ovr_N        : Natural := 0;
   Tree_Emitted : Natural := 0;
   Yield_Emitted : Natural := 0;   --  the same count for `->`
   Hosted_Types : U;
   Hosted_Spec  : U;
   Hosted_Withs : U;
   Hosted_Code  : U;
   Hosted_Walks : U;                --  " rule=Walk_Proc", for each bit rule that has one
   Hosted_Acts  : Boolean := False; --  some %action to run after the text is read
   Is_Hosted    : Boolean := False;

   procedure Set_Hosted (Types, Spec, Withs, Code : String; Walks : String := "") is
   begin
      Hosted_Walks := To_Unbounded_String (" " & Walks & " ");
      Hosted_Acts  := Walks /= "";
      Hosted_Types := To_Unbounded_String (Types);
      Hosted_Spec  := To_Unbounded_String (Spec);
      Hosted_Withs := To_Unbounded_String (Withs);
      Hosted_Code  := To_Unbounded_String (Code);
      Is_Hosted := True;
   end Set_Hosted;

   function Ident (Rule : String) return String is (Ada_Ident (Rule));
   function Type_Name (Rule : String) return String is
     (Ada_Ident (Rule) & "_Type");
   function Parse_Fn (Rule : String) return String is
     ("Parse_" & Ada_Ident (Rule));
   function Scan_Fn (Rule : String) return String is
     ("Scan_" & Ada_Ident (Rule));

   --  The call of the scanner of a token rule, as a phrase rule makes it: the host's, or the one of a grammar the parser switches to
   --  that replaces it while that grammar is in force (`(if P.G = 1 then Scan_X_N (A) else Scan_N (A))`).  Args are the arguments.
   function Scan_Call (Rules : HBNF_Grammar.Rule_Vectors.Vector; Rule, Args : String) return String is
      Res : Unbounded_String := To_Unbounded_String (Scan_Fn (Rule) & " (" & Args & ")");
   begin
      if HBNF_Grammar.Uses_Switch and then HBNF_Grammar.Grammar_Of (Rule) = 0 then
         for K in 1 .. HBNF_Grammar.Switch_Count loop
            if HBNF_Grammar.Is_Switch_Target (K) then
               declare
                  Full : constant String := HBNF_Grammar.Switch_Prefix (K) & "--" & Rule;
               begin
                  if HBNF_Grammar.Is_Token_Override (Rules, Full) then
                     Res := To_Unbounded_String
                       ("(if P.G = " & Img (K) & " then " & Scan_Fn (Full) & " (" & Args & ") else " & To_String (Res) & ")");
                  end if;
               end;
            end if;
         end loop;
      end if;
      return To_String (Res);
   end Scan_Call;

   function Guard_Slot (K : Natural) return String is
     ("Frames.Element (Fb +" & Natural'Image (K) & ")");

   --  A number expression of a rule with a frame (`k + 1`) as Ada: the names are
   --  slots of the frame, which is the top of Frames from Fb.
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
               Append (R, "Frames.Element (Fb +"
                 & Natural'Image (Natural'Max (0, HBNF_Grammar.Slot_Of (Owner, Text (I .. J - 1))))
                 & ")");
               I := J;
            end;
         else
            Append (R, Text (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (R);
   end Frame_Expr;

   --  The Ada call that parses a reference to a rule: the rule's function, or
   --  for a rule with parameters that are numbers its Call_ function, which
   --  makes the frame from the arguments, worked out in the frame the reference
   --  stands in.
   function Rule_Call (Owner, Nm, Text : String) return String is
      Callee : constant HBNF_Grammar.Frame_Info := HBNF_Grammar.Frame_Of (Nm);
      Args   : Unbounded_String;
      Start  : Natural := Text'First;
      Depth  : Natural := 0;
   begin
      if Length (Callee.Slots) = 0 or else Callee.Shares then
         return "Parse_" & Ada_Ident (Nm) & " (P)";
      end if;
      for I in Text'Range loop
         if Text (I) = '(' then
            Depth := Depth + 1;
         elsif Text (I) = ')' then
            Depth := Depth - 1;
         elsif Text (I) = ',' and then Depth = 0 then
            Append (Args, ", " & Frame_Expr (Owner, Text (Start .. I - 1)));
            Start := I + 1;
         end if;
      end loop;
      if Text'Length > 0 then
         Append (Args, ", " & Frame_Expr (Owner, Text (Start .. Text'Last)));
      end if;
      return "Call_" & Ada_Ident (Nm) & " (P" & To_String (Args) & ")";
   end Rule_Call;

   function Rule_Call (Owner : String; E : Element_Access) return String is
     (Rule_Call (Owner, To_String (E.Name), To_String (E.Args)));

   --  The same for a reference that is the name of a rule Nm, written as the
   --  element E (a name, or the group a list repeats).
   function Rule_Call (Owner, Nm : String; E : Element_Access) return String is
     (Rule_Call
        (Owner, Nm,
         (if E.Kind = Name then To_String (E.Args)
          elsif E.Kind = Group and then Natural (E.Items.Length) = 1
            and then E.Items (1).Kind = Name
          then To_String (E.Items (1).Args)
          else "")));

   --  The Ada type a rule reference denotes: a core scalar inlines; any
   --  other reference resolves to the referenced rule's own type name.
   function Ada_Type_Of (Rules : Rule_Vectors.Vector; Ref : String)
     return String is
      S : constant String := Scalar_Ada_Type (Ref);
   begin
      if S /= "" then
         return S;
      end if;
      if Find (Rules, Ref) = 0 and then not HBNF_Grammar.Is_Wire_Rule (Ref) then
         raise Parse_Error with "undefined rule: " & HBNF_Grammar.Spelled (Ref)
           & (if HBNF_Grammar.Spelled (Ref) /= Ref then ", which no `::=` defines" else "");
      end if;
      return Ada_Ident (Ref) & "_Type";
   end Ada_Type_Of;

   --  The underlying scalar Ada type a rule name resolves to, chasing
   --  single-name aliases and scanner actions to their target (so `str | word` and
   --  `ipv4 | ipv6` both collapse to `Unbounded_String`).  "" if not scalar.
   function Resolve_Type
     (Rules : Rule_Vectors.Vector; N : String; Depth : Natural := 0)
      return String
   is
      C : constant String := Scalar_Ada_Type (N);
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
               return "Unbounded_String";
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
   --  the same scalar Ada type, that type (a scalar union); else "".
   function Scalar_Union_Type
     (Rules : Rule_Vectors.Vector; Els : Element_Vectors.Vector)
      return String
   is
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

   --  The Ada type of the value a rule makes: the one it declares (`name :: Integer = ...`), or `Character` for a rule that only
   --  holds an `%emit`; empty for a rule that builds a tree.
   function Emit_Value_Type (R : Rule) return String is
      T : constant String := HBNF_Grammar.Value_Type (To_String (R.Name));
   begin
      if T /= "" then
         return T;
      elsif Holds_Emit (R.Pattern) then
         return "Character";
      end if;
      return "";
   end Emit_Value_Type;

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
                       Inline_Type => To_Unbounded_String (Ada_Type_Of (Rules, HBNF_IR.Text (Ty, 1))));
            else
               return (Kind        => Scalar,
                       Inline_Type => To_Unbounded_String ("Unbounded_String"));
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
                  --  A group of a single rule reference (`*( entry )`) is
                  --  a list of that rule's type, not an anonymous struct.
                  if Natural (E.Items.Length) = 1
                    and then E.Items (1).Kind = Name
                  then
                     return (Kind        => List,
                             Elem_Name    => E.Items (1).Name,
                             Elem_Members => Member_Vectors.Empty_Vector);
                  else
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
                  end if;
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

   function Is_Record (Info : Rule_Info) return Boolean is
     (Info.Kind = Struct);


   --  The Rust/Zig/Ada type a value of rule N is written as: a core scalar, a token, a
   --  rule that is one name (chased), or a choice of names that all come to the same type;
   --  "" if it is none of these.
   function Value_Type
     (Rules : Rule_Vectors.Vector; N : String; Depth : Natural := 0) return String
   is
      C : constant String := Scalar_Ada_Type (N);
   begin
      if C /= "" then
         return C;
      elsif Is_Char_Rule (Rules, N) then
         return "Unbounded_String";
      elsif Depth > 8 then
         return "";
      end if;
      declare
         J : constant Natural := Find (Rules, N);
      begin
         if J = 0 then
            return "";
         elsif Rules (J).Jet_Code /= Null_Unbounded_String then
            return "Unbounded_String";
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
   --  (`Alt_No`, from 1): a record whose pattern has a top-level alternation,
   --  and a list entry that is a group with one.  The writer needs it; the C
   --  tree has the same.
   --  With --spans a record and a list entry say where they are in the text
   --  (`Span_Start`, `Span_End`: byte offsets from 0; the blanks before a node
   --  are not in it).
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

   --  The rule an alias chain ends at: Over_Leaf is then "the target is a
   --  record or a list".  A chosen back edge always resolves to a record
   --  (a list rule contributes no outgoing edges, so it cannot be on a
   --  cycle), which is what lets the callers use its declared access type.
   function Leaf_Target (Rules : Rule_Vectors.Vector; Idx : Natural)
     return Natural
   is
      J : Natural := Idx;
   begin
      for K in 1 .. 20 loop
         declare
            P : constant Element_Vectors.Vector := Rules (J).Pattern;
         begin
            if Analyze (Rules, J).Kind = Scalar
              and then Natural (P.Length) = 1
              and then P (1).Kind = Name
              and then Scalar_Ada_Type (To_String (P (1).Name)) = ""
            then
               declare
                  Nx : constant Natural := Find (Rules, To_String (P (1).Name));
               begin
                  exit when Nx = 0;
                  J := Nx;
               end;
            else
               exit;
            end if;
         end;
      end loop;
      return J;
   end Leaf_Target;

   --  True when a scalar rule is an alias (directly or through further
   --  aliases) to a record or list (`src = host`, `a = b` with `b = host`):
   --  its subtype must follow the target's full type, so it is emitted in
   --  the record+alias phase rather than among the leaves.
   function Over_Leaf (Rules : Rule_Vectors.Vector; Idx : Natural)
     return Boolean
   is (Analyze (Rules, Leaf_Target (Rules, Idx)).Kind in Struct | List);

   --  True when (Owner, Member) is the field the detector chose to hold
   --  indirectly.  A member name is unique within its record, so the pair
   --  names the edge.
   function Is_Back (Backs : Edge_Vectors.Vector;
                     Owner : Natural; Member : String) return Boolean is
   begin
      for E of Backs loop
         if E.Owner = Owner and then To_String (E.Member) = Member then
            return True;
         end if;
      end loop;
      return False;
   end Is_Back;

   --  The rule a reference resolves to through its alias chain: for a member
   --  naming `expr` with `expr = prim`, that is `prim`.  A chosen back edge
   --  always resolves to a record, because a list rule contributes no
   --  outgoing edges and so cannot lie on a cycle.
   function Leaf_Record (Rules : Rule_Vectors.Vector; Ref : String)
     return Natural
   is (Leaf_Target (Rules, Find (Rules, Ref)));

   --  The record a name stands for when it is an alias of a record, not a
   --  record itself (`x = item`); 0 otherwise.  Held in a vector or in a list
   --  entry, which are declared before any record body, it is the record's
   --  access type, as a record member is.
   function Alias_Record (Rules : Rule_Vectors.Vector; Ref : String)
     return Natural is
      J : constant Natural := Find (Rules, Ref);
   begin
      if J = 0 or else Scalar_Ada_Type (Ref) /= ""
        or else Analyze (Rules, J).Kind /= Scalar
        or else not Over_Leaf (Rules, J)
      then
         return 0;
      end if;
      declare
         L : constant Natural := Leaf_Record (Rules, Ref);
      begin
         return (if L /= 0 and then Is_Record (Analyze (Rules, L)) then L else 0);
      end;
   end Alias_Record;

   --  The rules a record or deferred alias must follow in the combined
   --  record+alias emission: a record follows the deferred aliases its
   --  by-value members name, and a deferred alias (`src = host`) follows
   --  its target when that target is in the same phase (a record or a
   --  further alias); a list target was already emitted with the vectors.
   --  A back edge is left out: it is about to become an access type, so it
   --  no longer orders anything (and would otherwise stall the sort).
   function Type_Deps
     (Rules : Rule_Vectors.Vector; Backs : Edge_Vectors.Vector; Idx : Natural)
      return Natural_Vectors.Vector
   is
      Info : constant Rule_Info := Analyze (Rules, Idx);
      D    : Natural_Vectors.Vector;
   begin
      if Info.Kind = Struct then
         for M of Info.Members loop
            if not M.Is_List
              and then not Is_Back (Backs, Idx, To_String (M.Name))
            then
               declare
                  J : constant Natural := Find (Rules, To_String (M.Name));
               begin
                  if J > 0 and then Over_Leaf (Rules, J) then
                     D.Append (J);
                  end if;
               end;
            end if;
         end loop;
      elsif Info.Kind = Scalar and then Over_Leaf (Rules, Idx) then
         declare
            P : constant Element_Vectors.Vector := Rules (Idx).Pattern;
            J : constant Natural := Find (Rules, To_String (P (1).Name));
         begin
            if J > 0
              and then (Is_Record (Analyze (Rules, J))
                        or else (Analyze (Rules, J).Kind = Scalar
                                 and then Over_Leaf (Rules, J)))
            then
               D.Append (J);
            end if;
         end;
      end if;
      return D;
   end Type_Deps;

   --  The fields Ada must hold indirectly, one per cycle in the by-value
   --  graph, chosen by the one detector in HBNF_Compilable.  A record already
   --  refers to another record through an access type, so the edges that
   --  embed by value are the ones that reach a record through an alias
   --  (`Over_Leaf`): a member naming a scalar alias over a record, and an
   --  alias naming one.  A list member is a vector, which is indirect, so it
   --  imposes no order.  This is `Type_Deps` in edge form, so the detector
   --  refuses exactly the schemas the sort used to stall on.
   function Back_Edges_Ada (Rules : Rule_Vectors.Vector)
     return Edge_Vectors.Vector
   is
      E : Edge_Vectors.Vector;
   begin
      for I in 1 .. Natural (Rules.Length) loop
         declare
            Info : constant Rule_Info := Analyze (Rules, I);
         begin
            case Info.Kind is
               when Struct =>
                  for M of Info.Members loop
                     if not M.Is_List then
                        declare
                           J : constant Natural := Find (Rules, To_String (M.Name));
                        begin
                           if J > 0 and then Over_Leaf (Rules, J) then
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
                  if Over_Leaf (Rules, I) then
                     declare
                        P : constant Element_Vectors.Vector :=
                          Rules (I).Pattern;
                        J : constant Natural := Find (Rules, To_String (P (1).Name));
                     begin
                        if J > 0
                          and then (Is_Record (Analyze (Rules, J))
                                    or else (Analyze (Rules, J).Kind = Scalar
                                             and then Over_Leaf (Rules, J)))
                        then
                           E.Append
                             (HBNF_Compilable.By_Value_Edge'
                                (Owner => I,
                                 Member => Null_Unbounded_String,
                                 Target => J));
                        end if;
                     end;
                  end if;
               when others =>
                  null;
            end case;
         end;
      end loop;
      return Back_Edges (Natural (Rules.Length), E);
   end Back_Edges_Ada;

   --  Whether a text rule has an `%action { }`; the records then carry where they began (`Span_Start`), so that the action says the line.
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

   --  Interfaces has integers of 8, 16, 32 and 64 bits: another width that the grammar reads is a subrange of the next of them, under the
   --  name the rest of the code expects, so 'Value refuses what does not fit.
   function Odd_Width_Subtypes (Rules : Rule_Vectors.Vector) return String is
      Used : array (Boolean, 1 .. 64) of Boolean := [others => [others => False]];

      procedure Walk (Els : Element_Vectors.Vector) is
      begin
         for E of Els loop
            if E.Kind = Name then
               declare
                  N    : constant String := To_String (E.Name);
                  Bits : constant Natural := HBNF_Grammar.Int_Bits (N);
               begin
                  if Bits > 0 and then Bits /= HBNF_Grammar.Std_Width (Bits) then
                     Used (N (N'First) = 'u', Bits) := True;
                  end if;
               end;
            elsif E.Kind = Group then
               Walk (E.Items);
            end if;
         end loop;
      end Walk;

      Res : Unbounded_String;
   begin
      for R of Rules loop
         Walk (R.Pattern);
      end loop;
      for Unsigned in Boolean loop
         for Bits in 1 .. 64 loop
            if Used (Unsigned, Bits) then
               declare
                  function Num (V : Long_Long_Long_Integer) return String is
                     I : constant String := V'Image;
                  begin
                     return (if V < 0 then I else I (I'First + 1 .. I'Last));
                  end Num;
                  B : constant String := Num (Long_Long_Long_Integer (Bits));
                  W : constant String := Num (Long_Long_Long_Integer (HBNF_Grammar.Std_Width (Bits)));
               begin
                  Append (Res, "   subtype " & (if Unsigned then "Unsigned_" else "Integer_") & B & " is Interfaces."
                    & (if Unsigned then "Unsigned_" else "Integer_") & W & " range "
                    & (if Unsigned then "0 .. " & Num (2 ** Bits - 1)
                       else Num (-(2 ** (Bits - 1))) & " .. " & Num (2 ** (Bits - 1) - 1))
                    & ";" & LF);
               end;
            end if;
         end loop;
      end loop;
      return (if Length (Res) = 0 then "" else To_String (Res) & LF);
   end Odd_Width_Subtypes;

   function Emit (Rules : Rule_Vectors.Vector; Package_Name : String)
     return String
   is

      Spans_Forced : constant Boolean := Force_Spans (Rules);
      pragma Unreferenced (Spans_Forced);

      N : constant Natural := Natural (Rules.Length);

      --  The fields to hold indirectly, one per by-value cycle.  Unlike C
      --  this can be a constant elaborated here: Over_Leaf's alias chase is
      --  bounded, so there is no unbounded search to run away with.
      Backs : constant Edge_Vectors.Vector := Back_Edges_Ada (Rules);

      --  Append Text as an Ada comment block, one "-- " per line (a leading
      --  comment may span several schema lines).
      procedure Append_Comment (B : in out U; Text : String) is
         Line_Start : Natural := Text'First;
      begin
         if Text'Length = 0 then
            return;
         end if;
         for K in Text'Range loop
            if Text (K) = ASCII.LF then
               Append (B, "   -- " & Text (Line_Start .. K - 1) & LF);
               Line_Start := K + 1;
            end if;
         end loop;
         Append (B, "   -- " & Text (Line_Start .. Text'Last));
      end Append_Comment;

      Infos : Info_Vectors.Vector;

      --  The vector element type for a list of Ref, or the type of a record's
      --  member: an access to the record (so recursion can be broken), or the
      --  scalar inlined by value.
      function Elem_Type (Owner : Natural; Ref : String; Held : Boolean := False)
        return String is
         S : constant String := Scalar_Ada_Type (Ref);
         J : constant Natural := Find (Rules, Ref);
      begin
         if S /= "" then
            return S;                           -- a core scalar
         elsif J > 0 and then Is_Record (Infos (J)) then
            return Ada_Ident (Ref) & "_Access"; -- a record: access breaks it
         elsif Held and then Alias_Record (Rules, Ref) /= 0 then
            --  An alias of a record (`x = item`) in a list entry is held as
            --  the record is held: through its access type, which is declared
            --  before any body, where the alias's subtype is not yet.
            return Ada_Ident
              (To_String (Rules (Leaf_Record (Rules, Ref)).Name)) & "_Access";
         elsif Is_Back (Backs, Owner, Ref) then
            --  The field chosen to break a cycle, naming an alias over a
            --  record: the alias's subtype would embed that record by value,
            --  which is the cycle.  Point at the resolved record instead; its
            --  access type is declared with the other records, before any
            --  record body, so this can be referenced where the body is.
            return Ada_Ident
              (To_String (Rules (Leaf_Record (Rules, Ref)).Name)) & "_Access";
         elsif J > 0 and then Infos (J).Kind = Scalar
           and then Leaf_Target (Rules, J) /= 0
           and then Leaf_Target (Rules, J) /= J
           and then Infos (Leaf_Target (Rules, J)).Kind = List
         then
            --  An alias of a list (`cmd-word = WORD`, a repetition): its subtype is declared
            --  after the entries that hold it, so name the list's own type
            return Ada_Ident (To_String (Rules (Leaf_Target (Rules, J)).Name)) & "_Type";
         else
            return Ada_Type_Of (Rules, Ref);    -- a scalar/enum/list rule
         end if;
      end Elem_Type;

      --  The vector package behind a reference whose rule is a list (through
      --  any aliases), or "" when it is not one.  A vector of vectors needs
      --  the element vector's `=` in scope at the instantiation, and that `=`
      --  is declared in the element's own vector package.
      function Vector_Pkg (Ref : String) return String is
         J : constant Natural := Find (Rules, Ref);
      begin
         if J = 0 or else Scalar_Ada_Type (Ref) /= "" then
            return "";
         end if;
         declare
            L : constant Natural := Leaf_Target (Rules, J);
         begin
            if Infos (L).Kind = List then
               return Ada_Ident (To_String (Rules (L).Name)) & "_Vectors";
            end if;
         end;
         return "";
      end Vector_Pkg;

      --  A vector package instantiation.  Elem_Pkg is the vector package of
      --  the element when the element is itself a vector.
      function Emit_Vector
        (Name, Elem : String; Elem_Pkg : String := "") return String is
         B : U;
      begin
         --  Before the instantiation, which is where the `=` is needed.
         if Elem_Pkg /= "" then
            Append (B, "   use type " & Elem_Pkg & ".Vector;");
            Append (B, LF);
         end if;
         Append (B, "   package " & Name & " is new Ada.Containers.Vectors");
         Append (B, LF);
         Append (B, "     (Positive, " & Elem & ");");
         Append (B, LF);
         return To_String (B);
      end Emit_Vector;

      --  A record component of type T, with the value it has when the parse sets nothing there (an alternative not taken): Ada
      --  leaves a number, a boolean or an enum undefined, where the other backends give zero.
      function Defaulted (T : String) return String is
         function Zero (Name : String) return String is
           (if Name in "Long_Long_Integer" | "Natural"
              or else Ada.Strings.Fixed.Index (Name, "Unsigned_") = Name'First
              or else Ada.Strings.Fixed.Index (Name, "Integer_") = Name'First
            then " := 0" elsif Name = "Boolean" then " := False" else "");
      begin
         --  A rule's own type goes by its kind: a rule called `integer` is not the built-in Integer_32.
         for J in 1 .. Natural (Rules.Length) loop
            if Ada_Ident (To_String (Rules (J).Name)) & "_Type" = T then
               if Analyze (Rules, J).Kind = Enum then
                  return T & " := " & T & "'First";
               elsif Analyze (Rules, J).Kind = Scalar then
                  return T & Zero (Resolve_Type (Rules, To_String (Rules (J).Name)));
               end if;
               return T;
            end if;
         end loop;
         return T & Zero (T);
      end Defaulted;

      --  A scalar, enum or record declaration, carrying the rule's comments.
      function Emit_Rule (Idx : Natural; Info : Rule_Info) return String is
         R    : constant Rule := Rules (Idx);
         Base : constant String := Ada_Ident (To_String (R.Name));
         TN   : constant String := Base & "_Type";
         Buf  : U;
      begin
         if R.Leading_Comment /= Null_Unbounded_String then
            Append_Comment (Buf, To_String (R.Leading_Comment));
            Append (Buf, LF);
         end if;

         if Emit_Value_Type (R) /= "" then
            --  a rule that makes a value (`name :: Type = ...`, or holds an `%emit`): no tree node, the type of the value
            return To_String (Buf) & "   subtype " & TN & " is " & Emit_Value_Type (R) & ";" & LF;
         end if;

         case Info.Kind is
            when Scalar =>
               declare
                  V : HBNF_Template.Context := HBNF_Template.View;
               begin
                  HBNF_Template.Put (V, "name", TN);
                  HBNF_Template.Put (V, "type", To_String (Info.Inline_Type));
                  Append (Buf, HBNF_Template.Render_File ("ada_scalar", V));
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
                       (Row, "ident",
                        HBNF_Template.New_Scalar
                          (Base & "_" & To_String (Names (I))));
                     HBNF_Template.Insert
                       (Row, "value",
                        HBNF_Template.New_Scalar
                          (Ada.Strings.Fixed.Trim
                             (Integer'Image (Vals (I)), Ada.Strings.Left)));
                     --  Mustache has no join, so the separator is a flag on
                     --  every row but the first: `{{#sep}}, {{/sep}}`.
                     if J > 1 then
                        HBNF_Template.Insert (Row, "sep", HBNF_Template.New_Scalar ("1"));
                     end if;
                     HBNF_Template.Append (Items, Row);
                     end;
                  end loop;
                  HBNF_Template.Put (V, "name", TN);
                  HBNF_Template.Put (V, "items", Items);
                  if Enum_Sparse (Vals, Ord) then
                     HBNF_Template.Put (V, "rep", HBNF_Template.New_Scalar ("1"));
                  end if;
                  Append (Buf, HBNF_Template.Render_File ("ada_enum", V));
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
                        HBNF_Template.New_Scalar (Ada_Field (To_String (M.Name))));
                     HBNF_Template.Insert
                       (Row, "type",
                        HBNF_Template.New_Scalar
                          (if M.Is_List
                           then Base & "_" & Ada_Ident (To_String (M.Name))
                                & "_Vectors.Vector"
                           else Defaulted (Elem_Type (Idx, To_String (M.Name)))));
                     HBNF_Template.Append (Items, Row);
                  end loop;
                  if Struct_Alt (R, Info) then
                     Row := HBNF_Template.New_Map;
                     HBNF_Template.Insert (Row, "field", HBNF_Template.New_Scalar ("Alt_No"));
                     HBNF_Template.Insert (Row, "type", HBNF_Template.New_Scalar ("Natural"));
                     HBNF_Template.Append (Items, Row);
                  end if;
                  if Has_Span (Info) then
                     for F in 1 .. 2 loop
                        Row := HBNF_Template.New_Map;
                        HBNF_Template.Insert (Row, "field", HBNF_Template.New_Scalar (if F = 1 then "Span_Start" else "Span_End"));
                        HBNF_Template.Insert (Row, "type", HBNF_Template.New_Scalar ("Natural"));
                        HBNF_Template.Append (Items, Row);
                     end loop;
                  end if;
                  HBNF_Template.Put (V, "name", TN);
                  HBNF_Template.Put (V, "items", Items);
                  Append (Buf, HBNF_Template.Render_File ("ada_struct", V));
               end;
               Append (Buf, LF);
            when List =>
               null;  --  handled by Emit_List
         end case;

         if R.Trailing_Comment /= Null_Unbounded_String then
            Append (Buf, " -- " & To_String (R.Trailing_Comment));
            Append (Buf, LF);
         end if;
         return To_String (Buf);
      end Emit_Rule;

      --  A top-level list rule: the vector package plus a subtype, carrying
      --  the rule's comments.  A group element becomes a named record first.
      function Emit_List (Idx : Natural; Info : Rule_Info) return String is
         R    : constant Rule := Rules (Idx);
         Base : constant String := Ada_Ident (To_String (R.Name));
         TN   : constant String := Base & "_Type";
         Buf  : U;
      begin
         if R.Leading_Comment /= Null_Unbounded_String then
            Append_Comment (Buf, To_String (R.Leading_Comment));
            Append (Buf, LF);
         end if;

         if Info.Elem_Members.Is_Empty then
            if Info.Elem_Name = Null_Unbounded_String then
               --  A repeated literal: degenerate, treat as a string list.
               Append (Buf, Emit_Vector (Base & "_Vectors",
                                         "Unbounded_String"));
            else
               Append (Buf, Emit_Vector
                 (Base & "_Vectors", Elem_Type (Idx, To_String (Info.Elem_Name), True),
                  Vector_Pkg (To_String (Info.Elem_Name))));
            end if;
         else
            --  A group element: emit a named entry record (value members).
            declare
               Items : constant HBNF_Template.Value_Access := HBNF_Template.New_List;
               Row   : HBNF_Template.Value_Access;
               V     : HBNF_Template.Context := HBNF_Template.View;
            begin
               for M of Info.Elem_Members loop
                  Row := HBNF_Template.New_Map;
                  HBNF_Template.Insert
                    (Row, "field",
                     HBNF_Template.New_Scalar (Ada_Field (To_String (M.Name))));
                  HBNF_Template.Insert
                    (Row, "type",
                     HBNF_Template.New_Scalar (Defaulted (Elem_Type (Idx, To_String (M.Name), True))));
                  HBNF_Template.Append (Items, Row);
               end loop;
               if Entry_Alt (R, Info) then
                  Row := HBNF_Template.New_Map;
                  HBNF_Template.Insert (Row, "field", HBNF_Template.New_Scalar ("Alt_No"));
                  HBNF_Template.Insert (Row, "type", HBNF_Template.New_Scalar ("Natural"));
                  HBNF_Template.Append (Items, Row);
               end if;
               if Has_Span (Info) then
                  for F in 1 .. 2 loop
                     Row := HBNF_Template.New_Map;
                     HBNF_Template.Insert (Row, "field", HBNF_Template.New_Scalar (if F = 1 then "Span_Start" else "Span_End"));
                     HBNF_Template.Insert (Row, "type", HBNF_Template.New_Scalar ("Natural"));
                     HBNF_Template.Append (Items, Row);
                  end loop;
               end if;
               HBNF_Template.Put (V, "name", Base & "_Entry");
               HBNF_Template.Put (V, "items", Items);
               Append (Buf, HBNF_Template.Render_File ("ada_struct", V));
            end;
            Append (Buf, LF);
            Append (Buf, Emit_Vector (Base & "_Vectors", Base & "_Entry"));
         end if;
         declare
            V : HBNF_Template.Context := HBNF_Template.View;
         begin
            HBNF_Template.Put (V, "name", TN);
            HBNF_Template.Put (V, "base", Base);
            Append (Buf, HBNF_Template.Render_File ("ada_list_subtype", V));
         end;
         Append (Buf, LF);

         if R.Trailing_Comment /= Null_Unbounded_String then
            Append (Buf, " -- " & To_String (R.Trailing_Comment));
            Append (Buf, LF);
         end if;
         return To_String (Buf);
      end Emit_List;

      Emitted   : array (1 .. N) of Boolean := [others => False];
      Remaining : Natural := 0;
      Res       : U;
   begin
      for I in 1 .. N loop
         Infos.Append (Analyze (Rules, I));
      end loop;

      Append (Res, "--  generated by hbnf -- do not edit");
      Append (Res, LF);
      Append (Res, "with Ada.Containers.Vectors;");
      Append (Res, LF);
      Append (Res, "with Ada.Strings.Unbounded;");
      Append (Res, LF);
      Append (Res, "with Interfaces;");
      Append (Res, LF);
      Append (Res, LF);
      Append (Res, "package " & Package_Name & " is");
      Append (Res, LF);
      Append (Res, LF);
      Append (Res, "   use Ada.Strings.Unbounded;");
      Append (Res, LF);
      Append (Res, "   use Interfaces;");
      Append (Res, LF);
      Append (Res, LF);
      Append (Res, Odd_Width_Subtypes (Rules));

      --  Leaves: scalar subtypes and enumerations, in dependency order — a
      --  scalar alias referencing another rule's type (e.g. `addr = ipv4`)
      --  must follow it.
      declare
         function Scalar_Ref (Idx : Natural) return Natural is
            R : constant Rule := Rules (Idx);
            P : constant Element_Vectors.Vector := R.Pattern;
            J : Natural;
         begin
            if Natural (P.Length) = 1 and then P (1).Kind = Name
              and then Scalar_Ada_Type (To_String (P (1).Name)) = ""
            then
               J := Find (Rules, To_String (P (1).Name));
               --  A scalar alias over a record/list (`src = host`) is a
               --  subtype, not a leaf that must follow its target.  Only a
               --  leaf target (another scalar or enum) orders the alias after
               --  it.
               if J > 0
                 and then (Infos (J).Kind = Scalar or else Infos (J).Kind = Enum)
               then
                  return J;
               end if;
            end if;
            return 0;
         end Scalar_Ref;

         Remaining_Leaves : Natural := 0;
      begin
         for I in 1 .. N loop
            if (Infos (I).Kind = Scalar or else Infos (I).Kind = Enum)
              and then not Over_Leaf (Rules, I)
            then
               Remaining_Leaves := Remaining_Leaves + 1;
            end if;
         end loop;
         while Remaining_Leaves > 0 loop
            declare
               Progress : Boolean := False;
            begin
               for I in 1 .. N loop
                  if (Infos (I).Kind = Scalar or else Infos (I).Kind = Enum)
                    and then not Over_Leaf (Rules, I)
                    and then not Emitted (I)
                  then
                     declare
                        D : constant Natural := Scalar_Ref (I);
                     begin
                        if D = 0 or else Emitted (D) then
                           Append (Res, Emit_Rule (I, Infos (I)));
                           Append (Res, LF);
                           Emitted (I) := True;
                           Remaining_Leaves := Remaining_Leaves - 1;
                           Progress := True;
                        end if;
                     end;
                  end if;
               end loop;
               if not Progress then
                  raise Parse_Error with "scalar cycle in schema";
               end if;
            end;
         end loop;
      end;

      --  The bit rules' types: they hold the scalars above, and the records
      --  below hold them.
      Append (Res, Hosted_Types);

      --  Incomplete declarations for every record type, then an access type
      --  for each, so records may refer to one another through access.
      for I in 1 .. N loop
         if Is_Record (Infos (I)) and then Emit_Value_Type (Rules (I)) = "" then
            Append (Res, "   type " & Ada_Ident (To_String (Rules (I).Name)) &
                    "_Type;");
            Append (Res, LF);
         end if;
      end loop;
      Append (Res, LF);
      for I in 1 .. N loop
         if Is_Record (Infos (I)) and then Emit_Value_Type (Rules (I)) = "" then
            Append (Res, "   type " & Ada_Ident (To_String (Rules (I).Name)) &
                    "_Access is access " &
                    Ada_Ident (To_String (Rules (I).Name)) & "_Type;");
            Append (Res, LF);
         end if;
      end loop;
      Append (Res, LF);

      --  Vector packages: one per top-level list rule, and one per repeated
      --  member of a record rule.  A vector's element, or a group entry's
      --  member, may itself be a list, whose type must be declared first, so
      --  these go in dependency order: rule order wherever nothing is out of
      --  order, and an item whose list is not yet declared waits a pass.
      declare
         --  The list rule a reference ends at (through aliases), 0 if none.
         function List_Leaf (Ref : String) return Natural is
            J : constant Natural := Find (Rules, Ref);
         begin
            if J = 0 or else Scalar_Ada_Type (Ref) /= "" then
               return 0;
            end if;
            declare
               L : constant Natural := Leaf_Target (Rules, J);
            begin
               return (if Infos (L).Kind = List then L else 0);
            end;
         end List_Leaf;

         function Declared (Ref : String; Self : Natural) return Boolean is
            L : constant Natural := List_Leaf (Ref);
         begin
            return L = 0 or else L = Self or else Emitted (L);
         end Declared;

         type Item_Done is array (1 .. N) of Boolean;
         List_Done : Item_Done := [others => False];
         --  A record's repeated-member vectors, done per record.
         Rec_Done  : Item_Done := [others => False];
         Left      : Natural := 0;

         function Rec_Ready (I : Natural) return Boolean is
            Mem : constant Member_Vectors.Vector := Infos (I).Members;
         begin
            for M of Mem loop
               if M.Is_List and then not Declared (To_String (M.Name), 0) then
                  return False;
               end if;
            end loop;
            return True;
         end Rec_Ready;

         function List_Ready (I : Natural) return Boolean is
            Info : constant Rule_Info := Infos (I);
            Ent  : constant Member_Vectors.Vector := Info.Elem_Members;
         begin
            if not Ent.Is_Empty then
               for M of Ent loop
                  if not Declared (To_String (M.Name), I) then
                     return False;
                  end if;
               end loop;
            elsif Info.Elem_Name /= Null_Unbounded_String then
               return Declared (To_String (Info.Elem_Name), I);
            end if;
            return True;
         end List_Ready;
      begin
         for I in 1 .. N loop
            if Infos (I).Kind = List then
               Left := Left + 1;
            elsif Infos (I).Kind = Struct then
               declare
                  Mem : constant Member_Vectors.Vector := Infos (I).Members;
               begin
                  for M of Mem loop
                     if M.Is_List then
                        Left := Left + 1;
                        exit;
                     end if;
                  end loop;
               end;
            end if;
         end loop;
         while Left > 0 loop
            declare
               Progress : Boolean := False;
            begin
               for I in 1 .. N loop
                  if Infos (I).Kind = List
                    and then not List_Done (I) and then List_Ready (I)
                  then
                     Append (Res, Emit_List (I, Infos (I)));
                     Append (Res, LF);
                     Emitted (I) := True;
                     List_Done (I) := True;
                     Left := Left - 1;
                     Progress := True;
                  elsif Infos (I).Kind = Struct and then not Rec_Done (I)
                    and then Rec_Ready (I)
                  then
                     Rec_Done (I) := True;
                     declare
                        Any : Boolean := False;
                        Mem : constant Member_Vectors.Vector := Infos (I).Members;
                     begin
                        for M of Mem loop
                           if M.Is_List then
                              Any := True;
                              Append (Res, Emit_Vector
                                (Ada_Ident (To_String (Rules (I).Name)) & "_" &
                                 Ada_Ident (To_String (M.Name)) & "_Vectors",
                                 Elem_Type (I, To_String (M.Name), True),
                                 Vector_Pkg (To_String (M.Name))));
                              Append (Res, LF);
                           end if;
                        end loop;
                        if Any then
                           Left := Left - 1;
                           Progress := True;
                        end if;
                     end;
                  end if;
               end loop;
               if not Progress then
                  raise Parse_Error with
                    "a list's element or entry names a list that names it "
                    & "back: the vector types would contain each other";
               end if;
            end;
         end loop;
      end;

      --  The fields to hold indirectly are already in Backs, computed at the
      --  top: a cycle with no field to break (an all-alias cycle) is still
      --  refused there, by Back_Edges itself.  The sort below is where a
      --  record cycle used to be caught, and its stall-raise stays as
      --  now-unreachable defense, as it does in C.

      --  Record bodies and their subtype aliases (`loport = port`), in
      --  by-value dependency order: a record follows the aliases its by-value
      --  members name, and an alias follows its target record.  A cycle here
      --  means a record contains another by value, transitively, with no list
      --  to break it — infinite size.
      for I in 1 .. N loop
         if Is_Record (Infos (I))
           or else (Infos (I).Kind = Scalar and then Over_Leaf (Rules, I))
         then
            Remaining := Remaining + 1;
         end if;
      end loop;
      while Remaining > 0 loop
         declare
            Progress : Boolean := False;
         begin
            for I in 1 .. N loop
               if (Is_Record (Infos (I))
                   or else (Infos (I).Kind = Scalar and then Over_Leaf (Rules, I)))
                 and then not Emitted (I)
               then
                  declare
                     Ready : Boolean := True;
                  begin
                     for D of Type_Deps (Rules, Backs, I) loop
                        if not Emitted (D) then
                           Ready := False;
                        end if;
                     end loop;
                     if Ready then
                        Append (Res, Emit_Rule (I, Infos (I)));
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

      Append (Res, "end " & Package_Name & ";");
      Append (Res, LF);
      return To_String (Res);
   end Emit;

   function Ctx_On return Boolean is (HBNF_Grammar.Context_Count > 0);

   function Ctx_Const (Name : String) return String is ("Ctx_" & Ada_Ident (Name));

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

   --  The journal of switches (`=> grammar(x)`) and what undoes them: a switch is an event at
   --  the position where its alternative ended, and going back before it undoes it.
   function Switch_Support return String is
      R : Unbounded_String;
   begin
      if not HBNF_Grammar.Uses_Switch then
         return "";
      end if;
      Append (R, LF
        & "   type Event is record" & LF
        & "      Pos : Natural;" & LF
        & "      G   : Natural;" & LF
        & "   end record;" & LF
        & "   package Event_Vectors is new Ada.Containers.Vectors (Positive, Event);" & LF
        & "   Events : Event_Vectors.Vector;" & LF & LF
        & "   procedure Push_G (P : in out Parser; G : Natural) is" & LF
        & "   begin" & LF
        & "      Events.Set_Length (Ada.Containers.Count_Type (P.Nev));" & LF
        & "      Events.Append (Event'(Pos => P.Pos, G => G));" & LF
        & "      P.Nev := P.Nev + 1;" & LF
        & "      P.G := G;" & LF
        & "   end Push_G;" & LF & LF
        & "   procedure Set_Pos (P : in out Parser; Pos : Natural) is" & LF
        & "   begin" & LF
        & "      P.Pos := Pos;" & LF
        & "      if P.Nev > 0 and then Events (P.Nev).Pos > Pos then" & LF
        & "         while P.Nev > 0 and then Events (P.Nev).Pos > Pos loop" & LF
        & "            P.Nev := P.Nev - 1;" & LF
        & "         end loop;" & LF
        & "         P.G := (if P.Nev > 0 then Events (P.Nev).G else 0);" & LF
        & "      end if;" & LF
        & "   end Set_Pos;" & LF & LF
        & "   function Grammar_Named (S : String) return Natural is" & LF
        & "   begin" & LF);
      for K in 1 .. HBNF_Grammar.Switch_Count loop
         if HBNF_Grammar.Is_Switch_Target (K) then
            Append (R, "      if S = """ & Ada_Escape (HBNF_Grammar.Switch_Dotted (K)) & """ then return "
              & Img (K) & "; end if;" & LF);
         end if;
      end loop;
      Append (R, "      return 0;" & LF & "   end Grammar_Named;" & LF);
      return To_String (R);
   end Switch_Support;

   function Reread_Support return String is
   begin
      if not HBNF_Grammar.Uses_Reread then
         return "";
      end if;
      return LF
        & "" & LF
        & "   --  `with tag.params = tag2`: in b, each name of the comma-separated list ps is replaced by the matching argument of the list as" & LF
        & "   --  (split at the commas outside brackets and strings, blanks trimmed); both lists may be kept with their outer brackets." & LF
        & "   function Bnf_Subst (B, Ps_In, As_In : String) return String is" & LF
        & "      type Span is record" & LF
        & "         F, L : Natural;" & LF
        & "      end record;" & LF
        & "      Ps_F : Natural := Ps_In'First;" & LF
        & "      Ps_L : Natural := Ps_In'Last;" & LF
        & "      As_F : Natural := As_In'First;" & LF
        & "      As_L : Natural := As_In'Last;" & LF
        & "      Pn, An : array (1 .. 32) of Span;" & LF
        & "      Np, Na : Natural := 0;" & LF
        & "      R : Unbounded_String;" & LF
        & "      function Trim_Span (S : String; F, L : Natural) return Span is" & LF
        & "         A : Natural := F;" & LF
        & "         Z : Natural := L;" & LF
        & "      begin" & LF
        & "         while A <= Z and then S (A) in ' ' | ASCII.HT | ASCII.LF loop" & LF
        & "            A := A + 1;" & LF
        & "         end loop;" & LF
        & "         while Z >= A and then S (Z) in ' ' | ASCII.HT | ASCII.LF loop" & LF
        & "            Z := Z - 1;" & LF
        & "         end loop;" & LF
        & "         return (A, Z);" & LF
        & "      end Trim_Span;" & LF
        & "   begin" & LF
        & "      if Ps_L > Ps_F and then Ps_In (Ps_F) = '(' and then Ps_In (Ps_L) = ')' then" & LF
        & "         Ps_F := Ps_F + 1;" & LF
        & "         Ps_L := Ps_L - 1;" & LF
        & "      end if;" & LF
        & "      if As_L > As_F and then As_In (As_F) = '(' and then As_In (As_L) = ')' then" & LF
        & "         As_F := As_F + 1;" & LF
        & "         As_L := As_L - 1;" & LF
        & "      end if;" & LF
        & "      declare" & LF
        & "         St : Natural := Ps_F;" & LF
        & "      begin" & LF
        & "         for I in Ps_F .. Ps_L + 1 loop" & LF
        & "            if I = Ps_L + 1 or else Ps_In (I) = ',' then" & LF
        & "               declare" & LF
        & "                  Sp : constant Span := Trim_Span (Ps_In, St, I - 1);" & LF
        & "               begin" & LF
        & "                  if Sp.L >= Sp.F and then Np < 32 then" & LF
        & "                     Np := Np + 1;" & LF
        & "                     Pn (Np) := Sp;" & LF
        & "                  end if;" & LF
        & "               end;" & LF
        & "               St := I + 1;" & LF
        & "            end if;" & LF
        & "         end loop;" & LF
        & "      end;" & LF
        & "      declare" & LF
        & "         St    : Natural := As_F;" & LF
        & "         Depth : Integer := 0;" & LF
        & "         Q     : Character := ASCII.NUL;" & LF
        & "      begin" & LF
        & "         for I in As_F .. As_L + 1 loop" & LF
        & "            if I <= As_L then" & LF
        & "               declare" & LF
        & "                  C : constant Character := As_In (I);" & LF
        & "               begin" & LF
        & "                  if Q /= ASCII.NUL then" & LF
        & "                     if C = Q then" & LF
        & "                        Q := ASCII.NUL;" & LF
        & "                     end if;" & LF
        & "                  elsif C = '""' or else C = ''' then" & LF
        & "                     Q := C;" & LF
        & "                  elsif C = '(' then" & LF
        & "                     Depth := Depth + 1;" & LF
        & "                  elsif C = ')' then" & LF
        & "                     Depth := Depth - 1;" & LF
        & "                  end if;" & LF
        & "               end;" & LF
        & "            end if;" & LF
        & "            if I = As_L + 1 or else (As_In (I) = ',' and then Depth = 0 and then Q = ASCII.NUL) then" & LF
        & "               if Na < 32 then" & LF
        & "                  Na := Na + 1;" & LF
        & "                  An (Na) := Trim_Span (As_In, St, I - 1);" & LF
        & "               end if;" & LF
        & "               St := I + 1;" & LF
        & "            end if;" & LF
        & "         end loop;" & LF
        & "      end;" & LF
        & "      declare" & LF
        & "         I : Natural := B'First;" & LF
        & "      begin" & LF
        & "         while I <= B'Last loop" & LF
        & "            declare" & LF
        & "               C : constant Character := B (I);" & LF
        & "            begin" & LF
        & "               if C = '_' or else C in 'A' .. 'Z' | 'a' .. 'z' then" & LF
        & "                  declare" & LF
        & "                     J   : Natural := I;" & LF
        & "                     Hit : Natural := 0;" & LF
        & "                  begin" & LF
        & "                     while J <= B'Last and then (B (J) = '_' or else B (J) in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9') loop" & LF
        & "                        J := J + 1;" & LF
        & "                     end loop;" & LF
        & "                     for K in 1 .. Np loop" & LF
        & "                        if K <= Na and then Pn (K).L >= Pn (K).F and then Ps_In (Pn (K).F .. Pn (K).L) = B (I .. J - 1) then" & LF
        & "                           Hit := K;" & LF
        & "                           exit;" & LF
        & "                        end if;" & LF
        & "                     end loop;" & LF
        & "                     if Hit > 0 then" & LF
        & "                        Append (R, As_In (An (Hit).F .. An (Hit).L));" & LF
        & "                     else" & LF
        & "                        Append (R, B (I .. J - 1));" & LF
        & "                     end if;" & LF
        & "                     I := J;" & LF
        & "                  end;" & LF
        & "               else" & LF
        & "                  Append (R, C);" & LF
        & "                  I := I + 1;" & LF
        & "               end if;" & LF
        & "            end;" & LF
        & "         end loop;" & LF
        & "      end;" & LF
        & "      return To_String (R);" & LF
        & "   end Bnf_Subst;" & LF
        & "" & LF & LF;
   end Reread_Support;

   function Context_Support return String is
      R : Unbounded_String;
   begin
      if not Ctx_On then
         return "";
      end if;
      Append (R, LF & "   --  ---- contexts: named sets of names the parser keeps while it reads ----" & LF);
      for Q in 1 .. HBNF_Grammar.Context_Count loop
         Append (R, "   " & Ctx_Const (HBNF_Grammar.Context_Name (Q)) & " : constant Natural := " & Img (Q - 1) & ";" & LF);
      end loop;
      Append (R,
        "   type Cx_Entry is record" & LF
        & "      Kind    : Natural := 0;    --  0: add, 1: del, 2: fact_str, 3: fact_inc" & LF
        & "      Ctx     : Natural := 0;" & LF
        & "      Del     : Boolean := False;" & LF
        & "      Shadow  : Boolean := False;" & LF
        & "      Name    : Unbounded_String;" & LF
        & "      Val     : Unbounded_String;   --  the value of a fact (`=> tag.attr = tag2`), when the entry is one" & LF
        & "      Has_Val : Boolean := False;" & LF
        & "      Delta_V : Long_Long_Integer := 0;" & LF
        & "   end record;" & LF
        & "   package Cx_Vectors is new Ada.Containers.Vectors (Positive, Cx_Entry);" & LF
        & "   Cx_Log : Cx_Vectors.Vector;" & LF & LF
        & "   function Cx_Has (P : Parser; C : Natural; S : String) return Boolean is" & LF
        & "   begin" & LF
        & "      for I in reverse 1 .. P.Ncx loop" & LF
        & "         if Cx_Log (I).Kind /= 3 and then Cx_Log (I).Ctx = C and then To_String (Cx_Log (I).Name) = S then" & LF
        & "            return not Cx_Log (I).Del;" & LF
        & "         end if;" & LF
        & "      end loop;" & LF
        & "      return False;" & LF
        & "   end Cx_Has;" & LF & LF
        & "   function Cx_Has_Any (P : Parser; S : String) return Boolean is" & LF
        & "   begin" & LF
        & "      for Fc in 0 .. " & Img (HBNF_Grammar.Context_Count - 1) & " loop" & LF
        & "         if Cx_Has (P, Fc, S) then return True; end if;" & LF
        & "      end loop;" & LF
        & "      return False;" & LF
        & "   end Cx_Has_Any;" & LF
        & "   pragma Unreferenced (Cx_Has_Any);" & LF & LF
        & "   procedure Cx_Fact_Get (P : Parser; C : Natural; S : String; Found : out Boolean; Val : out Unbounded_String) is" & LF
        & "   begin" & LF
        & "      Found := False;" & LF
        & "      Val := Null_Unbounded_String;" & LF
        & "      if not Cx_Has (P, C, S) then" & LF
        & "         return;" & LF
        & "      end if;" & LF
        & "      for I in reverse 1 .. P.Ncx loop" & LF
        & "         if Cx_Log (I).Ctx = C and then To_String (Cx_Log (I).Name) = S then" & LF
        & "            if Cx_Log (I).Del then" & LF
        & "               return;" & LF
        & "            elsif Cx_Log (I).Has_Val then" & LF
        & "               Val := Cx_Log (I).Val;" & LF
        & "               Found := True;" & LF
        & "               return;" & LF
        & "            end if;" & LF
        & "         end if;" & LF
        & "      end loop;" & LF
        & "   end Cx_Fact_Get;" & LF
        & "   pragma Unreferenced (Cx_Fact_Get);" & LF & LF
        & "   function Cx_Fact_Count (P : Parser; C : Natural; S : String) return Long_Long_Integer is" & LF
        & "      Sum : Long_Long_Integer := 0;" & LF
        & "   begin" & LF
        & "      for I in reverse 1 .. P.Ncx loop" & LF
        & "         if Cx_Log (I).Ctx = C and then To_String (Cx_Log (I).Name) = S then" & LF
        & "            if Cx_Log (I).Kind = 3 then" & LF
        & "               Sum := Sum + Cx_Log (I).Delta_V;" & LF
        & "            elsif Cx_Log (I).Del then" & LF
        & "               exit;" & LF
        & "            end if;" & LF
        & "         end if;" & LF
        & "      end loop;" & LF
        & "      return Sum;" & LF
        & "   end Cx_Fact_Count;" & LF
        & "   pragma Unreferenced (Cx_Fact_Count);" & LF & LF
        & "   procedure Cx_Fact_Inc (P : in out Parser; C : Natural; S : String; D : Long_Long_Integer) is" & LF
        & "   begin" & LF
        & "      Cx_Log.Set_Length (Ada.Containers.Count_Type (P.Ncx));" & LF
        & "      Cx_Log.Append (Cx_Entry'(Kind => 3, Ctx => C, Del => False, Shadow => False, Name => To_Unbounded_String (S), Val => Null_Unbounded_String, Has_Val => False, Delta_V => D));" & LF
        & "      P.Ncx := P.Ncx + 1;" & LF
        & "   end Cx_Fact_Inc;" & LF
        & "   pragma Unreferenced (Cx_Fact_Inc);" & LF & LF
        & "   --  an add and a removal are entries; the newest entry of a name says whether it is in; going back is cutting the log" & LF
        & "   --  to the count P.Ncx had (a failed alternative, the end of a scope)" & LF
        & "   procedure Cx_Put (P : in out Parser; C : Natural; S : String; Del : Boolean; Val : String := """"; Has_Val : Boolean := False) is" & LF
        & "      Kind : constant Natural := (if Has_Val then 2 elsif Del then 1 else 0);" & LF
        & "      Sh   : constant Boolean := (if Kind = 0 then Cx_Has (P, C, S) else False);" & LF
        & "   begin" & LF
        & "      Cx_Log.Set_Length (Ada.Containers.Count_Type (P.Ncx));" & LF
        & "      Cx_Log.Append (Cx_Entry'(Kind => Kind, Ctx => C, Del => Del, Shadow => Sh, Name => To_Unbounded_String (S), Val => To_Unbounded_String (Val), Has_Val => Has_Val, Delta_V => 0));" & LF
        & "      P.Ncx := P.Ncx + 1;" & LF
        & "      if Sh then" & LF
        & "         for Fc in 0 .. " & Img (HBNF_Grammar.Context_Count - 1) & " loop" & LF
        & "            if Fc /= C then" & LF
        & "               declare Fnd : Boolean; Ov : Unbounded_String; Cur : Long_Long_Integer; begin" & LF
        & "                  Cx_Fact_Get (P, Fc, S, Fnd, Ov);" & LF
        & "                  if Fnd then" & LF
        & "                     Cx_Log.Set_Length (Ada.Containers.Count_Type (P.Ncx));" & LF
        & "                     Cx_Log.Append (Cx_Entry'(Kind => 1, Ctx => Fc, Del => True, Shadow => False, Name => To_Unbounded_String (S), Val => Null_Unbounded_String, Has_Val => False, Delta_V => 0));" & LF
        & "                     P.Ncx := P.Ncx + 1;" & LF
        & "                  end if;" & LF
        & "                  Cur := Cx_Fact_Count (P, Fc, S);" & LF
        & "                  if Cur /= 0 then Cx_Fact_Inc (P, Fc, S, -Cur); end if;" & LF
        & "               end;" & LF
        & "            end if;" & LF
        & "         end loop;" & LF
        & "      end if;" & LF
        & "   end Cx_Put;" & LF
        & "   pragma Unreferenced (Cx_Put);" & LF & LF
        & (if HBNF_Grammar.Nested_Rewrite_Rule = "" then "" else
             "   --  what a rewrite made of the Len characters at At_P, at this depth of rewrites: an entry, undone with the match" & LF
           & "   procedure Cx_Rw_Put (P : in out Parser; At_P, Len : Natural; V : String; Depth : Natural) is" & LF
           & "   begin" & LF
           & "      Cx_Log.Set_Length (Ada.Containers.Count_Type (P.Ncx));" & LF
           & "      Cx_Log.Append (Cx_Entry'(Kind => 4, Ctx => Natural'Last - Depth, Del => False, Shadow => False, Name => Null_Unbounded_String, Val => To_Unbounded_String (V), Has_Val => False, Delta_V => Long_Long_Integer (At_P) * 2 ** 32 + Long_Long_Integer (Len)));" & LF
           & "      P.Ncx := P.Ncx + 1;" & LF
           & "   end Cx_Rw_Put;" & LF & LF
           & "   --  the text of those characters, with what the rewrites inside them made in place of what they matched" & LF
           & "   function Cx_Rw (P : Parser; At_P, Len, Depth : Natural) return String is" & LF
           & "      Last  : constant Natural := At_P + Len;" & LF
           & "      Low   : Natural := Last;" & LF
           & "      Inner : Cx_Vectors.Vector;" & LF
           & "      Out_S : Unbounded_String;" & LF
           & "      Done  : Natural := At_P;" & LF
           & "      function Start (E : Cx_Entry) return Natural is (Natural (E.Delta_V / 2 ** 32));" & LF
           & "      function Stop (E : Cx_Entry) return Natural is (Start (E) + Natural (E.Delta_V mod 2 ** 32));" & LF
           & "   begin" & LF
           & "      for I in reverse 1 .. P.Ncx loop" & LF
           & "         if Cx_Log (I).Kind = 4 and then Cx_Log (I).Ctx = Natural'Last - Depth then" & LF
           & "            exit when Stop (Cx_Log (I)) <= At_P and then Stop (Cx_Log (I)) /= Start (Cx_Log (I));" & LF
           & "            if Start (Cx_Log (I)) >= At_P and then Stop (Cx_Log (I)) <= Low then" & LF
           & "               Inner.Append (Cx_Log (I));" & LF
           & "               Low := Start (Cx_Log (I));" & LF
           & "            end if;" & LF
           & "         end if;" & LF
           & "      end loop;" & LF
           & "      for K in reverse 1 .. Natural (Inner.Length) loop" & LF
           & "         Append (Out_S, P.Text (Done .. Start (Inner (K)) - 1));" & LF
           & "         Append (Out_S, Inner (K).Val);" & LF
           & "         Done := Stop (Inner (K));" & LF
           & "      end loop;" & LF
           & "      return To_String (Out_S) & P.Text (Done .. Last - 1);" & LF
           & "   end Cx_Rw;" & LF & LF
           & (if not HBNF_Grammar.Uses_Tree then "" else
                "   --  a text a `->>` made is finished with: what was recorded of it goes" & LF
              & "   procedure Cx_Rw_Drop (P : in out Parser; Mark, Depth : Natural) is" & LF
              & "      I : Natural := Mark + 1;" & LF
              & "   begin" & LF
              & "      Cx_Log.Set_Length (Ada.Containers.Count_Type (P.Ncx));" & LF
              & "      while I <= P.Ncx loop" & LF
              & "         if Cx_Log (I).Kind = 4 and then Cx_Log (I).Ctx < Natural'Last - Depth then" & LF
              & "            Cx_Log.Delete (I);" & LF
              & "            P.Ncx := P.Ncx - 1;" & LF
              & "         else" & LF
              & "            I := I + 1;" & LF
              & "         end if;" & LF
              & "      end loop;" & LF
              & "   end Cx_Rw_Drop;" & LF & LF))
        & "   procedure Cx_Scope_End (P : in out Parser; Mark : Natural) is" & LF
        & "   begin" & LF
        & "      if P.Ncx <= Mark then return; end if;" & LF
        & "      declare" & LF
        & "         Cnt : constant Natural := P.Ncx - Mark;" & LF
        & "         Tmp : array (1 .. Cnt) of Cx_Entry;" & LF
        & "      begin" & LF
        & "         for K in 1 .. Cnt loop Tmp (K) := Cx_Log (Mark + K); end loop;" & LF
        & "         P.Ncx := Mark;" & LF
        & "         for K in 1 .. Cnt loop" & LF
        & (if HBNF_Grammar.Nested_Rewrite_Rule = "" then "" else
             "            if Tmp (K).Kind = 4 then Cx_Log.Set_Length (Ada.Containers.Count_Type (P.Ncx)); Cx_Log.Append (Tmp (K)); P.Ncx := P.Ncx + 1; end if;" & LF)
        & "            if Tmp (K).Kind in 2 | 3 then" & LF
        & "               declare Nm : constant String := To_String (Tmp (K).Name); Local : Boolean := False; begin" & LF
        & "                  for J in 1 .. K - 1 loop" & LF
        & "                     if Tmp (J).Kind = 0 and then To_String (Tmp (J).Name) = Nm and then (Tmp (J).Shadow or else not Cx_Has_Any (P, Nm)) then" & LF
        & "                        Local := True; exit;" & LF
        & "                     end if;" & LF
        & "                  end loop;" & LF
        & "                  if not Local then" & LF
        & "                     if Tmp (K).Kind = 2 then Cx_Put (P, Tmp (K).Ctx, Nm, False, To_String (Tmp (K).Val), True);" & LF
        & "                     else Cx_Fact_Inc (P, Tmp (K).Ctx, Nm, Tmp (K).Delta_V); end if;" & LF
        & "                  end if;" & LF
        & "               end;" & LF
        & "            end if;" & LF
        & "         end loop;" & LF
        & "      end;" & LF
        & "   end Cx_Scope_End;" & LF
        & "   pragma Unreferenced (Cx_Scope_End);" & LF & LF
        & "   function Cx_Scope_Names (P : Parser; C : Natural; Mark : Natural) return Cx_Vectors.Vector is" & LF
        & "      Out_V : Cx_Vectors.Vector;" & LF
        & "   begin" & LF
        & "      for I in Mark + 1 .. P.Ncx loop" & LF
        & "         if Cx_Log (I).Kind = 0 and then Cx_Log (I).Ctx = C and then Cx_Has (P, C, To_String (Cx_Log (I).Name)) then" & LF
        & "            declare Nm : constant String := To_String (Cx_Log (I).Name); Dup : Boolean := False; begin" & LF
        & "               for X of Out_V loop if To_String (X.Name) = Nm then Dup := True; exit; end if; end loop;" & LF
        & "               if not Dup then Out_V.Append (Cx_Log (I)); end if;" & LF
        & "            end;" & LF
        & "         end if;" & LF
        & "      end loop;" & LF
        & "      return Out_V;" & LF
        & "   end Cx_Scope_Names;" & LF
        & "   pragma Unreferenced (Cx_Scope_Names);" & LF & LF);
      return To_String (R);
   end Context_Support;

   --  The grammar's preamble (`{ code }` before its rules, in `language Ada`): its lines that begin with `with`, `use` or `pragma` are
   --  context clauses and go before the package; the rest is declarations for the body, before the rules.
   function Preamble_Part (Withs : Boolean) return String is
      T : constant String := HBNF_Grammar.Preamble ("Ada");
      R : Unbounded_String;
      B : Natural := T'First;
   begin
      for K in T'First .. T'Last + 1 loop
         if K > T'Last or else T (K) = ASCII.LF then
            declare
               Ln : constant String := Ada.Strings.Fixed.Trim (T (B .. K - 1), Ada.Strings.Left);
               Cc : constant Boolean := Ln'Length >= 5 and then (Ln (Ln'First .. Ln'First + 4) = "with " or else Ln (Ln'First .. Ln'First + 3) = "use "
                                                               or else Ln (Ln'First .. Ln'First + 5) = "pragma");
            begin
               if Cc = Withs and then T (B .. K - 1)'Length > 0 then
                  Append (R, T (B .. K - 1) & LF);
               end if;
            end;
            B := K + 1;
         end if;
      end loop;
      return To_String (R);
   end Preamble_Part;
   function Preamble_Withs return String is (Preamble_Part (True));
   function Preamble_Body return String is (Preamble_Part (False));

   --  The package body, with the Hbnf_Fits_ functions it calls declared
   --  ahead of everything: one for each number type the grammar reads.
   function With_Range_Helpers (Parser : String) return String is
      After   : constant String := "   use Interfaces;";
      At_Use  : constant Natural := Ada.Strings.Fixed.Index (Parser, After);
      Helpers : Unbounded_String;

      procedure Add (T : String; Unsigned : Boolean) is
      begin
         if Ada.Strings.Fixed.Index (Parser, "Hbnf_Fits_" & T & " (") = 0 then
            return;
         end if;
         Append (Helpers, LF & LF
           & "   --  Does the number S fit " & T & "?  One that does not is not matched." & LF
           & "   function Hbnf_Fits_" & T & " (S : String) return Boolean is" & LF
           & "      V : " & T & ";" & LF
           & "   begin" & LF
           & (if Unsigned
              then "      if S (S'First) = '-' then" & LF
                 & "         return False;" & LF
                 & "      end if;" & LF
              else "")
           & "      V := " & T & "'Value (S);" & LF
           & "      return V'Valid;" & LF
           & "   exception" & LF
           & "      when Constraint_Error =>" & LF
           & "         return False;" & LF
           & "   end Hbnf_Fits_" & T & ";");
      end Add;
   begin
      Add ("Long_Long_Integer", False);
      for N in 1 .. 64 loop
         declare
            W : constant String := Positive'Image (N);
         begin
            Add ("Integer_" & W (W'First + 1 .. W'Last), False);
            Add ("Unsigned_" & W (W'First + 1 .. W'Last), True);
         end;
      end loop;
      if Length (Helpers) = 0 then
         return Parser;
      end if;
      return Parser (Parser'First .. At_Use + After'Length - 1) & To_String (Helpers)
        & Parser (At_Use + After'Length .. Parser'Last);
   end With_Range_Helpers;

   function Emit_Parser
     (Rules : HBNF_Grammar.Rule_Vectors.Vector; Package_Name : String)
      return String
   is

      Spans_Forced : constant Boolean := Force_Spans (Rules);
      pragma Unreferenced (Spans_Forced);

      N : constant Natural := Natural (Rules.Length);

      --  Can a rule match the empty text?  Then a scan of length 0 is a match,
      --  not a failure (a lifted `[ x ]` of a token is such a rule).
      Nullable : constant HBNF_Lookahead.Flags :=
        HBNF_Lookahead.Nullable_Set (Rules);

      function Can_Be_Empty (Nm : String) return Boolean is
        (Find (Rules, Nm) > 0 and then Nullable (Find (Rules, Nm)));

      --  The same fields Emit declares as access types, so that here they are
      --  allocated through the pointer rather than assigned into a record.
      --  Two independent computations of one graph: Emit and Emit_Parser do
      --  not share state, and Back_Edges is a pure function of the rules.
      Backs : constant Edge_Vectors.Vector := Back_Edges_Ada (Rules);

      function Is_Core (Name : String) return Boolean is
        (Scalar_Ada_Type (Name) /= "");

      function Has_Alt (Els : Element_Vectors.Vector) return Boolean is
      begin
         for E of Els loop
            if E.Kind = Alt then
               return True;
            end if;
         end loop;
         return False;
      end Has_Alt;

      --  True when a rule is a record (struct): its parse yields a _Type whose
      --  full declaration may come after its use, so a list of it stores an
      --  _Access.  Scalars (core, alias, or union) and enums are not records.
      function Is_Struct (Name : String) return Boolean is
         J : constant Natural := Find (Rules, Name);
      begin
         if J = 0 then
            return False;
         end if;
         if Is_Char_Rule (Rules, Name) then
            return False;  -- a char rule is a scalar (Unbounded_String)
         end if;
         declare
            R : constant Rule := Rules (J);
            P : constant Element_Vectors.Vector := R.Pattern;
         begin
            if R.Jet_Code /= Null_Unbounded_String then
               return False;
            end if;
            if Natural (P.Length) = 1 then
               declare
                  E : constant Element_Access := P (1);
               begin
                  if E.Min /= 1 or else E.Max /= 1 then
                     return False;  -- a list
                  end if;
                  return E.Kind = HBNF_Grammar.Group;  -- ( x ) = struct
               end;
            else
               return not Is_Pure_Literal_Alt (P)
                 and then Scalar_Union_Type (Rules, P) = "";
            end if;
         end;
      end Is_Struct;

      --  The condition that the code point (in Cp) lies in [Lo, Hi].  `Cp >= 0`
      --  is a useless comparison (Cp is Natural), so the lower bound is dropped
      --  when Lo = 0.
      function Range_Cond (Lo, Hi : Natural) return String is
      begin
         if Lo = 0 then
            return "(Cp <= " & Img (Hi) & ")";
         else
            return "(Cp >= " & Img (Lo) & " and then Cp <= " & Img (Hi) & ")";
         end if;
      end Range_Cond;

      --  The same for a position that may be a second range too (a letter of a case-insensitive literal).
      function Range_Cond (Lo, Hi, Lo2, Hi2 : Natural) return String is
        (if Hi2 >= Lo2
         then "(" & Range_Cond (Lo, Hi) & " or else " & Range_Cond (Lo2, Hi2) & ")"
         else Range_Cond (Lo, Hi));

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
      --  else the built-in scanner of the same name (see Emit_Builtin_Scans).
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

      function Scan_Fn (Name : String) return String is
        ("Scan_" & Ada_Ident (Core_Base (Name)));

      --  The whole call of the scanner a rule is read with in place: a core type's, or a token rule's, which the grammar in force may replace.
      function Scan_Here (Name : String) return String is
        (if Scan_Fn (Name) = "Scan_" & Ada_Ident (Name)
         then Scan_Call (Rules, Name, "P.Text.all, P.Pos, Limit (P)")
         else Scan_Fn (Name) & " (P.Text.all, P.Pos, Limit (P))");

      --  The type a number of a core scalar (int / uN / iN) is read as, or
      --  "" for another scalar.
      function Number_Type (Name : String) return String is
      begin
         if Name = "int" then
            return "Long_Long_Integer";
         elsif Name'Length >= 2
           and then (Name (Name'First) = 'u' or else Name (Name'First) = 'i')
           and then (for all C of Name (Name'First + 1 .. Name'Last) => C in '0' .. '9')
         then
            return (if Name (Name'First) = 'u' then "Unsigned_" else "Integer_")
              & Name (Name'First + 1 .. Name'Last);
         end if;
         return "";
      end Number_Type;

      --  a boolean is one of these six words
      Bool_Words : constant String := """yes"" | ""no"" | ""on"" | ""off"" | ""true"" | ""false""";

      --  The condition that rejects a matched bareword that is a keyword (a
      --  `word` must not swallow a directive's keyword), or a number that does
      --  not fit its type.  N is the matched length, the text starts at P.Pos.
      function Scalar_Reject (Name : String) return String is
        (if Name = "atom" or else Name = "word"
         then " or else Is_Keyword (P.Text (P.Pos .. P.Pos + N - 1))"
         elsif Number_Type (Name) /= ""
         then " or else not Hbnf_Fits_" & Number_Type (Name) & " (P.Text (P.Pos .. P.Pos + N - 1))"
         elsif Name in "bool" | "flag"
         then " or else P.Text (P.Pos .. P.Pos + N - 1) not in " & Bool_Words
         else "");

      --  The positive form of Scalar_Reject, for a branch that accepts on N.
      function Scalar_Guard (Name : String) return String is
        (if Name = "atom" or else Name = "word"
         then " and then not Is_Keyword (P.Text (P.Pos .. P.Pos + N - 1))"
         elsif Number_Type (Name) /= ""
         then " and then Hbnf_Fits_" & Number_Type (Name) & " (P.Text (P.Pos .. P.Pos + N - 1))"
         elsif Name in "bool" | "flag"
         then " and then P.Text (P.Pos .. P.Pos + N - 1) in " & Bool_Words
         else "");

      --  The Ada expression converting the matched text (length N, at P.Pos)
      --  into the core scalar's value.
      function Scalar_Value (Name : String) return String is
         Sl : constant String := "P.Text (P.Pos .. P.Pos + N - 1)";
      begin
         if Name = "str" then
            return "Str_Value (" & Sl & ")";
         elsif Name = "int" then
            return "Long_Long_Integer'Value (" & Sl & ")";
         elsif Name = "bool" or else Name = "flag" then
            return Sl & " = ""yes"" or else " & Sl & " = ""on"" or else "
              & Sl & " = ""true""";
         elsif Name'Length >= 2 then
            declare
               P : constant Character := Name (Name'First);
               R : constant String := Name (Name'First + 1 .. Name'Last);
            begin
               if (P = 'u' or else P = 'i')
                 and then (for all C of R => C in '0' .. '9')
               then
                  return (if P = 'u' then "Unsigned_" else "Integer_") & R
                    & "'Value (" & Sl & ")";
               end if;
            end;
         end if;
         return "To_Unbounded_String (" & Sl & ")";
      end Scalar_Value;

      --  A letter-led literal is a keyword: it is matched by the `word`
      --  scanner, so `in` never matches the front of `input`.  Any other
      --  literal compares bytes.  (Same rule as the C backend's.)
      function Is_Keyword_Lit (S : String) return Boolean renames HBNF_Grammar.Keyword_Literal;

      --  A letter-led literal of a phrase rule is a whole word (`§26/34 & 51`): see HBNF_Grammar.Boundary_Literal.
      function Lit_Fn (Owner : Natural; No_Case : Boolean; Lit : String) return String is
      begin
         if Is_Keyword_Lit (Lit) then
            return (if No_Case then "Expect_Word_Nocase" else "Expect_Word");
         elsif HBNF_Grammar.Boundary_Literal (Lit) and then Owner in 1 .. Natural (Rules.Length)
           and then Rules (Owner).Whitespace /= Null_Unbounded_String
         then
            return (if No_Case then "Expect_Lit_Nocase_B" else "Expect_Lit_B");
         end if;
         return (if No_Case then "Expect_Lit_Nocase" else "Expect_Lit");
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
      --  injects each as a C scanner action, and this backend has its own Ada for them.
      function Is_Builtin_Jet (Nm : String) return Boolean is
        (Nm = "word" or else Nm = "int" or else Nm = "str" or else Nm = "ws");

      --  The scanner a scanner action rule runs: the built-in Ada one, or the stub for
      --  hand-written C.
      function Jet_Fn (Nm : String) return String is
        ((if Is_Builtin_Jet (Nm) then "Scan_" else "Jet_") & Ada_Ident (Nm));

      function Ret_Type (Idx : Natural) return String is
        (Ada_Ident (To_String (Rules (Idx).Name)) & "_Type");

      --  What a parse function does when something it called failed: a failure is a flag on the
      --  parser (P.Failed), not an exception, and every call that can fail is followed by this.
      --  The default is to give up the rule, returning what it has (the caller looks at the flag);
      --  inside a way of trying (an alternative, a repeated entry) it is a jump to the place that
      --  tries the next, so FA is changed there and put back.
      FA     : Unbounded_String := To_Unbounded_String ("return R;");
      Lbl_No : Natural := 0;
      --  the type of the record the sequence being written assigns to (`R.`, `El.`, or an alternative's copy): a member of
      --  `all of ( ... )` that fails gives the record back as it was
      Cur_TN : Unbounded_String;
      function Chk return String is ("if P.Failed then " & To_String (FA) & " end if;");

      --  How many `->>` a pattern holds (groups too).
      function Count_Tree (V : Element_Vectors.Vector) return Natural is
         C : Natural := 0;
      begin
         for E of V loop
            if E.Kind = Block and then E.Op = B_Tree then
               C := C + 1;
            elsif E.Kind = Group then
               C := C + Count_Tree (E.Items);
            end if;
         end loop;
         return C;
      end Count_Tree;

      --  How many `->` a pattern holds (groups too).
      function Count_Yield (V : Element_Vectors.Vector) return Natural is
         C : Natural := 0;
      begin
         for E of V loop
            if E.Kind = Block and then E.Op = B_Yield then
               C := C + 1;
            elsif E.Kind = Group then
               C := C + Count_Yield (E.Items);
            end if;
         end loop;
         return C;
      end Count_Yield;

      --  True when a `->` has a splice alone on its line (the parser then needs Hbnf_Ind).
      function Yield_Indents (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if E.Kind = Block and then E.Op = B_Yield and then (for some P of E.Parts => P.Standalone) then
               return True;
            elsif E.Kind = Group and then Yield_Indents (E.Items) then
               return True;
            end if;
         end loop;
         return False;
      end Yield_Indents;

      --  True when the segment First .. Last ends in `->> template`.
      function Ends_Tree
        (Els : Element_Vectors.Vector; First, Last : Natural) return Boolean is
        (First <= Last and then Last <= Natural (Els.Length)
         and then Els (Last).Kind = Block and then Els (Last).Op = B_Tree);

      procedure Emit_Seq
        (Owner : Natural;
         Els : Element_Vectors.Vector; First, Last : Natural;
         Dst : String; Buf : in out U; Ind : String := "      ";
         Alloc_Records : Boolean := False;
         Active_Scope : String := "") is
         --  Whether this rule's file skips whitespace between elements
         --  (`whitespace none` says it does not).
         Skips : constant Boolean :=
           Rules (Owner).Whitespace /= Null_Unbounded_String;
         --  `x as K` keeps where the text x matched is and how long; `$K`
         --  is that text again.  The pair is local to this sequence.
         Sid : constant String := Img (Bref_Seq + 1);
         Cur_Scope : Unbounded_String := To_Unbounded_String (Active_Scope);
         Tree_Here : constant Boolean := Ends_Tree (Els, First, Last);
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
         Wrapped : constant Boolean := Tree_Here
           or else (HBNF_Grammar.Nested_Rewrite_Rule /= ""
                    and then (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op in B_Tree | B_Yield))
           or else (for some K in First .. Last => Self_Skipping (Els (K), K)) or else
           (for some K in First .. Last =>
              Els (K).Kind = Block and then Els (K).Op in B_As | B_Num | B_Val_Test | B_Both | B_Test | B_Not_Test | B_Scope | B_Reread | B_Where | B_Bind_Code);
         Ovr_Was : constant Natural := Ovr_N;
         Skip_To : Natural := 0;     --  the members of an `all of ( ... )` that its marker has written
         --  the number of the sequence that declared the tag, when a rewrite above it reads it
         function Tag_Sid (Tag : Unbounded_String) return String is
         begin
            for J in 1 .. Ovr_N loop
               if Ovr_Tag (J) = Tag then
                  return To_String (Ovr_Sid (J));
               end if;
            end loop;
            return Sid;
         end Tag_Sid;
         function Tag_Var (Pfx : String; Tag : Unbounded_String) return String is
           (Pfx & "_" & Ada_Ident (To_String (Tag)) & "_" & Tag_Sid (Tag));
         --  Several operations may follow one element (`x in S not in T`): each asks about the text of that element, so each
         --  refers to where the element began, not to the operation before it.
         --  The text a tag kept
         function Tag_Slice (Tag : String) return String is
           ("P.Text (" & Tag_Var ("Cp", To_Unbounded_String (Tag)) & " .. " & Tag_Var ("Cp", To_Unbounded_String (Tag))
            & " + " & Tag_Var ("Cl", To_Unbounded_String (Tag)) & " - 1)");
         --  what a template puts for a tag: where rewrites nest, with what those inside it made
         Nests : constant Boolean := HBNF_Grammar.Nested_Rewrite_Rule /= "";
         Depth : constant String := (if HBNF_Grammar.Uses_Tree then "Tree_Depth" else "0");
         function Tag_Text (Tag : String) return String is
           (if Nests then "Cx_Rw (P, " & Tag_Var ("Cp", To_Unbounded_String (Tag)) & ", "
              & Tag_Var ("Cl", To_Unbounded_String (Tag)) & ", " & Depth & ")"
            else Tag_Slice (Tag));
         function Keep_Rewrite (Text, Ind : String) return String is
           (Ind & "declare" & LF & Ind & "   Kr : constant Natural := P.Pos;" & LF
            & Ind & "   Sr : Natural;" & LF & Ind & "begin" & LF
            & Ind & "   P.Pos := Rw_" & Sid & ";" & (if Skips then " Skip_Ws (P);" else "") & " Sr := P.Pos; P.Pos := Kr;" & LF
            & Ind & "   Cx_Rw_Put (P, Sr, Kr - Sr, " & Text & ", " & Depth & ");" & LF
            & Ind & "end;" & LF);
         --  A string of a template (C's escapes: \n, \t, \", \\) as an Ada expression
         function Tmpl_Lit (S : String) return String is
            R   : Unbounded_String;
            Cur : Unbounded_String;
            K   : Natural := S'First;
            procedure Flush is
            begin
               if Length (Cur) > 0 then
                  if Length (R) > 0 then
                     Append (R, " & ");
                  end if;
                  Append (R, """" & To_String (Cur) & """");
                  Cur := Null_Unbounded_String;
               end if;
            end Flush;
            procedure Add_Char (Code : String) is
            begin
               Flush;
               if Length (R) > 0 then
                  Append (R, " & ");
               end if;
               Append (R, Code);
            end Add_Char;
         begin
            while K <= S'Last loop
               if S (K) = '\' and then K < S'Last then
                  K := K + 1;
                  case S (K) is
                     when 'n' => Add_Char ("ASCII.LF");
                     when 't' => Add_Char ("ASCII.HT");
                     when 'r' => Add_Char ("ASCII.CR");
                     when '0' => Add_Char ("ASCII.NUL");
                     when '"' => Append (Cur, """""");
                     when others => Append (Cur, S (K));
                  end case;
               elsif S (K) = '"' then
                  Append (Cur, """""");
               else
                  Append (Cur, S (K));
               end if;
               K := K + 1;
            end loop;
            Flush;
            return (if Length (R) = 0 then """""" else To_String (R));
         end Tmpl_Lit;
         --  A rewrite's template (CONTEXTS.md section 30) as the statements that put its parts, one after the other, in `Sb`: a string
         --  as written, a tag as the text it kept, `tag.attr` as the fact the context `attr` holds for that text.  A function of a tag
         --  (`f(tag)`) is not generated here.
         function Tmpl_Ada (T : String) return String is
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
                     Append (R, Ind & "   Append (Sb, " & Tmpl_Lit (T (S0 .. K - 1)) & ");" & LF);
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
                           Append (R, Ind & "   declare Fv : Unbounded_String; Ff : Boolean; begin Cx_Fact_Get (P, "
                             & Ctx_Const (W (D + 1 .. W'Last)) & ", " & Tag_Slice (W (W'First .. D - 1))
                             & ", Ff, Fv); if Ff then Append (Sb, Fv); end if; end;" & LF);
                        else
                           Append (R, Ind & "   Append (Sb, " & Tag_Slice (W) & ");" & LF);
                        end if;
                     end;
                  end;
               end if;
            end loop;
            return To_String (R);
         end Tmpl_Ada;
         function Is_Op (J : Natural) return Boolean is
           (Els (J).Kind = Block and then Els (J).Op in B_Test | B_Not_Test | B_As | B_Num | B_Val_Test | B_Both | B_Where | B_Bind_Code);
         function Base_Of (K : Natural) return Natural is
            J : Natural := K - 1;
         begin
            while J > First and then Is_Op (J) loop
               J := J - 1;
            end loop;
            return J;
         end Base_Of;

         function Blanks_Before (K : Natural) return Boolean is
           (Skips and then HBNF_Grammar.Is_Blanks_Element (Rules (Owner), Els (Base_Of (K))));

         --  A rule that is one repetition that may be empty (`*x`, `[ x ]`) skips white space before each item and
         --  puts the position back where none comes, so no skip is made before the call (see hbnf_c.adb).

         --  The tags bound inside the groups of the alternative: the rewrite at its end reads them too.
         procedure Group_Tags (V : Element_Vectors.Vector; Top : Boolean; Into : in out Element_Vectors.Vector) is
         begin
            for E of V loop
               if E.Kind = Group then
                  Group_Tags (E.Items, False, Into);
               elsif E.Kind = Block and then E.Op = B_As and then not Top then
                  Into.Append (E);
               end if;
            end loop;
         end Group_Tags;
         --  A template (CONTEXTS.md section 30) as the statements that put its parts, one after the other,
         --  in the buffer Sb: a string as written, a tag as the text it kept.
         function Tree_Adds (T : String; Ind : String) return String is
            R : U;
            K : Natural := T'First;
         begin
            while K <= T'Last loop
               if T (K) in ' ' | ASCII.HT | ASCII.LF | ASCII.CR then
                  K := K + 1;
               elsif T (K) = '"' then
                  declare
                     Lit : U;
                     Pieces : U;
                  begin
                     K := K + 1;
                     while K <= T'Last and then T (K) /= '"' loop
                        declare
                           C : Character := T (K);
                        begin
                           if C = '\' and then K < T'Last then
                              K := K + 1;
                              C := (case T (K) is
                                    when 'n' => ASCII.LF,
                                    when 't' => ASCII.HT,
                                    when 'r' => ASCII.CR,
                                    when others => T (K));
                           end if;
                           if C in ASCII.NUL .. ASCII.US or else C = ASCII.DEL then
                              Append (Pieces, '"' & Ada_Escape (To_String (Lit)) & '"' & " & Character'Val ("
                                & Img (Character'Pos (C)) & ") & ");
                              Lit := Null_Unbounded_String;
                           else
                              Append (Lit, C);
                           end if;
                        end;
                        K := K + 1;
                     end loop;
                     K := K + 1;
                     Append (Pieces, '"' & Ada_Escape (To_String (Lit)) & '"');
                     Append (R, Ind & "Append (Sb, " & To_String (Pieces) & ");" & LF);
                  end;
               else
                  declare
                     S0 : constant Natural := K;
                  begin
                     while K <= T'Last and then T (K) not in ' ' | ASCII.HT | ASCII.LF | ASCII.CR | '"' loop
                        K := K + 1;
                     end loop;
                     declare
                        Tg : constant Unbounded_String := To_Unbounded_String (T (S0 .. K - 1));
                     begin
                        if (for all J in 1 .. Ovr_N => Ovr_Tag (J) /= Tg)
                          and then not (for some X in First .. Last =>
                                         Els (X).Kind = Block and then Els (X).Op = B_As and then Els (X).Ctx = Tg)
                        then
                           raise Parse_Error with
                             "rule `" & To_String (Rules (Owner).Name) & "`: `->>` reads `" & T (S0 .. K - 1)
                             & "`, which is no `as` tag of its alternative";
                        end if;
                        Append (R, Ind & "Append (Sb, " & Tag_Text (To_String (Tg)) & ");" & LF);
                     end;
                  end;
               end if;
            end loop;
            return To_String (R);
         end Tree_Adds;
         --  A capture read through the frame (`$K^`): the number of the frame, as a Natural.
         function Up_Slot_Img (E : Element_Access; Part : Character) return String is
           ("Frames.Element (Fb +" & Natural'Image (Natural'Max (0, HBNF_Grammar.Slot_Of
              (To_String (Rules (Owner).Name),
               HBNF_Grammar.Up_Slot_Of (To_String (E.Ctx), Part)))) & ")");
         function Cap (Pfx : String; E : Element_Access) return String is
           (if HBNF_Grammar.Up_Level (To_String (E.Ctx)) >= 0
            then "Natural (" & Up_Slot_Img (E, (if Pfx = "Cp" then 'p' else 'l')) & ")"
            else Tag_Var (Pfx, E.Ctx));
      begin
         Bref_Seq := Bref_Seq + 1;
         if Wrapped then
            Append (Buf, Ind & "declare");
            Append (Buf, LF);
            if Tree_Here then
               declare
                  Gt : Element_Vectors.Vector;
               begin
                  Group_Tags (Els, True, Gt);
                  for G of Gt loop
                     if (for all J in 1 .. Ovr_N => Ovr_Tag (J) /= G.Ctx) then
                        Ovr_N := Ovr_N + 1;
                        Ovr_Tag (Ovr_N) := G.Ctx;
                        Ovr_Sid (Ovr_N) := To_Unbounded_String (Sid);
                        Append (Buf, Ind & "   " & Tag_Var ("Cp", G.Ctx) & " : Natural := 1;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   " & Tag_Var ("Cl", G.Ctx) & " : Natural := 0;");
                        Append (Buf, LF);
                     end if;
                  end loop;
               end;
            end if;
            for K in First .. Last loop
               if Els (K).Kind = Block and then Els (K).Op = B_As then
                  if Tag_Sid (Els (K).Ctx) = Sid then
                     Append (Buf, Ind & "   " & Tag_Var ("Cp", Els (K).Ctx) & " : Natural := 1;");
                     Append (Buf, LF);
                     Append (Buf, Ind & "   " & Tag_Var ("Cl", Els (K).Ctx) & " : Natural := 0;");
                     Append (Buf, LF);
                  end if;
                  if not Is_Op (K - 1) then
                     Append (Buf, Ind & "   Es_" & Sid & "_" & Img (Base_Of (K)) & " : Natural := 1;");
                     Append (Buf, LF);
                  end if;
               elsif Els (K).Kind = Block and then Els (K).Op in B_Num | B_Val_Test | B_Both | B_Test | B_Not_Test | B_Where | B_Bind_Code then
                  if not Is_Op (K - 1) then
                     Append (Buf, Ind & "   Es_" & Sid & "_" & Img (Base_Of (K)) & " : Natural := 1;");
                     Append (Buf, LF);
                  end if;
               elsif Els (K).Kind = Block and then Els (K).Op = B_Scope then
                  Append (Buf, Ind & "   Sc_" & Sid & "_" & Img (K) & " : Natural := 0;");
                  Append (Buf, LF);
               end if;
               if Els (K).Kind = Name and then Self_Skipping (Els (K), K) then
                  Append (Buf, Ind & "   Sb_" & Sid & "_" & Img (K) & " : Natural := 1;");
                  Append (Buf, LF);
                  Append (Buf, Ind & "   Sa_" & Sid & "_" & Img (K) & " : Natural := 1;");
                  Append (Buf, LF);
               end if;
            end loop;
            if Nests and then (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op in B_Tree | B_Yield) then
               Append (Buf, Ind & "   Rw_" & Sid & " : Natural := 1;" & LF);
            end if;
            if (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op = B_Reread) then
               Append (Buf, Ind & "   Sg_" & Sid & " : Natural := 1;   --  where this sequence began: a rewrite replaces what it matched");
               Append (Buf, LF);
            end if;
            Append (Buf, Ind & "begin");
            Append (Buf, LF);
            if (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op = B_Reread) then
               Append (Buf, Ind & "Sg_" & Sid & " := P.Pos;");
               Append (Buf, LF);
            end if;
            if Nests and then (for some K in First .. Last => Els (K).Kind = Block and then Els (K).Op in B_Tree | B_Yield) then
               Append (Buf, Ind & "Rw_" & Sid & " := P.Pos;" & LF);
            end if;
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
               --  pass tries the members not yet taken, in the order written, each as the sequence would write it, with a jump
               --  to the member's own failure place; one that matched is marked and the pass starts again, and when none matches
               --  the group is over.  A member that failed gives back its input and the record as it was.
               declare
                  N    : constant Natural := Els (K).Id;
                  Gid  : constant String := Sid & "_" & Img (K);
                  Req  : Natural := 0;
                  Pk   : constant Character := HBNF_Grammar.Pick_Kind (Els (K));
                  Cmb  : constant Boolean := Pk = 'C';
                  PMin : constant Natural := HBNF_Grammar.Pick_Min (Els (K));
                  PMax : constant Natural := HBNF_Grammar.Pick_Max (Els (K));
                  TN   : constant String := To_String (Cur_TN);
                  RV   : constant String := Dst (Dst'First .. Dst'Last - 1);   --  the record the members are written to
                  Save_FA : constant Unbounded_String := FA;
                  Req_Cond : Unbounded_String;
               begin
                  Append (Buf, Ind & "declare");
                  Append (Buf, LF);
                  Append (Buf, Ind & "   Ao_" & Gid & " : array (1 .. " & Img (N) & ") of Boolean := (others => False);  Cnt_" & Gid & " : Natural := 0;");
                  Append (Buf, LF);
                  Append (Buf, Ind & "begin");
                  Append (Buf, LF);
                  if not Cmb then
                     Append (Buf, Ind & "   Pass_" & Gid & " : loop");
                     Append (Buf, LF);
                     if Pk /= ' ' then
                        Append (Buf, Ind & "      exit Pass_" & Gid & " when Cnt_" & Gid & " >= " & Img (PMax) & ";");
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
                           if Length (Req_Cond) > 0 then
                              Append (Req_Cond, " and then ");
                           end if;
                           Append (Req_Cond, "Ao_" & Gid & " (" & Img (J) & ")");
                        end if;
                        Append (Buf, Ind & "      if " & (if Cmb then "Cnt_" & Gid & " < " & Img (PMax)
                                                         else "not Ao_" & Gid & " (" & Img (J) & ")") & " then");
                        Append (Buf, LF);
                        Append (Buf, Ind & "         declare");
                        Append (Buf, LF);
                        Append (Buf, Ind & "            Sv_" & Sj & " : constant Natural := P.Pos;");
                        Append (Buf, LF);
                        if Ctx_On then
                           Append (Buf, Ind & "            Cx_" & Sj & " : constant Natural := P.Ncx;");
                           Append (Buf, LF);
                        end if;
                        Append (Buf, Ind & "            Rc_" & Sj & " : constant " & TN & " := " & RV & ";");
                        Append (Buf, LF);
                        Append (Buf, Ind & "         begin");
                        Append (Buf, LF);
                        FA := To_Unbounded_String ("goto Mf_" & Sj & ";");
                        Emit_Seq (Owner, Element_Vectors.To_Vector (Mem, 1), 1, 1, Dst, Buf, Ind & "            ", Alloc_Records,
                                  Active_Scope => To_String (Cur_Scope));
                        FA := Save_FA;
                        Append (Buf, Ind & "            if P.Pos > Sv_" & Sj & " then");
                        Append (Buf, LF);
                        Append (Buf, Ind & "               Ao_" & Gid & " (" & Img (J) & ") := True;  Cnt_" & Gid & " := Cnt_" & Gid & " + 1;");
                        Append (Buf, LF);
                        if not Cmb then
                           Append (Buf, Ind & "               goto Nx_" & Gid & ";");
                           Append (Buf, LF);
                        end if;
                        Append (Buf, Ind & "            end if;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "            goto Md_" & Sj & ";");
                        Append (Buf, LF);
                        Append (Buf, Ind & "            <<Mf_" & Sj & ">> P.Failed := False;  P.Pos := Sv_" & Sj & ";  "
                          & (if Ctx_On then "P.Ncx := Cx_" & Sj & ";  " else "") & RV & " := Rc_" & Sj & ";");
                        Append (Buf, LF);
                        Append (Buf, Ind & "            <<Md_" & Sj & ">> null;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "         end;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      end if;");
                        Append (Buf, LF);
                     end;
                  end loop;
                  if not Cmb then
                     Append (Buf, Ind & "      exit Pass_" & Gid & ";");
                     Append (Buf, LF);
                     Append (Buf, Ind & "      <<Nx_" & Gid & ">> null;");
                     Append (Buf, LF);
                     Append (Buf, Ind & "   end loop Pass_" & Gid & ";");
                     Append (Buf, LF);
                  end if;
                  if Pk /= ' ' then
                     if PMin > 0 then
                        Append (Buf, Ind & "   if Cnt_" & Gid & " < " & Img (PMin) & " then Fail (P, ""the members of the group""); "
                          & To_String (FA) & " end if;");
                        Append (Buf, LF);
                     end if;
                  elsif Req > 0 then
                     Append (Buf, Ind & "   if not (" & To_String (Req_Cond) & ") then Fail (P, ""all of the members of the group""); "
                       & To_String (FA) & " end if;");
                     Append (Buf, LF);
                  elsif Els (K).Code /= Null_Unbounded_String then
                     Append (Buf, Ind & "   if Cnt_" & Gid & " = 0 then Fail (P, ""one of the members of the group""); "
                       & To_String (FA) & " end if;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, Ind & "end;");
                  Append (Buf, LF);
                  Skip_To := K + N;
               end;
            else
            declare
               E : constant Element_Access := Els (K);
            begin
               if K < Last and then Els (K + 1).Kind = Block
                 and then Els (K + 1).Op in B_As | B_Num | B_Val_Test | B_Both | B_Test | B_Not_Test | B_Where | B_Bind_Code
                 and then not Is_Op (K)
               then
                  Append (Buf, Ind & "Es_" & Sid & "_" & Img (K) & " := P.Pos;");
                  Append (Buf, LF);
               end if;
               case E.Kind is
                  when Literal =>
                     declare
                        Lit : constant String := To_String (E.Lit);
                     begin
                        if Self_Skipping (E, K) then
                           Append (Buf, Ind & "Sb_" & Sid & "_" & Img (K) & " := P.Pos; Skip_Ws (P); Sa_" & Sid & "_"
                             & Img (K) & " := P.Pos;");
                           Append (Buf, LF);
                           Pend := To_Unbounded_String
                             ("if P.Pos = Sa_" & Sid & "_" & Img (K) & " then P.Pos := Sb_" & Sid & "_" & Img (K) & "; end if;");
                        elsif Skips and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), E) then
                           Append (Buf, Ind & "Skip_Ws (P);");
                           Append (Buf, LF);
                        end if;
                        Append (Buf, Ind & Lit_Fn (Owner, E.No_Case, Lit)
                          & " (P, """ & Ada_Escape (Lit) & """); " & Chk);
                        Append (Buf, LF);
                     end;
                  when Name =>
                     if Is_Core (To_String (E.Name)) then
                        --  A core scalar: run its scanner at the position and
                        --  convert the matched text.
                        declare
                           NM : constant String := To_String (E.Name);
                        begin
                           if Self_Skipping (E, K) then
                           Append (Buf, Ind & "Sb_" & Sid & "_" & Img (K) & " := P.Pos; Skip_Ws (P); Sa_" & Sid & "_"
                             & Img (K) & " := P.Pos;");
                           Append (Buf, LF);
                           Pend := To_Unbounded_String
                             ("if P.Pos = Sa_" & Sid & "_" & Img (K) & " then P.Pos := Sb_" & Sid & "_" & Img (K) & "; end if;");
                        elsif Skips and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), E) then
                              Append (Buf, Ind & "Skip_Ws (P);");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Ind & "declare");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   N : constant Natural := "
                             & Scan_Here (NM) & ";");
                           Append (Buf, LF);
                           Append (Buf, Ind & "begin");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   if N = 0" & Scalar_Reject (NM)
                             & " then Fail (P, """ & Core_Desc (NM)
                             & """); " & To_String (FA) & " end if;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   " & Dst
                             & Ada_Field (NM) & " := " & Scalar_Value (NM)
                             & "; P.Pos := P.Pos + N;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "end;");
                           Append (Buf, LF);
                        end;
                     elsif Is_Hidden (To_String (E.Name)) then
                        --  Matched, and kept nowhere: the tree has no field for it.
                        declare
                           NM : constant String := To_String (E.Name);
                        begin
                           if Self_Skipping (E, K) then
                           Append (Buf, Ind & "Sb_" & Sid & "_" & Img (K) & " := P.Pos; Skip_Ws (P); Sa_" & Sid & "_"
                             & Img (K) & " := P.Pos;");
                           Append (Buf, LF);
                           Pend := To_Unbounded_String
                             ("if P.Pos = Sa_" & Sid & "_" & Img (K) & " then P.Pos := Sb_" & Sid & "_" & Img (K) & "; end if;");
                        elsif Skips and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), E) then
                              Append (Buf, Ind & "Skip_Ws (P);");
                              Append (Buf, LF);
                           end if;
                           if Is_Char_Rule (Rules, NM) then
                              Append (Buf, Ind & "declare N : constant Natural := "
                                & Scan_Call (Rules, NM, "P.Text.all, P.Pos, Limit (P)") & "; begin"
                                & (if Can_Be_Empty (NM) then ""
                                   else " if N = 0 then Fail (P, """ & NM & """); "
                                        & To_String (FA) & " end if;")
                                & " P.Pos := P.Pos + N; end;");
                           else
                              Append (Buf, Ind & "declare V : " & Ada_Ident (NM) & "_Type := "
                                & Rule_Call (To_String (Rules (Owner).Name), E) & "; begin "
                                & Chk & " end;");
                           end if;
                           Append (Buf, LF);
                        end;
                     elsif Is_Char_Rule (Rules, To_String (E.Name)) then
                        --  A char-rule reference runs its scanner here and
                        --  yields the matched text, as a core `str` would.
                        declare
                           NM : constant String := To_String (E.Name);
                        begin
                           if Self_Skipping (E, K) then
                           Append (Buf, Ind & "Sb_" & Sid & "_" & Img (K) & " := P.Pos; Skip_Ws (P); Sa_" & Sid & "_"
                             & Img (K) & " := P.Pos;");
                           Append (Buf, LF);
                           Pend := To_Unbounded_String
                             ("if P.Pos = Sa_" & Sid & "_" & Img (K) & " then P.Pos := Sb_" & Sid & "_" & Img (K) & "; end if;");
                        elsif Skips and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), E) then
                              Append (Buf, Ind & "Skip_Ws (P);");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Ind & "declare");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   N : constant Natural := "
                             & Scan_Call (Rules, NM, "P.Text.all, P.Pos, Limit (P)") & ";");
                           Append (Buf, LF);
                           Append (Buf, Ind & "begin");
                           Append (Buf, LF);
                           if not Can_Be_Empty (NM) then
                              Append (Buf, Ind & "   if N = 0 then Fail (P, """
                                & NM & """); " & To_String (FA) & " end if;");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Ind & "   " & Dst & Ada_Field (NM)
                             & " := To_Unbounded_String"
                             & " (P.Text (P.Pos .. P.Pos + N - 1));"
                             & " P.Pos := P.Pos + N;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "end;");
                           Append (Buf, LF);
                        end;
                     else
                        declare
                           NM : constant String := To_String (E.Name);
                           Back : constant Boolean :=
                             Is_Back (Backs, Owner, NM);
                           --  An alias of a record held in a list entry is
                           --  allocated as that record; in a record's own field
                           --  it stays a value of the alias's subtype.
                           AR : constant Natural :=
                             (if Alloc_Records and then Owner > 0
                                and then Analyze (Rules, Owner).Kind = List
                              then Alias_Record (Rules, NM)
                              else 0);
                           --  A back-edge member names an alias over a record,
                           --  so it is allocated as that record; a struct
                           --  member is allocated as itself.
                           TN : constant String :=
                             (if Back or else AR /= 0
                              then Ada_Ident
                                (To_String
                                   (Rules (Leaf_Record (Rules, NM)).Name))
                                & "_Type"
                              else Ada_Ident (NM) & "_Type");
                        begin
                           if Self_Skipping (E, K) then
                           Append (Buf, Ind & "Sb_" & Sid & "_" & Img (K) & " := P.Pos; Skip_Ws (P); Sa_" & Sid & "_"
                             & Img (K) & " := P.Pos;");
                           Append (Buf, LF);
                           Pend := To_Unbounded_String
                             ("if P.Pos = Sa_" & Sid & "_" & Img (K) & " then P.Pos := Sb_" & Sid & "_" & Img (K) & "; end if;");
                        elsif Skips and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), E) then
                              Append (Buf, Ind & "Skip_Ws (P);");
                              Append (Buf, LF);
                           end if;
                           if Alloc_Records
                             and then (Is_Struct (NM) or else Back or else AR /= 0)
                           then
                              --  parsed into a value first, so a failed rule allocates nothing
                              Append (Buf, Ind & "declare V : " & Ada_Ident (NM) & "_Type := "
                                & Rule_Call (To_String (Rules (Owner).Name), E) & "; begin " & Chk & " "
                                & Dst & Ada_Field (NM) & " := new " & TN & "'(V); end;");
                           else
                              Append (Buf, Ind & Dst & Ada_Field (NM)
                                & " := " & Rule_Call (To_String (Rules (Owner).Name), E) & "; " & Chk);
                           end if;
                           Append (Buf, LF);
                        end;
                     end if;
                  when Group =>
                     Emit_Seq (Owner, E.Items, 1, Natural (E.Items.Length),
                               Dst, Buf, Ind & "   ", Alloc_Records,
                               Active_Scope => To_String (Cur_Scope));
                  when Alt =>
                     null;
                  when Char_Range =>
                     null;
                  when Block =>
                     if E.Op = B_Yield then
                        --  `-> template`: the rule yields the text of the template.  Nothing reads it: it is the
                        --  member `str`, the other members cleared.
                        declare
                           RN   : constant String := To_String (Rules (Owner).Name);
                           CN   : constant String := Ada_Ident (RN);
                           Tgt  : constant String := Dst (Dst'First .. Dst'Last - 1);
                           --  a string as an Ada expression: what is not printable ASCII by its code
                           function Str_Expr (S : String) return String is
                              R : U := To_Unbounded_String ("""""");
                              Open : Boolean := False;
                           begin
                              for C of S loop
                                 if C in ' ' .. '~' then
                                    if not Open then
                                       Append (R, " & """);
                                       Open := True;
                                    end if;
                                    Append (R, (if C = '"' then """""" else [1 => C]));
                                 else
                                    if Open then
                                       Append (R, '"');
                                       Open := False;
                                    end if;
                                    Append (R, " & Character'Val (" & Img (Character'Pos (C)) & ")");
                                 end if;
                              end loop;
                              if Open then
                                 Append (R, '"');
                              end if;
                              return To_String (R);
                           end Str_Expr;
                           function Slice_Of (Tag : String) return String is
                              Tg : constant Unbounded_String := To_Unbounded_String (Tag);
                           begin
                              if (for all J in 1 .. Ovr_N => Ovr_Tag (J) /= Tg)
                                and then not (for some X in First .. K =>
                                               Els (X).Kind = Block and then Els (X).Op = B_As and then Els (X).Ctx = Tg)
                              then
                                 raise Parse_Error with
                                   "rule `" & RN & "` has a `->` whose tag `" & Tag & "` is not kept by an `as` in the "
                                   & "same alternative before it: the Ada backend cannot read it here";
                              end if;
                              return Tag_Text (Tag);
                           end Slice_Of;
                        begin
                           if Dst = "El." or else Is_Hosted or else Analyze (Rules, Owner).Kind /= Struct then
                              raise Parse_Error with
                                "rule `" & RN & "` has a `->` and its node is not a record the Ada backend can give a "
                                & "text: `->` is not built here for a list entry or a hosted parser";
                           end if;
                           Yield_Emitted := Yield_Emitted + 1;
                           Append (Buf, Ind & "declare" & LF & Ind & "   Sb : Unbounded_String;" & LF
                             & Ind & "   Nil : " & CN & "_Type;" & LF & Ind & "begin" & LF);
                           for Part of E.Parts loop
                              if Part.Kind = HBNF_Grammar.Part_Param then
                                 if Part.Standalone then
                                    Append (Buf, Ind & "   Append (Sb, " & Str_Expr (To_String (Part.Indent)) & ");" & LF);
                                 end if;
                                 Append (Buf, Ind & "   declare" & LF & Ind & "      Num : constant String := "
                                   & Guard_Slot (Natural'Value (To_String (Part.Arg))) & "'Image;" & LF
                                   & Ind & "   begin" & LF
                                   & Ind & "      Append (Sb, (if Num (Num'First) = ' ' then Num (Num'First + 1 .. Num'Last) else Num));"
                                   & LF & Ind & "   end;" & LF);
                                 if Part.Standalone and then Part.Newline then
                                    Append (Buf, Ind & "   Append (Sb, " & Str_Expr ([1 => ASCII.LF]) & ");" & LF);
                                 end if;
                              else
                              Append (Buf, Ind & "   Append (Sb, "
                                & (if Part.Kind = HBNF_Grammar.Part_Lit then Str_Expr (To_String (Part.Text))
                                   elsif Part.Standalone then
                                     "Hbnf_Ind (" & Slice_Of (To_String (Part.Text)) & ", "
                                     & Str_Expr (To_String (Part.Indent)) & ", "
                                     & (if Part.Newline then "True" else "False") & ")"
                                   else Slice_Of (To_String (Part.Text)))
                                & ");" & LF);
                              end if;
                           end loop;
                           Append (Buf, Ind & "   Free_" & CN & " (" & Tgt & ");" & LF
                             & Ind & "   " & Tgt & " := Nil;" & LF
                             & Ind & "   " & Tgt & "." & Ada_Field ("str") & " := Sb;" & LF
                             & (if Nests then Keep_Rewrite ("To_String (Sb)", Ind & "   ") else "")
                             & Ind & "end;" & LF);
                        end;
                     elsif E.Op = B_Tree then
                        --  `->> template`: the tree is as if the template had matched.  The template is built as text,
                        --  read by the rule itself, and the result is the value of this alternative.
                        declare
                           RN   : constant String := Ada_Ident (To_String (Rules (Owner).Name));
                           Tgt  : constant String := Dst (Dst'First .. Dst'Last - 1);
                           Lst  : constant Boolean := Analyze (Rules, Owner).Kind = List;
                           Ty   : constant String := RN & "_Type";
                        begin
                           if K /= Last or else Analyze (Rules, Owner).Kind not in Struct | List then
                              raise Parse_Error with
                                "rule `" & To_String (Rules (Owner).Name) & "` has a `->>` and is not a record rule "
                                & "or a list of entries; the Ada backend generates `->>` for those";
                           end if;
                           Tree_Emitted := Tree_Emitted + 1;
                           Append (Buf, Ind & "declare");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Sb : Unbounded_String;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "begin");
                           Append (Buf, LF);
                           Append (Buf, Tree_Adds (To_String (E.Code), Ind & "   "));
                           Append (Buf, Ind & "   if Tree_Depth >= 200 then Fail (P, ""a rewrite that ends""); "
                             & To_String (FA) & " end if;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   declare");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      Tx : aliased constant String := To_String (Sb);");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      Sp : Parser := (Text => Tx'Unchecked_Access, Pos => 1, "
                             & "Last => Natural'Last, " & (if HBNF_Grammar.Context_Count > 0 then "Ncx => P.Ncx, " else "")
                             & "others => <>);");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      V  : " & Ty & ";");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   begin");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      Tree_Depth := Tree_Depth + 1;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      V := Parse_" & RN & " (Sp);");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      Tree_Depth := Tree_Depth - 1;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      if Sp.Failed or else Sp.Pos <= Tx'Last"
                             & (if Lst then " or else Natural (V.Length) /= 1" else "") & " then");
                           Append (Buf, LF);
                           Append (Buf, Ind & "         Fail (P, ""a tree that is as `" & To_String (Rules (Owner).Name)
                             & "`""); " & To_String (FA));
                           Append (Buf, LF);
                           Append (Buf, Ind & "      end if;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      " & Tgt & " := "
                             & (if Lst then "V.First_Element" else "V") & ";");
                           Append (Buf, LF);
                           if HBNF_Grammar.Context_Count > 0 then
                              --  what was put while reading stays; what was recorded of the text made here goes with it
                              Append (Buf, (if Nests then Ind & "      Cx_Rw_Drop (Sp, P.Ncx, " & Depth & ");" & LF else "")
                                & Ind & "      P.Ncx := Sp.Ncx;" & LF);
                           end if;
                           if Nests then
                              Append (Buf, Keep_Rewrite ("To_String (Sb)", Ind & "      "));
                           end if;
                           Append (Buf, Ind & "   end;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "end;");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_As then
                        --  where the text of the element before began, after the blanks
                        Append (Buf, Ind & "declare Kq : constant Natural := P.Pos; begin"
                          & (if Skips and then not Blanks_Before (K) then " P.Pos := Es_" & Sid & "_" & Img (Base_Of (K))
                               & "; Skip_Ws (P);" else "")
                          & " " & Tag_Var ("Cp", E.Ctx) & " := "
                          & (if Skips and then not Blanks_Before (K) then "P.Pos" else "Es_" & Sid & "_" & Img (Base_Of (K)))
                          & "; " & Tag_Var ("Cl", E.Ctx) & " := Kq - "
                          & Tag_Var ("Cp", E.Ctx)
                          & (if E.Id = 1
                             then "; Frames.Replace_Element (Fb +"
                                  & Natural'Image (Natural'Max (0, HBNF_Grammar.Slot_Of
                                      (To_String (Rules (Owner).Name),
                                       HBNF_Grammar.Up_Slot_Of (To_String (E.Ctx), 'p'))))
                                  & ", Long_Long_Integer (" & Tag_Var ("Cp", E.Ctx) & ")); "
                                  & "Frames.Replace_Element (Fb +"
                                  & Natural'Image (Natural'Max (0, HBNF_Grammar.Slot_Of
                                      (To_String (Rules (Owner).Name),
                                       HBNF_Grammar.Up_Slot_Of (To_String (E.Ctx), 'l'))))
                                  & ", Long_Long_Integer (" & Tag_Var ("Cl", E.Ctx) & "))"
                             else "")
                          & "; P.Pos := Kq; end;");
                        Append (Buf, LF);
                     elsif E.Op = B_Same and then E.Path /= Null_Unbounded_String then
                        --  `"END-" + $K`: the front and the text kept as K, one word
                        declare
                           Pre : constant String := To_String (E.Path);
                           Cp  : constant String := Cap ("Cp", E);
                           Cl  : constant String := Cap ("Cl", E);
                           function Differs (A, B : String) return String is
                             (if E.Id = 2 then "not Ada.Strings.Equal_Case_Insensitive (" & A & ", " & B & ")"
                              else A & " /= " & B);
                           Msg : constant String := "`" & Ada_Escape (Pre) & "` and the text kept as `"
                             & Ada_Escape (To_String (E.Ctx)) & "`";
                           PL  : constant String := Img (Pre'Length);
                        begin
                           if Self_Skipping (E, K) then
                           Append (Buf, Ind & "Sb_" & Sid & "_" & Img (K) & " := P.Pos; Skip_Ws (P); Sa_" & Sid & "_"
                             & Img (K) & " := P.Pos;");
                           Append (Buf, LF);
                           Pend := To_Unbounded_String
                             ("if P.Pos = Sa_" & Sid & "_" & Img (K) & " then P.Pos := Sb_" & Sid & "_" & Img (K) & "; end if;");
                        elsif Skips and then not HBNF_Grammar.Is_Blanks_Element (Rules (Owner), E) then
                              Append (Buf, Ind & "Skip_Ws (P);");
                              Append (Buf, LF);
                           end if;
                           if Is_Keyword_Lit (Pre) then
                              Append (Buf, Ind & "declare Nw : constant Natural := Scan_Word (P.Text.all, P.Pos, Limit (P)); begin");
                              Append (Buf, LF);
                              Append (Buf, Ind & "   if Nw /= " & PL & " + " & Cl & " or else "
                                & Differs ("P.Text (P.Pos .. P.Pos + " & PL & " - 1)", """" & Ada_Escape (Pre) & """")
                                & " or else "
                                & Differs ("P.Text (P.Pos + " & PL & " .. P.Pos + Nw - 1)",
                                           "P.Text (" & Cp & " .. " & Cp & " + " & Cl & " - 1)")
                                & " then Fail (P, """ & Msg & """); " & To_String (FA) & " end if;");
                              Append (Buf, LF);
                              Append (Buf, Ind & "   P.Pos := P.Pos + Nw; end;");
                           else
                              Append (Buf, Ind & "if P.Pos + " & PL & " + " & Cl & " - 1 > Limit (P) or else "
                                & Differs ("P.Text (P.Pos .. P.Pos + " & PL & " - 1)", """" & Ada_Escape (Pre) & """")
                                & " or else "
                                & Differs ("P.Text (P.Pos + " & PL & " .. P.Pos + " & PL & " + " & Cl & " - 1)",
                                           "P.Text (" & Cp & " .. " & Cp & " + " & Cl & " - 1)")
                                & " then Fail (P, """ & Msg & """); " & To_String (FA) & " end if;");
                              Append (Buf, LF);
                              Append (Buf, Ind & "P.Pos := P.Pos + " & PL & " + " & Cl & ";");
                           end if;
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Same then
                        if Skips and then not HBNF_Grammar.Is_Blanks_Capture (Rules, To_String (E.Ctx)) then
                           Append (Buf, Ind & "Skip_Ws (P);");
                           Append (Buf, LF);
                        end if;
                        Append (Buf, Ind & "if P.Pos + " & Cap ("Cl", E)
                          & " - 1 > Limit (P) or else "
                          & (if E.Id = 2 then "not Ada.Strings.Equal_Case_Insensitive (" else "")
                          & "P.Text (P.Pos .. P.Pos + "
                          & Cap ("Cl", E) & " - 1)" & (if E.Id = 2 then ", " else " /= ")
                          & "P.Text (" & Cap ("Cp", E)
                          & " .. " & Cap ("Cp", E) & " + " & Cap ("Cl", E)
                          & " - 1)" & (if E.Id = 2 then ")" else "") & " then Fail (P, ""the same text again, `"
                          & Ada_Escape (To_String (E.Ctx)) & "`""); " & To_String (FA) & " end if;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "P.Pos := P.Pos + " & Cap ("Cl", E) & ";");
                        Append (Buf, LF);
                     elsif E.Op in B_Test | B_Not_Test then
                        --  `x in S` / `x not in S`: the text x matched is (not) in the context
                        Append (Buf, Ind & "declare Kq : constant Natural := P.Pos; St : Natural := Es_" & Sid & "_"
                          & Img (Base_Of (K)) & "; begin"
                          & (if Skips then " P.Pos := St; Skip_Ws (P); St := P.Pos;" else "") & " P.Pos := Kq;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   if " & (if E.Op = B_Test then "not " else "") & "Cx_Has (P, "
                          & Ctx_Const (To_String (E.Ctx)) & ", P.Text (St .. Kq - 1)) then P.Pos := St; Fail (P, ""a name "
                          & (if E.Op = B_Test then "in `" else "not in `") & Ada_Escape (To_String (E.Ctx)) & "`""); "
                          & To_String (FA) & " end if; end;");
                        Append (Buf, LF);
                     elsif E.Op in B_Where | B_Bind_Code then
                        --  the author's Ada, over the text of the element before (as C's is): `P` the parser, `Text` what that
                        --  element matched, `Len` its length, and the node being made is in scope.  The code is the body of a
                        --  function (`%where`, giving a Boolean; false fails the alternative) or a procedure (`%bind { }`):
                        --  its declarations, `begin` and statements, as a scanner's are.
                        Append (Buf, Ind & "declare Kq : constant Natural := P.Pos; St : Natural := Es_" & Sid & "_"
                          & Img (Base_Of (K)) & "; begin"
                          & (if Skips then " P.Pos := St; Skip_Ws (P); St := P.Pos;" else "") & " P.Pos := Kq;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   declare");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      Text : constant String := P.Text (St .. Kq - 1);");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      Len  : constant Natural := Text'Length;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      pragma Unreferenced (Text, Len);");
                        Append (Buf, LF);
                        if E.Op = B_Where then
                           Append (Buf, Ind & "      function Where_Fn return Boolean is");
                           Append (Buf, LF);
                           Append (Buf, To_String (E.Code));
                           Append (Buf, LF);
                           Append (Buf, Ind & "      end Where_Fn;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   begin");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      if not Where_Fn then P.Pos := St; Fail (P, ""a valid "
                             & Ada_Escape (To_String (Rules (Owner).Name)) & """); " & To_String (FA) & " end if;");
                        else
                           Append (Buf, Ind & "      procedure Bind_Proc is");
                           Append (Buf, LF);
                           Append (Buf, To_String (E.Code));
                           Append (Buf, LF);
                           Append (Buf, Ind & "      end Bind_Proc;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   begin");
                           Append (Buf, LF);
                           Append (Buf, Ind & "      Bind_Proc;");
                        end if;
                        Append (Buf, LF);
                        Append (Buf, Ind & "   end;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "end;");
                        Append (Buf, LF);
                     elsif E.Op = B_Bind then
                        --  `%bind set field`: the text of the field just read goes into the set
                        declare
                           Path : constant String := To_String (E.Path);
                           R    : Unbounded_String := To_Unbounded_String (Dst);
                           B    : Natural := Path'First;
                        begin
                           for Q in Path'Range loop
                              if Path (Q) = '.' then
                                 Append (R, Ada_Field (Path (B .. Q - 1)) & ".");
                                 B := Q + 1;
                              end if;
                           end loop;
                           Append (R, Ada_Field (Path (B .. Path'Last)));
                           Append (Buf, Ind & "Cx_Put (P, " & Ctx_Const (To_String (E.Ctx)) & ", To_String ("
                             & To_String (R) & "), False);");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Fact then
                        --  `=> tag.attr = tag2`: the text kept as tag2 is the attribute `attr` of the name kept as tag
                        Append (Buf, Ind & "Cx_Put (P, " & Ctx_Const (To_String (E.Path)) & ", " & Tag_Slice (To_String (E.Ctx))
                          & ", False, " & Tag_Slice (To_String (E.Code)) & ", True);");
                        Append (Buf, LF);
                     elsif E.Op = B_Reread then
                        --  `=> template [with tag.attr = tag2]`: the match is replaced by the template, and the parse starts again
                        --  on the new text (the request is in P, and Parse_Text splices it in and goes round); the first request counts
                        declare
                           W  : constant String := To_String (E.Path);
                           Eq : Natural := 0;
                        begin
                           Append (Buf, Ind & "declare");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Kq : constant Natural := P.Pos;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   St : Natural := Sg_" & Sid & ";");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Sb : Unbounded_String;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "begin");
                           Append (Buf, LF);
                           if Skips then
                              Append (Buf, Ind & "   P.Pos := St; Skip_Ws (P); St := P.Pos; P.Pos := Kq;");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Tmpl_Ada (To_String (E.Code)));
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
                                 Append (Buf, Ind & "   declare Ps : Unbounded_String; Ff : Boolean; begin Cx_Fact_Get (P, "
                                   & Ctx_Const (L (D + 1 .. L'Last)) & ", " & Tag_Slice (L (L'First .. D - 1)) & ", Ff, Ps);"
                                   & " if Ff then Sb := To_Unbounded_String (Bnf_Subst (To_String (Sb), To_String (Ps), "
                                   & Tag_Slice (A) & ")); end if; end;");
                                 Append (Buf, LF);
                              end;
                           end if;
                           Append (Buf, Ind & "   if not P.Rr then P.Rr := True; P.Rr_S := St; P.Rr_E := Kq; P.Rr_T := Sb; end if;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Fail (P, ""a rewrite""); " & To_String (FA));
                           Append (Buf, LF);
                           Append (Buf, Ind & "end;");
                           Append (Buf, LF);
                        end;
                     elsif E.Op in B_Add | B_Remove then
                        --  `=> set += tag` and `set -= tag`: the text kept as the tag goes into the set (Path), or out of it
                        Append (Buf, Ind & "Cx_Put (P, " & Ctx_Const (To_String (E.Path)) & ", P.Text ("
                          & Tag_Var ("Cp", E.Ctx) & " .. " & Tag_Var ("Cp", E.Ctx) & " + " & Tag_Var ("Cl", E.Ctx)
                          & " - 1), " & (if E.Op = B_Remove then "True" else "False") & ");");
                        Append (Buf, LF);
                     elsif E.Op = B_Fact_Inc then
                        Append (Buf, Ind & "Cx_Fact_Inc (P, " & Ctx_Const (To_String (E.Path)) & ", "
                          & Tag_Slice (To_String (E.Ctx)) & ", " & To_String (E.Code) & ");");
                        Append (Buf, LF);
                     elsif E.Op = B_Fact_Test then
                        declare
                           OpS : constant String :=
                             (case E.Id is
                                 when 0 => "=",
                                 when 1 => "/=",
                                 when 2 => "<",
                                 when 3 => "<=",
                                 when 4 => ">",
                                 when others => ">=");
                        begin
                           Append (Buf, Ind & "if not (Cx_Fact_Count (P, " & Ctx_Const (To_String (E.Path)) & ", "
                             & Tag_Slice (To_String (E.Ctx)) & ") " & OpS & " " & To_String (E.Code)
                             & ") then Fail (P, ""a valid " & Ada_Escape (To_String (Rules (Owner).Name)) & """); "
                             & To_String (FA) & " end if;");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Exit then
                        declare
                           Mode   : constant Natural := E.Id mod 4;
                           Sc_Use : constant String :=
                             (if Cur_Scope /= Null_Unbounded_String then To_String (Cur_Scope) else "0");
                           NLk    : constant Natural := Natural (E.Look.Length);
                           Has_Fl : constant Boolean := (Mode /= 2 and then NLk >= 1) or else (Mode = 2 and then NLk >= 2);
                           function Cmp_A (Id : Natural) return String is
                             (case Id is when 0 => "=", when 1 => "/=", when 2 => "<",
                                         when 3 => "<=", when 4 => ">", when others => ">=");
                        begin
                           Append (Buf, Ind & "declare Ex_Ns : constant Cx_Vectors.Vector := Cx_Scope_Names (P, "
                             & Ctx_Const (To_String (E.Ctx)) & ", " & Sc_Use & "); begin" & LF);
                           Append (Buf, Ind & "   for Ex_E of Ex_Ns loop" & LF);
                           Append (Buf, Ind & "      declare" & LF);
                           Append (Buf, Ind & "         Text : constant String := To_String (Ex_E.Name);" & LF);
                           Append (Buf, Ind & "         Len  : constant Natural := Text'Length;" & LF);
                           Append (Buf, Ind & "         pragma Unreferenced (Text, Len);" & LF);
                           Append (Buf, Ind & "         Take : Boolean := True;" & LF);
                           Append (Buf, Ind & "      begin" & LF);
                           if Has_Fl then
                              declare
                                 Fl : constant Element_Access := E.Look (1);
                              begin
                                 Append (Buf, Ind & "         Take := Cx_Fact_Count (P, "
                                   & Ctx_Const (To_String (Fl.Path)) & ", Text) "
                                   & Cmp_A (Fl.Id) & " " & To_String (Fl.Code) & ";" & LF);
                              end;
                           end if;
                           Append (Buf, Ind & "         if Take then" & LF);
                           if Mode = 0 then
                              Append (Buf, Ind & "            declare" & LF);
                              Append (Buf, Ind & "               procedure Exit_Proc is" & LF);
                              Append (Buf, To_String (E.Code) & LF);
                              Append (Buf, Ind & "               end Exit_Proc;" & LF);
                              Append (Buf, Ind & "            begin" & LF);
                              Append (Buf, Ind & "               Exit_Proc;" & LF);
                              Append (Buf, Ind & "            end;" & LF);
                           elsif Mode = 1 then
                              Append (Buf, Ind & "            declare" & LF);
                              Append (Buf, Ind & "               function Exit_Fn return Boolean is" & LF);
                              Append (Buf, To_String (E.Code) & LF);
                              Append (Buf, Ind & "               end Exit_Fn;" & LF);
                              Append (Buf, Ind & "            begin" & LF);
                              Append (Buf, Ind & "               if not Exit_Fn then Fail (P, ""a valid "
                                & Ada_Escape (To_String (Rules (Owner).Name)) & """); " & To_String (FA) & " end if;" & LF);
                              Append (Buf, Ind & "            end;" & LF);
                           else
                              declare
                                 Pr : constant Element_Access := E.Look (NLk);
                              begin
                                 Append (Buf, Ind & "            if not (Cx_Fact_Count (P, "
                                   & Ctx_Const (To_String (Pr.Path)) & ", Text) "
                                   & Cmp_A (Pr.Id) & " " & To_String (Pr.Code)
                                   & ") then Fail (P, ""a valid "
                                   & Ada_Escape (To_String (Rules (Owner).Name)) & """); " & To_String (FA) & " end if;" & LF);
                              end;
                           end if;
                           Append (Buf, Ind & "         end if;" & LF);
                           Append (Buf, Ind & "      end;" & LF);
                           Append (Buf, Ind & "   end loop;" & LF);
                           Append (Buf, Ind & "end;" & LF);
                        end;
                     elsif E.Op = B_Scope then
                        --  what is bound inside the rest of this sequence is gone at its end
                        Append (Buf, Ind & "Sc_" & Sid & "_" & Img (K) & " := P.Ncx;");
                        Cur_Scope := To_Unbounded_String ("Sc_" & Sid & "_" & Img (K));
                        Append (Buf, LF);
                     elsif E.Op = B_Switch then
                        if E.Path = Null_Unbounded_String then
                           Append (Buf, Ind & "Push_G (P, "
                             & Img (HBNF_Grammar.Switch_Index (To_String (E.Ctx))) & ");");
                        else
                           Append (Buf, Ind & "declare Gn : constant Natural := Grammar_Named (P.Text ("
                             & Tag_Var ("Cp", E.Ctx) & " .. " & Tag_Var ("Cp", E.Ctx) & " + "
                             & Tag_Var ("Cl", E.Ctx) & " - 1)); begin if Gn = 0 then P.Pos := "
                             & Tag_Var ("Cp", E.Ctx) & "; Fail (P, ""a grammar: "
                             & Ada_Escape (Switch_Names) & """); " & To_String (FA)
                             & " else Push_G (P, Gn); end if; end;");
                        end if;
                        Append (Buf, LF);
                     elsif E.Op = B_Guard then
                        --  the clause of a rule with numeric parameters applies
                        Append (Buf, Ind & "if not " & HBNF_Grammar.Render_Guard
                          (To_String (E.Ctx), Guard_Slot'Access,
                           "and then", "or else", "not ", "=", ">=", "<=")
                          & " then Fail (P, ""a number the rule takes""); " & To_String (FA) & " end if;");
                        Append (Buf, LF);
                     elsif E.Op = B_Spaces then
                        --  exactly that many spaces
                        Append (Buf, Ind & "declare Nn : constant Long_Long_Integer := "
                          & Frame_Expr (To_String (Rules (Owner).Name), To_String (E.Ctx))
                          & "; Ii : Long_Long_Integer := 0; begin"
                          & " while Ii < Nn and then P.Pos + Natural (Ii) <= Limit (P)"
                          & " and then P.Text (P.Pos + Natural (Ii)) = ' ' loop Ii := Ii + 1; end loop;"
                          & " if Ii /= Nn then Fail (P, ""the indentation""); " & To_String (FA)
                          & " end if; P.Pos := P.Pos + Natural (Nn); end;");
                        Append (Buf, LF);
                     elsif E.Op = B_Bol then
                        --  the position is the start of a line; nothing is consumed
                        Append (Buf, Ind & "if not (P.Pos = P.Text'First or else P.Text (P.Pos - 1) = ASCII.LF) then"
                          & " Fail (P, ""the beginning of a line""); " & To_String (FA) & " end if;");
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
                                       Append (Cond, " or else ");
                                    end if;
                                    Append (Cond, "P.G = " & Img (HBNF_Grammar.Switch_Index (Pre)));
                                    Fst := I + 1;
                                 end;
                              end if;
                           end loop;
                           Append (Buf, Ind & "if " & (if E.Path = Null_Unbounded_String then "not (" else "(") & To_String (Cond)
                             & ") then P.Failed := True; " & To_String (FA) & " end if;");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Eol then
                        --  a line feed, a carriage return or the end of the input follows
                        Append (Buf, Ind & "if not (P.Pos > Limit (P) or else P.Text (P.Pos) = ASCII.LF"
                          & " or else P.Text (P.Pos) = ASCII.CR) then"
                          & " Fail (P, ""the end of a line""); " & To_String (FA) & " end if;");
                        Append (Buf, LF);
                     elsif E.Op = B_Col_Test then
                        --  `x where (col = 6)`: a test of the column at this position
                        Append (Buf, Ind & "declare");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   Qc : Natural := P.Pos;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   Cc : Natural := 0;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "begin");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   while Qc > P.Text'First and then P.Text (Qc - 1) /= ASCII.LF and then P.Text (Qc - 1) /= ASCII.CR loop");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      Qc := Qc - 1;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      if Character'Pos (P.Text (Qc)) / 64 /= 2 then Cc := Cc + 1; end if;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   end loop;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   if not (" & HBNF_Grammar.Col_Condition_Text (To_String (E.Path), "ada")
                          & ") then Fail (P, ""a column where `" & To_String (E.Path) & "`""); " & To_String (FA) & " end if;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "end;");
                        Append (Buf, LF);
                     elsif E.Op = B_Col then
                        --  the column: the code points since the line began
                        Append (Buf, Ind & "declare Qq : Natural := P.Pos; Cc : Long_Long_Integer := 0; begin"
                          & " while Qq > P.Text'First and then P.Text (Qq - 1) /= ASCII.LF"
                          & " and then P.Text (Qq - 1) /= ASCII.CR loop Qq := Qq - 1;"
                          & " if Character'Pos (P.Text (Qq)) / 64 /= 2 then Cc := Cc + 1; end if; end loop;"
                          & " Frames.Replace_Element (Fb +"
                          & Natural'Image (Natural'Max (0, HBNF_Grammar.Slot_Of
                              (To_String (Rules (Owner).Name), To_String (E.Ctx))))
                          & ", Cc); end;");
                        Append (Buf, LF);
                     elsif E.Op = B_Both then
                        --  `a intersect b` and `x in ( "a" "b" )`: the text the element before matched is read again by the rule b (or is
                        --  one of the literals and rules written), ending where it ended; the parser is a copy, cut at Kk, and is put back
                        declare
                           Members : Element_Vectors.Vector;
                        begin
                           if E.Look.First_Element.Kind = Group then
                              Members := E.Look.First_Element.Items;
                           else
                              Members.Append (E.Look.First_Element);
                           end if;
                           Append (Buf, Ind & "declare");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Sv  : constant Parser := P;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Kk  : constant Natural := P.Pos;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   St  : Natural := Es_" & Sid & "_" & Img (Base_Of (K)) & ";");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   In_Set : Boolean := False;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "begin");
                           Append (Buf, LF);
                           if Skips then
                              Append (Buf, Ind & "   P.Pos := St;  Skip_Ws (P);  St := P.Pos;  P.Pos := Kk;");
                              Append (Buf, LF);
                           end if;
                           for X of Members loop
                              if X.Kind = Literal then
                                 if X.No_Case then
                                    raise Parse_Error with
                                      "rule `" & To_String (Rules (Owner).Name)
                                      & "` has a written set with a literal that ignores case, which the Ada backend does not generate";
                                 end if;
                                 Append (Buf, Ind & "   if not In_Set and then Kk - St =" & Natural'Image (Length (X.Lit))
                                   & " and then P.Text (St .. Kk - 1) = """ & Ada_Escape (To_String (X.Lit)) & """ then In_Set := True; end if;");
                                 Append (Buf, LF);
                              elsif X.Kind = Name then
                                 declare
                                    NM   : constant String := To_String (X.Name);
                                    Scan : constant String :=
                                      (if Is_Core (NM) then Scan_Fn (NM)
                                       elsif Is_Char_Rule (Rules, NM) then "Scan_" & Ada_Ident (NM)
                                       else "");
                                    J    : constant Natural := Find (Rules, NM);
                                 begin
                                    if Scan /= "" then
                                       Append (Buf, Ind & "   if not In_Set then declare N : constant Natural := "
                                         & (if Is_Core (NM) then Scan & " (P.Text.all, St, Kk - 1)"
                                            else Scan_Call (Rules, NM, "P.Text.all, St, Kk - 1"))
                                         & "; begin if N = Kk - St and then (N > 0 or else "
                                         & (if Is_Core (NM) then "False" else (if Can_Be_Empty (NM) then "True" else "False"))
                                         & ") then In_Set := True; end if; end; end if;");
                                       Append (Buf, LF);
                                    elsif J = 0 then
                                       raise Parse_Error with "`intersect` and a written set take rules that are defined, and `" & NM & "` is not";
                                    else
                                       Append (Buf, Ind & "   if not In_Set then");
                                       Append (Buf, LF);
                                       Append (Buf, Ind & "      P.Pos := St;  P.Last := Kk;");
                                       Append (Buf, LF);
                                       Append (Buf, Ind & "      declare V : " & Ada_Ident (NM) & "_Type := "
                                         & Rule_Call (To_String (Rules (Owner).Name), X) & "; begin"
                                         & " if not P.Failed and then P.Pos = Kk then In_Set := True; end if;"
                                         & (if Analyze (Rules, J).Kind in Struct | List
                                            then " Free_" & Ada_Ident (NM) & " (V);" else "")
                                         & " end;");
                                       Append (Buf, LF);
                                       Append (Buf, Ind & "      P := Sv;");
                                       Append (Buf, LF);
                                       Append (Buf, Ind & "   end if;");
                                       Append (Buf, LF);
                                    end if;
                                 end;
                              end if;
                           end loop;
                           Append (Buf, Ind & "   if not In_Set then Fail (P, """
                             & (if E.Look.First_Element.Kind = Group then "one of the words written"
                                else "text that is also `" & To_String (E.Look.First_Element.Name) & "`")
                             & """); " & To_String (FA) & " end if;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "end;");
                           Append (Buf, LF);
                        end;
                     elsif E.Op = B_Num then
                        --  the number the element before matched
                        Append (Buf, Ind & "declare Vv : Long_Long_Integer := 0; begin"
                          & " for Qq in Es_" & Sid & "_" & Img (Base_Of (K)) & " .. P.Pos - 1 loop"
                          & " Vv := Vv * 10 + Long_Long_Integer (Character'Pos (P.Text (Qq)) - 48); end loop;"
                          & " Frames.Replace_Element (Fb +"
                          & Natural'Image (Natural'Max (0, HBNF_Grammar.Slot_Of
                              (To_String (Rules (Owner).Name), To_String (E.Ctx))))
                          & ", Vv); end;");
                        Append (Buf, LF);
                     elsif E.Op = B_Val_Test then
                        --  `x where (v <= 65535)`: the number the element before matched, and the column it starts in
                        Append (Buf, Ind & "declare");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   Kq : constant Natural := P.Pos;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   St : Natural := Es_" & Sid & "_" & Img (Base_Of (K)) & ";");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   Vv, Cc : Long_Long_Integer := 0;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   Qq : Natural;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   Neg : Boolean := False;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "begin");
                        Append (Buf, LF);
                        if Skips and then not Blanks_Before (K) then
                           Append (Buf, Ind & "   P.Pos := St; Skip_Ws (P); St := P.Pos; P.Pos := Kq;");
                           Append (Buf, LF);
                        end if;
                        Append (Buf, Ind & "   Qq := St;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   if Qq < Kq and then P.Text (Qq) = '-' then Neg := True; Qq := Qq + 1; end if;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   while Qq < Kq and then P.Text (Qq) in '0' .. '9' loop"
                          & " Vv := Vv * 10 + Long_Long_Integer (Character'Pos (P.Text (Qq)) - 48); Qq := Qq + 1; end loop;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   if Neg then Vv := -Vv; end if;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   Qq := St;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   while Qq > P.Text'First and then P.Text (Qq - 1) /= ASCII.LF and then P.Text (Qq - 1) /= ASCII.CR loop");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      Qq := Qq - 1;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      if Character'Pos (P.Text (Qq)) / 64 /= 2 then Cc := Cc + 1; end if;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   end loop;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "   if not (" & HBNF_Grammar.Col_Condition_Text (To_String (E.Path), "ada")
                          & ") then P.Pos := St; Fail (P, ""a value where `" & To_String (E.Path) & "`""); P.Pos := Kq; " & To_String (FA) & " end if;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "end;");
                        Append (Buf, LF);
                     elsif E.Op in B_Not | B_And then
                        --  !x / &x: x is tried at this place and nothing is consumed
                        declare
                           Desc     : Unbounded_String;
                           First_El : Boolean := True;
                           Open     : Boolean := False;
                           procedure Close is
                           begin
                              if Open then
                                 Append (Buf, Ind & "      if Ok then Hit := True; end if;");
                                 Append (Buf, LF);
                                 Append (Buf, Ind & "   end if;");
                                 Append (Buf, LF);
                                 Open := False;
                              end if;
                           end Close;
                        begin
                           Append (Buf, Ind & "declare");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Sv  : constant Parser := P;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Hit : Boolean := False;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Ok  : Boolean;");
                           Append (Buf, LF);
                           Append (Buf, Ind & "   Hp  : Natural := 0;");
                           Append (Buf, LF);
                           if Skips then
                              Append (Buf, Ind & "   H1  : Natural := 0;");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Ind & "begin");
                           Append (Buf, LF);
                           --  Tested where the element before ended, then, if blanks stood there, after them.
                           if Skips then
                              Append (Buf, Ind & "   Skip_Ws (P);");
                              Append (Buf, LF);
                              Append (Buf, Ind & "   H1 := P.Pos;");
                              Append (Buf, LF);
                              Append (Buf, Ind & "   for Ps in 0 .. 1 loop");
                              Append (Buf, LF);
                              Append (Buf, Ind & "   exit when Hit or else (Ps = 1 and then H1 = Sv.Pos);");
                              Append (Buf, LF);
                              Append (Buf, Ind & "   Hp := (if Ps = 0 then Sv.Pos else H1);");
                           else
                              Append (Buf, Ind & "   Hp := P.Pos;");
                           end if;
                           Append (Buf, LF);
                           for X of E.Look loop
                              if X.Kind = Alt then
                                 Close;
                                 Append (Desc, " or ");
                              else
                                 if not Open then
                                    Append (Buf, Ind & "   if not Hit then");
                                    Append (Buf, LF);
                                    Append (Buf, Ind & "      Ok := True;  P.Pos := Hp;");
                                    Append (Buf, LF);
                                    Open := True;
                                    First_El := True;
                                 end if;
                                 if not First_El and then Skips then
                                    Append (Buf, Ind & "      if Ok then Skip_Ws (P); end if;");
                                    Append (Buf, LF);
                                 end if;
                                 First_El := False;
                                 if X.Kind = Literal then
                                    declare
                                       Lit : constant String := To_String (X.Lit);
                                    begin
                                       Append (Desc, "`" & Lit & "`");
                                       Append (Buf, Ind & "      if Ok then " & Lit_Fn (Owner, X.No_Case, Lit)
                                         & " (P, """ & Ada_Escape (Lit) & """);"
                                         & " if P.Failed then P.Failed := False; Ok := False; end if; end if;");
                                    end;
                                 else
                                    declare
                                       NM : constant String := To_String (X.Name);
                                       Scan : constant String :=
                                         (if Is_Core (NM) then Scan_Fn (NM)
                                          elsif Is_Char_Rule (Rules, NM)
                                          then "Scan_" & Ada_Ident (NM)
                                          else "");
                                    begin
                                       Append (Desc, NM);
                                       if Scan /= "" then
                                          Append (Buf, Ind & "      if Ok then declare N : constant Natural := "
                                            & (if Is_Core (NM) then Scan & " (P.Text.all, P.Pos, Limit (P))"
                                               else Scan_Call (Rules, NM, "P.Text.all, P.Pos, Limit (P)")) & "; begin"
                                            & " if N > 0 then P.Pos := P.Pos + N; else Ok := False; end if;"
                                            & " end; end if;");
                                       elsif Find (Rules, NM) = 0 then
                                          raise Parse_Error with
                                            "a lookahead (`!` or `&`) looks at a literal, a rule or "
                                            & "alternatives of those, and `" & NM & "` is not defined";
                                       else
                                          --  a phrase rule: parsed here and thrown away; the whole parser is put
                                          --  back below
                                          declare
                                             J : constant Natural := Find (Rules, NM);
                                          begin
                                             Append (Buf, Ind & "      if Ok then declare V : "
                                               & Ada_Ident (NM) & "_Type := "
                                               & Rule_Call (To_String (Rules (Owner).Name), X) & "; begin"
                                               & " if P.Failed then P.Failed := False; Ok := False; end if;"
                                               & (if Analyze (Rules, J).Kind in Struct | List
                                                  then " Free_" & Ada_Ident (NM) & " (V);" else "")
                                               & " end; end if;");
                                          end;
                                       end if;
                                    end;
                                 end if;
                                 Append (Buf, LF);
                              end if;
                           end loop;
                           Close;
                           if Skips then
                              Append (Buf, Ind & "   end loop;");
                              Append (Buf, LF);
                           end if;
                           Append (Buf, Ind & "   P := Sv;");
                           Append (Buf, LF);
                           if E.Op = B_Not then
                              Append (Buf, Ind & "   if Hit then Fail (P, ""something other than "
                                & Ada_Escape (To_String (Desc)) & """); " & To_String (FA) & " end if;");
                           else
                              Append (Buf, Ind & "   if not Hit then Fail (P, """
                                & Ada_Escape (To_String (Desc)) & """); " & To_String (FA) & " end if;");
                           end if;
                           Append (Buf, LF);
                           Append (Buf, Ind & "end;");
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
         for Q in reverse First .. Last loop
            if Els (Q).Kind = Block and then Els (Q).Op = B_Scope then
               Append (Buf, Ind & "Cx_Scope_End (P, Sc_" & Sid & "_" & Img (Q) & ");");
               Append (Buf, LF);
            end if;
         end loop;
         if Wrapped then
            Append (Buf, Ind & "end;");
            Append (Buf, LF);
         end if;
         Ovr_N := Ovr_Was;
      end Emit_Seq;

      --  Emit a backtracking alternation over the Alt-separated branches in
      --  Els.  Each branch runs in its own `declare` block with a fresh R, so a
      --  partial match never leaves stale fields; a failed branch restores
      --  P.Pos (via the caller's Save) and falls to the next, a successful one
      --  returns R directly.  After the last branch fails, control falls
      --  through for the caller's own failure handling.
      procedure Emit_Alternation
        (Owner : Natural;
         Els : Element_Vectors.Vector; TN : String;
         Buf : in out U; Ind : String := "         ";
         Alloc_Records : Boolean := False) is
         N  : constant Natural := Natural (Els.Length);
         Bs : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (Els);
         Lbl, Old_FA : Unbounded_String;
         --  Alternatives that begin alike read the shared elements once, then try their own rests in the
         --  order written (HBNF_Lookahead.Factor; a run may hold runs).
         Pl : constant HBNF_Lookahead.Plan := HBNF_Lookahead.Factor
             (Els, Enable => not (for some E of Els => E.Kind = Block and then E.Op in B_Tree | B_Yield));

         --  The tail of a leaf: its guard, its number, the return of the record Rec ("R." or "R2_n.").
         procedure Finish (Br : Natural; Rec : String) is
         begin
            --  First match wins: this branch is taken only if the next
            --  code point can follow the choice.
            if Bs (Br).Last < N and then Els (Bs (Br).Last + 1).Kind = Alt
              and then Els (Bs (Br).Last + 1).Guard /= 0
            then
               declare
                  G : constant String := Natural'Image (Els (Bs (Br).Last + 1).Guard);
               begin
                  Append (Buf, Ind & "   declare");
                  Append (Buf, LF);
                  Append (Buf, Ind & "      Sv : constant Natural := P.Pos;");
                  Append (Buf, LF);
                  Append (Buf, Ind & "      Ok : Boolean;");
                  Append (Buf, LF);
                  Append (Buf, Ind & "   begin");
                  Append (Buf, LF);
                  if Rules (Owner).Whitespace /= Null_Unbounded_String then
                     Append (Buf, Ind & "      Skip_Ws (P);");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, Ind & "      Ok := Guard_" & G (G'First + 1 .. G'Last)
                    & " (P.Text.all, P.Pos);");
                  Append (Buf, LF);
                  Append (Buf, Ind & "      P.Pos := Sv;");
                  Append (Buf, LF);
                  Append (Buf, Ind & "      if not Ok then Fail (P, ""what can "
                    & "follow here""); " & To_String (FA) & " end if;");
                  Append (Buf, LF);
                  Append (Buf, Ind & "   end;");
                  Append (Buf, LF);
               end;
            end if;
            if Struct_Alt (Rules (Owner), Analyze (Rules, Owner))
              and then not Ends_Tree (Els, Bs (Br).First, Bs (Br).Last)
            then
               Append (Buf, Ind & "   " & Rec & "Alt_No := " & Img (Br) & ";");
               Append (Buf, LF);
            end if;
            Append (Buf, Ind & "   return " & Rec (Rec'First .. Rec'Last - 1) & ";");
            Append (Buf, LF);
         end Finish;

         --  Node Un, reading into the record Rec ("R." or "R2_n."), with Fail the goto of where it goes
         --  when none of it matches.  A run reads the shared elements, then tries its kids in turn: all
         --  but the last on a copy, which is dropped when the kid fails.
         procedure Node (Un : Positive; Rec, Fail : String) is
            Nd : constant HBNF_Lookahead.Unit := Pl.Units (Un);
            Save_FA : constant Unbounded_String := FA;
         begin
            FA := To_Unbounded_String (Fail);
            if Nd.Kind in HBNF_Lookahead.Leaf then
               if Nd.First <= Nd.Last then
                  Emit_Seq (Owner, Els, Nd.First, Nd.Last, Rec, Buf, Ind & "   ", Alloc_Records);
               end if;
               Finish (Nd.Br, Rec);
               FA := Save_FA;
               return;
            end if;
            Emit_Seq (Owner, Els, Nd.First, Nd.Last, Rec, Buf, Ind & "   ", Alloc_Records);
            Append (Buf, Ind & "   declare");
            Append (Buf, LF);
            Append (Buf, Ind & "      Pf : constant Natural := P.Pos;"
              & (if Ctx_On then "  Cxf : constant Natural := P.Ncx;" else ""));
            Append (Buf, LF);
            Append (Buf, Ind & "   begin");
            Append (Buf, LF);
            declare
               Q  : Natural := 0;
               NK : constant Natural := Natural (Nd.Kids.Length);
            begin
               for Kid of Nd.Kids loop
                  Q := Q + 1;
                  Lbl_No := Lbl_No + 1;
                  declare
                     Inner : constant String := "Alt_Fail_" & Img (Lbl_No);
                     Copy  : constant String := "R" & Img (Lbl_No);
                  begin
                     if Q < NK then
                        Append (Buf, Ind & "      declare");
                        Append (Buf, LF);
                        Append (Buf, Ind & "         " & Copy & " : " & TN & " := " & Rec (Rec'First .. Rec'Last - 1) & ";");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      begin");
                        Append (Buf, LF);
                        Node (Kid, Copy & ".", "goto " & Inner & ";");
                        Append (Buf, Ind & "         <<" & Inner & ">> null;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      end;");
                        Append (Buf, LF);
                        Append (Buf, Ind & "      P.Failed := False; P.Pos := Pf;" & (if Ctx_On then " P.Ncx := Cxf;" else ""));
                        Append (Buf, LF);
                     else
                        Node (Kid, Rec, "goto " & Inner & ";");
                        Append (Buf, Ind & "      <<" & Inner & ">> null;");
                        Append (Buf, LF);
                     end if;
                  end;
               end loop;
            end;
            Append (Buf, Ind & "   end;");
            Append (Buf, LF);
            FA := Save_FA;
         end Node;
      begin
         for Top_U of Pl.Top loop
            Lbl_No := Lbl_No + 1;
            Lbl := To_Unbounded_String ("Alt_Fail_" & Img (Lbl_No));
            Old_FA := FA;
            Append (Buf, Ind & "declare");
            Append (Buf, LF);
            Append (Buf, Ind & "   R : " & TN & ";");
            Append (Buf, LF);
            Append (Buf, Ind & "begin");
            Append (Buf, LF);
            Node (Top_U, "R.", "goto " & To_String (Lbl) & ";");
            Append (Buf, Ind & "   <<" & To_String (Lbl) & ">> null;");
            Append (Buf, LF);
            Append (Buf, Ind & "end;");
            Append (Buf, LF);
            --  reached only when the branch failed: the next one starts where this began
            Append (Buf, Ind & "P.Failed := False; P.Pos := Save;" & (if Ctx_On then " P.Ncx := Save_Cx;" else ""));
            Append (Buf, LF);
            FA := Old_FA;
         end loop;
      end Emit_Alternation;

      --  A rule that declares a value (`name :: Type = ...`) or holds an `%emit`: a function that runs its pattern and returns the
      --  value, with no tree node (CONTEXTS.md and ABNF.md, "Values at recognition").  `%emit{ code }` is the author's own Ada,
      --  run where its place in the sequence is reached, `$$` the value being made, each element a local variable of its rule's
      --  name.  Ordered choices and repetitions give back what they read and put back what `rollback { name : Type }` names.
      procedure Emit_Valued (Idx : Natural; Buf : in out U) is
         R   : constant Rule := Rules (Idx);
         RN  : constant String := To_String (R.Name);
         Lbl : Natural := 0;
         Seen : String_Vectors.Vector;
         Rb  : String_Vectors.Vector;     --  the names `rollback { }` lists
         Rbt : String_Vectors.Vector;     --  and their types

         procedure Unsupported (What : String) is
         begin
            raise Parse_Error with "rule `" & RN & "` runs an %emit, and " & What & " is not generated for Ada in such a rule yet";
         end Unsupported;

         function Fresh return String is
         begin
            Lbl := Lbl + 1;
            return Img (Lbl);
         end Fresh;

         --  `$$` is the value the rule is making
         function Code_Of (Text : String) return String is
            Res : U;
            K   : Natural := Text'First;
         begin
            while K <= Text'Last loop
               if K < Text'Last and then Text (K) = '$' and then Text (K + 1) = '$' then
                  Append (Res, "Rv");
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
               Append (S, " Rb" & Tag & "_" & Img (K) & " : constant " & To_String (Rbt (K)) & " := " & To_String (Rb (K)) & ";");
            end loop;
            return To_String (S);
         end Save;

         function Restore (Tag : String) return String is
            S : U;
         begin
            for K in 1 .. Natural (Rb.Length) loop
               Append (S, To_String (Rb (K)) & " := Rb" & Tag & "_" & Img (K) & "; ");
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
                     J : constant Natural := Find (Rules, N);
                  begin
                     if not Seen.Contains (E.Name) then
                        Seen.Append (E.Name);
                        Append (Buf, "      " & Ada_Field (N) & " : "
                          & (if J > 0 and then Emit_Value_Type (Rules (J)) /= "" then Ret_Type (J)
                             else Ada_Type_Of (Rules, N)) & ";" & LF);
                     end if;
                  end;
               end if;
            end loop;
         end Locals;

         procedure Gen (V : Element_Vectors.Vector; F, L : Natural; Fail, Ind : String);

         --  One occurrence of E; Fail is where a failure goes.
         procedure One (E : Element_Access; Fail, Ind : String) is
            Old_FA : constant Unbounded_String := FA;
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
                           Append (Buf, Ind & "Skip_Ws (P);" & LF);
                        end if;
                        Append (Buf, Ind & Ada_Field (N) & " := Parse_" & Ada_Ident (N) & " (P);" & LF);
                        Append (Buf, Ind & "if P.Failed then " & Fail & " end if;" & LF);
                     else
                        FA := To_Unbounded_String (Fail);
                        Emit_Seq (Idx, Single, 1, 1, "", Buf, Ind);
                        FA := Old_FA;
                     end if;
                  end;
               when Block =>
                  if E.Op = B_Emit then
                     Append (Buf, Ind & "begin" & LF & Ind & "   " & Code_Of (To_String (E.Code)) & LF & Ind & "end;" & LF);
                  else
                     Unsupported ("a `" & HBNF_Grammar.Block_Op'Image (E.Op) & "` element");
                  end if;
               when Literal | Char_Range =>
                  FA := To_Unbounded_String (Fail);
                  Emit_Seq (Idx, Single, 1, 1, "", Buf, Ind);
                  FA := Old_FA;
               when others =>
                  Unsupported ("this kind of element");
            end case;
         end One;

         --  E as often as its bounds say; a part that fails gives back what it took, and the loop ends
         procedure Elem (E : Element_Access; Fail, Ind : String) is
         begin
            if E.Min = 1 and then E.Max = 1 then
               One (E, Fail, Ind);
               return;
            end if;
            declare
               Id : constant String := Fresh;
            begin
               Append (Buf, Ind & "declare" & LF
                 & Ind & "   Cnt_" & Id & " : Natural := 0;" & LF
                 & Ind & "begin" & LF
                 & Ind & "   loop" & LF
                 & Ind & "      declare" & LF
                 & Ind & "         Sv_" & Id & " : constant Natural := P.Pos;" & To_String (Unbounded_String'(To_Unbounded_String (Save ("l" & Id)))) & LF
                 & Ind & "      begin" & LF);
               if E.Max >= 0 then
                  Append (Buf, Ind & "         exit when Cnt_" & Id & " >= " & Img (Natural (E.Max)) & ";" & LF);
               end if;
               One (E, "goto Rf_" & Id & ";", Ind & "         ");
               Append (Buf, Ind & "         Cnt_" & Id & " := Cnt_" & Id & " + 1;" & LF
                 & Ind & "         exit when P.Pos = Sv_" & Id & ";" & LF
                 & Ind & "         goto Rn_" & Id & ";" & LF
                 & Ind & "         <<Rf_" & Id & ">> P.Failed := False;  P.Pos := Sv_" & Id & ";  " & Restore ("l" & Id) & "exit;" & LF
                 & Ind & "         <<Rn_" & Id & ">> null;" & LF
                 & Ind & "      end;" & LF
                 & Ind & "   end loop;" & LF);
               if E.Min > 0 then
                  Append (Buf, Ind & "   if Cnt_" & Id & " < " & Img (E.Min) & " then " & Fail & " end if;" & LF);
               end if;
               Append (Buf, Ind & "end;" & LF);
            end;
         end Elem;

         procedure Seq_Range (V : Element_Vectors.Vector; St, En : Natural; Fail, Ind : String) is
         begin
            for K in St .. En loop
               Elem (V (K), Fail, Ind);
            end loop;
         end Seq_Range;

         --  V (F .. L): the alternatives are tried in order; one that fails gives back its input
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
               Append (Buf, Ind & "declare" & LF
                 & Ind & "   As_" & Id & " : constant Natural := P.Pos;" & Save ("a" & Id) & LF
                 & Ind & "begin" & LF);
               for Br of Bs loop
                  N := N + 1;
                  if N < Natural (Bs.Length) then
                     Append (Buf, Ind & "   begin" & LF);
                     Seq_Range (V, Br.First, Br.Last, "goto An_" & Id & "_" & Img (N) & ";", Ind & "      ");
                     Append (Buf, Ind & "      goto Ad_" & Id & ";" & LF
                       & Ind & "   end;" & LF
                       & Ind & "   <<An_" & Id & "_" & Img (N) & ">> P.Failed := False;  P.Pos := As_" & Id & ";  "
                       & Restore ("a" & Id) & LF);
                  else
                     Seq_Range (V, Br.First, Br.Last, Fail, Ind & "   ");
                  end if;
               end loop;
               Append (Buf, Ind & "   <<Ad_" & Id & ">> null;" & LF & Ind & "end;" & LF);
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
                     C    : Natural := 0;
                  begin
                     for Q in Item'Range loop
                        if Item (Q) = ':' then
                           C := Q;
                           exit;
                        end if;
                     end loop;
                     if Item /= "" then
                        if C = 0 then
                           Unsupported ("`rollback { " & Item & " }` without a type (Ada writes `rollback { " & Item & " : Integer }`)");
                        end if;
                        Rb.Append (To_Unbounded_String (Ada.Strings.Fixed.Trim (Item (Item'First .. C - 1), Ada.Strings.Both)));
                        Rbt.Append (To_Unbounded_String (Ada.Strings.Fixed.Trim (Item (C + 1 .. Item'Last), Ada.Strings.Both)));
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
         Append (Buf, "      Rv : " & Ret_Type (Idx) & ";" & LF
           & "      Start : constant Natural := P.Pos;" & LF);
         Locals (R.Pattern);
         Append (Buf, "   begin" & LF);
         Gen (R.Pattern, 1, Natural (R.Pattern.Length), "goto Rule_Fail;", "      ");
         Append (Buf, "      return Rv;" & LF
           & "      <<Rule_Fail>> P.Pos := Start;" & LF
           & "      return Rv;" & LF);
      end Emit_Valued;

      procedure Emit_Rule_Decl (Idx : Natural; Buf : in out U) is
         R        : constant Rule := Rules (Idx);
         P        : constant Element_Vectors.Vector := R.Pattern;
         TN       : constant String := Ada_Ident (To_String (R.Name)) & "_Type";
         Delegate : constant Boolean :=
           Natural (P.Length) = 1 and then P (1).Kind = HBNF_Grammar.Name
             and then P (1).Min = 1 and then P (1).Max = 1
             and then not Is_Core (To_String (P (1).Name))
             and then not Is_Char_Rule (Rules, To_String (R.Name));
      begin
         if not Delegate then
            Append (Buf, "   R : " & TN & ";");
            Append (Buf, LF);
            if Natural (P.Length) = 1
              and then (P (1).Min /= 1 or else P (1).Max /= 1)
              and then P (1).Kind = HBNF_Grammar.Group
            then
               Append (Buf, "   Save : Natural;");
               Append (Buf, LF);
               if Ctx_On then
                  Append (Buf, "   Save_Cx : Natural;");
                  Append (Buf, LF);
               end if;
            end if;
         end if;
      end Emit_Rule_Decl;

      procedure Emit_Rule_Parser (Idx : Natural; Buf : in out U) is
         R  : constant Rule := Rules (Idx);
         P  : constant Element_Vectors.Vector := R.Pattern;
         NM : constant String := To_String (R.Name);
         TN : constant String := Ada_Ident (NM) & "_Type";
         Is_List : constant Boolean := Natural (P.Length) = 1
           and then (P (1).Min /= 1 or else P (1).Max /= 1);
         Is_Yield : constant Boolean := (for some E of P => E.Kind = Block and then E.Op = B_Yield);
         Is_Enum : constant Boolean := not Is_List and then not Is_Yield and then Is_Pure_Literal_Alt (P);
         SU : constant String := (if not Is_List and then not Is_Yield then Scalar_Union_Type (Rules, P) else "");
         Old_FA : Unbounded_String;

         --  The lines that run a scanner at the position and, when it matched,
         --  yield the text: a char rule, or a scanner action (a built-in scanner or the
         --  stub for C code this backend cannot run).
         procedure Emit_Scan_Text (Call, Desc : String) is
         begin
            Append (Buf, "      declare");
            Append (Buf, LF);
            Append (Buf, "         N : constant Natural := " & Call & ";");
            Append (Buf, LF);
            Append (Buf, "      begin");
            Append (Buf, LF);
            if R.Jet_Code /= Null_Unbounded_String
              or else not Can_Be_Empty (NM)
            then
               Append (Buf, "         if N = 0 then Fail (P, """ & Desc & """); return R; end if;");
               Append (Buf, LF);
            end if;
            Append (Buf, "         R := To_Unbounded_String (P.Text (P.Pos .. P.Pos + N - 1));");
            Append (Buf, LF);
            Append (Buf, "         P.Pos := P.Pos + N;");
            Append (Buf, LF);
            Append (Buf, "         return R;");
            Append (Buf, LF);
            Append (Buf, "      end;");
            Append (Buf, LF);
         end Emit_Scan_Text;

         --  The condition that literal L is at the position: a keyword by the
         --  `word` scanner (so `in` never matches `input`), any other literal
         --  by its bytes; in any case for a %i literal.
         function Lit_At (L : Element_Access) return String is
            S  : constant String := To_String (L.Lit);
            NL : constant String := Img (S'Length);
            Sl : constant String := "P.Text (P.Pos .. P.Pos + " & NL & " - 1)";
            Eq : constant String :=
              (if L.No_Case
               then "Ada.Strings.Equal_Case_Insensitive (" & Sl & ", """
                    & Ada_Escape (S) & """)"
               else Sl & " = """ & Ada_Escape (S) & """");
         begin
            if Is_Keyword_Lit (S) then
               return "Scan_Word (P.Text.all, P.Pos, Limit (P)) = " & NL
                 & " and then " & Eq;
            end if;
            return "P.Pos + " & NL & " - 1 <= Limit (P) and then " & Eq
              & (if HBNF_Grammar.Boundary_Literal (S) and then Rules (Idx).Whitespace /= Null_Unbounded_String
                 then " and then Lit_End (P, " & NL & ")" else "");
         end Lit_At;
      begin
         FA := To_Unbounded_String ("return R;");
         if Is_Char_Rule (Rules, NM) then
            --  A char rule is a scanner: run it here and capture the text.
            Emit_Scan_Text (Scan_Call (Rules, NM, "P.Text.all, P.Pos, Limit (P)"), NM);
            return;
         end if;
         if R.Jet_Code /= Null_Unbounded_String then
            --  A scanner action: its scanner (a built-in) or the stub for hand-written C.
            Emit_Scan_Text (Jet_Fn (NM) & " (P.Text.all, P.Pos, Limit (P))", "a " & NM);
            return;
         end if;
         if Is_List then
            declare
               E      : constant Element_Access := P (1);
               --  A list of a single rule reference: `1*name` or `*( name )`.
               Simple : constant Unbounded_String :=
                 (if E.Kind = HBNF_Grammar.Name then E.Name
                  elsif E.Kind = HBNF_Grammar.Group
                    and then Natural (E.Items.Length) = 1
                    and then E.Items (1).Kind = HBNF_Grammar.Name
                  then E.Items (1).Name
                  else Null_Unbounded_String);
               --  A group of literals only, `0*1( "log" )`, has no fields:
               --  its entries are strings, as the type declaration says.
               function Has_Name (V : Element_Vectors.Vector) return Boolean is
                 (for some X of V =>
                    (X.Kind = HBNF_Grammar.Name and then not Is_Hidden (To_String (X.Name)))
                    or else (X.Kind = HBNF_Grammar.Group
                             and then Has_Name (X.Items)));
               Elem : constant String :=
                 (if Simple /= Null_Unbounded_String
                  then Ada_Type_Of (Rules, To_String (Simple))
                  elsif E.Kind = HBNF_Grammar.Group and then not Has_Name (E.Items)
                  then "Unbounded_String"
                  else Ada_Ident (NM) & "_Entry");
            begin
               if E.Min > 0 then
                  --  Repetition bounds, as the C backend enforces them.
                  Append (Buf, "      declare");
                  Append (Buf, LF);
                  Append (Buf, "         Start : constant Natural := P.Pos;");
                  Append (Buf, LF);
                  Append (Buf, "      begin");
                  Append (Buf, LF);
               end if;
               if Simple /= Null_Unbounded_String then
                  --  PEG's `*`: stop at the end of input and at the first
                  --  element that fails, with the position restored; the
                  --  caller then decides.
                  Append (Buf, "      loop");
                  Append (Buf, LF);
                  if E.Max >= 0 then
                     Append (Buf, "         exit when Natural (R.Length) >= "
                       & Img (Natural (E.Max)) & ";");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "         declare");
                  Append (Buf, LF);
                  Append (Buf, "            Start : constant Natural := P.Pos;");
                  Append (Buf, LF);
                  if Ctx_On then
                     Append (Buf, "            Cx_St : constant Natural := P.Ncx;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "         begin");
                  Append (Buf, LF);
                  if R.Whitespace /= Null_Unbounded_String then
                     Append (Buf, "            Skip_Ws (P);");
                     Append (Buf, LF);
                  end if;
                  if not Repeated_Body_Nullable (Rules, E) then
                     Append (Buf, "            if P.Pos > Limit (P) then P.Pos := Start; exit; end if;");
                     Append (Buf, LF);
                  end if;
                  if Is_Core (To_String (Simple)) then
                     --  A list of a core type (`*word`): read the text in
                     --  place; there is no Parse_ function for a core type.
                     Append (Buf, "            declare");
                     Append (Buf, LF);
                     Append (Buf, "               N : constant Natural := "
                       & Scan_Here (To_String (Simple)) & ";");
                     Append (Buf, LF);
                     Append (Buf, "            begin");
                     Append (Buf, LF);
                     Append (Buf, "               if N = 0"
                       & Scalar_Reject (To_String (Simple))
                       & " then P.Pos := Start; exit; end if;");
                     Append (Buf, LF);
                     Append (Buf, "               R.Append ("
                       & Scalar_Value (To_String (Simple)) & ");");
                     Append (Buf, LF);
                     Append (Buf, "               P.Pos := P.Pos + N;");
                     Append (Buf, LF);
                     Append (Buf, "            end;");
                  elsif Is_Struct (To_String (Simple)) then
                     Append (Buf, "            declare V : " & Ada_Ident (To_String (Simple))
                       & "_Type := " & Rule_Call (To_String (R.Name), To_String (Simple), E) & "; begin"
                       & " if P.Failed then P.Failed := False; P.Pos := Start;" & (if Ctx_On then " P.Ncx := Cx_St;" else "") & " exit; end if;"
                       & " R.Append (new " & Ada_Ident (To_String (Simple)) & "_Type'(V)); end;");
                  elsif Alias_Record (Rules, To_String (Simple)) /= 0 then
                     Append (Buf, "            declare V : " & Ada_Ident (To_String (Simple))
                       & "_Type := " & Rule_Call (To_String (R.Name), To_String (Simple), E) & "; begin"
                       & " if P.Failed then P.Failed := False; P.Pos := Start;" & (if Ctx_On then " P.Ncx := Cx_St;" else "") & " exit; end if;"
                       & " R.Append (new "
                       & Ada_Ident
                           (To_String
                              (Rules (Leaf_Record (Rules, To_String (Simple))).Name))
                       & "_Type'(V)); end;");
                  else
                     Append (Buf, "            declare V : " & Elem & " := "
                       & Rule_Call (To_String (R.Name), To_String (Simple), E) & "; begin"
                       & " if P.Failed then P.Failed := False; P.Pos := Start;" & (if Ctx_On then " P.Ncx := Cx_St;" else "") & " exit; end if;"
                       & " R.Append (V); end;");
                  end if;
                  Append (Buf, LF);
                  --  What is repeated can match nothing: an iteration that
                  --  did not advance would match the same nothing again.
                  if Repeated_Body_Nullable (Rules, E) then
                     Append (Buf, "            exit when P.Pos = Start;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "         end;");
                  Append (Buf, LF);
                  Append (Buf, "      end loop;");
                  Append (Buf, LF);
               elsif E.Kind = Group then
                  Append (Buf, "      loop");
                  Append (Buf, LF);
                  if E.Max >= 0 then
                     Append (Buf, "         exit when Natural (R.Length) >= "
                       & Img (Natural (E.Max)) & ";");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "         Save := P.Pos;" & (if Ctx_On then "  Save_Cx := P.Ncx;" else ""));
                  Append (Buf, LF);
                  Append (Buf, "         declare");
                  Append (Buf, LF);
                  Append (Buf, "            E : " & Elem & ";");
                  Append (Buf, LF);
                  Append (Buf, "            Matched : Boolean := False;");
                  Append (Buf, LF);
                  Append (Buf, "         begin");
                  Append (Buf, LF);
                  declare
                     St : Natural := 1;
                     Br : Natural := 0;
                  begin
                     for K in 1 .. Natural (E.Items.Length) + 1 loop
                        if K > Natural (E.Items.Length)
                          or else E.Items (K).Kind = Alt
                        then
                           Br := Br + 1;
                           if St <= K - 1 then
                              --  Left recursion, as a loop: the first entry
                              --  is a base, each later one a tail.
                              Append (Buf, "            if not Matched"
                                & (if R.Left_Bases = 0 then ""
                                   elsif Br <= R.Left_Bases
                                   then " and then R.Is_Empty"
                                   else " and then not R.Is_Empty")
                                & " then");
                              Append (Buf, LF);
                              Append (Buf, "               declare");
                              Append (Buf, LF);
                              Append (Buf, "                  El : " & Elem & ";");
                              Append (Buf, LF);
                              Append (Buf, "               begin");
                              Append (Buf, LF);
                              Lbl_No := Lbl_No + 1;
                              Old_FA := FA;
                              FA := To_Unbounded_String ("goto Ent_Fail_" & Img (Lbl_No) & ";");
                              Cur_TN := To_Unbounded_String (Ada_Ident (To_String (Rules (Idx).Name)) & "_Entry");
                              Emit_Seq (Idx, E.Items, St, K - 1, "El.",
                                        Buf, "                  ", True);
                              FA := Old_FA;
                              if Entry_Alt (R, Analyze (Rules, Idx))
                                and then not Ends_Tree (E.Items, St, K - 1)
                              then
                                 Append (Buf, "                  El.Alt_No := " & Img (Br) & ";");
                                 Append (Buf, LF);
                              end if;
                              Append (Buf, "                  E := El; Matched := True;");
                              Append (Buf, LF);
                              Append (Buf, "                  <<Ent_Fail_" & Img (Lbl_No) & ">> null;");
                              Append (Buf, LF);
                              Append (Buf, "               end;");
                              Append (Buf, LF);
                              Append (Buf, "               if P.Failed then P.Failed := False; P.Pos := Save;"
                                & (if Ctx_On then " P.Ncx := Save_Cx;" else "") & " end if;");
                              Append (Buf, LF);
                              Append (Buf, "            end if;");
                              Append (Buf, LF);
                           end if;
                           St := K + 1;
                        end if;
                     end loop;
                  end;
                  Append (Buf, "            exit when not Matched;");
                  Append (Buf, LF);
                  if Has_Span (Analyze (Rules, Idx)) then
                     if R.Whitespace /= Null_Unbounded_String then
                        Append (Buf, "            declare K : constant Natural := P.Pos; begin"
                          & " P.Pos := Save; Skip_Ws (P); E.Span_Start := P.Pos - 1; P.Pos := K; end;");
                     else
                        Append (Buf, "            E.Span_Start := Save - 1;");
                     end if;
                     Append (Buf, LF);
                     Append (Buf, "            E.Span_End := P.Pos - 1;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "            R.Append (E);");
                  Append (Buf, LF);
                  if Repeated_Body_Nullable (Rules, E) then
                     Append (Buf, "            exit when P.Pos = Save;");
                     Append (Buf, LF);
                  end if;
                  Append (Buf, "         end;");
                  Append (Buf, LF);
                  Append (Buf, "      end loop;");
                  Append (Buf, LF);
               end if;
               if E.Min > 0 then
                  Append (Buf, "         if Natural (R.Length) < " & Img (E.Min)
                    & " then P.Pos := Start; Fail (P, ""a " & NM & """); return R; end if;");
                  Append (Buf, LF);
                  Append (Buf, "      end;");
                  Append (Buf, LF);
               end if;
               Append (Buf, "      return R;");
               Append (Buf, LF);
            end;
         elsif Is_Enum then
            --  Each alternative matches its literal at the position, in order:
            --  a keyword by the `word` scanner, any other literal by its bytes.
            Append (Buf, "      if P.Pos > Limit (P) then Fail (P, ""a " & TN & """); return R; end if;");
            Append (Buf, LF);
            declare
               Lits   : String_Vectors.Vector;
               Names  : String_Vectors.Vector;
               St     : Natural := 1;
               Branch : Natural := 0;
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

               St := 1;
               for K in 1 .. Natural (P.Length) + 1 loop
                  if K > Natural (P.Length) or else P (K).Kind = Alt then
                     if St <= K - 1 and then P (St).Kind = Literal then
                        Append (Buf, (if Branch = 0 then "      if " else "      elsif ")
                          & Lit_At (P (St)) & " then");
                        Append (Buf, LF);
                        Append (Buf, "         R := " & Ada_Ident (NM) & "_"
                          & To_String (Names (Branch + 1))
                          & "; P.Pos := P.Pos + "
                          & Img (To_String (P (St).Lit)'Length) & ";");
                        Append (Buf, LF);
                        Branch := Branch + 1;
                     end if;
                     St := K + 1;
                  end if;
               end loop;
            end;
            Append (Buf, "      else Fail (P, """);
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
                        Append (Buf, "`" & Ada_Escape (To_String (P (St).Lit)) & "`");
                        First := False;
                     end if;
                     St := K + 1;
                  end if;
               end loop;
            end;
            Append (Buf, """); end if;");
            Append (Buf, LF);
            Append (Buf, "      return R;");
            Append (Buf, LF);
         elsif Natural (P.Length) = 1 and then P (1).Kind = Name then
            if Is_Core (To_String (P (1).Name)) then
               declare
                  CN : constant String := To_String (P (1).Name);
               begin
                  Append (Buf, "      declare");
                  Append (Buf, LF);
                  Append (Buf, "         N : constant Natural := " & Scan_Here (CN) & ";");
                  Append (Buf, LF);
                  Append (Buf, "      begin");
                  Append (Buf, LF);
                  Append (Buf, "         if N = 0" & Scalar_Reject (CN)
                    & " then Fail (P, """ & Core_Desc (CN) & """); return R; end if;");
                  Append (Buf, LF);
                  Append (Buf, "         R := " & Scalar_Value (CN)
                    & "; P.Pos := P.Pos + N;");
                  Append (Buf, LF);
                  Append (Buf, "         return R;");
                  Append (Buf, LF);
                  Append (Buf, "      end;");
                  Append (Buf, LF);
               end;
            elsif HBNF_Grammar.Except_Operand (NM) /= "" then
               --  `X = A - B` with a phrase on a side: parse A; then try B on
               --  exactly the text A matched (the input ends where A did, and
               --  B must end there too).  If it does, X does not match.
               declare
                  A : constant String := To_String (P (1).Name);
                  B : constant String := HBNF_Grammar.Except_Operand (NM);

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

                  function Owns (Nm : String) return Boolean is
                     J : constant Natural := Find (Rules, Chase (Nm));
                  begin
                     return J /= 0
                       and then Analyze (Rules, J).Kind in Struct | List;
                  end Owns;
               begin
                  Append (Buf, "      declare" & LF);
                  Append (Buf, "         Save : constant Natural := P.Pos;" & LF);
                  Append (Buf, "         R    : " & Ada_Ident (NM) & "_Type := Parse_"
                    & Ada_Ident (A) & " (P);" & LF);
                  Append (Buf, "         Stop : constant Natural := P.Pos;" & LF);
                  Append (Buf, "         Keep : constant Natural := P.Last;" & LF);
                  Append (Buf, "         Same : Boolean := False;" & LF);
                  Append (Buf, "         Tmp  : " & Ada_Ident (B) & "_Type;" & LF);
                  Append (Buf, "      begin" & LF);
                  Append (Buf, "         if P.Failed then return R; end if;" & LF);
                  Append (Buf, "         P.Pos := Save;" & LF);
                  Append (Buf, "         P.Last := Stop;" & LF);
                  Append (Buf, "         Tmp := Parse_" & Ada_Ident (B) & " (P);" & LF);
                  Append (Buf, "         if P.Failed then" & LF);
                  Append (Buf, "            P.Failed := False;" & LF);
                  Append (Buf, "         else" & LF);
                  Append (Buf, "            Same := P.Pos = Stop;" & LF);
                  if Owns (B) then
                     Append (Buf, "            Free_" & Ada_Ident (Chase (B))
                       & " (Tmp);" & LF);
                  end if;
                  Append (Buf, "         end if;" & LF);
                  Append (Buf, "         P.Last := Keep;" & LF);
                  Append (Buf, "         P.Pos := Stop;" & LF);
                  Append (Buf, "         if Same then" & LF);
                  if Owns (A) then
                     Append (Buf, "            Free_" & Ada_Ident (Chase (A))
                       & " (R);" & LF);
                  end if;
                  Append (Buf, "            P.Pos := Save;" & LF);
                  Append (Buf, "            Fail (P, ""`" & A & "` that is not `" & B
                    & """);" & LF);
                  Append (Buf, "         end if;" & LF);
                  Append (Buf, "         return R;" & LF);
                  Append (Buf, "      end;" & LF);
               end;
            else
               Append (Buf, "      return "
                 & Rule_Call (To_String (R.Name), P (1)) & ";");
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
                              declare
                                 CN : constant String := To_String (E.Name);
                              begin
                                 Append (Buf, "      declare");
                                 Append (Buf, LF);
                                 Append (Buf, "         N : constant Natural := "
                                   & Scan_Here (CN) & ";");
                                 Append (Buf, LF);
                                 Append (Buf, "      begin");
                                 Append (Buf, LF);
                                 Append (Buf, "         if N > 0"
                                   & Scalar_Guard (CN) & " then");
                                 Append (Buf, LF);
                                 Append (Buf, "            R := " & Scalar_Value (CN)
                                   & "; P.Pos := P.Pos + N; return R;");
                                 Append (Buf, LF);
                                 Append (Buf, "         end if;");
                                 Append (Buf, LF);
                                 Append (Buf, "      end;");
                                 Append (Buf, LF);
                              end;
                           elsif E.Kind = Name then
                              Append (Buf, "      R := Parse_" & Ada_Ident (To_String (E.Name)) & " (P);");
                              Append (Buf, LF);
                              Append (Buf, "      if not P.Failed then return R; end if;");
                              Append (Buf, LF);
                              Append (Buf, "      P.Failed := False;");
                              Append (Buf, LF);
                           end if;
                        end;
                     end if;
                     St := K + 1;
                  end if;
               end loop;
            end;
            Append (Buf, "      Fail (P, ""a " & NM & """);");
            Append (Buf, LF);
            Append (Buf, "      return R;");
            Append (Buf, LF);
         elsif Has_Alt (P) then
            --  A struct alternation: try each branch with backtracking.
            Append (Buf, "      declare");
            Append (Buf, LF);
            Append (Buf, "         Save : constant Natural := P.Pos;");
            Append (Buf, LF);
            if Ctx_On then
               Append (Buf, "         Save_Cx : constant Natural := P.Ncx;");
               Append (Buf, LF);
            end if;
            Append (Buf, "      begin");
            Append (Buf, LF);
            Cur_TN := To_Unbounded_String (TN);
            Emit_Alternation (Idx, P, TN, Buf, "         ", True);
            Append (Buf, "         P.Pos := Save;" & (if Ctx_On then "  P.Ncx := Save_Cx;" else ""));
            Append (Buf, LF);
            Append (Buf, "         Fail (P, ""a " & NM & """);");
            Append (Buf, LF);
            Append (Buf, "         return R;");
            Append (Buf, LF);
            Append (Buf, "      end;");
            Append (Buf, LF);
         else
            Cur_TN := To_Unbounded_String (TN);
            Emit_Seq (Idx, P, 1, Natural (P.Length), "R.", Buf, "      ",
                      True);
            Append (Buf, "      return R;");
            Append (Buf, LF);
         end if;
      end Emit_Rule_Parser;

      Spec  : U;
      Bdy  : U;

      --  The built-in scanners, for each of word/int/str/ws that is a scanner action in
      --  the grammar (not defined as a char rule), and `word` besides when
      --  the grammar names no `word` at all, since a keyword is matched by it.
      procedure Emit_Builtin_Scans is
         function Is_Jet (Nm : String) return Boolean is
            J : constant Natural := Find (Rules, Nm);
         begin
            return J > 0 and then Rules (J).Jet_Code /= Null_Unbounded_String;
         end Is_Jet;

         procedure Put (Text : String) is
         begin
            Append (Bdy, Text);
            Append (Bdy, LF);
         end Put;
      begin
         if Is_Jet ("word") or else Find (Rules, "word") = 0 then
            Put ("   function Scan_Word (S : String; Pos, Len : Natural) return Natural is");
            Put ("      I : Natural := Pos;");
            Put ("   begin");
            Put ("      if I > Len");
            Put ("        or else S (I) not in 'a' .. 'z' | 'A' .. 'Z' | '_' | '-'");
            Put ("      then");
            Put ("         return 0;");
            Put ("      end if;");
            Put ("      I := I + 1;");
            Put ("      while I <= Len");
            Put ("        and then S (I) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.'");
            Put ("      loop");
            Put ("         I := I + 1;");
            Put ("      end loop;");
            Put ("      return I - Pos;");
            Put ("   end Scan_Word;");
            Put ("");
         end if;
         if Is_Jet ("int") then
            Put ("   function Scan_Int (S : String; Pos, Len : Natural) return Natural is");
            Put ("      I     : Natural := Pos;");
            Put ("      Start : Natural;");
            Put ("   begin");
            Put ("      if I < Len and then S (I) = '-' and then S (I + 1) in '0' .. '9' then");
            Put ("         I := I + 1;");
            Put ("      end if;");
            Put ("      Start := I;");
            Put ("      while I <= Len and then S (I) in '0' .. '9' loop");
            Put ("         I := I + 1;");
            Put ("      end loop;");
            Put ("      return (if I > Start then I - Pos else 0);");
            Put ("   end Scan_Int;");
            Put ("");
         end if;
         if Is_Jet ("str") then
            Put ("   function Scan_Str (S : String; Pos, Len : Natural) return Natural is");
            Put ("      I : Natural;");
            Put ("   begin");
            Put ("      if Pos > Len or else S (Pos) /= '""' then");
            Put ("         return 0;");
            Put ("      end if;");
            Put ("      I := Pos + 1;");
            Put ("      while I <= Len and then S (I) /= '""' loop");
            Put ("         if S (I) = '\' and then I < Len then");
            Put ("            I := I + 1;");
            Put ("         end if;");
            Put ("         I := I + 1;");
            Put ("      end loop;");
            Put ("      if I > Len then");
            Put ("         return 0;");
            Put ("      end if;");
            Put ("      return I + 1 - Pos;");
            Put ("   end Scan_Str;");
            Put ("");
         end if;
         if Is_Jet ("ws") then
            Put ("   function Scan_Ws (S : String; Pos, Len : Natural) return Natural is");
            Put ("   begin");
            Put ("      if Pos <= Len");
            Put ("        and then S (Pos) in ' ' | ASCII.HT | ASCII.CR | ASCII.LF");
            Put ("      then");
            Put ("         return 1;");
            Put ("      end if;");
            Put ("      return 0;");
            Put ("   end Scan_Ws;");
            Put ("");
         end if;
      end Emit_Builtin_Scans;

      --  The generated Free_<rule> declarations (for the child spec) and
      --  bodies (for the child body), filled once before either is rendered.
      Free_Decls : U;
      Free_Body  : U;
      Ast_Body   : U;     --  the walker and the dump (--ast)
      Act_Decls  : U;     --  the %actions of the bit rules, run after the read
      Act_Body   : U;

      --  Emit the greedy loop for a repetition: match one full branch of the
      --  DNF (the longest one) as many times as Max allows (0 = unbounded),
      --  then require Min.  A branch is a sequence of decoded code points.
      --  Fail runs when fewer than Min iterations matched (`return 0` in a
      --  single branch, `Ok := False` in an alternation branch) and names the
      --  caller's variables, so the branch locals are `Match`/`O`/`Br`, not
      --  the caller's `Ok`.
      procedure Emit_Repeat (A : Cp_Atom; Ind : String; Fail : String) is
      begin
         Append (Bdy, Ind & "declare");
         Append (Bdy, LF);
         Append (Bdy, Ind & "   Cnt : Natural := 0;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "begin");
         Append (Bdy, LF);
         if A.Max = 0 then
            Append (Bdy, Ind & "   loop");
         else
            Append (Bdy, Ind & "   while Cnt < " & Img (A.Max) & " loop");
         end if;
         Append (Bdy, LF);
         Append (Bdy, Ind & "      declare");
         Append (Bdy, LF);
         Append (Bdy, Ind & "         Br    : Natural := 0;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "         O     : Natural;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "         Match : Boolean;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "      begin");
         Append (Bdy, LF);
         for B of A.Sub loop
            Append (Bdy, Ind & "         O := 0;");
            Append (Bdy, LF);
            Append (Bdy, Ind & "         Match := True;");
            Append (Bdy, LF);
            for Rg of B loop
               Append (Bdy, Ind & "         if Match then");
               Append (Bdy, LF);
               Append (Bdy, Ind & "            N := Decode_Utf8 (S, Pos + Off + O, Len, Cp);");
               Append (Bdy, LF);
               Append (Bdy, Ind & "            Match := N > 0 and then "
                 & Range_Cond (Rg.Lo, Rg.Hi, Rg.Lo2, Rg.Hi2) & ";");
               Append (Bdy, LF);
               Append (Bdy, Ind & "            if Match then O := O + N; end if;");
               Append (Bdy, LF);
               Append (Bdy, Ind & "         end if;");
               Append (Bdy, LF);
            end loop;
            Append (Bdy, Ind & "         if Match and then O > Br then Br := O; end if;");
            Append (Bdy, LF);
         end loop;
         Append (Bdy, Ind & "         exit when Br = 0;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "         Off := Off + Br;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "         Cnt := Cnt + 1;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "      end;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "   end loop;");
         Append (Bdy, LF);
         if A.Min > 0 then
            Append (Bdy, Ind & "   if Cnt < " & Img (A.Min) & " then " & Fail & "; end if;");
            Append (Bdy, LF);
         end if;
         Append (Bdy, Ind & "end;");
         Append (Bdy, LF);
      end Emit_Repeat;

      --  A lookahead: the function written for it (Emit_Look_Fn) says whether
      --  what it looks at matches here; nothing is consumed.  Fail runs when
      --  the lookahead is not satisfied.
      procedure Emit_Look (A : Cp_Atom; Ind : String; Fail : String) is
      begin
         Append (Bdy, Ind & "if " & (if A.Negative then "" else "not ") & "Look_"
           & Ada_Ident (To_String (A.Fn)) & " (S, Pos + Off, Len) then " & Fail & "; end if;");
         Append (Bdy, LF);
      end Emit_Look;

      --  bol and eol: tests of the position, in the scanner; nothing is consumed.
      procedure Emit_Bol (Ind : String; Fail : String) is
      begin
         Append (Bdy, Ind & "if not (Pos + Off = S'First or else S (Pos + Off - 1) = ASCII.LF) then "
           & Fail & "; end if;");
         Append (Bdy, LF);
      end Emit_Bol;

      procedure Emit_Eol (Ind : String; Fail : String) is
      begin
         Append (Bdy, Ind & "if not (Pos + Off > Len or else S (Pos + Off) = ASCII.LF"
           & " or else S (Pos + Off) = ASCII.CR) then " & Fail & "; end if;");
         Append (Bdy, LF);
      end Emit_Eol;

      --  `x where (col = 6)`: the column, code points since the line began, is Cc in the condition.
      procedure Emit_Col (A : Cp_Atom; Ind : String; Fail : String) is
      begin
         Append (Bdy, Ind & "declare");
         Append (Bdy, LF);
         Append (Bdy, Ind & "   Qc : Natural := Pos + Off;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "   Cc : Natural := 0;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "begin");
         Append (Bdy, LF);
         Append (Bdy, Ind & "   while Qc > S'First and then S (Qc - 1) /= ASCII.LF and then S (Qc - 1) /= ASCII.CR loop");
         Append (Bdy, LF);
         Append (Bdy, Ind & "      Qc := Qc - 1;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "      if Character'Pos (S (Qc)) / 64 /= 2 then Cc := Cc + 1; end if;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "   end loop;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "   if not (" & HBNF_Grammar.Col_Condition_Text (Col_Cond (A.Lo), "ada") & ") then "
           & Fail & "; end if;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "end;");
         Append (Bdy, LF);
      end Emit_Col;

      --  An Iter: a rule or a group that holds a lookahead or a position test, repeated.  One time of it is the function
      --  written for it (Emit_Loop_Fn), which says how many bytes the longest of its branches takes (0: none matches);
      --  take as many times as match, then require the least.
      procedure Emit_Loop (A : Cp_Atom; Ind : String; Fail : String) is
         Needs_Cnt : constant Boolean := A.Hi /= 0 or else A.Lo > 0;
      begin
         Append (Bdy, Ind & "declare");
         Append (Bdy, LF);
         if Needs_Cnt then
            Append (Bdy, Ind & "   Cnt : Natural := 0;");
            Append (Bdy, LF);
         end if;
         Append (Bdy, Ind & "   Mo  : Natural;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "begin");
         Append (Bdy, LF);
         Append (Bdy, Ind & "   loop");
         Append (Bdy, LF);
         if A.Hi /= 0 then
            Append (Bdy, Ind & "      exit when Cnt >= " & Img (A.Hi) & ";");
            Append (Bdy, LF);
         end if;
         Append (Bdy, Ind & "      Mo := Loop_" & Ada_Ident (To_String (A.Fn)) & " (S, Pos + Off, Len);");
         Append (Bdy, LF);
         Append (Bdy, Ind & "      exit when Mo = 0;");
         Append (Bdy, LF);
         Append (Bdy, Ind & "      Off := Off + Mo;" & (if Needs_Cnt then "  Cnt := Cnt + 1;" else ""));
         Append (Bdy, LF);
         Append (Bdy, Ind & "   end loop;");
         Append (Bdy, LF);
         if A.Lo > 0 then
            Append (Bdy, Ind & "   if Cnt < " & Img (A.Lo) & " then " & Fail & "; end if;");
            Append (Bdy, LF);
         end if;
         Append (Bdy, Ind & "end;");
         Append (Bdy, LF);
      end Emit_Loop;

      --  The function a lookahead calls: true when some branch matches at Pos
      --  (the empty one too).
      procedure Emit_Look_Fn (H : Look_Helper) is
      begin
         Append (Bdy, "   function Look_" & Ada_Ident (To_String (H.Name))
           & " (S : String; Pos, Len : Natural) return Boolean is");
         Append (Bdy, LF);
         Append (Bdy, "      Cp   : Natural;");
         Append (Bdy, LF);
         Append (Bdy, "      N    : Natural;");
         Append (Bdy, LF);
         Append (Bdy, "      Off  : Natural;");
         Append (Bdy, LF);
         Append (Bdy, "      Ok   : Boolean;");
         Append (Bdy, LF);
         Append (Bdy, "   begin");
         Append (Bdy, LF);
         for B of H.Branches loop
            Append (Bdy, "      Off := 0;");
            Append (Bdy, LF);
            Append (Bdy, "      Ok := True;");
            Append (Bdy, LF);
            for A of B loop
               Append (Bdy, "      if Ok then");
               Append (Bdy, LF);
               case A.Kind is
                  when Single =>
                     Append (Bdy, "         N := Decode_Utf8 (S, Pos + Off, Len, Cp);");
                     Append (Bdy, LF);
                     Append (Bdy, "         Ok := N > 0 and then "
                       & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2) & ";");
                     Append (Bdy, LF);
                     Append (Bdy, "         if Ok then Off := Off + N; end if;");
                     Append (Bdy, LF);
                  when Repeat =>
                     Emit_Repeat (A, "         ", "Ok := False");
                  when Iter =>
                     Emit_Loop (A, "         ", "Ok := False");
                  when Look =>
                     Emit_Look (A, "         ", "Ok := False");
                  when Col_Test =>
                     Emit_Col (A, "         ", "Ok := False");
                  when Bol =>
                     Emit_Bol ("         ", "Ok := False");
                  when Eol =>
                     Emit_Eol ("         ", "Ok := False");
               end case;
               Append (Bdy, "      end if;");
               Append (Bdy, LF);
            end loop;
            Append (Bdy, "      if Ok then return True; end if;");
            Append (Bdy, LF);
         end loop;
         Append (Bdy, "      return False;");
         Append (Bdy, LF);
         Append (Bdy, "   end Look_" & Ada_Ident (To_String (H.Name)) & ";");
         Append (Bdy, LF);
         Append (Bdy, LF);
      end Emit_Look_Fn;

      --  The function one time of an Iter calls: how many bytes the longest branch takes at Pos (0: none matches).
      procedure Emit_Loop_Fn (H : Look_Helper) is
      begin
         Append (Bdy, "   function Loop_" & Ada_Ident (To_String (H.Name))
           & " (S : String; Pos, Len : Natural) return Natural is");
         Append (Bdy, LF);
         Append (Bdy, "      Cp   : Natural;");
         Append (Bdy, LF);
         Append (Bdy, "      N    : Natural;");
         Append (Bdy, LF);
         Append (Bdy, "      Off  : Natural;");
         Append (Bdy, LF);
         Append (Bdy, "      Ok   : Boolean;");
         Append (Bdy, LF);
         Append (Bdy, "      Best : Natural := 0;");
         Append (Bdy, LF);
         Append (Bdy, "   begin");
         Append (Bdy, LF);
         for B of H.Branches loop
            Append (Bdy, "      Off := 0;");
            Append (Bdy, LF);
            Append (Bdy, "      Ok := True;");
            Append (Bdy, LF);
            for A of B loop
               Append (Bdy, "      if Ok then");
               Append (Bdy, LF);
               case A.Kind is
                  when Single =>
                     Append (Bdy, "         N := Decode_Utf8 (S, Pos + Off, Len, Cp);");
                     Append (Bdy, LF);
                     Append (Bdy, "         Ok := N > 0 and then "
                       & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2) & ";");
                     Append (Bdy, LF);
                     Append (Bdy, "         if Ok then Off := Off + N; end if;");
                     Append (Bdy, LF);
                  when Repeat =>
                     Emit_Repeat (A, "         ", "Ok := False");
                  when Iter =>
                     Emit_Loop (A, "         ", "Ok := False");
                  when Look =>
                     Emit_Look (A, "         ", "Ok := False");
                  when Col_Test =>
                     Emit_Col (A, "         ", "Ok := False");
                  when Bol =>
                     Emit_Bol ("         ", "Ok := False");
                  when Eol =>
                     Emit_Eol ("         ", "Ok := False");
               end case;
               Append (Bdy, "      end if;");
               Append (Bdy, LF);
            end loop;
            Append (Bdy, "      if Ok and then Off > Best then Best := Off; end if;");
            Append (Bdy, LF);
         end loop;
         Append (Bdy, "      return Best;");
         Append (Bdy, LF);
         Append (Bdy, "   end Loop_" & Ada_Ident (To_String (H.Name)) & ";");
         Append (Bdy, LF);
         Append (Bdy, LF);
      end Emit_Loop_Fn;
   begin
      --  Free_<rule>: release a tree the parse functions built.  A consumer
      --  calls Free_<root> once it is finished with one, and the access nodes
      --  go back to the heap.  The parser is untouched -- a parse that fails
      --  part-way still abandons its partial tree, as it always has -- so this
      --  is purely a dispose for the caller, and the first lifetime code the
      --  Ada backend emits.  It lives in this child package because the
      --  parent is a spec with no body, and adding one would change the files
      --  the generator writes.
      declare
         --  The loop releasing every element of a vector of the named record:
         --  each element is an access node the parse appended with `new`.  A
         --  local stands in for the element because Unchecked_Deallocation
         --  takes its argument `in out`, and a vector element reached through
         --  `V (K)` is a function call, not a variable.
         procedure Free_Vector (Buf : in out U; Vec, Elem : String) is
         begin
            Append (Buf, "   for K in " & Vec & ".First_Index .. "
                    & Vec & ".Last_Index loop" & LF);
            Append (Buf, "      declare" & LF);
            Append (Buf, "         E : " & Elem & "_Access := " & Vec
                    & " (K);" & LF);
            Append (Buf, "      begin" & LF);
            Append (Buf, "         if E /= null then" & LF);
            Append (Buf, "            Free_" & Elem & " (E.all);" & LF);
            Append (Buf, "            " & Vec & ".Replace_Element (K, null);"
                    & LF);
            Append (Buf, "            Dealloc_" & Elem & " (E);" & LF);
            Append (Buf, "         end if;" & LF);
            Append (Buf, "      end;" & LF);
            Append (Buf, "   end loop;" & LF);
         end Free_Vector;

         --  The loop releasing every element of a vector whose elements are
         --  themselves vectors, each freed by its own list rule's Free_.  The
         --  element is a copy (Free_ takes it `in out`), so it is stored back:
         --  the original would otherwise keep the pointers just released.
         procedure Free_List_Vector (Buf : in out U; Vec, Elem : String) is
         begin
            Append (Buf, "   for K in " & Vec & ".First_Index .. "
                    & Vec & ".Last_Index loop" & LF);
            Append (Buf, "      declare" & LF);
            Append (Buf, "         E : " & Elem & "_Type := " & Vec
                    & " (K);" & LF);
            Append (Buf, "      begin" & LF);
            Append (Buf, "         Free_" & Elem & " (E);" & LF);
            Append (Buf, "         " & Vec & ".Replace_Element (K, E);" & LF);
            Append (Buf, "      end;" & LF);
            Append (Buf, "   end loop;" & LF);
         end Free_List_Vector;

         --  One member of a record, released in place.  Prefix is how the record
         --  is named: `V.` for the parameter, `E.` for a local copy of a vector
         --  element.
         procedure Free_Member
           (Idx : Natural; M : Member; Prefix : String; Buf : in out U;
            Held : Boolean := False) is
            NM  : constant String := To_String (M.Name);
            F   : constant String := Ada_Field (NM);
            J   : constant Natural := Find (Rules, NM);
            --  The record this member's field is an access to: its own rule
            --  when that is a record, else the record its alias chain reaches
            --  (which is what a back-edge member names).
            Rec : constant Natural :=
              (if J > 0 and then Is_Record (Analyze (Rules, J)) then
                  J
               elsif Is_Back (Backs, Idx, NM) then
                  Leaf_Record (Rules, NM)
               elsif Held and then Alias_Record (Rules, NM) /= 0 then
                  Leaf_Record (Rules, NM)
               else
                  0);
         begin
            if M.Is_List then
               --  A vector declared for this member.  Its elements are the
               --  element rule's access nodes whenever Emit made that rule a
               --  record, which is exactly when they were allocated.
               if J > 0 and then Is_Record (Analyze (Rules, J)) then
                  Free_Vector (Buf, Prefix & F, Ada_Ident (NM));
               elsif Alias_Record (Rules, NM) /= 0 then
                  Free_Vector
                    (Buf, Prefix & F,
                     Ada_Ident
                       (To_String (Rules (Leaf_Record (Rules, NM)).Name)));
               elsif J > 0 and then Over_Leaf (Rules, J)
                 and then Analyze (Rules, Leaf_Target (Rules, J)).Kind = List
               then
                  Free_List_Vector
                    (Buf, Prefix & F,
                     Ada_Ident (To_String (Rules (Leaf_Target (Rules, J)).Name)));
               end if;
            elsif Rec > 0 then
               Append (Buf, "   if " & Prefix & F & " /= null then" & LF);
               Append (Buf, "      Free_"
                       & Ada_Ident (To_String (Rules (Rec).Name))
                       & " (" & Prefix & F & ".all);" & LF);
               Append (Buf, "      Dealloc_"
                       & Ada_Ident (To_String (Rules (Rec).Name))
                       & " (" & Prefix & F & ");" & LF);
               Append (Buf, "   end if;" & LF);
            elsif J > 0 and then Analyze (Rules, J).Kind = List then
               --  A member naming a list rule: that rule's own Free_ walks
               --  the vector it is a subtype of.
               Append (Buf, "   Free_" & Ada_Ident (NM) & " (" & Prefix & F & ");"
                       & LF);
            elsif J > 0 and then Analyze (Rules, J).Kind = Scalar
              and then Over_Leaf (Rules, J)
            then
               --  A record held by value through an alias (`src = host`).
               --  The alias's subtype denotes the same record, so its own
               --  Free_ takes it as it stands.
               Append (Buf, "   Free_"
                       & Ada_Ident
                           (To_String (Rules (Leaf_Record (Rules, NM)).Name))
                       & " (" & Prefix & F & ");" & LF);
            end if;
            --  Anything else -- a scalar, an enum, an Unbounded_String --
            --  owns no heap node; the string finalizes itself.
         end Free_Member;
      begin
         --  One Unchecked_Deallocation instance per record access type, in the
         --  child body so a consumer never sees them.
         for I in 1 .. N loop
            if Is_Record (Analyze (Rules, I)) then
               Append (Free_Body, "   procedure Dealloc_"
                       & Ada_Ident (To_String (Rules (I).Name))
                       & " is new Ada.Unchecked_Deallocation ("
                       & Ada_Ident (To_String (Rules (I).Name)) & "_Type, "
                       & Ada_Ident (To_String (Rules (I).Name)) & "_Access);"
                       & LF);
            end if;
         end loop;
         Append (Free_Body, LF);

         for I in 1 .. N loop
            declare
               Info : constant Rule_Info := Analyze (Rules, I);
               CN   : constant String :=
                 Ada_Ident (To_String (Rules (I).Name));
            begin
               if Is_Record (Info) or else Info.Kind = List then
                  declare
                     Stmts : U;
                  begin
                     if Is_Record (Info) then
                        for M of Info.Members loop
                           Free_Member (I, M, "V.", Stmts);
                        end loop;
                     elsif Info.Elem_Members.Is_Empty
                       and then Info.Elem_Name /= Null_Unbounded_String
                     then
                        declare
                           E : constant Natural :=
                             Find (Rules, To_String (Info.Elem_Name));
                        begin
                           if E > 0 and then Is_Record (Analyze (Rules, E))
                           then
                              Free_Vector (Stmts, "V",
                                Ada_Ident (To_String (Info.Elem_Name)));
                           elsif Alias_Record
                                   (Rules, To_String (Info.Elem_Name)) /= 0
                           then
                              Free_Vector
                                (Stmts, "V",
                                 Ada_Ident
                                   (To_String
                                      (Rules (Leaf_Record
                                        (Rules, To_String (Info.Elem_Name))).Name)));
                           elsif E > 0 and then Over_Leaf (Rules, E)
                             and then Analyze
                               (Rules, Leaf_Target (Rules, E)).Kind = List
                           then
                              --  A list of lists (`sums = 1*sum`).
                              Free_List_Vector
                                (Stmts, "V",
                                 Ada_Ident
                                   (To_String
                                      (Rules (Leaf_Target (Rules, E)).Name)));
                           end if;
                        end;
                     elsif not Info.Elem_Members.Is_Empty then
                        --  A group element is a record held by value in the
                        --  vector, holding the access nodes of its members.
                        --  Each is freed on a copy that is then stored back.
                        --  An entry's members are typed bare, not as vectors.
                        declare
                           Inner : U;
                        begin
                           for M of Info.Elem_Members loop
                              Free_Member
                                (I, (Name => M.Name, Is_List => False, Partial => False),
                                 "E.", Inner, Held => True);
                           end loop;
                           if To_String (Inner) /= "" then
                              Append (Stmts, "   for K in V.First_Index .. "
                                      & "V.Last_Index loop" & LF);
                              Append (Stmts, "      declare" & LF);
                              Append (Stmts, "         E : " & CN & "_Entry := V (K);"
                                      & LF);
                              Append (Stmts, "      begin" & LF);
                              Append (Stmts, To_String (Inner));
                              Append (Stmts, "         V.Replace_Element (K, E);"
                                      & LF);
                              Append (Stmts, "      end;" & LF);
                              Append (Stmts, "   end loop;" & LF);
                           end if;
                        end;
                     end if;

                     Append (Free_Decls, "   procedure Free_" & CN
                             & " (V : in out " & CN & "_Type);" & LF);
                     Append (Free_Body, "   procedure Free_" & CN
                             & " (V : in out " & CN & "_Type) is" & LF);
                     if To_String (Stmts) = "" then
                        --  Nothing to release: say so, and say the parameter
                        --  is deliberately unused (a statement list may not
                        --  be empty, and a silent unused parameter warns).
                        Append (Free_Body, "      pragma Unreferenced (V);" & LF);
                        Append (Free_Body, "   begin" & LF);
                        Append (Free_Body, "      null;" & LF);
                     else
                        Append (Free_Body, "   begin" & LF);
                        Append (Free_Body, To_String (Stmts));
                     end if;
                     Append (Free_Body, "   end Free_" & CN & ";" & LF);
                     Append (Free_Body, LF);
                  end;
               end if;
            end;
         end loop;
      end;

      --  The %actions of the bit rules a text rule holds, run after the whole
      --  text has been read: Act_<rule> walks a record, children first, and
      --  calls the Walk_<bit rule> of each bit rule it holds.
      if (Is_Hosted and then Hosted_Acts) or else (not Is_Hosted and then Any_Text_Action (Rules)) then
         declare
            --  The walk procedure of a bit rule, "" if it has none.
            function Walk_Of (Name : String) return String is
               Key : constant String := " " & Name & "=";
               Found : constant Natural := Index (Hosted_Walks, Key);
            begin
               if Find (Rules, Name) /= 0 or else Found = 0 then
                  return "";
               end if;
               declare
                  S : constant String := To_String (Hosted_Walks);
                  E : Natural := Found + Key'Length;
               begin
                  while E <= S'Last and then S (E) /= ' ' loop
                     E := E + 1;
                  end loop;
                  return S (Found + Key'Length .. E - 1);
               end;
            end Walk_Of;

            procedure Act_Vector (Buf : in out U; Vec, Elem : String) is
            begin
               Append (Buf, "   for E of " & Vec & " loop" & LF);
               Append (Buf, "      if E /= null then Act_" & Elem & " (E.all, H); end if;" & LF);
               Append (Buf, "   end loop;" & LF);
            end Act_Vector;

            procedure Act_List_Vector (Buf : in out U; Vec, Elem : String) is
            begin
               Append (Buf, "   for E of " & Vec & " loop" & LF);
               Append (Buf, "      Act_" & Elem & " (E, H);" & LF);
               Append (Buf, "   end loop;" & LF);
            end Act_List_Vector;

            procedure Act_Member
              (Idx : Natural; M : Member; Prefix : String; Buf : in out U;
               Held : Boolean := False)
            is
               NM  : constant String := To_String (M.Name);
               F   : constant String := Ada_Field (NM);
               J   : constant Natural := Find (Rules, NM);
               W   : constant String := Walk_Of (NM);
               Rec : constant Natural :=
                 (if J > 0 and then Is_Record (Analyze (Rules, J)) then
                     J
                  elsif Is_Back (Backs, Idx, NM) then
                     Leaf_Record (Rules, NM)
                  elsif Held and then Alias_Record (Rules, NM) /= 0 then
                     Leaf_Record (Rules, NM)
                  else
                     0);
            begin
               if W /= "" then
                  if M.Is_List then
                     Append (Buf, "   for E of " & Prefix & F & " loop" & LF);
                     Append (Buf, "      " & W & " (E, H);" & LF);
                     Append (Buf, "   end loop;" & LF);
                  else
                     Append (Buf, "   " & W & " (" & Prefix & F & ", H);" & LF);
                  end if;
               elsif M.Is_List then
                  if J > 0 and then Is_Record (Analyze (Rules, J)) then
                     Act_Vector (Buf, Prefix & F, Ada_Ident (NM));
                  elsif Alias_Record (Rules, NM) /= 0 then
                     Act_Vector
                       (Buf, Prefix & F,
                        Ada_Ident
                          (To_String (Rules (Leaf_Record (Rules, NM)).Name)));
                  elsif J > 0 and then Over_Leaf (Rules, J)
                    and then Analyze (Rules, Leaf_Target (Rules, J)).Kind = List
                  then
                     Act_List_Vector
                       (Buf, Prefix & F,
                        Ada_Ident (To_String (Rules (Leaf_Target (Rules, J)).Name)));
                  end if;
               elsif Rec > 0 then
                  Append (Buf, "   if " & Prefix & F & " /= null then" & LF);
                  Append (Buf, "      Act_" & Ada_Ident (To_String (Rules (Rec).Name))
                          & " (" & Prefix & F & ".all, H);" & LF);
                  Append (Buf, "   end if;" & LF);
               elsif J > 0 and then Analyze (Rules, J).Kind = List then
                  Append (Buf, "   Act_" & Ada_Ident (NM) & " (" & Prefix & F
                          & ", H);" & LF);
               elsif J > 0 and then Analyze (Rules, J).Kind = Scalar
                 and then Over_Leaf (Rules, J)
               then
                  Append (Buf, "   Act_"
                          & Ada_Ident
                              (To_String (Rules (Leaf_Record (Rules, NM)).Name))
                          & " (" & Prefix & F & ", H);" & LF);
               end if;
            end Act_Member;
            --  The author's Ada for rule Idx, run over the node `N` (Var, a record) once its children are done: the body of a procedure,
            --  its declarations, `begin` and statements, as a scanner's is.  `H.Line` is the line the node began on; `Bind_Error (H, "...")`
            --  reports a mistake without stopping the walk, and the read fails when it ends, with the first.
            function Action_Of (Idx : Natural; Var, Pad : String) return String is
               Ty : constant String :=
                 Ada_Ident (To_String (Rules (Idx).Name)) & (if Var = "E" then "_Entry" else "_Type");
            begin
               if Rules (Idx).Action_Code = Null_Unbounded_String or else Is_Hosted then
                  return "";
               end if;
               return Pad & "declare" & LF
                 & Pad & "   N : " & Ty & " renames " & Var & ";" & LF
                 & Pad & "   procedure Action_Body is" & LF
                 & To_String (Rules (Idx).Action_Code) & LF
                 & Pad & "   end Action_Body;" & LF
                 & Pad & "begin" & LF
                 & (if Has_Span (Analyze (Rules, Idx))
                    then Pad & "   H.Line := Bnf_Line (H.Text.all, N.Span_Start);" & LF else "")
                 & Pad & "   Action_Body;" & LF
                 & Pad & "end;" & LF;
            end Action_Of;
         begin
            if not Is_Hosted then
               for I in 1 .. N loop
                  if Rules (I).Action_Code /= Null_Unbounded_String
                    and then not (Is_Record (Analyze (Rules, I))
                                  or else (Analyze (Rules, I).Kind = List
                                           and then not Analyze (Rules, I).Elem_Members.Is_Empty))
                  then
                     --  the walk visits records; a scalar, an enum or a list of plain items is a field of one
                     raise HBNF_Grammar.Parse_Error with
                       To_String (Rules (I).Name) & ": an action runs on a node (a sequence, alternation or list rule of records); "
                       & "this rule is not one, so put the action on the rule that uses it";
                  end if;
               end loop;
               Append (Act_Decls,
                 "   type Hooks is record" & LF
                 & "      Text     : access constant String := null;" & LF
                 & "      Line     : Natural := 0;" & LF
                 & "      Nerr     : Natural := 0;" & LF
                 & "      Err_Line : Natural := 0;" & LF
                 & "      Msg      : String (1 .. 512) := (others => ' ');" & LF
                 & "      Msg_Len  : Natural := 0;" & LF
                 & "   end record;" & LF
                 & "   procedure Bind_Error (H : in out Hooks; Message : String);" & LF
                 & "   function Bnf_Line (Text : String; Pos : Natural) return Positive;" & LF & LF);
               Append (Act_Body,
                 "   procedure Bind_Error (H : in out Hooks; Message : String) is" & LF
                 & "   begin" & LF
                 & "      if H.Nerr = 0 then" & LF
                 & "         H.Msg_Len := Natural'Min (Message'Length, H.Msg'Length);" & LF
                 & "         H.Msg (1 .. H.Msg_Len) := Message (Message'First .. Message'First + H.Msg_Len - 1);" & LF
                 & "         H.Err_Line := H.Line;" & LF
                 & "      end if;" & LF
                 & "      H.Nerr := H.Nerr + 1;" & LF
                 & "   end Bind_Error;" & LF & LF
                 & "   function Bnf_Line (Text : String; Pos : Natural) return Positive is" & LF
                 & "      L : Positive := 1;" & LF
                 & "   begin" & LF
                 & "      for I in Text'First .. Natural'Min (Pos, Text'Last) loop" & LF
                 & "         if Text (I) = ASCII.LF then L := L + 1; end if;" & LF
                 & "      end loop;" & LF
                 & "      return L;" & LF
                 & "   end Bnf_Line;" & LF & LF);
            end if;
            for I in 1 .. N loop
               declare
                  Info : constant Rule_Info := Analyze (Rules, I);
                  CN   : constant String := Ada_Ident (To_String (Rules (I).Name));
                  Stmts : U;
               begin
                  if Is_Record (Info) or else Info.Kind = List then
                     if Is_Record (Info) then
                        for M of Info.Members loop
                           Act_Member (I, M, "V.", Stmts);
                        end loop;
                        Append (Stmts, Action_Of (I, "V", "   "));
                     elsif Info.Elem_Members.Is_Empty
                       and then Info.Elem_Name /= Null_Unbounded_String
                     then
                        declare
                           EN : constant String := To_String (Info.Elem_Name);
                           E  : constant Natural := Find (Rules, EN);
                           W  : constant String := Walk_Of (EN);
                        begin
                           if W /= "" then
                              Append (Stmts, "   for E of V loop" & LF
                                      & "      " & W & " (E, H);" & LF
                                      & "   end loop;" & LF);
                           elsif E > 0 and then Is_Record (Analyze (Rules, E)) then
                              Act_Vector (Stmts, "V", Ada_Ident (EN));
                           elsif Alias_Record (Rules, EN) /= 0 then
                              Act_Vector
                                (Stmts, "V",
                                 Ada_Ident
                                   (To_String (Rules (Leaf_Record (Rules, EN)).Name)));
                           elsif E > 0 and then Over_Leaf (Rules, E)
                             and then Analyze (Rules, Leaf_Target (Rules, E)).Kind = List
                           then
                              Act_List_Vector
                                (Stmts, "V",
                                 Ada_Ident
                                   (To_String (Rules (Leaf_Target (Rules, E)).Name)));
                           end if;
                        end;
                     elsif not Info.Elem_Members.Is_Empty then
                        declare
                           Inner : U;
                        begin
                           for M of Info.Elem_Members loop
                              Act_Member
                                (I, (Name => M.Name, Is_List => False, Partial => False),
                                 "E.", Inner, Held => True);
                           end loop;
                           Append (Inner, Action_Of (I, "E", "      "));
                           if To_String (Inner) /= "" then
                              Append (Stmts, "   for E of V loop" & LF
                                      & To_String (Inner) & "   end loop;" & LF);
                           end if;
                        end;
                     end if;
                     Append (Act_Decls, "   procedure Act_" & CN & " (V : " & CN
                             & "_Type; H : in out Hooks);" & LF);
                     Append (Act_Body, "   procedure Act_" & CN & " (V : " & CN
                             & "_Type; H : in out Hooks) is" & LF);
                     if To_String (Stmts) = "" then
                        Append (Act_Body, "      pragma Unreferenced (V, H);" & LF
                                & "   begin" & LF & "      null;" & LF);
                     else
                        Append (Act_Body, "   begin" & LF & To_String (Stmts));
                     end if;
                     Append (Act_Body, "   end Act_" & CN & ";" & LF & LF);
                  end if;
               end;
            end loop;
         end;
      end if;

      --  The tree as nodes (--ast): `Node` is any record or list element of the
      --  tree, `Node_Walk` visits them (enter, leave, skip, stop), `Node_Kids`
      --  lists a node's members, and `Node_Dump` writes the S-expression C's
      --  node_dump writes, so a tree dumps the same in every language.  Plain
      --  Ada over the types above; the walker knows nothing of the grammar.
      if Ast_On and then (Is_Record (Analyze (Rules, 1))
                          or else Analyze (Rules, 1).Kind = List
                          or else Over_Leaf (Rules, 1))
      then
         declare
            WB : U renames Ast_Body;
            SP : U renames Free_Decls;

            procedure P (Ind : Natural; S : String) is
            begin
               Append (WB, [1 .. 3 * Ind => ' ']);
               Append (WB, S);
               Append (WB, LF);
            end P;

            procedure PS (Ind : Natural; S : String) is
            begin
               Append (SP, [1 .. 3 * Ind => ' ']);
               Append (SP, S);
               Append (SP, LF);
            end PS;

            function Q (S : String) return String is ("""" & Ada_Escape (S) & """");

            function Walked_Kind (I : Natural) return Boolean is
              (Is_Record (Analyze (Rules, I)) or else Analyze (Rules, I).Kind = List);

            function V (I : Natural) return String is
              (Ada_Ident (To_String (Rules (I).Name)));

            --  The type a node of rule I points at.
            function Elem_Type (I : Natural) return String is
               Info : constant Rule_Info := Analyze (Rules, I);
            begin
               if Is_Record (Info) then
                  return V (I) & "_Type";
               elsif not Info.Elem_Members.Is_Empty then
                  return V (I) & "_Entry";
               elsif Info.Elem_Name /= Null_Unbounded_String then
                  declare
                     EN : constant String := To_String (Info.Elem_Name);
                     E  : constant Natural := Find (Rules, EN);
                  begin
                     if E > 0 and then Is_Record (Analyze (Rules, E)) then
                        return Ada_Ident (EN) & "_Type";
                     elsif Alias_Record (Rules, EN) /= 0 then
                        return Ada_Ident
                          (To_String (Rules (Leaf_Record (Rules, EN)).Name)) & "_Type";
                     end if;
                     return Ada_Type_Of (Rules, EN);
                  end;
               end if;
               return "Unbounded_String";
            end Elem_Type;

            --  Whether the elements of list rule I sit in the vector through
            --  an access (a record) rather than by value.
            function Elem_Is_Access (I : Natural) return Boolean is
               Info : constant Rule_Info := Analyze (Rules, I);
            begin
               if Info.Kind /= List or else not Info.Elem_Members.Is_Empty
                 or else Info.Elem_Name = Null_Unbounded_String
               then
                  return False;
               end if;
               declare
                  EN : constant String := To_String (Info.Elem_Name);
                  E  : constant Natural := Find (Rules, EN);
               begin
                  return (E > 0 and then Is_Record (Analyze (Rules, E)))
                    or else Alias_Record (Rules, EN) /= 0;
               end;
            end Elem_Is_Access;

            --  The rule the root is walked as: itself, or what it is an alias of.
            Rt : constant Natural :=
              (if Is_Record (Analyze (Rules, 1)) or else Analyze (Rules, 1).Kind = List
               then 1 else Leaf_Target (Rules, 1));

            function Node_Of (I : Natural; Ref : String) return String is
              ("(Kind => " & V (I) & "_Kind, Ref_" & V (I) & " => " & Ref & ")");

            --  A node of list rule L from the element Idx of the vector Vec.
            function Elem_Node (L : Natural; Vec, Idx : String) return String is
              (if Elem_Is_Access (L)
               then Node_Of (L, V (L) & "_Ref (" & Vec & ".Element (" & Idx & "))")
               else Node_Of (L, V (L) & "_Ref'(" & Vec & ".Constant_Reference ("
                                & Idx & ").Element.all'Unchecked_Access)"));

            procedure Push (Ind : Natural; Name, Index, Value : String) is
            begin
               P (Ind, "K.Append (Kid'(Name => To_Unbounded_String (" & Q (Name)
                  & "), Index => " & Index & ", Value => " & Value & "));");
            end Push;

            procedure Kid
              (Idx : Natural; Nm : String; Is_List : Boolean; Prefix : String;
               Held : Boolean; Ind : Natural)
            is
               F   : constant String := Prefix & Ada_Field (Nm);
               Lbl : constant String := Member_Label (Nm);
               J   : constant Natural := Find (Rules, Nm);
               T   : constant String :=
                 Value_Type (Rules, Nm);
               Rec : constant Natural :=
                 (if J > 0 and then Is_Record (Analyze (Rules, J)) then J
                  elsif Is_Back (Backs, Idx, Nm) then Leaf_Record (Rules, Nm)
                  elsif Held and then Alias_Record (Rules, Nm) /= 0
                  then Leaf_Record (Rules, Nm)
                  else 0);
            begin
               if Is_List then
                  if Rec > 0 or else (J > 0 and then Alias_Record (Rules, Nm) /= 0) then
                     declare
                        R : constant Natural :=
                          (if Rec > 0 then Rec else Leaf_Record (Rules, Nm));
                     begin
                        P (Ind, "for I in " & F & ".First_Index .. " & F & ".Last_Index loop");
                        Push (Ind + 1, Lbl, "I - " & F & ".First_Index",
                              "(Kind => Node_Val, N => "
                              & Node_Of (R, V (R) & "_Ref (" & F & ".Element (I))") & ")");
                        P (Ind, "end loop;");
                     end;
                  elsif T = "Unbounded_String" then
                     P (Ind, "for I in " & F & ".First_Index .. " & F & ".Last_Index loop");
                     Push (Ind + 1, Lbl, "I - " & F & ".First_Index",
                           "(Kind => Str_Val, S => " & F & ".Element (I))");
                     P (Ind, "end loop;");
                  end if;
               elsif Rec > 0 then
                  P (Ind, "if " & F & " /= null then");
                  Push (Ind + 1, Lbl, "-1", "(Kind => Node_Val, N => "
                        & Node_Of (Rec, V (Rec) & "_Ref (" & F & ")") & ")");
                  P (Ind, "end if;");
               elsif J > 0 and then Analyze (Rules, J).Kind = List and then Scalar_Ada_Type (Nm) = "" then
                  P (Ind, "for I in " & F & ".First_Index .. " & F & ".Last_Index loop");
                  Push (Ind + 1, Lbl, "I - " & F & ".First_Index",
                        "(Kind => Node_Val, N => " & Elem_Node (J, F, "I") & ")");
                  P (Ind, "end loop;");
               elsif J > 0 and then Analyze (Rules, J).Kind = Enum and then Scalar_Ada_Type (Nm) = "" then
                  declare
                     Names : constant String_Vectors.Vector :=
                       Enum_Names (Analyze (Rules, J).Literals);
                  begin
                     P (Ind, "case " & F & " is");
                     for Ln in 1 .. Natural (Analyze (Rules, J).Literals.Length) loop
                        P (Ind + 1, "when " & Ada_Ident (Nm) & "_" & To_String (Names (Ln)) & " =>");
                        Push (Ind + 2, Lbl, "-1", "(Kind => Enum_Val, E => To_Unbounded_String ("
                              & Q (To_String (Analyze (Rules, J).Literals (Ln))) & "))");
                     end loop;
                     P (Ind, "end case;");
                  end;
               elsif T = "Unbounded_String" then
                  Push (Ind, Lbl, "-1", "(Kind => Str_Val, S => " & F & ")");
               elsif T = "Boolean" then
                  Push (Ind, Lbl, "-1", "(Kind => Bool_Val, B => " & F & ")");
               elsif T'Length > 8 and then T (T'First .. T'First + 7) = "Unsigned" then
                  Push (Ind, Lbl, "-1", "(Kind => UInt_Val, U => Interfaces.Unsigned_64 (" & F & "))");
               elsif T = "Long_Long_Integer" or else
                 (T'Length > 7 and then T (T'First .. T'First + 6) = "Integer")
               then
                  Push (Ind, Lbl, "-1", "(Kind => Int_Val, I => Long_Long_Integer (" & F & "))");
               end if;
            end Kid;

            procedure Members
              (Idx : Natural; Alts_Of : Element_Vectors.Vector; Has_Alts : Boolean;
               All_Members : Member_Vectors.Vector; Bare : Boolean; Ind : Natural)
            is
            begin
               if not Has_Alts then
                  for M of All_Members loop
                     Kid (Idx, To_String (M.Name), M.Is_List and then not Bare, "X.", Bare, Ind);
                  end loop;
                  return;
               end if;
               P (Ind, "case X.Alt_No is");
               declare
                  St : Natural := 1;
                  Br : Natural := 0;
                  Nn : constant Natural := Natural (Alts_Of.Length);
               begin
                  for Kk in 1 .. Nn + 1 loop
                     if Kk > Nn or else Alts_Of (Kk).Kind = Alt then
                        Br := Br + 1;
                        declare
                           Sub  : Element_Vectors.Vector;
                           Ms   : Member_Vectors.Vector;
                           Lits : String_Vectors.Vector;
                           Hasa : Boolean := False;
                        begin
                           for Jj in St .. Kk - 1 loop
                              Sub.Append (Alts_Of (Jj));
                           end loop;
                           Collect (Sub, Ms, Lits, Hasa);
                           P (Ind + 1, "when " & Img (Br) & " =>");
                           for M of Ms loop
                              Kid (Idx, To_String (M.Name), M.Is_List and then not Bare,
                                   "X.", Bare, Ind + 2);
                           end loop;
                           P (Ind + 2, "null;");
                        end;
                        St := Kk + 1;
                     end if;
                  end loop;
               end;
               P (Ind + 1, "when others => null;");
               P (Ind, "end case;");
            end Members;

            function Has_Alts (I : Natural) return Boolean is
              (Struct_Alt (Rules (I), Analyze (Rules, I))
               or else (Entry_Alt (Rules (I), Analyze (Rules, I))
                        and then Rules (I).Left_Bases = 0));

            function Alt_Els (I : Natural) return Element_Vectors.Vector is
              (if Analyze (Rules, I).Kind = Struct then Rules (I).Pattern
               else Rules (I).Pattern (1).Items);
         begin
            --  the specification
            PS (1, "--  The tree as nodes (--ast): any record or list element, walked, listed and dumped.");
            declare
               Kinds : Unbounded_String;
            begin
               for I in 1 .. N loop
                  if Walked_Kind (I) then
                     Append (Kinds, (if Length (Kinds) > 0 then ", " else "") & V (I) & "_Kind");
                  end if;
               end loop;
               PS (1, "type Node_Kind is (" & To_String (Kinds) & ");");
            end;
            for I in 1 .. N loop
               if Walked_Kind (I) then
                  PS (1, "type " & V (I) & "_Ref is access constant " & Elem_Type (I) & ";");
               end if;
            end loop;
            PS (1, "type Node (Kind : Node_Kind := " & V (Rt) & "_Kind) is record");
            PS (2, "case Kind is");
            for I in 1 .. N loop
               if Walked_Kind (I) then
                  PS (3, "when " & V (I) & "_Kind => Ref_" & V (I) & " : " & V (I) & "_Ref;");
               end if;
            end loop;
            PS (2, "end case;");
            PS (1, "end record;");
            PS (1, "type Val_Kind is (Node_Val, Str_Val, Int_Val, UInt_Val, Bool_Val, Enum_Val);");
            PS (1, "type Val (Kind : Val_Kind := Str_Val) is record");
            PS (2, "case Kind is");
            PS (3, "when Node_Val => N : Node;");
            PS (3, "when Str_Val  => S : Unbounded_String;");
            PS (3, "when Int_Val  => I : Long_Long_Integer;");
            PS (3, "when UInt_Val => U : Interfaces.Unsigned_64;");
            PS (3, "when Bool_Val => B : Boolean;");
            PS (3, "when Enum_Val => E : Unbounded_String;");
            PS (2, "end case;");
            PS (1, "end record;");
            PS (1, "--  A member of a node: its name, its place if it is a list element (-1 if not), what it holds.");
            PS (1, "type Kid is record");
            PS (2, "Name  : Unbounded_String;");
            PS (2, "Index : Integer := -1;");
            PS (2, "Value : Val;");
            PS (1, "end record;");
            PS (1, "package Kid_Vectors is new Ada.Containers.Vectors (Positive, Kid);");
            PS (1, "type Walk_Action is (Continue, Skip, Stop);");
            PS (1, "--  Override Enter and Leave; Enter answers Continue, Skip (no descent, no Leave) or Stop.");
            PS (1, "type Walker is abstract tagged limited null record;");
            PS (1, "function Enter (W : in out Walker; N : Node) return Walk_Action is (Continue);");
            PS (1, "function Leave (W : in out Walker; N : Node) return Walk_Action is (Continue);");
            PS (1, "function Node_Kind_Name (N : Node) return String;");
            PS (1, "--  Which alternative a node took, from 1; 0 for a node whose rule has none recorded.");
            PS (1, "function Node_Alt (N : Node) return Natural;");
            PS (1, "function Node_Alt_Name (N : Node; Alt : Natural) return String;");
            PS (1, "function Node_Kids (N : Node) return Kid_Vectors.Vector;");
            PS (1, "--  False if the walk was stopped.");
            PS (1, "function Node_Walk (N : Node; W : in out Walker'Class) return Boolean;");
            PS (1, "--  The S-expression of a node: (kind[alternative] member=value ...).");
            PS (1, "function Node_Dump (N : Node) return String;");
            PS (1, "--  Two nodes are equal when their dumps are.");
            PS (1, "function Node_Equal (A, B : Node) return Boolean;");
            declare
               R  : constant Rule := Rules (1);
               CN : constant String := Ada_Ident (To_String (R.Name));
            begin
               PS (1, "function Walk_" & CN & " (Root : " & Ret_Type (1)
                   & "; W : in out Walker'Class) return Boolean;");
               PS (1, "function Dump_" & CN & " (Root : " & Ret_Type (1) & ") return String;");
            end;
            if Spans_On then
               PS (1, "--  Where a node is in the text: its first byte and its last + 1 (offsets from 0;");
               PS (1, "--  the blanks before it are not in it).  Known is False for a node with no span.");
               PS (1, "type Span is record");
               PS (2, "Known : Boolean := False;");
               PS (2, "First : Natural := 0;");
               PS (2, "Last  : Natural := 0;");
               PS (1, "end record;");
               PS (1, "function Node_Span (N : Node) return Span;");
               PS (1, "type Place is record");
               PS (2, "Line : Positive;");
               PS (2, "Col  : Positive;");
               PS (1, "end record;");
               PS (1, "--  The line and the column, both from 1, of a byte offset (from 0) of Text.");
               PS (1, "function Node_Where (Text : String; Pos : Natural) return Place;");
            end if;
            if Parents_On then
               PS (1, "--  Which node holds each node (--parents): built by Link_<Root>, read by Parent.");
               PS (1, "type Parent_Key is record");
               PS (2, "Addr : System.Storage_Elements.Integer_Address;");
               PS (2, "Kind : Node_Kind;");
               PS (1, "end record;");
               PS (1, "use type System.Storage_Elements.Integer_Address;");
               PS (1, "function ""<"" (A, B : Parent_Key) return Boolean is");
               PS (2, "(A.Addr < B.Addr or else (A.Addr = B.Addr and then A.Kind < B.Kind));");
               PS (1, "package Parent_Maps is new Ada.Containers.Ordered_Maps (Parent_Key, Node);");
               PS (1, "type Parents is record");
               PS (2, "Map : Parent_Maps.Map;");
               PS (1, "end record;");
               PS (1, "type Maybe_Node (Found : Boolean := False) is record");
               PS (2, "case Found is");
               PS (3, "when True  => N : Node;");
               PS (3, "when False => null;");
               PS (2, "end case;");
               PS (1, "end record;");
               PS (1, "--  The node that holds N; not Found for a root.");
               PS (1, "function Parent (Ps : Parents; N : Node) return Maybe_Node;");
               PS (1, "function Link_" & Ada_Ident (To_String (Rules (1).Name))
                   & " (Root : " & Ret_Type (1) & ") return Parents;");
            end if;
            PS (0, "");

            --  the body
            P (1, "--  ---- the tree as nodes (--ast) ----");
            P (1, "function Node_Kind_Name (N : Node) return String is");
            P (2, "(case N.Kind is");
            declare
               First : Boolean := True;
            begin
               for I in 1 .. N loop
                  if Walked_Kind (I) then
                     P (3, (if First then "" else "") & "when " & V (I) & "_Kind => "
                        & Q (To_String (Rules (I).Name)) & ",");
                     First := False;
                  end if;
               end loop;
            end;
            P (3, "when others => """");");
            P (1, "");
            P (1, "function Node_Alt (N : Node) return Natural is");
            P (1, "begin");
            P (2, "case N.Kind is");
            for I in 1 .. N loop
               if Walked_Kind (I) and then Has_Alts (I) then
                  P (3, "when " & V (I) & "_Kind => return N.Ref_" & V (I) & ".Alt_No;");
               end if;
            end loop;
            P (3, "when others => return 0;");
            P (2, "end case;");
            P (1, "end Node_Alt;");
            P (1, "");
            P (1, "function Node_Alt_Name (N : Node; Alt : Natural) return String is");
            P (1, "begin");
            P (2, "case N.Kind is");
            for I in 1 .. N loop
               if Walked_Kind (I) and then Has_Alts (I) then
                  P (3, "when " & V (I) & "_Kind =>");
                  P (4, "case Alt is");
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
                        P (5, "when " & Img (B) & " => return " & Q (Alt_Label (Els, B)) & ";");
                     end loop;
                  end;
                  P (5, "when others => return """";");
                  P (4, "end case;");
               end if;
            end loop;
            P (3, "when others => return """";");
            P (2, "end case;");
            P (1, "end Node_Alt_Name;");
            P (1, "");
            P (1, "function Node_Kids (N : Node) return Kid_Vectors.Vector is");
            P (2, "K : Kid_Vectors.Vector;");
            P (1, "begin");
            P (2, "case N.Kind is");
            for I in 1 .. N loop
               if Walked_Kind (I) then
                  declare
                     Info : constant Rule_Info := Analyze (Rules, I);
                  begin
                     P (3, "when " & V (I) & "_Kind =>");
                     P (4, "declare");
                     P (5, "X : constant " & V (I) & "_Ref := N.Ref_" & V (I) & ";");
                     P (4, "begin");
                     if Is_Record (Info) then
                        Members (I, Alt_Els (I), Has_Alts (I), Info.Members, False, 5);
                     elsif not Info.Elem_Members.Is_Empty then
                        Members (I, Alt_Els (I), Has_Alts (I), Info.Elem_Members, True, 5);
                     elsif Info.Elem_Name /= Null_Unbounded_String then
                        declare
                           EN : constant String := To_String (Info.Elem_Name);
                           E  : constant Natural := Find (Rules, EN);
                           Lf : constant Natural :=
                             (if E > 0 and then Is_Record (Analyze (Rules, E)) then E
                              elsif Alias_Record (Rules, EN) /= 0 then Leaf_Record (Rules, EN)
                              else 0);
                        begin
                           if Lf > 0 then
                              Push (5, Member_Label (EN), "-1",
                                    "(Kind => Node_Val, N => " & Node_Of (Lf, V (Lf) & "_Ref (X)") & ")");
                           elsif Resolve_Type (Rules, EN) = "Unbounded_String" then
                              Push (5, Member_Label (EN), "-1", "(Kind => Str_Val, S => X.all)");
                           end if;
                        end;
                     else
                        Push (5, "value", "-1", "(Kind => Str_Val, S => X.all)");
                     end if;
                     P (5, "null;");
                     P (4, "end;");
                  end;
               end if;
            end loop;
            P (2, "end case;");
            P (2, "return K;");
            P (1, "end Node_Kids;");
            P (1, "");
            P (1, "function Node_Walk (N : Node; W : in out Walker'Class) return Boolean is");
            P (2, "A : constant Walk_Action := Enter (W, N);");
            P (1, "begin");
            P (2, "if A = Stop then");
            P (3, "return False;");
            P (2, "elsif A = Skip then");
            P (3, "return True;");
            P (2, "end if;");
            P (2, "for K of Node_Kids (N) loop");
            P (3, "if K.Value.Kind = Node_Val and then not Node_Walk (K.Value.N, W) then");
            P (4, "return False;");
            P (3, "end if;");
            P (2, "end loop;");
            P (2, "return Leave (W, N) /= Stop;");
            P (1, "end Node_Walk;");
            P (1, "");
            P (1, "procedure Dump_Into (S : in out Unbounded_String; N : Node) is");
            P (2, "A : constant Natural := Node_Alt (N);");
            P (2, "function Img (X : Long_Long_Integer) return String is");
            P (3, "(if X < 0 then Long_Long_Integer'Image (X)");
            P (3, " else Long_Long_Integer'Image (X) (2 .. Long_Long_Integer'Image (X)'Last));");
            P (1, "begin");
            P (2, "Append (S, ""("" & Node_Kind_Name (N));");
            P (2, "if A /= 0 then");
            P (3, "Append (S, ""["" & Node_Alt_Name (N, A) & ""]"");");
            P (2, "end if;");
            P (2, "for K of Node_Kids (N) loop");
            P (3, "Append (S, "" "" & To_String (K.Name));");
            P (3, "if K.Index >= 0 then");
            P (4, "Append (S, ""["" & Img (Long_Long_Integer (K.Index)) & ""]"");");
            P (3, "end if;");
            P (3, "Append (S, ""="");");
            P (3, "case K.Value.Kind is");
            P (4, "when Node_Val => Dump_Into (S, K.Value.N);");
            P (4, "when Str_Val =>");
            P (5, "Append (S, '""');");
            P (5, "for C of To_String (K.Value.S) loop");
            P (6, "if C = '""' or else C = '\' then");
            P (7, "Append (S, '\');");
            P (6, "end if;");
            P (6, "if C = ASCII.LF then");
            P (7, "Append (S, ""\n"");");
            P (6, "else");
            P (7, "Append (S, C);");
            P (6, "end if;");
            P (5, "end loop;");
            P (5, "Append (S, '""');");
            P (4, "when Int_Val  => Append (S, Img (K.Value.I));");
            P (4, "when UInt_Val => Append (S, Img (Long_Long_Integer (K.Value.U)));");
            P (4, "when Bool_Val => Append (S, (if K.Value.B then ""true"" else ""false""));");
            P (4, "when Enum_Val => Append (S, K.Value.E);");
            P (3, "end case;");
            P (2, "end loop;");
            P (2, "Append (S, "")"");");
            P (1, "end Dump_Into;");
            P (1, "");
            P (1, "function Node_Dump (N : Node) return String is");
            P (2, "S : Unbounded_String;");
            P (1, "begin");
            P (2, "Dump_Into (S, N);");
            P (2, "return To_String (S);");
            P (1, "end Node_Dump;");
            P (1, "");
            P (1, "function Node_Equal (A, B : Node) return Boolean is");
            P (2, "(Node_Dump (A) = Node_Dump (B));");
            P (1, "");
            if Spans_On then
               P (1, "function Node_Span (N : Node) return Span is");
               P (1, "begin");
               P (2, "case N.Kind is");
               for I in 1 .. N loop
                  if Walked_Kind (I) then
                     declare
                        Info : constant Rule_Info := Analyze (Rules, I);
                        L    : Natural := 0;
                     begin
                        if Info.Kind = List and then Info.Elem_Members.Is_Empty
                          and then Info.Elem_Name /= Null_Unbounded_String
                        then
                           declare
                              EN : constant String := To_String (Info.Elem_Name);
                              E  : constant Natural := Find (Rules, EN);
                           begin
                              L := (if E > 0 and then Is_Record (Analyze (Rules, E)) then E
                                    elsif Alias_Record (Rules, EN) /= 0 then Leaf_Record (Rules, EN)
                                    else 0);
                           end;
                        end if;
                        if Has_Span (Info) or else (L > 0 and then Has_Span (Analyze (Rules, L))) then
                           P (3, "when " & V (I) & "_Kind =>");
                           P (4, "return (Known => True, First => N.Ref_" & V (I)
                              & ".Span_Start, Last => N.Ref_" & V (I) & ".Span_End);");
                        end if;
                     end;
                  end if;
               end loop;
               P (3, "when others => return (Known => False, First => 0, Last => 0);");
               P (2, "end case;");
               P (1, "end Node_Span;");
               P (1, "");
               P (1, "function Node_Where (Text : String; Pos : Natural) return Place is");
               P (2, "L : Positive := 1;");
               P (2, "C : Positive := 1;");
               P (1, "begin");
               P (2, "for I in 0 .. Pos - 1 loop");
               P (3, "exit when Text'First + I > Text'Last;");
               P (3, "if Text (Text'First + I) = ASCII.LF then");
               P (4, "L := L + 1;");
               P (4, "C := 1;");
               P (3, "else");
               P (4, "C := C + 1;");
               P (3, "end if;");
               P (2, "end loop;");
               P (2, "return (Line => L, Col => C);");
               P (1, "end Node_Where;");
               P (1, "");
            end if;
            if Parents_On then
               P (1, "function Key_Of (N : Node) return Parent_Key is");
               P (1, "begin");
               P (2, "case N.Kind is");
               for I in 1 .. N loop
                  if Walked_Kind (I) then
                     P (3, "when " & V (I) & "_Kind =>");
                     P (4, "return (System.Storage_Elements.To_Integer (N.Ref_" & V (I)
                        & ".all'Address), N.Kind);");
                  end if;
               end loop;
               P (2, "end case;");
               P (1, "end Key_Of;");
               P (1, "");
               P (1, "function Parent (Ps : Parents; N : Node) return Maybe_Node is");
               P (2, "C : constant Parent_Maps.Cursor := Ps.Map.Find (Key_Of (N));");
               P (1, "begin");
               P (2, "if Parent_Maps.Has_Element (C) then");
               P (3, "return (Found => True, N => Parent_Maps.Element (C));");
               P (2, "end if;");
               P (2, "return (Found => False);");
               P (1, "end Parent;");
               P (1, "");
               P (1, "procedure Link_Into (M : in out Parent_Maps.Map; N : Node) is");
               P (1, "begin");
               P (2, "for K of Node_Kids (N) loop");
               P (3, "if K.Value.Kind = Node_Val then");
               P (4, "M.Include (Key_Of (K.Value.N), N);");
               P (4, "Link_Into (M, K.Value.N);");
               P (3, "end if;");
               P (2, "end loop;");
               P (1, "end Link_Into;");
               P (1, "");
               declare
                  CN : constant String := Ada_Ident (To_String (Rules (1).Name));
               begin
                  P (1, "function Link_" & CN & " (Root : " & Ret_Type (1) & ") return Parents is");
                  P (2, "Ps : Parents;");
                  P (1, "begin");
                  if Is_Record (Analyze (Rules, Rt)) then
                     P (2, "Link_Into (Ps.Map, " & Node_Of (Rt, V (Rt) & "_Ref'(Root'Unrestricted_Access)") & ");");
                  else
                     P (2, "for I in Root.First_Index .. Root.Last_Index loop");
                     P (3, "Link_Into (Ps.Map, " & Elem_Node (Rt, "Root", "I") & ");");
                     P (2, "end loop;");
                  end if;
                  P (2, "return Ps;");
                  P (1, "end Link_" & CN & ";");
                  P (1, "");
               end;
            end if;
            declare
               R  : constant Rule := Rules (1);
               CN : constant String := Ada_Ident (To_String (R.Name));
            begin
               P (1, "function Walk_" & CN & " (Root : " & Ret_Type (1)
                  & "; W : in out Walker'Class) return Boolean is");
               P (1, "begin");
               if Is_Record (Analyze (Rules, Rt)) then
                  P (2, "return Node_Walk (" & Node_Of (Rt, V (Rt) & "_Ref'(Root'Unrestricted_Access)") & ", W);");
               else
                  P (2, "for I in Root.First_Index .. Root.Last_Index loop");
                  P (3, "if not Node_Walk (" & Elem_Node (Rt, "Root", "I") & ", W) then");
                  P (4, "return False;");
                  P (3, "end if;");
                  P (2, "end loop;");
                  P (2, "return True;");
               end if;
               P (1, "end Walk_" & CN & ";");
               P (1, "");
               P (1, "function Dump_" & CN & " (Root : " & Ret_Type (1) & ") return String is");
               if Is_Record (Analyze (Rules, Rt)) then
                  P (1, "begin");
                  P (2, "return Node_Dump (" & Node_Of (Rt, V (Rt) & "_Ref'(Root'Unrestricted_Access)") & ");");
               else
                  P (2, "S : Unbounded_String := To_Unbounded_String (""(" & To_String (R.Name) & """);");
                  P (1, "begin");
                  P (2, "for I in Root.First_Index .. Root.Last_Index loop");
                  P (3, "Append (S, "" "");");
                  P (3, "Dump_Into (S, " & Elem_Node (Rt, "Root", "I") & ");");
                  P (2, "end loop;");
                  P (2, "return To_String (S) & "")"";");
               end if;
               P (1, "end Dump_" & CN & ";");
               P (1, "");
            end;
         end;
      end if;

      if Writer_On and then (Is_Record (Analyze (Rules, 1))
                             or else Analyze (Rules, 1).Kind = List
                             or else Over_Leaf (Rules, 1))
      then
         Append (Free_Decls, "   --  The tree as text, canonical; Ok is False, and Message says why, when a"
                 & LF & "   --  node cannot be written." & LF
                 & "   procedure Write_" & Ada_Ident (To_String (Rules (1).Name))
                 & " (V : " & Ret_Type (1) & ";" & LF
                 & "      Text : out Unbounded_String; Ok : out Boolean;" & LF
                 & "      Message : out Unbounded_String);" & LF & LF
                 & "   --  A pretty-printer's say in how the tree is written: Before is asked before each" & LF
                 & "   --  token or literal and returns what goes before it (not Found: the writer's own" & LF
                 & "   --  spacing); Replace may give other text for it; On_Enter and On_Leave are called on" & LF
                 & "   --  entering and leaving each node, with its rule's name." & LF
                 & "   type Layout is tagged limited null record;" & LF
                 & "   type Opt_Text (Found : Boolean := False) is record" & LF
                 & "      case Found is" & LF
                 & "         when True  => Text : Unbounded_String;" & LF
                 & "         when False => null;" & LF
                 & "      end case;" & LF
                 & "   end record;" & LF
                 & "   function Before (L : in out Layout; S : String) return Opt_Text is (Found => False);" & LF
                 & "   function Replace (L : in out Layout; S : String) return Opt_Text is (Found => False);" & LF
                 & "   procedure On_Enter (L : in out Layout; Rule : String) is null;" & LF
                 & "   procedure On_Leave (L : in out Layout; Rule : String) is null;" & LF
                 & "   procedure Write_" & Ada_Ident (To_String (Rules (1).Name))
                 & "_With (V : " & Ret_Type (1) & ";" & LF
                 & "      Lay : in out Layout'Class; Text : out Unbounded_String; Ok : out Boolean;" & LF
                 & "      Message : out Unbounded_String);" & LF & LF);
      end if;

      --  Package specification: the exception and Parse_Text.
      declare
         V : HBNF_Template.Context := HBNF_Template.View;
      begin
         HBNF_Template.Put (V, "pkg", Package_Name);
         HBNF_Template.Put (V, "ret", Ret_Type (1));
         HBNF_Template.Put (V, "frees", To_String (Free_Decls));
         HBNF_Template.Put (V, "hosted_spec", To_String (Hosted_Spec));
         HBNF_Template.Put (V, "spec_withs",
           (if Length (Ast_Body) > 0
            then "with Ada.Containers.Vectors;" & LF & "with Interfaces;" & LF
                 & (if Parents_On
                    then "with Ada.Containers.Ordered_Maps;" & LF
                         & "with System.Storage_Elements;" & LF
                    else "")
            else ""));
         Append (Spec, HBNF_Template.Render_File ("ada_parser_spec", V));
         Append (Spec, LF);
      end;

      --  Package body, in the order Ada needs: the scanners, then the parser
      --  primitives that call them, then the rules.
      declare
         Nocase_With : constant String :=
           (if Has_No_Case (Rules)
            then "with Ada.Strings.Equal_Case_Insensitive;" & LF
            else "");
         V : HBNF_Template.Context := HBNF_Template.View;
      begin
         HBNF_Template.Put (V, "pkg", Package_Name);
         HBNF_Template.Put (V, "nocase_with", Nocase_With);
         HBNF_Template.Put (V, "free_with", "with Ada.Unchecked_Deallocation;" & LF);
         HBNF_Template.Put (V, "switch_with",
           (if HBNF_Grammar.Uses_Switch or else Ctx_On then "with Ada.Containers.Vectors;" & LF else ""));
         HBNF_Template.Put (V, "hosted_with",
           To_String (Hosted_Withs) & Preamble_Withs
           & (if Parents_On and then Length (Ast_Body) > 0
              then "with System.Storage_Elements;" & LF else ""));
         Append (Bdy, HBNF_Template.Render_File ("ada_parser_body", V));
      end;

      --  The scanners.  A core rule the grammar does not define (`word`,
      --  `int`, `str`, `ws`) is a built-in: hand-written Ada, the same scan
      --  the C backend's scanner actions make.  Any other scanner action is hand-written C, which
      --  this backend cannot run, so it is a stub that matches nothing.
      Emit_Builtin_Scans;
      --  The guards `/` sets where a union needs backtracking (first match
      --  wins, as RFC 3986 section 3.2.2 settles `host`): is the next code
      --  point one that can follow the choice?
      for G in 1 .. HBNF_Grammar.Guard_Count loop
         declare
            Rs  : constant HBNF_Grammar.Guard_Range_Array :=
              HBNF_Grammar.Guard_Ranges (G);
            Gid : constant String := Natural'Image (G);
         begin
            Append (Bdy, "   function Guard_" & Gid (Gid'First + 1 .. Gid'Last)
              & " (S : String; Pos : Natural) return Boolean is" & LF);
            if Rs'Length = 0 then
               Append (Bdy, "   begin" & LF);
               Append (Bdy, "      return Pos > S'Last"
                 & (if HBNF_Grammar.Guard_Eoi (G) then "" else " and then False")
                 & ";" & LF);
               Append (Bdy, "   end Guard_" & Gid (Gid'First + 1 .. Gid'Last) & ";"
                 & LF & LF);
               goto Next_Guard_A;
            end if;
            Append (Bdy, "      B : Natural;" & LF);
            Append (Bdy, "      N : Natural;" & LF);
            Append (Bdy, "      C : Natural;" & LF);
            Append (Bdy, "   begin" & LF);
            Append (Bdy, "      if Pos > S'Last then return "
              & (if HBNF_Grammar.Guard_Eoi (G) then "True" else "False")
              & "; end if;" & LF);
            Append (Bdy, "      B := Character'Pos (S (Pos));" & LF);
            Append (Bdy, "      N := (if B < 16#80# then 1 elsif B < 16#E0# then 2"
              & " elsif B < 16#F0# then 3 else 4);" & LF);
            Append (Bdy, "      if Pos + N - 1 > S'Last then return False; end if;" & LF);
            Append (Bdy, "      C := (if N = 1 then B elsif N = 2 then B mod 16#20#"
              & " elsif N = 3 then B mod 16#10# else B mod 8);" & LF);
            Append (Bdy, "      for K in 1 .. N - 1 loop" & LF);
            Append (Bdy, "         C := C * 64 + Character'Pos (S (Pos + K)) mod 64;" & LF);
            Append (Bdy, "      end loop;" & LF);
            Append (Bdy, "      return False");
            for R of Rs loop
               Append (Bdy, " or else (C >= " & Natural'Image (R.Lo)
                 & " and then C <= " & Natural'Image (R.Hi) & ")");
            end loop;
            Append (Bdy, ";" & LF);
            Append (Bdy, "   end Guard_" & Gid (Gid'First + 1 .. Gid'Last) & ";" & LF & LF);
            <<Next_Guard_A>> null;
         end;
      end loop;
      for I in 1 .. N loop
         if Rules (I).Jet_Code /= Null_Unbounded_String
           and then not Is_Builtin_Jet (To_String (Rules (I).Name))
         then
            declare
               NM   : constant String := To_String (Rules (I).Name);
               Code : constant String :=
                 HBNF_Grammar.Jet_Body (NM, HBNF_Grammar.Ada_Target);
            begin
               Append (Bdy, "   function Jet_" & Ada_Ident (NM)
                 & " (S : String; Pos, Len : Natural) return Natural is");
               Append (Bdy, LF);
               if Code /= "" then
                  --  The author's body, declarations and `begin` included.
                  Append (Bdy, Code);
                  Append (Bdy, LF);
               else
                  Append (Bdy, "      pragma Unreferenced (S, Pos, Len);");
                  Append (Bdy, LF);
                  Append (Bdy, "   begin");
                  Append (Bdy, LF);
                  Append (Bdy, "      return 0;  --  no Ada code: write `"
                    & NM & " = Ada { ... }`");
                  Append (Bdy, LF);
               end if;
               Append (Bdy, "   end Jet_" & Ada_Ident (NM) & ";");
               Append (Bdy, LF);
               Append (Bdy, LF);
            end;
         end if;
      end loop;

      --  Character-layer scanners (code-point matching, mirroring the C
      --  backend): each char-level rule compiles to a scanner over decoded
      --  UTF-8 code points, and a phrase rule runs it where it names the rule.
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
            Append (Bdy, "   function Decode_Utf8 (S : String; Pos, Len : Natural; Cp : out Natural) return Natural is");
            Append (Bdy, LF);
            Append (Bdy, "      B0 : Unsigned_32;");
            Append (Bdy, LF);
            Append (Bdy, "      N  : Natural := 0;");
            Append (Bdy, LF);
            Append (Bdy, "      C  : Unsigned_32 := 0;");
            Append (Bdy, LF);
            Append (Bdy, "      B  : Unsigned_32;");
            Append (Bdy, LF);
            Append (Bdy, "   begin");
            Append (Bdy, LF);
            Append (Bdy, "      Cp := 0;");
            Append (Bdy, LF);
            Append (Bdy, "      if Pos > Len then return 0; end if;");
            Append (Bdy, LF);
            Append (Bdy, "      B0 := Unsigned_32 (Character'Pos (S (Pos)));");
            Append (Bdy, LF);
            Append (Bdy, "      if B0 < 16#80# then");
            Append (Bdy, LF);
            Append (Bdy, "         Cp := Natural (B0); return 1;");
            Append (Bdy, LF);
            Append (Bdy, "      elsif (B0 and 16#E0#) = 16#C0# then N := 2; C := B0 and 16#1F#;");
            Append (Bdy, LF);
            Append (Bdy, "      elsif (B0 and 16#F0#) = 16#E0# then N := 3; C := B0 and 16#0F#;");
            Append (Bdy, LF);
            Append (Bdy, "      elsif (B0 and 16#F8#) = 16#F0# then N := 4; C := B0 and 16#07#;");
            Append (Bdy, LF);
            Append (Bdy, "      else return 0;");
            Append (Bdy, LF);
            Append (Bdy, "      end if;");
            Append (Bdy, LF);
            Append (Bdy, "      if Pos + N - 1 > Len then return 0; end if;");
            Append (Bdy, LF);
            Append (Bdy, "      for J in 1 .. N - 1 loop");
            Append (Bdy, LF);
            Append (Bdy, "         B := Unsigned_32 (Character'Pos (S (Pos + J)));");
            Append (Bdy, LF);
            Append (Bdy, "         if (B and 16#C0#) /= 16#80# then return 0; end if;");
            Append (Bdy, LF);
            Append (Bdy, "         C := C * 16#40# or (B and 16#3F#);");
            Append (Bdy, LF);
            Append (Bdy, "      end loop;");
            Append (Bdy, LF);
            Append (Bdy, "      Cp := Natural (C); return N;");
            Append (Bdy, LF);
            Append (Bdy, "   end Decode_Utf8;");
            Append (Bdy, LF);
            Append (Bdy, LF);
         end if;
      end;

      declare
         --  The exceptions (`X = A - B`) call the scanner of B, which may come
         --  after X: their wrappers go after every scanner.
         Wrappers : U;
      begin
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
                  --  `X = A - B`: A's text, unless B matches exactly that text.
                  Append (Wrappers, "   function Scan_" & Ada_Ident (NM)
                    & " (S : String; Pos, Len : Natural) return Natural is" & LF);
                  Append (Wrappers, "      N : constant Natural := Scan_"
                    & Ada_Ident (HBNF_Grammar.Except_Base (NM))
                    & " (S, Pos, Len);" & LF);
                  Append (Wrappers, "   begin" & LF);
                  Append (Wrappers, "      if N = 0 or else Scan_"
                    & Ada_Ident (HBNF_Grammar.Except_Operand (NM))
                    & " (S, Pos, Pos + N - 1) = N then" & LF);
                  Append (Wrappers, "         return 0;" & LF);
                  Append (Wrappers, "      end if;" & LF);
                  Append (Wrappers, "      return N;" & LF);
                  Append (Wrappers, "   end Scan_" & Ada_Ident (NM) & ";" & LF & LF);
               elsif Is_Dfa_Token (Rules, NM) then
                  declare
                     D   : HBNF_Lookahead.Dfa_State_Vectors.Vector;
                     Ok  : Boolean;
                     Why : Unbounded_String;
                     Lo, Hi, To, First, Acc : Unbounded_String;
                  begin
                     HBNF_Lookahead.Token_Dfa (Rules, NM, D, Ok, Why);
                     HBNF_Lookahead.Dfa_Tables (D, Lo, Hi, To, First, Acc);
                     Append (Bdy, "   function Scan_" & Ada_Ident (NM)
                       & " (S : String; Pos, Len : Natural) return Natural is" & LF);
                     Append (Bdy, "      type Table is array (Natural range <>) of Natural;" & LF);
                     Append (Bdy, "      Lo    : constant Table := (" & To_String (Lo) & ");" & LF);
                     Append (Bdy, "      Hi    : constant Table := (" & To_String (Hi) & ");" & LF);
                     Append (Bdy, "      To    : constant Table := (" & To_String (To) & ");" & LF);
                     Append (Bdy, "      First : constant Table := (" & To_String (First) & ");" & LF);
                     Append (Bdy, "      Acc   : constant Table := (" & To_String (Acc) & ");" & LF);
                     Append (Bdy, "      I     : Natural := Pos;" & LF);
                     Append (Bdy, "      Best  : Natural := 0;" & LF);
                     Append (Bdy, "      St    : Natural := 0;" & LF);
                     Append (Bdy, "      Cp, N, K : Natural;" & LF);
                     Append (Bdy, "   begin" & LF);
                     Append (Bdy, "      loop" & LF);
                     Append (Bdy, "         if Acc (St) /= 0 then Best := I - Pos; end if;" & LF);
                     Append (Bdy, "         exit when I > Len;" & LF);
                     Append (Bdy, "         N := Decode_Utf8 (S, I, Len, Cp);" & LF);
                     Append (Bdy, "         exit when N = 0;" & LF);
                     Append (Bdy, "         K := First (St);" & LF);
                     Append (Bdy, "         while K < First (St + 1)" & LF);
                     Append (Bdy, "           and then not (Cp >= Lo (K) and then Cp <= Hi (K))" & LF);
                     Append (Bdy, "         loop" & LF);
                     Append (Bdy, "            K := K + 1;" & LF);
                     Append (Bdy, "         end loop;" & LF);
                     Append (Bdy, "         exit when K = First (St + 1);" & LF);
                     Append (Bdy, "         St := To (K);" & LF);
                     Append (Bdy, "         I := I + N;" & LF);
                     Append (Bdy, "      end loop;" & LF);
                     Append (Bdy, "      return Best;" & LF);
                     Append (Bdy, "   end Scan_" & Ada_Ident (NM) & ";" & LF & LF);
                  end;
               else
               for H of Look_Helpers (DNF) loop
                  if H.Is_Iter then
                     Emit_Loop_Fn (H);
                  else
                     Emit_Look_Fn (H);
                  end if;
               end loop;
               Append (Bdy, "   function Scan_" & Ada_Ident (NM)
                 & " (S : String; Pos, Len : Natural) return Natural is");
               Append (Bdy, LF);
               if Natural (DNF.Length) = 1 then
                  --  One branch: a sequence of code points, decoded in turn,
                  --  ending at most in one repetition.
                  Append (Bdy, "      Cp  : Natural;");
                  Append (Bdy, LF);
                  Append (Bdy, "      N   : Natural;");
                  Append (Bdy, LF);
                  Append (Bdy, "      Off : Natural := 0;");
                  Append (Bdy, LF);
                  Append (Bdy, "   begin");
                  Append (Bdy, LF);
                  for A of DNF (1) loop
                     case A.Kind is
                        when Single =>
                           Append (Bdy, "      N := Decode_Utf8 (S, Pos + Off, Len, Cp);");
                           Append (Bdy, LF);
                           Append (Bdy, "      if N = 0 or else not "
                             & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2) & " then return 0; end if;");
                           Append (Bdy, LF);
                           Append (Bdy, "      Off := Off + N;");
                           Append (Bdy, LF);
                        when Repeat =>
                           Emit_Repeat (A, "      ", "return 0");
                        when Iter =>
                           Emit_Loop (A, "      ", "return 0");
                        when Look =>
                           Emit_Look (A, "      ", "return 0");
                        when Col_Test =>
                           Emit_Col (A, "      ", "return 0");
                        when Bol =>
                           Emit_Bol ("      ", "return 0");
                        when Eol =>
                           Emit_Eol ("      ", "return 0");
                     end case;
                  end loop;
                  Append (Bdy, "      return Off;");
                  Append (Bdy, LF);
               else
                  --  Alternation: try each branch, keep the longest match.
                  Append (Bdy, "      Cp   : Natural;");
                  Append (Bdy, LF);
                  Append (Bdy, "      N    : Natural;");
                  Append (Bdy, LF);
                  Append (Bdy, "      Best : Natural := 0;");
                  Append (Bdy, LF);
                  Append (Bdy, "      Off  : Natural;");
                  Append (Bdy, LF);
                  Append (Bdy, "      Ok   : Boolean;");
                  Append (Bdy, LF);
                  Append (Bdy, "   begin");
                  Append (Bdy, LF);
                  for B of DNF loop
                     Append (Bdy, "      Off := 0;");
                     Append (Bdy, LF);
                     Append (Bdy, "      Ok := True;");
                     Append (Bdy, LF);
                     for A of B loop
                        case A.Kind is
                           when Single =>
                              Append (Bdy, "      if Ok then");
                              Append (Bdy, LF);
                              Append (Bdy, "         N := Decode_Utf8 (S, Pos + Off, Len, Cp);");
                              Append (Bdy, LF);
                              Append (Bdy, "         Ok := N > 0 and then "
                                & Range_Cond (A.Lo, A.Hi, A.Lo2, A.Hi2) & ";");
                              Append (Bdy, LF);
                              Append (Bdy, "         if Ok then Off := Off + N; end if;");
                              Append (Bdy, LF);
                              Append (Bdy, "      end if;");
                              Append (Bdy, LF);
                           when Repeat =>
                              Append (Bdy, "      if Ok then");
                              Append (Bdy, LF);
                              Emit_Repeat (A, "         ", "Ok := False");
                              Append (Bdy, "      end if;");
                              Append (Bdy, LF);
                           when Iter =>
                              Append (Bdy, "      if Ok then");
                              Append (Bdy, LF);
                              Emit_Loop (A, "         ", "Ok := False");
                              Append (Bdy, "      end if;");
                              Append (Bdy, LF);
                           when Look =>
                              Append (Bdy, "      if Ok then");
                              Append (Bdy, LF);
                              Emit_Look (A, "         ", "Ok := False");
                              Append (Bdy, "      end if;");
                              Append (Bdy, LF);
                           when Col_Test =>
                              Append (Bdy, "      if Ok then");
                              Append (Bdy, LF);
                              Emit_Col (A, "         ", "Ok := False");
                              Append (Bdy, "      end if;");
                              Append (Bdy, LF);
                           when Bol | Eol =>
                              Append (Bdy, "      if Ok then");
                              Append (Bdy, LF);
                              if A.Kind = Bol then
                                 Emit_Bol ("         ", "Ok := False");
                              else
                                 Emit_Eol ("         ", "Ok := False");
                              end if;
                              Append (Bdy, "      end if;");
                              Append (Bdy, LF);
                        end case;
                     end loop;
                     Append (Bdy, "      if Ok and then Off > Best then Best := Off; end if;");
                     Append (Bdy, LF);
                  end loop;
                  Append (Bdy, "      return Best;");
                  Append (Bdy, LF);
               end if;
               Append (Bdy, "   end Scan_" & Ada_Ident (NM) & ";");
               Append (Bdy, LF);
               Append (Bdy, LF);
               end if;
            end;
         end if;
      end loop;
      Append (Bdy, To_String (Wrappers));
      end;


      --  The parser primitives (position, errors, literals, whitespace).
      declare
         Nocase_Proc : U;
         Skip_Body   : U;
         Kw_Fn       : U;
         V : HBNF_Template.Context := HBNF_Template.View;
      begin
         if HBNF_Grammar.Uses_Boundary (Rules) then
            --  a letter-led literal of a phrase rule is a whole word: no letter, digit or `_` follows it
            Append (Nocase_Proc,
              "   function Lit_End (P : Parser; N : Natural) return Boolean is" & LF
              & "   begin" & LF
              & "      if P.Pos + N > Limit (P) then" & LF
              & "         return True;" & LF
              & "      end if;" & LF
              & "      return P.Text (P.Pos + N) not in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_';" & LF
              & "   end Lit_End;" & LF & LF
              & "   procedure Expect_Lit_B (P : in out Parser; Lit : String) is" & LF
              & "   begin" & LF
              & "      if P.Pos + Lit'Length - 1 <= Limit (P)" & LF
              & "        and then P.Text (P.Pos .. P.Pos + Lit'Length - 1) = Lit" & LF
              & "        and then Lit_End (P, Lit'Length)" & LF
              & "      then" & LF
              & "         P.Pos := P.Pos + Lit'Length;" & LF
              & "      else" & LF
              & "         Fail (P, ""`"" & Lit & ""`"");" & LF
              & "      end if;" & LF
              & "   end Expect_Lit_B;" & LF & LF);
            if Has_No_Case (Rules) then
               Append (Nocase_Proc,
                 "   procedure Expect_Lit_Nocase_B (P : in out Parser; Lit : String) is" & LF
                 & "   begin" & LF
                 & "      if P.Pos + Lit'Length - 1 <= Limit (P)" & LF
                 & "        and then Ada.Strings.Equal_Case_Insensitive" & LF
                 & "                   (P.Text (P.Pos .. P.Pos + Lit'Length - 1), Lit)" & LF
                 & "        and then Lit_End (P, Lit'Length)" & LF
                 & "      then" & LF
                 & "         P.Pos := P.Pos + Lit'Length;" & LF
                 & "      else" & LF
                 & "         Fail (P, ""`"" & Lit & ""`"");" & LF
                 & "      end if;" & LF
                 & "   end Expect_Lit_Nocase_B;" & LF & LF);
            end if;
         end if;
         if Has_No_Case (Rules) then
            Append (Nocase_Proc,
              "   procedure Expect_Word_Nocase (P : in out Parser; Lit : String) is" & LF
              & "      N : constant Natural := Scan_Word (P.Text.all, P.Pos, Limit (P));" & LF
              & "   begin" & LF
              & "      if N = Lit'Length" & LF
              & "        and then Ada.Strings.Equal_Case_Insensitive" & LF
              & "                   (P.Text (P.Pos .. P.Pos + N - 1), Lit)" & LF
              & "      then" & LF
              & "         P.Pos := P.Pos + N;" & LF
              & "      else" & LF
              & "         Fail (P, ""`"" & Lit & ""`"");" & LF
              & "      end if;" & LF
              & "   end Expect_Word_Nocase;" & LF & LF
              & "   --  A case-insensitive literal that is not a keyword: its characters." & LF
              & "   procedure Expect_Lit_Nocase (P : in out Parser; Lit : String) is" & LF
              & "   begin" & LF
              & "      if P.Pos + Lit'Length - 1 <= Limit (P)" & LF
              & "        and then Ada.Strings.Equal_Case_Insensitive" & LF
              & "                   (P.Text (P.Pos .. P.Pos + Lit'Length - 1), Lit)" & LF
              & "      then" & LF
              & "         P.Pos := P.Pos + Lit'Length;" & LF
              & "      else" & LF
              & "         Fail (P, ""`"" & Lit & ""`"");" & LF
              & "      end if;" & LF
              & "   end Expect_Lit_Nocase;" & LF & LF);
         end if;
         if HBNF_Grammar.Uses_Switch then
            Append (Skip_Body, "      N : Natural;" & LF & "   begin" & LF
              & "      case P.G is" & LF);
            for Gx in 1 .. HBNF_Grammar.Switch_Count + 1 loop
               declare
                  W : constant String :=
                    HBNF_Grammar.Switch_Ws (Rules, (if Gx > HBNF_Grammar.Switch_Count then 0 else Gx));
               begin
                  Append (Skip_Body, "         when "
                    & (if Gx > HBNF_Grammar.Switch_Count then "others" else Img (Gx)) & " =>" & LF);
                  if W = "" then
                     Append (Skip_Body, "            null;" & LF);
                  else
                     Append (Skip_Body, "            loop" & LF
                       & "               N := Scan_" & Ada_Ident (W)
                       & " (P.Text.all, P.Pos, Limit (P));" & LF
                       & "               exit when N = 0;" & LF
                       & "               P.Pos := P.Pos + N;" & LF
                       & "            end loop;" & LF);
                  end if;
               end;
            end loop;
            Append (Skip_Body, "      end case;" & LF & "   end Skip_Ws;");
         elsif Ws_Name = "" then
            Append (Skip_Body, "   begin" & LF & "      null;" & LF
              & "   end Skip_Ws;");
         else
            Append (Skip_Body, "      N : Natural;" & LF & "   begin" & LF
              & "      loop" & LF
              & "         N := Scan_" & Ada_Ident (Ws_Name)
              & " (P.Text.all, P.Pos, Limit (P));" & LF
              & "         exit when N = 0;" & LF
              & "         P.Pos := P.Pos + N;" & LF
              & "      end loop;" & LF
              & "   end Skip_Ws;");
         end if;
         Append (Kw_Fn, "   function Is_Keyword (S : String) return Boolean is" & LF
           & "   begin" & LF);
         if Keywords.Is_Empty then
            Append (Kw_Fn, "      pragma Unreferenced (S);" & LF
              & "      return False;" & LF);
         else
            Append (Kw_Fn, "      return");
            for K in 1 .. Natural (Keywords.Length) loop
               Append (Kw_Fn, (if K = 1 then " " else LF & "        or else ")
                 & "S = """ & Ada_Escape (To_String (Keywords (K))) & """");
            end loop;
            Append (Kw_Fn, ";" & LF);
         end if;
         Append (Kw_Fn, "   end Is_Keyword;" & LF);
         HBNF_Template.Put (V, "nocase_proc", To_String (Nocase_Proc));
         HBNF_Template.Put (V, "skip_ws", To_String (Skip_Body));
         HBNF_Template.Put (V, "keyword_fn", To_String (Kw_Fn));
         HBNF_Template.Put (V, "frame_code",
           (if HBNF_Grammar.Uses_Frames
            then LF
              & "   --  frames: the numbers of a rule with parameters worked out while parsing" & LF
              & "   package Frame_Vectors is new Ada.Containers.Vectors (Natural, Long_Long_Integer);" & LF
              & "   Frames : Frame_Vectors.Vector;" & LF
              & "   Fb     : Natural := 0;" & LF
              & "   function Push_Frame (N : Positive) return Natural is" & LF
              & "      Ob : constant Natural := Fb;" & LF
              & "   begin" & LF
              & "      Fb := Natural (Frames.Length);" & LF
              & "      for I in 1 .. N loop" & LF
              & "         Frames.Append (0);" & LF
              & "      end loop;" & LF
              & "      return Ob;" & LF
              & "   end Push_Frame;" & LF
              & "   procedure Pop_Frame (Ob : Natural) is" & LF
              & "   begin" & LF
              & "      Frames.Set_Length (Ada.Containers.Count_Type (Fb));" & LF
              & "      Fb := Ob;" & LF
              & "   end Pop_Frame;" & LF
            else ""));
         HBNF_Template.Put (V, "switch_fields",
           (if HBNF_Grammar.Uses_Switch
            then "      G   : Natural := 0;   --  the current grammar: 0 the including one, k the kth included" & LF
                 & "      Nev : Natural := 0;   --  how many switches are in force, in Events" & LF
            else "")
           & (if Ctx_On then "      Ncx : Natural := 0;   --  how many context entries are in force, in Cx_Log" & LF else "")
           & (if HBNF_Grammar.Uses_Reread
              then "      Rr   : Boolean := False;   --  a rewrite asked for the parse to start over on new text" & LF
                   & "      Rr_S, Rr_E : Natural := 0;   --  the text it replaces: [Rr_S, Rr_E)" & LF
                   & "      Rr_T : Unbounded_String;   --  and what it replaces it with" & LF
              else ""));
         HBNF_Template.Put (V, "switch_support", Switch_Support & Context_Support & Reread_Support);
         HBNF_Template.Put (V, "parser_bit",
           (if Is_Hosted
            then "      Bit  : Natural := 0;   --  bits of the octet at Pos a bit rule has read" & LF
            else ""));
         Append (Bdy, HBNF_Template.Render_File ("ada_parser_prims", V));
         --  the grammar's own Ada, in the package body before the rules (the `with` lines of it went where the context clauses are)
         Append (Bdy, Preamble_Body);
      end;
      Append (Bdy, LF);
      Append (Bdy, To_String (Free_Body));

      --  Forward declarations: a rule may call any other, in any order.
      --  A core-type char rule (str/int/word) is read as a scalar in place,
      --  and a building block is inlined into a scanner; neither needs a
      --  Parse function of its own.
      for I in 1 .. N loop
         declare
            NM : constant String := To_String (Rules (I).Name);
         begin
            if not (Is_Char_Rule (Rules, NM)
                    and then (Is_Core_Name (NM)
                              or else not Is_Char_Token (Rules, NM)))
            then
               Append (Bdy, "   function Parse_" & Ada_Ident (NM)
                 & " (P : in out Parser) return " & Ret_Type (I) & ";");
               Append (Bdy, LF);
            end if;
         end;
      end loop;
      --  A rule with parameters that are numbers is called through a function that
      --  makes its frame from the arguments, and ends it.
      for I in 1 .. N loop
         declare
            NM : constant String := To_String (Rules (I).Name);
            F  : constant HBNF_Grammar.Frame_Info := HBNF_Grammar.Frame_Of (NM);
         begin
            if Length (F.Slots) > 0 and then not F.Shares then
               declare
                  Slots : Natural := 1;
                  Decl  : Unbounded_String;
                  Sets  : Unbounded_String;
               begin
                  for C of To_String (F.Slots) loop
                     if C = ' ' then
                        Slots := Slots + 1;
                     end if;
                  end loop;
                  for A in 0 .. F.Arity - 1 loop
                     Append (Decl, "; A" & Img (A) & " : Long_Long_Integer");
                     Append (Sets, "      Frames.Replace_Element (Fb +" & Natural'Image (A)
                             & ", A" & Img (A) & ");" & LF);
                  end loop;
                  Append (Bdy, "   function Call_" & Ada_Ident (NM)
                    & " (P : in out Parser" & To_String (Decl) & ") return "
                    & Ret_Type (I) & " is" & LF
                    & "      Ob : constant Natural := Push_Frame (" & Img (Slots) & ");" & LF
                    & "   begin" & LF
                    & To_String (Sets)
                    & "      declare" & LF
                    & "         R : constant " & Ret_Type (I) & " := Parse_" & Ada_Ident (NM) & " (P);" & LF
                    & "      begin" & LF
                    & "         Pop_Frame (Ob);" & LF
                    & "         return R;" & LF
                    & "      end;" & LF
                    & "   end Call_" & Ada_Ident (NM) & ";" & LF & LF);
               end;
            end if;
         end;
      end loop;
      Append (Bdy, LF);
      if (for some I in 1 .. N => Count_Tree (Rules (I).Pattern) > 0) then
         --  how many rewrites are being read inside one another (the rewrite that never ends stops at 200)
         Append (Bdy, "   Tree_Depth : Natural := 0;" & LF & LF);
      end if;
      if (for some I in 1 .. N => Yield_Indents (Rules (I).Pattern)) then
         --  a `->` splice alone on its line: every line that is not empty indented, and the line feed the line had
         Append (Bdy,
           "   function Hbnf_Ind (V, Ind : String; Nl : Boolean) return String is" & LF
           & "      R : Unbounded_String;" & LF
           & "   begin" & LF
           & "      for I in V'Range loop" & LF
           & "         if V (I) /= ASCII.LF and then (I = V'First or else V (I - 1) = ASCII.LF) then" & LF
           & "            Append (R, Ind);" & LF
           & "         end if;" & LF
           & "         Append (R, V (I));" & LF
           & "      end loop;" & LF
           & "      if Nl and then V'Length > 0 and then V (V'Last) /= ASCII.LF then" & LF
           & "         Append (R, ASCII.LF);" & LF
           & "      end if;" & LF
           & "      return To_String (R);" & LF
           & "   end Hbnf_Ind;" & LF & LF);
      end if;
      Append (Bdy, Hosted_Code);
      if Length (Act_Decls) > 0 then
         Append (Bdy, To_String (Act_Decls) & LF & To_String (Act_Body));
      end if;

      for I in 1 .. N loop
         declare
            NM : constant String := To_String (Rules (I).Name);
         begin
            if not (Is_Char_Rule (Rules, NM)
                    and then (Is_Core_Name (NM)
                              or else not Is_Char_Token (Rules, NM)))
            then
               Append (Bdy, "   function Body_Of_" & Ada_Ident (NM)
                 & " (P : in out Parser) return " & Ret_Type (I) & " is");
               Append (Bdy, LF);
               if Emit_Value_Type (Rules (I)) /= "" then
                  Emit_Valued (I, Bdy);
               else
               Emit_Rule_Decl (I, Bdy);
               Append (Bdy, "   begin");
               Append (Bdy, LF);
               declare
                  Mark : constant Natural := Length (Bdy);
               begin
                  Tree_Emitted := 0;
                  Yield_Emitted := 0;
                  Emit_Rule_Parser (I, Bdy);
                  if Yield_Emitted /= Count_Yield (Rules (I).Pattern) then
                     raise Parse_Error with
                       "rule `" & NM & "` has a `->` in a shape the Ada backend does not generate "
                       & "(it does a record rule whose alternatives are read one by one)";
                  end if;
                  if Tree_Emitted /= Count_Tree (Rules (I).Pattern) then
                     raise Parse_Error with
                       "rule `" & NM & "` has a `->>` in a shape the Ada backend does not generate "
                       & "(it does a record rule or a list of entries whose alternatives are read one by one)";
                  end if;
                  if HBNF_Grammar.Uses_Switch then
                     --  going back to a position undoes the switches after it
                     declare
                        Seg : constant String := Slice (Bdy, Mark + 1, Length (Bdy));
                     begin
                        Delete (Bdy, Mark + 1, Length (Bdy));
                        Append (Bdy, HBNF_Grammar.Hook_Restores (Seg, "P.Pos := ", "Set_Pos (P, ", ");"));
                     end;
                  end if;
               end;
               end if;
               Append (Bdy, "   end Body_Of_" & Ada_Ident (NM) & ";");
               Append (Bdy, LF);
               Append (Bdy, LF);
               --  the rule is on the stack of rules being read while its body runs
               Append (Bdy, "   function Parse_" & Ada_Ident (NM)
                 & " (P : in out Parser) return " & Ret_Type (I) & " is" & LF
                 & "   begin" & LF
                 & "      Enter (P, " & Img (I) & ");" & LF
                 & "      declare" & LF
                 & (if Ctx_On then "         Cx0 : constant Natural := P.Ncx;" & LF else "")
                 & (if Emit_Value_Type (Rules (I)) = "" and then Analyze (Rules, I).Kind = Struct and then Has_Span (Analyze (Rules, I))
                    then "         Save : constant Natural := P.Pos;" & LF
                         & "         R : " & Ret_Type (I) & " := Body_Of_"
                    else "         R : constant " & Ret_Type (I) & " := Body_Of_")
                 & Ada_Ident (NM) & " (P);" & LF
                 & "      begin" & LF
                 & "         P.Depth := P.Depth - 1;" & LF
                 & (if Ctx_On then "         if P.Failed then P.Ncx := Cx0; end if;" & LF else "")
                 & (if Emit_Value_Type (Rules (I)) = "" and then Analyze (Rules, I).Kind = Struct and then Has_Span (Analyze (Rules, I))
                    then (if Rules (I).Whitespace /= Null_Unbounded_String
                          then "         declare K : constant Natural := P.Pos; begin P.Pos := Save;"
                               & " Skip_Ws (P); R.Span_Start := P.Pos - 1; P.Pos := K; end;" & LF
                          else "         R.Span_Start := Save - 1;" & LF)
                         & "         R.Span_End := P.Pos - 1;" & LF
                    else "")
                 & "         return R;" & LF
                 & "      end;" & LF
                 & "   end Parse_" & Ada_Ident (NM) & ";" & LF & LF);
            end if;
         end;
      end loop;

      Append (Bdy, To_String (Ast_Body));

      --  The rules an error names, by number (a rule the reader made up for a
      --  group or an option is left out), and the message of the farthest failure:
      --  what could have stood there, and, for a failure far from where the
      --  rule it is in began, that rule's line.
      declare
         procedure RL (S : String) is
         begin
            Append (Bdy, "   " & S);
            Append (Bdy, LF);
         end RL;
      begin
         RL ("function Rule_Name (I : Natural) return String is");
         RL ("  (case I is");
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
               RL ("     when " & Img (I) & " => "
                   & (if Hidden then """""" else """" & Ada_Escape (NM) & """") & ",");
            end;
         end loop;
         RL ("     when others => """");");
         RL ("");
         RL ("function Render (P : Parser) return String is");
         RL ("   At_Pos : constant Natural := P.Err_Pos;");
         RL ("   Last   : constant Natural := P.Text'Last;");
         RL ("   At_End : constant Boolean := At_Pos > Last;");
         RL ("   Line   : Natural := 1;");
         RL ("   Col    : Natural := 1;");
         RL ("   Start  : Natural := 1;");
         RL ("   Msg    : Unbounded_String;");
         RL ("");
         RL ("   function Img (N : Natural) return String is");
         RL ("      S : constant String := Natural'Image (N);");
         RL ("   begin");
         RL ("      return S (S'First + 1 .. S'Last);");
         RL ("   end Img;");
         RL ("begin");
         RL ("   for I in 1 .. Natural'Min (At_Pos, Last + 1) - 1 loop");
         RL ("      if P.Text (I) = ASCII.LF then");
         RL ("         Line := Line + 1;");
         RL ("         Col := 1;");
         RL ("         Start := I + 1;");
         RL ("      else");
         RL ("         Col := Col + 1;");
         RL ("      end if;");
         RL ("   end loop;");
         RL ("   Append (Msg, Img (Line) & "":"" & Img (Col) & "":"" & Img (At_Pos - 1) & "": expected "");");
         RL ("   if P.Alt_N > 1 then");
         RL ("      Append (Msg, ""one of "");");
         RL ("   end if;");
         RL ("   for I in 1 .. P.Alt_N loop");
         RL ("      if I > 1 then");
         RL ("         Append (Msg, "", "");");
         RL ("      end if;");
         RL ("      Append (Msg, P.Alts (I));");
         RL ("   end loop;");
         RL ("   if P.More then");
         RL ("      Append (Msg, "", ..."");");
         RL ("   end if;");
         RL ("   Append (Msg, "", found "" & Found (P, At_Pos));");
         RL ("   declare");
         RL ("      Stop : Natural := Start;");
         RL ("   begin");
         RL ("      while Stop <= Last and then P.Text (Stop) /= ASCII.LF loop");
         RL ("         Stop := Stop + 1;");
         RL ("      end loop;");
         RL ("      declare");
         RL ("         W   : constant Natural := Col - 1;");
         RL ("         Pad : constant String :=");
         RL ("           (if W <= Spaces'Length then Spaces (1 .. W) else Spaces);");
         RL ("      begin");
         RL ("         Append (Msg, ASCII.LF & ""  "" & P.Text (Start .. Stop - 1)");
         RL ("           & ASCII.LF & ""  "" & Pad & ""^"");");
         RL ("      end;");
         RL ("   end;");
         RL ("   for K in reverse 1 .. P.Err_Depth loop");
         RL ("      declare");
         RL ("         Nm : constant String := Rule_Name (P.Err_Stk (K));");
         RL ("         Sp : Natural := P.Err_Stkpos (K);");
         RL ("         L  : Natural := 1;");
         RL ("         Ls : Natural := 1;");
         RL ("         Le : Natural;");
         RL ("      begin");
         RL ("         if Nm'Length > 0 then");
         RL ("            while Sp <= Last and then P.Text (Sp) in ' ' | ASCII.HT | ASCII.LF | ASCII.CR loop");
         RL ("               Sp := Sp + 1;");
         RL ("            end loop;");
         RL ("            for I in 1 .. Natural'Min (Sp, Last + 1) - 1 loop");
         RL ("               if P.Text (I) = ASCII.LF then");
         RL ("                  L := L + 1;");
         RL ("                  Ls := I + 1;");
         RL ("               end if;");
         RL ("            end loop;");
         RL ("            if L + (if At_End then 1 else 3) <= Line then");
         RL ("               Le := Ls;");
         RL ("               while Le <= Last and then P.Text (Le) /= ASCII.LF loop");
         RL ("                  Le := Le + 1;");
         RL ("               end loop;");
         RL ("               Append (Msg, ASCII.LF & ""  "" & Img (L) & "":"" & Img (Sp - Ls + 1)");
         RL ("                 & "":"" & Img (Sp - 1) & ""..""");
         RL ("                 & Img (Line) & "":"" & Img (Col) & "":"" & Img (At_Pos - 1) & "": """);
         RL ("                 & (if At_End then ""the "" else ""inside the "") & Nm");
         RL ("                 & "" that begins here"" & (if At_End then "" is not finished:"" else "":"")");
         RL ("                 & ASCII.LF & ""  "" & P.Text (Ls .. Le - 1) & ASCII.LF & ""  """);
         RL ("                 & (if Sp - Ls <= Spaces'Length then Spaces (1 .. Sp - Ls) else Spaces)");
         RL ("                 & ""^"");");
         RL ("               exit;");
         RL ("            end if;");
         RL ("         end if;");
         RL ("      end;");
         RL ("   end loop;");
         RL ("   return To_String (Msg);");
         RL ("end Render;");
         RL ("");
      end;

      --  Write_<root>: the tree as text, when the grammar was generated with
      --  --writer.  Canonical, not lossless: literals come from the grammar,
      --  tokens from their text, and a blank goes between two items only where
      --  they would run together.  A bit rule in the text is written by its own
      --  Emit_Bits_<rule> (which runs its %emit), its octets going in as they
      --  are.  What it cannot write it says at run time, at the node, so a
      --  shape that is not built yet is never written as something close:
      --  alternatives are not recorded in this tree, so a rule that has them
      --  is not written.
      if Writer_On and then (Is_Record (Analyze (Rules, 1))
                             or else Analyze (Rules, 1).Kind = List
                             or else Over_Leaf (Rules, 1))
      then
         declare
            WB : U renames Bdy;

            procedure P (Ind : Natural; S : String) is
            begin
               Append (WB, [1 .. 3 * Ind => ' ']);
               Append (WB, S);
               Append (WB, LF);
            end P;

            function Q (S : String) return String is ("""" & Ada_Escape (S) & """");

            function Bad (Why : String) return String is
              ("Badw (W, " & Q (Why) & ");");

            function Core_Ok (Core : String) return Boolean is
               J : constant Natural := Find (Rules, Core);
            begin
               return (J > 0 and then Rules (J).Jet_Code /= Null_Unbounded_String)
                 or else (Core = "word" and then J = 0);
            end Core_Ok;

            --  The scanner that reads a token of this rule, "null" if none.
            function Scan_Of (Nm : String; Depth : Natural := 0) return String is
               J : constant Natural := Find (Rules, Nm);
            begin
               if Nm = "str" then
                  return (if Core_Ok ("str") then "Scan_Str'Access" else "null");
               elsif Nm = "int" or else (Scalar_Ada_Type (Nm) /= ""
                                         and then Nm /= "word" and then Nm /= "atom"
                                         and then Nm /= "bool" and then Nm /= "flag")
               then
                  return (if Core_Ok ("int") then "Scan_Int'Access" else "null");
               elsif Nm = "word" or else Nm = "atom" or else Nm = "bool"
                 or else Nm = "flag"
               then
                  return (if Core_Ok ("word") then "Scan_Word'Access" else "null");
               end if;
               if J = 0 or else Depth > 8 then
                  return "null";
               end if;
               if Is_Char_Rule (Rules, Nm) then
                  return "Scan_" & Ada_Ident (Nm) & "'Access";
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

            --  Write a scalar, enum or bit rule value, or a record held by
            --  value, the object Expr.
            procedure Leaf_Value (Nm, Expr, Gap : String; Ind : Natural) is
               J : constant Natural := Find (Rules, Nm);
               T : constant String :=
                 Value_Type (Rules, Nm);
            begin
               if J = 0
                 and then HBNF_Grammar.Is_Wire_Rule (Nm)
               then
                  P (Ind, "declare");
                  P (Ind + 1, "Bq  : Octets;");
                  P (Ind + 1, "Nbq : Natural;");
                  P (Ind + 1, "Okq : Boolean;");
                  P (Ind + 1, "Mq  : Unbounded_String;");
                  P (Ind, "begin");
                  P (Ind + 1, "Emit_Bits_" & Ada_Ident (Nm) & " (" & Expr
                     & ", Bq, Nbq, Okq, Mq);");
                  P (Ind + 1, "if not Okq then");
                  P (Ind + 2, "Badw (W, To_String (Mq));");
                  P (Ind + 1, "elsif Nbq mod 8 /= 0 then");
                  P (Ind + 2, Bad ("`" & Nm & "` does not end on an octet, so it cannot be written as text"));
                  P (Ind + 1, "else");
                  P (Ind + 2, "for K in 0 .. Nbq / 8 - 1 loop");
                  P (Ind + 3, "Wput (W, (1 => Character'Val (Bq.Element (K))));");
                  P (Ind + 2, "end loop;");
                  P (Ind + 1, "end if;");
                  P (Ind, "end;");
               elsif J > 0 and then Analyze (Rules, J).Kind = Scalar
                 and then not Rules (J).Pattern.Is_Empty
              and then (for all X of Rules (J).Pattern =>
                          X.Kind = Literal and then X.Min = 1 and then X.Max = 1)
               then
                  --  a rule that is one literal: the literal is its value
                  P (Ind, "Wlit (W, " & Gap & ", "
                     & Q (Lit_Text (J)) & ");");
               elsif J > 0 and then Analyze (Rules, J).Kind in Struct | List | Enum and then Scalar_Ada_Type (Nm) = "" then
                  P (Ind, "Wr_" & Ada_Ident (Nm) & " (W, " & Expr & ");");
               elsif J > 0 and then Analyze (Rules, J).Kind = Scalar
                 and then Over_Leaf (Rules, J)
               then
                  P (Ind, "Wr_"
                     & Ada_Ident (To_String (Rules (Leaf_Record (Rules, Nm)).Name))
                     & " (W, " & Expr & ");");
               elsif T = "Unbounded_String" then
                  P (Ind, "W" & (if Has_Str (Nm) then "str" else "tok") & " (W, "
                     & Gap & ", To_String (" & Expr & "), " & Scan_Of (Nm) & ");");
               elsif T = "Boolean" then
                  P (Ind, "Wtok (W, " & Gap & ", (if " & Expr
                     & " then ""yes"" else ""no""), " & Scan_Of ("word") & ");");
               elsif T = "Unsigned_64" then
                  P (Ind, "Wtok (W, " & Gap & ", Trim_Img (Unsigned_64'Image ("
                     & Expr & ")), " & Scan_Of ("int") & ");");
               elsif T /= "" then
                  P (Ind, "Wtok (W, " & Gap & ", Trim_Img (Long_Long_Integer'Image (Long_Long_Integer ("
                     & Expr & "))), " & Scan_Of ("int") & ");");
               else
                  P (Ind, Bad ("`" & Nm & "` is not a value the writer knows how to write"));
               end if;
            end Leaf_Value;

            --  One member of a record, or a repeated name of a sequence.
            procedure Member
              (Idx : Natural; Nm : String; Is_List : Boolean; Prefix, Gap : String;
               Ind : Natural; Held : Boolean)
            is
               F   : constant String := Prefix & Ada_Field (Nm);
               J   : constant Natural := Find (Rules, Nm);
               Rec : constant Natural :=
                 (if J > 0 and then Is_Record (Analyze (Rules, J)) then J
                  elsif Is_Back (Backs, Idx, Nm) then Leaf_Record (Rules, Nm)
                  elsif Held and then Alias_Record (Rules, Nm) /= 0
                  then Leaf_Record (Rules, Nm)
                  else 0);
            begin
               if Is_List then
                  P (Ind, "for Ex of " & F & " loop");
                  if J > 0 and then Is_Record (Analyze (Rules, J)) then
                     P (Ind + 1, "if Ex /= null then Wr_" & Ada_Ident (Nm) & " (W, Ex.all); end if;");
                  elsif Alias_Record (Rules, Nm) /= 0 then
                     P (Ind + 1, "if Ex /= null then Wr_"
                        & Ada_Ident (To_String (Rules (Leaf_Record (Rules, Nm)).Name))
                        & " (W, Ex.all); end if;");
                  elsif J > 0 and then Over_Leaf (Rules, J)
                    and then Analyze (Rules, Leaf_Target (Rules, J)).Kind = List
                  then
                     P (Ind + 1, "Wr_"
                        & Ada_Ident (To_String (Rules (Leaf_Target (Rules, J)).Name))
                        & " (W, Ex);");
                  else
                     Leaf_Value (Nm, "Ex", Gap, Ind + 1);
                  end if;
                  P (Ind, "end loop;");
               elsif Rec > 0 then
                  P (Ind, "if " & F & " /= null then Wr_"
                     & Ada_Ident (To_String (Rules (Rec).Name)) & " (W, " & F
                     & ".all); end if;");
               else
                  Leaf_Value (Nm, F, Gap, Ind);
               end if;
            end Member;

            --  The elements of a sequence, through accessor Prefix.
            procedure Elements
              (Idx : Natural; Els : Element_Vectors.Vector; Prefix, Gap : String;
               Ind : Natural; Held : Boolean; Alt_Ok : Boolean := False;
               Alt_Off : Natural := 0) is
               --  `x as K`: how x is written, for the `$K` that writes it again
               Tag_Name, Tag_Nm : String_Vectors.Vector;
               Last_Nm : Unbounded_String;
               Last_List : Boolean := False;
            begin
               if (for some X of Els => X.Kind = Alt) then
                  if not Alt_Ok then
                     P (Ind, Bad ("an alternation inside a group is not recorded in an Ada tree, so it is not written yet"));
                     return;
                  end if;
                  --  one branch per alternative, chosen by the one the parser took
                  declare
                     St : Natural := 1;
                     Br : Natural := 0;
                     Nn : constant Natural := Natural (Els.Length);
                  begin
                     P (Ind, "case " & Prefix & "Alt_No is");
                     for K in 1 .. Nn + 1 loop
                        if K > Nn or else Els (K).Kind = Alt then
                           Br := Br + 1;
                           declare
                              Sub : Element_Vectors.Vector;
                           begin
                              for J in St .. K - 1 loop
                                 Sub.Append (Els (J));
                              end loop;
                              P (Ind + 1, "when " & Img (Br + Alt_Off) & " =>");
                              Elements (Idx, Sub, Prefix, Gap, Ind + 2, Held);
                              P (Ind + 2, "null;");
                           end;
                           St := K + 1;
                        end if;
                     end loop;
                     P (Ind + 1, "when others =>");
                     P (Ind + 2, Bad ("no alternative was recorded (generate with --writer)"));
                     P (Ind, "end case;");
                  end;
                  return;
               end if;
               for E of Els loop
                  case E.Kind is
                     when Literal =>
                        P (Ind, "Wlit (W, " & Gap & ", " & Q (To_String (E.Lit)) & ");");
                     when Name =>
                        Member (Idx, To_String (E.Name),
                                E.Min /= 1 or else E.Max /= 1, Prefix, Gap, Ind, Held);
                        Last_Nm := E.Name;
                        Last_List := E.Min /= 1 or else E.Max /= 1;
                     when Block =>
                        if E.Op = B_As and then Last_Nm /= Null_Unbounded_String then
                           Tag_Name.Append (E.Ctx);
                           Tag_Nm.Append (Last_Nm);
                        elsif E.Op = B_Same and then E.Path /= Null_Unbounded_String then
                           for T in 1 .. Natural (Tag_Name.Length) loop
                              if Tag_Name (T) = E.Ctx then
                                 P (Ind, "Wlit (W, " & Gap & ", " & Q (To_String (E.Path)) & ");");
                                 Member (Idx, To_String (Tag_Nm (T)), False, Prefix, "False", Ind, Held);
                              end if;
                           end loop;
                        elsif E.Op = B_Same then
                           for T in 1 .. Natural (Tag_Name.Length) loop
                              if Tag_Name (T) = E.Ctx then
                                 Member (Idx, To_String (Tag_Nm (T)), False, Prefix, Gap, Ind, Held);
                              end if;
                           end loop;
                        end if;
                     when Group =>
                        if E.Min /= 1 or else E.Max /= 1 then
                           P (Ind, Bad ("a repeated group inside a sequence"));
                        else
                           Elements (Idx, E.Items, Prefix, Gap, Ind, Held);
                        end if;
                     when others =>
                        P (Ind, Bad ("an element the writer does not know"));
                  end case;
               end loop;
            end Elements;

            function List_Elem_Type (Info : Rule_Info; CN : String) return String is
              (if not Info.Elem_Members.Is_Empty then CN & "_Type" else CN & "_Type");
         begin
            P (1, "--  ---- write (the tree as text, canonical) ----");
            P (1, "type Scan_Access is access function (S : String; Pos, Len : Natural) return Natural;");
            P (1, "type Wr_State is record");
            P (2, "Buf   : Unbounded_String;");
            P (2, "Last  : Character := Character'Val (0);");
            P (2, "Bad   : Unbounded_String;");
            P (2, "Pscan : Scan_Access := null;");
            P (2, "Ptxt  : Unbounded_String;");
            P (2, "Lay   : access Layout'Class := null;");
            P (1, "end record;");
            P (1, "");
            P (1, "procedure Badw (W : in out Wr_State; Why : String) is");
            P (1, "begin");
            P (2, "if Length (W.Bad) = 0 then");
            P (3, "W.Bad := To_Unbounded_String (Why);");
            P (2, "end if;");
            P (1, "end Badw;");
            P (1, "");
            P (1, "procedure Wput (W : in out Wr_State; S : String) is");
            P (1, "begin");
            P (2, "if S'Length > 0 then");
            P (3, "Append (W.Buf, S);");
            P (3, "W.Last := S (S'Last);");
            P (2, "end if;");
            P (1, "end Wput;");
            P (1, "");
            P (1, "function Wdelim (C : Character) return Boolean is");
            P (2, "(C in '(' | ')' | '[' | ']' | ',' | ';');");
            P (1, "");
            P (1, "function Trim_Img (S : String) return String is");
            P (2, "(if S'Length > 0 and then S (S'First) = ' ' then S (S'First + 1 .. S'Last) else S);");
            P (1, "");
            P (1, "--  Would the item just written, with Mid and S after it, still end where it");
            P (1, "--  did when the grammar's own scanner reads it?");
            P (1, "function Wfits (W : Wr_State; Mid, S : String) return Boolean is");
            P (2, "T : constant String := To_String (W.Ptxt) & Mid & S;");
            P (1, "begin");
            P (2, "return W.Pscan (T, 1, T'Last) = Length (W.Ptxt);");
            P (1, "end Wfits;");
            P (1, "");
            P (1, "--  What goes between the last item and S: nothing, a blank or a newline, the");
            P (1, "--  first that keeps the last item from reading on into S.");
            P (1, "procedure Wbetween (W : in out Wr_State; Gap : Boolean; S : String) is");
            P (2, "A : constant Character := W.Last;");
            P (1, "begin");
            P (2, "if Length (W.Buf) = 0 or else S'Length = 0 then");
            P (3, "return;");
            P (2, "end if;");
            P (2, "declare");
            P (3, "B    : constant Character := S (S'First);");
            P (3, "Pref : constant String :=");
            P (4, "(if Gap and then A > ' ' and then B > ' ' and then not Wdelim (A)");
            P (4, "   and then not Wdelim (B) then "" "" else """");");
            P (2, "begin");
            P (3, "if W.Pscan /= null and then A > ' ' then");
            P (4, "if Wfits (W, Pref, S) then");
            P (5, "Wput (W, Pref);");
            P (4, "elsif Gap and then Wfits (W, "" "", S) then");
            P (5, "Wput (W, "" "");");
            P (4, "elsif Gap and then Wfits (W, (1 => ASCII.LF), S) then");
            P (5, "Wput (W, (1 => ASCII.LF));");
            P (4, "else");
            P (5, "Badw (W, ""two items cannot be written apart: the first would read on into the second"");");
            P (4, "end if;");
            P (3, "else");
            P (4, "Wput (W, Pref);");
            P (3, "end if;");
            P (2, "end;");
            P (1, "end Wbetween;");
            P (1, "");
            P (1, "procedure Wenter (W : in out Wr_State; Rule : String) is");
            P (1, "begin");
            P (2, "if W.Lay /= null then");
            P (3, "On_Enter (W.Lay.all, Rule);");
            P (2, "end if;");
            P (1, "end Wenter;");
            P (1, "");
            P (1, "procedure Wleave (W : in out Wr_State; Rule : String) is");
            P (1, "begin");
            P (2, "if W.Lay /= null then");
            P (3, "On_Leave (W.Lay.all, Rule);");
            P (2, "end if;");
            P (1, "end Wleave;");
            P (1, "");
            P (1, "procedure Wtext (W : in out Wr_State; Gap : Boolean; S : String; Scan : Scan_Access) is");
            P (2, "Sep   : Opt_Text;");
            P (2, "Out_T : Unbounded_String := To_Unbounded_String (S);");
            P (1, "begin");
            P (2, "if S'Length > 0 and then W.Lay /= null then");
            P (3, "Sep := Before (W.Lay.all, S);");
            P (2, "end if;");
            P (2, "if Sep.Found then");
            P (3, "Wput (W, To_String (Sep.Text));");
            P (2, "else");
            P (3, "Wbetween (W, Gap, S);");
            P (2, "end if;");
            P (2, "if S'Length > 0 and then W.Lay /= null then");
            P (3, "declare");
            P (4, "R : constant Opt_Text := Replace (W.Lay.all, S);");
            P (3, "begin");
            P (4, "if R.Found then");
            P (5, "Out_T := R.Text;");
            P (4, "end if;");
            P (3, "end;");
            P (2, "end if;");
            P (2, "Wput (W, To_String (Out_T));");
            P (2, "W.Pscan := Scan;");
            P (2, "if Scan /= null then");
            P (3, "W.Ptxt := Out_T;");
            P (2, "end if;");
            P (1, "end Wtext;");
            P (1, "");
            P (1, "procedure Wlit (W : in out Wr_State; Gap : Boolean; S : String) is");
            P (1, "begin");
            P (2, "Wtext (W, Gap, S, null);");
            P (1, "end Wlit;");
            P (1, "");
            P (1, "procedure Wtok (W : in out Wr_State; Gap : Boolean; S : String; Scan : Scan_Access) is");
            P (1, "begin");
            P (2, "Wtext (W, Gap, S, Scan);");
            P (1, "end Wtok;");
            P (1, "");
            P (1, "procedure Wstr (W : in out Wr_State; Gap : Boolean; S : String; Scan : Scan_Access) is");
            P (2, "T : Unbounded_String := To_Unbounded_String ("""""""");");
            P (1, "begin");
            P (2, "for C of S loop");
            P (3, "if C = '""' or else C = '\' then");
            P (4, "Append (T, '\');");
            P (3, "end if;");
            P (3, "Append (T, C);");
            P (2, "end loop;");
            P (2, "Append (T, '""');");
            P (2, "Wtext (W, Gap, To_String (T), Scan);");
            P (1, "end Wstr;");
            P (1, "");
            for I in 1 .. N loop
               declare
                  Info : constant Rule_Info := Analyze (Rules, I);
                  CN   : constant String := Ada_Ident (To_String (Rules (I).Name));
               begin
                  if Is_Record (Info) or else Info.Kind in List | Enum then
                     P (1, "procedure Wr_" & CN & " (W : in out Wr_State; N : "
                        & CN & "_Type);");
                  end if;
               end;
            end loop;
            P (1, "");
            for I in 1 .. N loop
               declare
                  R    : constant Rule := Rules (I);
                  Info : constant Rule_Info := Analyze (Rules, I);
                  CN   : constant String := Ada_Ident (To_String (R.Name));
                  Gap  : constant String :=
                    (if R.Whitespace /= Null_Unbounded_String then "True" else "False");
               begin
                  if Is_Record (Info) then
                     P (1, "procedure Wr_" & CN & " (W : in out Wr_State; N : "
                        & CN & "_Type) is");
                     P (1, "begin");
                     P (2, "Wenter (W, " & Q (To_String (R.Name)) & ");");
                     if Natural (R.Pattern.Length) = 1 and then R.Pattern (1).Kind = Group then
                        Elements (I, R.Pattern (1).Items, "N.", Gap, 2, False);
                     else
                        Elements (I, R.Pattern, "N.", Gap, 2, False,
                                  Struct_Alt (R, Info));
                     end if;
                     P (2, "Wleave (W, " & Q (To_String (R.Name)) & ");");
                     P (1, "end Wr_" & CN & ";");
                     P (1, "");
                  elsif Info.Kind = List then
                     P (1, "procedure Wr_" & CN & " (W : in out Wr_State; N : "
                        & CN & "_Type) is");
                     P (1, "begin");
                     P (2, "Wenter (W, " & Q (To_String (R.Name)) & ");");
                     declare
                        Nl : constant String :=
                          (if I = 1 and then HBNF_Grammar.Statements
                           then "Wlit (W, False, (1 => ASCII.LF));" else "null;");
                     begin
                        if Info.Elem_Members.Is_Empty and then Info.Elem_Name = Null_Unbounded_String then
                           --  repeated literals: each element is the text it matched
                           P (2, "for Ex of N loop");
                           P (3, "Wlit (W, " & Gap & ", To_String (Ex));");
                           P (3, Nl);
                           P (2, "end loop;");
                        elsif not Info.Elem_Members.Is_Empty and then R.Left_Bases > 0 then
                           P (2, "declare");
                           P (3, "First : Boolean := True;");
                           P (2, "begin");
                           P (3, "for Ex of N loop");
                           P (4, "if First then");
                           Elements (I, Base_Branches (R), "Ex.", Gap, 5, True, True, 0);
                           P (5, "null;");
                           P (4, "else");
                           Elements (I, Tail_Branches (R), "Ex.", Gap, 5, True, True,
                                     Alt_Labels_Count (Base_Branches (R)));
                           P (5, "null;");
                           P (4, "end if;");
                           P (4, "First := False;");
                           P (4, Nl);
                           P (3, "end loop;");
                           P (2, "end;");
                        elsif not Info.Elem_Members.Is_Empty then
                           P (2, "for Ex of N loop");
                           Elements (I, R.Pattern (1).Items, "Ex.", Gap, 3, True,
                                     Entry_Alt (R, Info));
                           P (3, Nl);
                           P (2, "end loop;");
                        else
                           declare
                              EN : constant String := To_String (Info.Elem_Name);
                              E  : constant Natural := Find (Rules, EN);
                           begin
                              P (2, "for Ex of N loop");
                              if E > 0 and then Is_Record (Analyze (Rules, E)) then
                                 P (3, "if Ex /= null then Wr_" & Ada_Ident (EN) & " (W, Ex.all); end if;");
                              elsif Alias_Record (Rules, EN) /= 0 then
                                 P (3, "if Ex /= null then Wr_"
                                    & Ada_Ident (To_String (Rules (Leaf_Record (Rules, EN)).Name))
                                    & " (W, Ex.all); end if;");
                              elsif E > 0 and then Over_Leaf (Rules, E)
                                and then Analyze (Rules, Leaf_Target (Rules, E)).Kind = List
                              then
                                 P (3, "Wr_"
                                    & Ada_Ident (To_String (Rules (Leaf_Target (Rules, E)).Name))
                                    & " (W, Ex);");
                              else
                                 Leaf_Value (EN, "Ex", Gap, 3);
                              end if;
                              P (3, Nl);
                              P (2, "end loop;");
                           end;
                        end if;
                     end;
                     P (2, "Wleave (W, " & Q (To_String (R.Name)) & ");");
                     P (1, "end Wr_" & CN & ";");
                     P (1, "");
                  elsif Info.Kind = Enum then
                     declare
                        Names : constant String_Vectors.Vector :=
                          Enum_Names (Info.Literals);
                     begin
                        P (1, "procedure Wr_" & CN & " (W : in out Wr_State; N : "
                           & CN & "_Type) is");
                        P (1, "begin");
                        P (2, "case N is");
                        for K in 1 .. Natural (Info.Literals.Length) loop
                           P (3, "when " & CN & "_" & To_String (Names (K))
                              & " => Wlit (W, " & Gap & ", "
                              & Q (To_String (Info.Literals (K))) & ");");
                        end loop;
                        P (2, "end case;");
                        P (1, "end Wr_" & CN & ";");
                        P (1, "");
                     end;
                  end if;
               end;
            end loop;
            declare
               CN : constant String := Ada_Ident (To_String (Rules (1).Name));
            begin
               P (1, "procedure Write_" & CN & " (V : " & Ret_Type (1)
                  & "; Text : out Unbounded_String; Ok : out Boolean;");
               P (3, "Message : out Unbounded_String) is");
               P (2, "Lay : Layout;");
               P (1, "begin");
               P (2, "Write_" & CN & "_With (V, Lay, Text, Ok, Message);");
               P (1, "end Write_" & CN & ";");
               P (1, "");
               P (1, "procedure Write_" & CN & "_With (V : " & Ret_Type (1)
                  & ";");
               P (3, "Lay : in out Layout'Class; Text : out Unbounded_String; Ok : out Boolean;");
               P (3, "Message : out Unbounded_String) is");
               P (2, "W : Wr_State;");
               P (1, "begin");
               P (2, "W.Lay := Lay'Unrestricted_Access;");
               P (2, "Wr_" & (if Over_Leaf (Rules, 1)
                              and then not Is_Record (Analyze (Rules, 1))
                              and then Analyze (Rules, 1).Kind /= List
                              then Ada_Ident (To_String (Rules (Leaf_Target (Rules, 1)).Name))
                              else CN) & " (W, V);");
               P (2, "Text := W.Buf;");
               P (2, "Ok := Length (W.Bad) = 0;");
               P (2, "Message := W.Bad;");
               P (1, "end Write_" & CN & "_With;");
               P (1, "");
            end;
         end;
      end if;

      --  Parse_Text: the whole text through the root rule.
      declare
         V : HBNF_Template.Context := HBNF_Template.View;
      begin
         HBNF_Template.Put (V, "root_type", Ret_Type (1));
         HBNF_Template.Put (V, "bit_init", (if Is_Hosted then ", Bit => 0" else ""));
         HBNF_Template.Put (V, "reset",
           (if Is_Hosted and then Hosted_Acts
            then "      Bnf_Warns.Clear;" & LF else "")
           & (if HBNF_Grammar.Uses_Frames
              then "      Frames.Clear; Fb := 0;"
                   & (if HBNF_Grammar.Frame_Size (To_String (Rules (1).Name)) > 0
                      then " for Ii in 1 .. " & Img (HBNF_Grammar.Frame_Size (To_String (Rules (1).Name)))
                           & " loop Frames.Append (0); end loop;"
                      else "") & LF else ""));
         HBNF_Template.Put (V, "actions",
           (if not Is_Hosted and then Any_Text_Action (Rules)
              and then (Is_Record (Analyze (Rules, 1)) or else Analyze (Rules, 1).Kind = List)
            then
              "      declare" & LF
              & "         H : Hooks;" & LF
              & "      begin" & LF
              & "         H.Text := P.Text;" & LF
              & "         Act_" & Ada_Ident (To_String (Rules (1).Name)) & " (R, H);" & LF
              & "         if H.Nerr > 0 then" & LF
              & "            raise Parse_Error with Natural'Image (H.Err_Line) (2 .. Natural'Image (H.Err_Line)'Last) & "":0: "" & H.Msg (1 .. H.Msg_Len);" & LF
              & "         end if;" & LF
              & "      end;" & LF
            elsif Is_Hosted and then Hosted_Acts
              and then (Is_Record (Analyze (Rules, 1))
                        or else Analyze (Rules, 1).Kind = List)
            then
              "      declare" & LF
              & "         H : Hooks;" & LF
              & "      begin" & LF
              & "         Act_" & Ada_Ident (To_String (Rules (1).Name)) & " (R, H);" & LF
              & "         Bnf_Warns := H.Warnings;" & LF
              & "      exception" & LF
              & "         when Bnf_Action_Fail =>" & LF
              & "            raise Parse_Error with To_String (H.Msg);" & LF
              & "      end;" & LF
            else ""));
         HBNF_Template.Put (V, "root_fn",
           "Parse_" & Ada_Ident (To_String (Rules (1).Name)));
         --  The root skips whitespace around itself if its file does.
         HBNF_Template.Put (V, "lead_ws",
           (if Rules (1).Whitespace /= Null_Unbounded_String
              and then not (not Rules (1).Pattern.Is_Empty
                            and then HBNF_Grammar.Is_Blanks_Element (Rules (1), Rules (1).Pattern.First_Element))
            then "      Skip_Ws (P);" & LF else ""));
         HBNF_Template.Put (V, "trail_ws",
           (if Rules (1).Whitespace /= Null_Unbounded_String
            then "      Skip_Ws (P);" & LF else ""));
         Append (Bdy, HBNF_Template.Render_File ((if HBNF_Grammar.Uses_Reread then "ada_parse_text_rr" else "ada_parse_text"), V));
      end;
      Append (Bdy, LF);
      Append (Bdy, LF);
      if Epilogue ("Ada") /= "" then
         Append (Bdy, Epilogue ("Ada"));
         Append (Bdy, LF);
      end if;
      Append (Bdy, "end " & Package_Name & ".Parser;");
      Append (Bdy, LF);

      return To_String (Spec) & LF & With_Range_Helpers (To_String (Bdy));
   end Emit_Parser;

end HBNF_Ada;
