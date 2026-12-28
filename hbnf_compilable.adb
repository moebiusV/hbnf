pragma Ada_2022;

with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Vectors;
with Ada.Strings.Hash;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with HBNF_Lookahead;

package body HBNF_Compilable is

   function "=" (A, B : Ada.Strings.Unbounded.Unbounded_String) return Boolean
     renames Ada.Strings.Unbounded."=";
   package Cond_Vectors is new Ada.Containers.Vectors (Positive, Ada.Strings.Unbounded.Unbounded_String);
   Col_Conds : Cond_Vectors.Vector;

   function Add_Col_Cond (Code : String) return Natural is
   begin
      for K in 1 .. Natural (Col_Conds.Length) loop
         if Ada.Strings.Unbounded.To_String (Col_Conds (K)) = Code then
            return K;
         end if;
      end loop;
      Col_Conds.Append (Ada.Strings.Unbounded.To_Unbounded_String (Code));
      return Natural (Col_Conds.Length);
   end Add_Col_Cond;

   function Col_Cond (N : Natural) return String is (Ada.Strings.Unbounded.To_String (Col_Conds (N)));


   use Ada.Strings.Unbounded;
   use HBNF_Grammar;

   function Has_Alt (V : Element_Vectors.Vector) return Boolean is
     (for some E of V => E.Kind = Alt);

   --  A literal's UTF-8 bytes as single-code-point ranges.
   function Code_Points (S : String) return Cp_Range_Vectors.Vector is
      V : Cp_Range_Vectors.Vector;
      I : Natural := S'First;
   begin
      while I <= S'Last loop
         declare
            B0 : constant Natural := Character'Pos (S (I));
            C  : Natural;
            N  : Natural;
         begin
            if B0 < 16#80# then
               C := B0; N := 1;
            elsif B0 in 16#C0# .. 16#DF# then
               C := B0 - 16#C0#; N := 2;
            elsif B0 in 16#E0# .. 16#EF# then
               C := B0 - 16#E0#; N := 3;
            elsif B0 in 16#F0# .. 16#F7# then
               C := B0 - 16#F0#; N := 4;
            else
               C := B0; N := 1;
            end if;
            for K in 1 .. N - 1 loop
               exit when I + K > S'Last;
               declare
                  B : constant Natural := Character'Pos (S (I + K));
               begin
                  if B not in 16#80# .. 16#BF# then
                     N := 1; C := B0; exit;
                  end if;
                  C := C * 16#40# + (B - 16#80#);
               end;
            end loop;
            V.Append (Cp_Range'(Lo => C, Hi => C, Lo2 => 1, Hi2 => 0));
            I := I + N;
         end;
      end loop;
      return V;
   end Code_Points;

   --  The code points a literal matches: one branch, the code points in order.  A case-insensitive one
   --  (`%i"A"`) has, for each ASCII letter, a position that is the letter in both cases (a second range), so
   --  a word of any length is one branch and not a branch for each of its 2**n spellings.
   function Case_Variants (S : String; No_Case : Boolean)
     return Cp_Branch_Vectors.Vector is
      Branch : Cp_Range_Vectors.Vector;
      Result : Cp_Branch_Vectors.Vector;
   begin
      for Rg of Code_Points (S) loop
         declare
            Other : constant Natural :=
              (if not No_Case or else Rg.Lo /= Rg.Hi then 0
               elsif Rg.Lo in 65 .. 90 then Rg.Lo + 32
               elsif Rg.Lo in 97 .. 122 then Rg.Lo - 32
               else 0);
         begin
            if Other /= 0 then
               Branch.Append (Cp_Range'(Lo => Rg.Lo, Hi => Rg.Hi, Lo2 => Other, Hi2 => Other));
            else
               Branch.Append (Rg);
            end if;
         end;
      end loop;
      Result.Append (Branch);
      return Result;
   end Case_Variants;

   procedure Reject (Rule_Name, What : String) is
   begin
      raise Parse_Error with
        Rule_Name & ": " & What & " inside a sequence is not supported by "
        & "the compiled backends yet; move it into a rule of its own";
   end Reject;

   function Same (A, B : Element_Access) return Boolean;

   function Same_Seq (A, B : Element_Vectors.Vector) return Boolean is
     (Natural (A.Length) = Natural (B.Length)
      and then (for all I in 1 .. Natural (A.Length) => Same (A (I), B (I))));

   function Same (A, B : Element_Access) return Boolean is
     (A.Kind = B.Kind and then A.Min = B.Min and then A.Max = B.Max
      and then (case A.Kind is
                  when Literal => A.Lit = B.Lit and then A.No_Case = B.No_Case,
                  when Name    => A.Name = B.Name,
                  when Group   => Same_Seq (A.Items, B.Items),
                  when Char_Range   => A.Lo = B.Lo and then A.Hi = B.Hi,
                  when Block   => A.Code = B.Code,
                  when Alt     => True,
                  when Negation => Same_Seq (A.Operand, B.Operand),
                  when Bit_Field => False));

   function Image (V : Element_Vectors.Vector; First, Last : Natural)
     return String is
      Buf : Unbounded_String;
   begin
      for I in First .. Last loop
         if I > First then
            Append (Buf, " ");
         end if;
         case V (I).Kind is
            when Literal =>
               Append (Buf, (if V (I).No_Case then "i" else "")
                            & '"' & To_String (V (I).Lit) & '"');
            when Name    => Append (Buf, V (I).Name);
            when Group   => Append (Buf, "( ... )");
            when Char_Range   => Append (Buf, "0x..");
            when Block   => Append (Buf, "%action{ ... }");
            when Alt     => Append (Buf, "|");
            when Bit_Field =>
               null;     --  a rule with bit fields never reaches here (Split_Wire)
            when Negation =>
               null;   --  resolved into a rule of ranges before this runs
         end case;
      end loop;
      return To_String (Buf);
   end Image;

   --  Shadowed alternatives found: each is printed as it is found, and the
   --  check fails once the whole schema has been walked.
   Shadowed : Natural := 0;

   --  Ordered choice keeps the first branch that matches, so a branch that
   --  begins with the whole of an earlier one can never be reached: the
   --  earlier one matches first (`"keypair" name | "keypair" name "key" k`
   --  never reads the key).  Reject it rather than parse less than the
   --  grammar says.
   Shadow_Ok : Boolean := False;

   procedure Allow_Shadowing (On : Boolean) is
   begin
      Shadow_Ok := On;
   end Allow_Shadowing;

   --  A choice among literals alone is read as a set of words, with no way
   --  back; the longer one goes first even with --forks.
   function Only_Literals (V : Element_Vectors.Vector) return Boolean is
      Prev : Boolean := False;       --  the previous element is a literal
   begin
      for E of V loop
         if E.Kind = Alt then
            Prev := False;
         elsif E.Kind /= Literal or else Prev then
            return False;            --  not a literal, or two in a row
         else
            Prev := True;
         end if;
      end loop;
      return True;
   end Only_Literals;

   procedure Check_Shadowing (Rule_Name : String; V : Element_Vectors.Vector)
   is
      type Span is record
         First, Last : Natural;
      end record;
      type Span_Array is array (Positive range <>) of Span;
      Count : Natural := 1;
   begin
      for E of V loop
         if E.Kind = Alt then
            Count := Count + 1;
         end if;
      end loop;
      if Count = 1 then
         return;
      end if;
      declare
         Br : Span_Array (1 .. Count);
         K  : Positive := 1;
         St : Positive := 1;
      begin
         for I in 1 .. Natural (V.Length) + 1 loop
            if I > Natural (V.Length) or else V (I).Kind = Alt then
               Br (K) := (St, I - 1);
               K := K + 1;
               St := I + 1;
            end if;
         end loop;
         for I in Br'Range loop
            for J in I + 1 .. Br'Last loop
               declare
                  LI : constant Natural := Br (I).Last - Br (I).First + 1;
                  LJ : constant Natural := Br (J).Last - Br (J).First + 1;
               begin
                  if LI > 0 and then LI < LJ
                    and then not (Shadow_Ok and then not Only_Literals (V))
                    and then (for all X in 0 .. LI - 1 =>
                                Same (V (Br (I).First + X),
                                      V (Br (J).First + X)))
                  then
                     Shadowed := Shadowed + 1;
                     HBNF_Grammar.Warn
                       (Rule_Name,
                        "the alternative `"
                        & Image (V, Br (J).First, Br (J).Last)
                        & "` can never match: the earlier `"
                        & Image (V, Br (I).First, Br (I).Last)
                        & "` matches its start first (put the longer one "
                        & "first)");
                  end if;
               end;
            end loop;
         end loop;
      end;
   end Check_Shadowing;

   --  Walk a sequence (or an alternation's branches).  Sole is True when V
   --  is a rule's whole pattern and has exactly one element: that element's
   --  repetition or grouping is the rule itself (a list, an optional rule,
   --  a grouped alternation) and the emitters handle it.
   procedure Walk
     (Rule_Name : String; V : Element_Vectors.Vector; Sole : Boolean) is
   begin
      Check_Shadowing (Rule_Name, V);
      for E of V loop
         case E.Kind is
            when Group =>
               if not Sole then
                  if E.Min /= 1 or else E.Max /= 1 then
                     Reject (Rule_Name,
                             (if E.Min = 0 and then E.Max = 1
                              then "an optional [ ]"
                              else "a repeated group"));
                  elsif Has_Alt (E.Items) then
                     Reject (Rule_Name, "an alternation group ( a / b )");
                  end if;
               end if;
               Walk (Rule_Name, E.Items, False);
            when Name =>
               if not Sole and then (E.Min /= 1 or else E.Max /= 1) then
                  Reject (Rule_Name,
                          "a repeated reference to " & To_String (E.Name));
               end if;
            when Literal | Alt | Char_Range | Block =>
               null;
            when Bit_Field =>
               null;     --  a rule with bit fields never reaches here (Split_Wire)
            when Negation =>
               null;   --  resolved into a rule of ranges before this runs
         end case;
      end loop;
   end Walk;

   function Find (Rules : Rule_Vectors.Vector; Name : String) return Natural is
   begin
      for I in 1 .. Natural (Rules.Length) loop
         if To_String (Rules (I).Name) = Name then
            return I;
         end if;
      end loop;
      return 0;
   end Find;

   Class_Merge : Natural := 0;

   function Span_Less (A, B : Cp_Span) return Boolean is (A.Lo < B.Lo);

   procedure Set_Class_Merge (N : Natural) is
   begin
      Class_Merge := N;
   end Set_Class_Merge;

   package Span_Sorting is new Cp_Span_Vectors.Generic_Sorting ("<" => Span_Less);

   --  The branches, with each run of Class_Merge or more that are one code point made one branch of one class
   --  (the order of the branches is kept: the run stands where its first branch stood).
   function Merge_Classes (Branches : Cp_Branch_Atom_Vectors.Vector) return Cp_Branch_Atom_Vectors.Vector is
      function Is_One (B : Cp_Atom_Vectors.Vector) return Boolean is
        (Natural (B.Length) = 1 and then B (1).Kind = Single);
      Result : Cp_Branch_Atom_Vectors.Vector;
      K      : Natural := 1;
      N      : constant Natural := Natural (Branches.Length);
   begin
      if Class_Merge = 0 then
         return Branches;
      end if;
      while K <= N loop
         declare
            Last : Natural := K;
         begin
            if Is_One (Branches (K)) then
               while Last < N and then Is_One (Branches (Last + 1)) loop
                  Last := Last + 1;
               end loop;
            end if;
            if Last - K + 1 < Class_Merge then
               for J in K .. Last loop
                  Result.Append (Branches (J));
               end loop;
            else
               declare
                  Spans  : Cp_Span_Vectors.Vector;
                  Merged : Cp_Span_Vectors.Vector;
                  One    : Cp_Atom_Vectors.Vector;
                  Cls    : Cp_Atom (Single);
               begin
                  for J in K .. Last loop
                     declare
                        A : constant Cp_Atom := Branches (J) (1);
                     begin
                        Spans.Append (Cp_Span'(Lo => A.Lo, Hi => A.Hi));
                        if A.Hi2 >= A.Lo2 then
                           Spans.Append (Cp_Span'(Lo => A.Lo2, Hi => A.Hi2));
                        end if;
                        for X of A.Extra loop
                           Spans.Append (X);
                        end loop;
                     end;
                  end loop;
                  Span_Sorting.Sort (Spans);
                  for Sp of Spans loop      --  overlapping and touching spans are one
                     if not Merged.Is_Empty and then Sp.Lo <= Merged.Last_Element.Hi + 1 then
                        if Sp.Hi > Merged.Last_Element.Hi then
                           Merged.Reference (Merged.Last_Index).Hi := Sp.Hi;
                        end if;
                     else
                        Merged.Append (Sp);
                     end if;
                  end loop;
                  Cls := (Kind => Single, Lo => Merged (1).Lo, Hi => Merged (1).Hi, Lo2 => 1, Hi2 => 0,
                          Extra => Cp_Span_Vectors.Empty_Vector);
                  for I in 2 .. Natural (Merged.Length) loop
                     Cls.Extra.Append (Merged (I));
                  end loop;
                  One.Append (Cls);
                  Result.Append (One);
               end;
            end if;
            K := Last + 1;
         end;
      end loop;
      return Result;
   end Merge_Classes;

   function Char_DNF (Rules : Rule_Vectors.Vector; Nm : String)
      return Cp_Branch_Atom_Vectors.Vector is

      Looks : Natural := 0;     --  the lookaheads met so far, which name their functions

      function Has_Trailing_Rep (Sub : Cp_Branch_Atom_Vectors.Vector)
        return Boolean is
        (for some B of Sub =>
           Natural (B.Length) > 0
           and then B (Natural (B.Length)).Kind = Repeat);

      pragma Unreferenced (Has_Trailing_Rep);

      --  The flat DNF (branches of single code points) of a rule that is not
      --  repeated: a repetition inside it is a repetition of a repetition,
      --  which the scanner cannot express.
      function Flat (J : Natural; Depth : Natural) return Cp_Branch_Vectors.Vector is
         R : constant Rule := Rules (J);

         function Flat_Seq (First, Last : Natural) return Cp_Branch_Vectors.Vector is
            Branches : Cp_Branch_Vectors.Vector;
         begin
            Branches.Append (Cp_Range_Vectors.Empty_Vector);
            for K in First .. Last loop
               declare
                  E : constant Element_Access := R.Pattern (K);
               begin
                  if E.Min /= 1 or else E.Max /= 1 then
                     raise Parse_Error with To_String (R.Name)
                       & ": a repetition of a repetition is not a scanner";
                  end if;
                  if E.Kind = Char_Range then
                     for B of Branches loop
                        B.Append (Cp_Range'(Lo => E.Lo, Hi => E.Hi, Lo2 => 1, Hi2 => 0));
                     end loop;
                  elsif E.Kind = Literal then
                     declare
                        Variants     : constant Cp_Branch_Vectors.Vector :=
                          Case_Variants (To_String (E.Lit), E.No_Case);
                        New_Branches : Cp_Branch_Vectors.Vector;
                     begin
                        for B of Branches loop
                           for V of Variants loop
                              declare
                                 Cat : Cp_Range_Vectors.Vector := B;
                              begin
                                 for Rg of V loop
                                    Cat.Append (Rg);
                                 end loop;
                                 New_Branches.Append (Cat);
                              end;
                           end loop;
                        end loop;
                        Branches := New_Branches;
                     end;
                  elsif E.Kind = Block then
                     raise Parse_Error with To_String (R.Name)
                       & ": a lookahead (`!` or `&`), `bol` or `eol` inside what a character rule repeats "
                       & "cannot be scanned.  Put it outside the repetition, or write what "
                       & "is repeated as a rule that has none";
                  elsif E.Kind = Name then
                     declare
                        Idx : constant Natural := Find (Rules, To_String (E.Name));
                        Sub : Cp_Branch_Vectors.Vector;
                        New_Branches : Cp_Branch_Vectors.Vector;
                     begin
                        if Idx /= 0 then
                           Sub := Flat (Idx, Depth - 1);
                        end if;
                        for B of Branches loop
                           for S of Sub loop
                              declare
                                 Cat : Cp_Range_Vectors.Vector := B;
                              begin
                                 for Rg of S loop
                                    Cat.Append (Rg);
                                 end loop;
                                 New_Branches.Append (Cat);
                              end;
                           end loop;
                        end loop;
                        Branches := New_Branches;
                     end;
                  end if;
               end;
            end loop;
            return Branches;
         end Flat_Seq;
      begin
         if J = 0 or else Depth = 0 or else Natural (R.Pattern.Length) = 0 then
            declare
               One : Cp_Branch_Vectors.Vector;
            begin
               One.Append (Cp_Range_Vectors.Empty_Vector);
               return One;
            end;
         end if;
         declare
            P        : constant Element_Vectors.Vector := R.Pattern;
            Branches : Cp_Branch_Vectors.Vector;
            St       : Natural := 1;
         begin
            for K in 1 .. Natural (P.Length) + 1 loop
               if K > Natural (P.Length) or else P (K).Kind = Alt then
                  declare
                     Sub : Cp_Branch_Vectors.Vector := Flat_Seq (St, K - 1);
                  begin
                     for S of Sub loop
                        Branches.Append (S);
                     end loop;
                  end;
                  St := K + 1;
               end if;
            end loop;
            return Branches;
         end;
      end Flat;

      --  The flat DNF of one repeated element: a Char_Range, a plain Literal,
      --  or a Name of a repetition-free rule (nested repetition raises).  The
      --  result may be a multi-code-point DNF; the scanner matches one full
      --  branch per iteration (maximal munch).
      function Flat_Element (E : Element_Access; Depth : Natural)
        return Cp_Branch_Vectors.Vector is
         Result : Cp_Branch_Vectors.Vector;
      begin
         if E.Kind = Char_Range then
            declare
               Inner : Cp_Range_Vectors.Vector;
            begin
               Inner.Append (Cp_Range'(Lo => E.Lo, Hi => E.Hi, Lo2 => 1, Hi2 => 0));
               Result.Append (Inner);
            end;
         elsif E.Kind = Literal then
            Result := Case_Variants (To_String (E.Lit), E.No_Case);
         elsif E.Kind /= Name then
            raise Parse_Error with
              "a character rule repeats something that is not one character, a literal or a "
              & "rule: a repetition or a group with its own repetition inside it cannot be "
              & "compiled to a scanner.  Write it as a scanner action in the language of the "
              & "backend (`name = C { ... }`), or as a rule that repeats a single branch";
         else
            declare
               Idx : constant Natural := Find (Rules, To_String (E.Name));
            begin
               if Idx = 0 then
                  Result.Append (Cp_Range_Vectors.Empty_Vector);
               else
                  Result := Flat (Idx, Depth - 1);
               end if;
            end;
         end if;
         return Result;
      end Flat_Element;

      --  Is the rule at J one Flat can make into branches of single code points?  A repeated
      --  rule that is not (it holds a group, a lookahead, a repetition) is a Loop's.
      function Flat_Ok (J : Natural; Depth : Natural) return Boolean is
      begin
         if J = 0 or else Depth = 0 then
            return True;
         end if;
         for E of Rules (J).Pattern loop
            if E.Kind = Alt then
               null;
            elsif E.Min /= 1 or else E.Max /= 1 or else E.Kind not in Char_Range | Literal | Name then
               return False;
            elsif E.Kind = Name and then not Flat_Ok (Find (Rules, To_String (E.Name)), Depth - 1) then
               return False;
            end if;
         end loop;
         return True;
      end Flat_Ok;

      --  The atom DNF (branches of Single/Repeat/Look/Loop atoms) of a pattern.
      function Atom_Pat (P : Element_Vectors.Vector; Depth : Natural)
        return Cp_Branch_Atom_Vectors.Vector;

      --  The atom DNF of a rule.
      function Atom (J : Natural; Depth : Natural)
        return Cp_Branch_Atom_Vectors.Vector is
      begin
         if J = 0 then
            return Atom_Pat (Element_Vectors.Empty_Vector, Depth);
         end if;
         return Atom_Pat (Rules (J).Pattern, Depth);
      end Atom;

      function Atom_Pat (P : Element_Vectors.Vector; Depth : Natural)
        return Cp_Branch_Atom_Vectors.Vector is

         function Atom_Seq (First, Last : Natural)
           return Cp_Branch_Atom_Vectors.Vector is
            Branches : Cp_Branch_Atom_Vectors.Vector;
         begin
            Branches.Append (Cp_Atom_Vectors.Empty_Vector);
            for K in First .. Last loop
               declare
                  E       : constant Element_Access := P (K);
                  Rep     : constant Boolean := E.Min /= 1 or else E.Max /= 1;
               begin
                  --  A repetition may sit in the middle of a branch: the
                  --  scanner matches the atoms in order, greedily, with no
                  --  backtracking (`1*DIGIT word_non_digit *word_char`).  A
                  --  following atom that overlaps the repetition's class
                  --  makes the branch unsatisfiable, which the author sees
                  --  as a never-matching rule rather than a wrong parse.
                  if Rep and then (E.Kind = Group
                                   or else (E.Kind = Name
                                            and then not Flat_Ok (Find (Rules, To_String (E.Name)),
                                                                  Depth - 1)))
                  then
                     --  Repeated, and more than a code point (or a flat rule) at a time: an Iter,
                     --  whose one time is a function of its own (like a lookahead's).
                     Looks := Looks + 1;
                     declare
                        Mine : constant Natural := Looks;     --  (what is inside numbers its own after this one)
                        Once : constant Cp_Branch_Atom_Vectors.Vector :=
                          (if E.Kind = Group then Atom_Pat (E.Items, Depth - 1)
                           else Atom (Find (Rules, To_String (E.Name)), Depth - 1));
                        Lp : constant Cp_Atom := Cp_Atom'
                          (Kind => Iter, Lo => E.Min,
                           Hi => (if E.Max = -1 then 0 else Natural (E.Max)),
                           Lo2 => 1, Hi2 => 0, Negative => False,
                           Fn => To_Unbounded_String
                             (Nm & "_loop_"
                              & Ada.Strings.Fixed.Trim (Natural'Image (Mine), Ada.Strings.Left)),
                           Inner => new Look_Body'(Branches => Once));
                     begin
                        for B of Branches loop
                           B.Append (Lp);
                        end loop;
                     end;
                  elsif Rep then
                     declare
                        Rpt : constant Cp_Atom :=
                          Cp_Atom'(Kind => Repeat, Lo => 0, Hi => 0, Lo2 => 1, Hi2 => 0,
                                   Min => E.Min,
                                   Max => (if E.Max = -1 then 0
                                           else Natural (E.Max)),
                                   Sub => Flat_Element (E, Depth));
                     begin
                        for B of Branches loop
                           B.Append (Rpt);
                        end loop;
                     end;
                  elsif E.Kind = Char_Range then
                     for B of Branches loop
                        B.Append (Cp_Atom'(Kind => Single,
                                           Lo => E.Lo, Hi => E.Hi, Lo2 => 1, Hi2 => 0,
                                           Extra => Cp_Span_Vectors.Empty_Vector));
                     end loop;
                  elsif E.Kind = Literal then
                     declare
                        Variants     : constant Cp_Branch_Vectors.Vector :=
                          Case_Variants (To_String (E.Lit), E.No_Case);
                        New_Branches : Cp_Branch_Atom_Vectors.Vector;
                     begin
                        for B of Branches loop
                           for V of Variants loop
                              declare
                                 Cat : Cp_Atom_Vectors.Vector := B;
                              begin
                                 for Rg of V loop
                                    Cat.Append (Cp_Atom'(Kind => Single,
                                                         Lo => Rg.Lo, Hi => Rg.Hi,
                                                         Lo2 => Rg.Lo2, Hi2 => Rg.Hi2,
                                                         Extra => Cp_Span_Vectors.Empty_Vector));
                                 end loop;
                                 New_Branches.Append (Cat);
                              end;
                           end loop;
                        end loop;
                        Branches := New_Branches;
                     end;
                  elsif E.Kind = Block and then E.Op = B_Col_Test then
                     for B of Branches loop
                        B.Append (Cp_Atom'(Kind => Col_Test, Lo => Add_Col_Cond (To_String (E.Path)), Hi => 0,
                                           Lo2 => 1, Hi2 => 0));
                     end loop;
                  elsif E.Kind = Block and then E.Op in B_Bol | B_Eol then
                     --  A test of the position: it moves nothing.
                     for B of Branches loop
                        if E.Op = B_Bol then
                           B.Append (Cp_Atom'(Kind => Bol, Lo => 0, Hi => 0, Lo2 => 1, Hi2 => 0));
                        else
                           B.Append (Cp_Atom'(Kind => Eol, Lo => 0, Hi => 0, Lo2 => 1, Hi2 => 0));
                        end if;
                     end loop;
                  elsif E.Kind = Block then
                     --  A lookahead: a function of its own matches what it looks at.
                     if E.Op not in B_Not | B_And or else E.Look.Is_Empty then
                        raise Parse_Error with
                          "a character rule holds something that is not text and not a "
                          & "lookahead (`!` or `&`)";
                     end if;
                     Looks := Looks + 1;
                     declare
                        Sub : constant Cp_Atom := Cp_Atom'
                          (Kind => Look, Lo => 0, Hi => 0, Lo2 => 1, Hi2 => 0,
                           Negative => E.Op = B_Not,
                           Fn       => To_Unbounded_String
                             (Nm & "_look_"
                              & Ada.Strings.Fixed.Trim (Natural'Image (Looks), Ada.Strings.Left)),
                           Inner    => new Look_Body'
                             (Branches => Atom_Pat (E.Look, Depth - 1)));
                     begin
                        for B of Branches loop
                           B.Append (Sub);
                        end loop;
                     end;
                  else
                     --  A non-repeated Name, or a group (its alternatives are the branches of a rule
                     --  of its own): distribute its atom DNF.
                     declare
                        Idx : constant Natural :=
                          (if E.Kind = Name then Find (Rules, To_String (E.Name)) else 0);
                        Sub : Cp_Branch_Atom_Vectors.Vector;
                        New_Branches : Cp_Branch_Atom_Vectors.Vector;
                     begin
                        if E.Kind = Group then
                           Sub := Atom_Pat (E.Items, Depth - 1);
                        elsif Idx /= 0 then
                           Sub := Atom (Idx, Depth - 1);
                        end if;
                        --  A referenced rule whose DNF ends in a repetition is
                        --  inlined here, so its repetition lands mid-sequence;
                        --  the scanner matches it greedily, in order.
                        for B of Branches loop
                           for S of Sub loop
                              declare
                                 Cat : Cp_Atom_Vectors.Vector := B;
                              begin
                                 for A of S loop
                                    Cat.Append (A);
                                 end loop;
                                 New_Branches.Append (Cat);
                              end;
                           end loop;
                        end loop;
                        Branches := New_Branches;
                     end;
                  end if;
               end;
            end loop;
            return Branches;
         end Atom_Seq;
      begin
         if Depth = 0 or else Natural (P.Length) = 0 then
            declare
               One : Cp_Branch_Atom_Vectors.Vector;
            begin
               One.Append (Cp_Atom_Vectors.Empty_Vector);
               return One;
            end;
         end if;
         declare
            Branches : Cp_Branch_Atom_Vectors.Vector;
            St       : Natural := 1;
         begin
            for K in 1 .. Natural (P.Length) + 1 loop
               if K > Natural (P.Length) or else P (K).Kind = Alt then
                  declare
                     Sub : Cp_Branch_Atom_Vectors.Vector := Atom_Seq (St, K - 1);
                  begin
                     for S of Sub loop
                        Branches.Append (S);
                     end loop;
                  end;
                  St := K + 1;
               end if;
            end loop;
            return Merge_Classes (Branches);
         end;
      end Atom_Pat;
   begin
      return Atom (Find (Rules, Nm), 20);
   end Char_DNF;

   function Look_Helpers (DNF : Cp_Branch_Atom_Vectors.Vector)
      return Look_Helper_Vectors.Vector is
      Result : Look_Helper_Vectors.Vector;

      procedure Walk (Branches : Cp_Branch_Atom_Vectors.Vector) is
      begin
         for B of Branches loop
            for A of B loop
               --  (an atom is shared by the branches a later alternation split in two)
               if A.Kind in Look | Iter
                 and then not (for some H of Result => H.Name = A.Fn)
               then
                  Walk (A.Inner.Branches);       --  what it calls first
                  Result.Append (Look_Helper'(Name => A.Fn, Branches => A.Inner.Branches,
                                              Is_Iter => A.Kind = Iter));
               end if;
            end loop;
         end loop;
      end Walk;
   begin
      Walk (DNF);
      return Result;
   end Look_Helpers;

   function Is_List_Rule (R : Rule) return Boolean is
     (Natural (R.Pattern.Length) = 1
      and then R.Jet_Code = Null_Unbounded_String
      and then not (R.Pattern (1).Min = 1 and then R.Pattern (1).Max = 1));

   --  Which rules can match nothing: HBNF_Lookahead's analysis, which also
   --  needs it for FIRST and FOLLOW.
   subtype Flags is HBNF_Lookahead.Flags;

   function Nullable_Set (Rules : Rule_Vectors.Vector) return Flags
     renames HBNF_Lookahead.Nullable_Set;

   function El_Nullable (Rules : Rule_Vectors.Vector; Nullable : Flags;
                         E : Element_Access) return Boolean
     renames HBNF_Lookahead.El_Nullable;

   function Seq_Nullable (Rules : Rule_Vectors.Vector; Nullable : Flags;
                          V : Element_Vectors.Vector;
                          First, Last : Natural) return Boolean
     renames HBNF_Lookahead.Seq_Nullable;

   function Repeated_Body_Nullable
     (Rules : Rule_Vectors.Vector; E : Element_Access) return Boolean is
      Nullable : constant Flags := Nullable_Set (Rules);
   begin
      case E.Kind is
         when Name =>
            declare
               J : constant Natural := Find (Rules, To_String (E.Name));
            begin
               return J /= 0 and then Nullable (J);
            end;
         when Group =>
            return Seq_Nullable
              (Rules, Nullable, E.Items, 1, Natural (E.Items.Length));
         when others =>
            return False;
      end case;
   end Repeated_Body_Nullable;

   --  Left recursion the reader did not turn into a loop: through other
   --  rules (`a = b x`, `b = a y`), or behind something that can match
   --  nothing (`a = [x] a y`).  The parser would call a rule again at the
   --  same position, and recurse until the stack ran out.  A rule can
   --  begin with the rules its leftmost elements name, and with the
   --  elements after one that can match nothing; a list rewritten from
   --  left recursion begins with its bases only, since a tail comes after
   --  an entry.
   procedure Check_Left_Recursion (Rules : Rule_Vectors.Vector) is
      N        : constant Natural := Natural (Rules.Length);
      Nullable : constant Flags := Nullable_Set (Rules);
      type Edge_Array is array (1 .. N) of Boolean;
      Left     : array (1 .. N) of Edge_Array :=
        [others => [others => False]];

      --  A reference with arguments (`binary(n + 1)`) comes back to the same rule
      --  with other numbers, which is not left recursion; one that hands on its own
      --  numbers (`f(n) = f(n) x`) is.
      function Rule_Of (E : Element_Access) return Natural is
        (if E.Kind /= Name then 0
         else Find (Rules, To_String (E.Name)));

      function Hands_On (Owner : Natural; E : Element_Access) return Boolean is
         F : constant HBNF_Grammar.Frame_Info :=
           HBNF_Grammar.Frame_Of (To_String (Rules (Owner).Name));
         Names : Unbounded_String;
         Count : Natural := 0;
         Slots : constant String := To_String (F.Slots);
         B     : Positive := Slots'First;
      begin
         if Length (E.Args) = 0 then
            return True;                   --  no arguments: the same as always
         end if;
         for I in Slots'First .. Slots'Last + 1 loop
            if I > Slots'Last or else Slots (I) = ' ' then
               if Count < F.Arity and then I > B then
                  Append (Names, (if Count > 0 then ", " else "") & Slots (B .. I - 1));
                  Count := Count + 1;
               end if;
               B := I + 1;
            end if;
         end loop;
         return To_String (E.Args) = To_String (Names);
      end Hands_On;

      function El_Nullable (E : Element_Access) return Boolean is
        (El_Nullable (Rules, Nullable, E));

      function Seq_Nullable (V : Element_Vectors.Vector;
                             First, Last : Natural) return Boolean is
        (Seq_Nullable (Rules, Nullable, V, First, Last));

      function Starts (R : Rule) return Element_Vectors.Vector is
        (if R.Left_Bases > 0
         and then not Seq_Nullable (Base_Branches (R), 1,
                                    Natural (Base_Branches (R).Length))
         then Base_Branches (R)
         else R.Pattern);

      --  Record in Left (From) every rule V's branches can begin with.
      procedure Mark (From : Positive; V : Element_Vectors.Vector) is
         Skip : Boolean := False;   --  past a branch's first solid element
      begin
         for E of V loop
            if E.Kind = Alt then
               Skip := False;
            elsif not Skip then
               if Rule_Of (E) /= 0 and then Hands_On (From, E) then
                  Left (From) (Rule_Of (E)) := True;
               elsif E.Kind = Group then
                  Mark (From, E.Items);
               end if;
               Skip := not El_Nullable (E);
            end if;
         end loop;
      end Mark;

   begin
      for I in 1 .. N loop
         if Rules (I).Jet_Code = Null_Unbounded_String then
            Mark (I, Starts (Rules (I)));
         end if;
      end loop;

      --  A depth-first search from each rule for a way back to it.
      for Root in 1 .. N loop
         declare
            From : array (1 .. N) of Natural := [others => 0];
            Seen : Edge_Array := [others => False];
            Stack : array (1 .. N) of Positive;
            Top   : Natural := 1;
         begin
            Stack (1) := Root;
            Seen (Root) := True;
            while Top > 0 loop
               declare
                  At_R : constant Positive := Stack (Top);
               begin
                  Top := Top - 1;
                  for J in 1 .. N loop
                     if Left (At_R) (J) and then J = Root then
                        declare
                           Path : Unbounded_String :=
                             To_Unbounded_String (To_String (Rules (Root).Name));
                           K    : Natural := At_R;
                           Hops : Unbounded_String;
                        begin
                           while K /= Root loop
                              Hops := " -> " & Rules (K).Name & Hops;
                              K := From (K);
                           end loop;
                           Append (Path, Hops);
                           Append (Path, " -> " & To_String (Rules (Root).Name));
                           --  GNAT cuts an exception message at 200
                           --  characters: keep it short.
                           raise Parse_Error with
                             To_String (Rules (Root).Name)
                             & ": left recursion "
                             & (if At_R = Root
                                then "after something that can match nothing"
                                else "through another rule")
                             & " (" & To_String (Path) & "); hbnf makes "
                             & "only direct left recursion (a = a x | y) "
                             & "into a loop";
                        end;
                     elsif Left (At_R) (J) and then not Seen (J) then
                        Seen (J) := True;
                        From (J) := At_R;
                        Top := Top + 1;
                        Stack (Top) := J;
                     end if;
                  end loop;
               end;
            end loop;
         end;
      end loop;
   end Check_Left_Recursion;

   procedure Append_Comma (S : in out Unbounded_String; Item : String) is
   begin
      if S /= Null_Unbounded_String then
         Append (S, ", ");
      end if;
      Append (S, Item);
   end Append_Comma;

   function Leads_With_Emit
     (Rules : HBNF_Grammar.Rule_Vectors.Vector;
      V     : HBNF_Grammar.Element_Vectors.Vector) return Boolean
   is
      function Walk (V : Element_Vectors.Vector; Depth : Natural) return Boolean is
         At_Start : Boolean := True;
      begin
         if Depth > 16 then
            return True;                 --  a cycle of rules that begin alike: assume the worst
         end if;
         for K in V.First_Index .. V.Last_Index loop
            if V (K).Kind = Alt then
               At_Start := True;
            elsif At_Start then
               declare
                  E : constant Element_Access := V (K);
               begin
                  case E.Kind is
                     when Block =>
                        if E.Op = B_Emit then
                           return True;
                        end if;               --  any other block reads nothing: look on
                     when Name =>
                        declare
                           J : constant Natural := Find (Rules, To_String (E.Name));
                        begin
                           if J /= 0 and then Walk (Rules (J).Pattern, Depth + 1) then
                              return True;
                           end if;
                        end;
                        if E.Min >= 1 then At_Start := False; end if;
                     when Group =>
                        if Walk (E.Items, Depth + 1) then
                           return True;
                        end if;
                        if E.Min >= 1 then At_Start := False; end if;
                     when others =>
                        if E.Min >= 1 then At_Start := False; end if;
                  end case;
               end;
            end if;
         end loop;
         return False;
      end Walk;
   begin
      return Walk (V, 0);
   end Leads_With_Emit;

   --  An `%emit` runs where its place in the sequence is reached and cannot be taken back
   --  (RFCPLAN.md step 15).  The generated parser takes an alternation's first alternative that
   --  matches and, when an alternative fails part way, goes on to the next; an option or a
   --  repetition that fails part way is dropped and what follows is tried at the start.  So an
   --  emit is safe only if nothing above it can retry past it.  Every choice that holds an emit,
   --  directly or through a rule it uses, must be told apart by the next code point: its
   --  alternatives' first sets must not meet, and a repeated part's first set must not meet
   --  what can follow it.  An emit under a lookahead (`!x`, `&x`) is refused: the lookahead
   --  runs on a copy of the parser and its effects would be dropped.  A scanner action or
   --  built-in the generator cannot see into is taken to begin with anything, which refuses.
   procedure Check_Emits (Rules : Rule_Vectors.Vector; Backend : String) is
      use HBNF_Lookahead;
      N     : constant Natural := Natural (Rules.Length);
      Bears : array (1 .. N) of Boolean := [others => False];

      function Has_Direct (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if E.Kind = Block and then E.Op = B_Emit then
               return True;
            elsif E.Kind = Group and then Has_Direct (E.Items) then
               return True;
            elsif E.Kind = Block and then Has_Direct (E.Look) then
               return True;
            end if;
         end loop;
         return False;
      end Has_Direct;

      --  Does this hold an emit, here or in a rule it uses?
      function Bearing (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            case E.Kind is
               when Block =>
                  if E.Op = B_Emit or else Bearing (E.Look) then
                     return True;
                  end if;
               when Group =>
                  if Bearing (E.Items) then
                     return True;
                  end if;
               when Name =>
                  declare
                     J : constant Natural := Find (Rules, To_String (E.Name));
                  begin
                     if J /= 0 and then Bears (J) then
                        return True;
                     end if;
                  end;
               when others =>
                  null;
            end case;
         end loop;
         return False;
      end Bearing;

      function Bearing_El (E : Element_Access) return Boolean is
        (Bearing (Element_Vectors.To_Vector (E, 1)));

      A : constant Analysis := Analyze (Rules);

      procedure Refuse (R : Natural; Why : String) is
      begin
         raise Parse_Error with
           "rule `" & To_String (Rules (R).Name) & "`: " & Why
           & ".  An %emit cannot be taken back, so nothing above it may retry past it";
      end Refuse;

      --  A part can fail after its emit has run when something required follows the first emit
      --  in it, or inside the rule or group that holds the emit.  One that ends in its emit
      --  cannot: it has succeeded by then, and what the choice around it tries next cannot
      --  run the emit a second time (`date-time %emit{ ... } / integer %emit{ ... }`).
      FAE : array (1 .. N) of Boolean := [others => False];

      function Can_Fail (E : Element_Access) return Boolean is
        (E.Min >= 1 and then E.Kind /= Alt and then not (E.Kind = Block and then E.Op = B_Emit));

      function Branch_Fae (V : Element_Vectors.Vector; B : Bounds) return Boolean;

      function El_Fae (E : Element_Access) return Boolean is
      begin
         case E.Kind is
            when Name =>
               declare
                  J : constant Natural := Find (Rules, To_String (E.Name));
               begin
                  return J /= 0 and then FAE (J);
               end;
            when Group =>
               for Br of Branches (E.Items) loop
                  if Branch_Fae (E.Items, Br) then
                     return True;
                  end if;
               end loop;
               return False;
            when others =>
               return False;
         end case;
      end El_Fae;

      function Branch_Fae (V : Element_Vectors.Vector; B : Bounds) return Boolean is
         K : Natural := 0;
      begin
         for P in B.First .. B.Last loop
            if (V (P).Kind = Block and then V (P).Op = B_Emit) or else Bearing_El (V (P)) then
               K := P;
               exit;
            end if;
         end loop;
         if K = 0 then
            return False;
         end if;
         if V (K).Kind /= Block and then El_Fae (V (K)) then
            return True;
         end if;
         for P in K + 1 .. B.Last loop
            if Can_Fail (V (P)) then
               return True;
            end if;
         end loop;
         return False;
      end Branch_Fae;

      --  The literals an alternative begins with, one after another: all it must match before
      --  anything else is read (`"[["`).  Next is where the elements after them begin.
      procedure Lead_Literals
        (V : Element_Vectors.Vector; B : Bounds; Text : out Unbounded_String; Next : out Natural) is
      begin
         Text := Null_Unbounded_String;
         Next := B.First;
         while Next <= B.Last and then V (Next).Kind = Literal
           and then V (Next).Min = 1 and then V (Next).Max = 1 and then not V (Next).No_Case
         loop
            Append (Text, V (Next).Lit);
            Next := Next + 1;
         end loop;
      end Lead_Literals;

      --  An alternative K that has begun with its literals P cannot be followed by a later
      --  alternative L that reads the same text: either L's literals differ from P, or they are a
      --  proper start of P and what L reads next cannot be the byte of P that is left.  (`"[["`
      --  and `"[" key`: a key does not begin with a bracket.)  Anything less certain is not
      --  disjoint.
      function Lit_Disjoint
        (V : Element_Vectors.Vector; BK, BL : Bounds; FB : Cp_Set) return Boolean
      is
         P, Q    : Unbounded_String;
         NK, NL  : Natural;
      begin
         Lead_Literals (V, BK, P, NK);
         Lead_Literals (V, BL, Q, NL);
         if Length (P) = 0 or else Length (Q) = 0 then
            return False;
         end if;
         declare
            PS : constant String := To_String (P);
            QS : constant String := To_String (Q);
            M  : constant Natural := Natural'Min (PS'Length, QS'Length);
         begin
            for I in 1 .. M loop
               if PS (PS'First + I - 1) /= QS (QS'First + I - 1) then
                  return True;
               end if;
            end loop;
            if QS'Length >= PS'Length then
               return False;
            end if;
            declare
               Left : constant Character := PS (PS'First + QS'Length);
               Set  : Cp_Set := FB;
               Null_Rest : Boolean := True;
            begin
               if Character'Pos (Left) > 127 then
                  return False;
               end if;
               if NL <= BL.Last then
                  Branch_First (A, Rules, V, (First => NL, Last => BL.Last), Set, Null_Rest);
                  if Null_Rest then
                     Set := Set or FB;
                  end if;
               end if;
               if Has_Any (Set) then
                  return False;
               end if;
               for I in 1 .. Range_Count (Set) loop
                  if Character'Pos (Left) in Range_Lo (Set, I) .. Range_Hi (Set, I) then
                     return False;
                  end if;
               end loop;
               return True;
            end;
         end;
      end Lit_Disjoint;

      --  E as if it were not optional or repeated: can what it holds be empty?
      function Required (E : Element_Access) return Element_Access is
         C : constant Element_Access := new HBNF_Grammar.Element'(E.all);
      begin
         C.Min := 1;
         C.Max := 1;
         return C;
      end Required;

      --  The next byte can say whether a part is there: it is not empty, not end of input, not
      --  text the generator cannot see into, and all of it is ASCII.
      function Testable (S : Cp_Set) return Boolean is
        (not Is_Empty (S) and then not Has_Any (S) and then not Has_Eoi (S)
         and then Range_Hi (S, Range_Count (S)) <= 127);

      --  Rolled: the grammar says what its emits change (`rollback { }`) and the rule runs its
      --  own emits, so the generated code puts that back at every retry and nothing is refused
      --  for a retry; an emit under a lookahead still is.
      procedure Walk (R : Natural; V : Element_Vectors.Vector; FB : Cp_Set; Rolled : Boolean := False) is
         Bs : constant Bounds_Vectors.Vector := Branches (V);
         type Firsts is array (1 .. Natural (Bs.Length)) of Cp_Set;
         F : Firsts := [others => Empty];
      begin
         --  an alternation that holds an emit: its alternatives told apart by the next code point
         if not Rolled and then Natural (Bs.Length) > 1 and then Bearing (V) then
            for K in 1 .. Natural (Bs.Length) loop
               declare
                  Set  : Cp_Set;
                  Null_Branch : Boolean;
               begin
                  Branch_First (A, Rules, V, Bs (K), Set, Null_Branch);
                  F (K) := (if Null_Branch then Set or FB else Set);
               end;
            end loop;
            for K in 1 .. Natural (Bs.Length) loop
               for L in K + 1 .. Natural (Bs.Length) loop
                  declare
                     M : constant Cp_Set := Meet (F (K), F (L));
                  begin
                     if Branch_Fae (V, Bs (K)) and then not Is_Empty (M)
                       and then not Lit_Disjoint (V, Bs (K), Bs (L), FB)
                     then
                        Refuse (R, "alternatives" & Natural'Image (K) & " and" & Natural'Image (L)
                                & " of a choice that holds an %emit can both begin with "
                                & (if Has_Any (M) then "text the generator cannot see into"
                                   else Image (M)));
                     end if;
                  end;
               end loop;
            end loop;
         end if;
         --  an alternative whose first effect is an emit runs it before it has looked at anything,
         --  so the alternatives must be told apart by the next byte, which the first pass tests
         if not Rolled and then Natural (Bs.Length) > 1 and then Leads_With_Emit (Rules, V) then
            for K in 1 .. Natural (Bs.Length) loop
               declare
                  Set  : Cp_Set;
                  Null_Branch : Boolean;
               begin
                  Branch_First (A, Rules, V, Bs (K), Set, Null_Branch);
                  if Null_Branch or else not Testable (Set) then
                     Refuse (R, "an alternative of a choice begins with an %emit, and the choice "
                             & "cannot be told apart by the next byte");
                  end if;
                  for L in K + 1 .. Natural (Bs.Length) loop
                     declare
                        Other : Cp_Set;
                        Null_Other : Boolean;
                     begin
                        Branch_First (A, Rules, V, Bs (L), Other, Null_Other);
                        if not Is_Empty (Meet (Set, Other)) then
                           Refuse (R, "alternatives" & Natural'Image (K) & " and" & Natural'Image (L)
                                   & " of a choice that begins with an %emit can both begin with "
                                   & Image (Meet (Set, Other)));
                        end if;
                     end;
                  end loop;
               end;
            end loop;
         end if;
         for B of Bs loop
            for P in B.First .. B.Last loop
               declare
                  E : constant Element_Access := V (P);
               begin
                  --  a part that may be absent and begins with an emit is entered only when the
                  --  next byte can start it
                  if not Rolled and then (E.Max < 0 or else E.Max > E.Min) and then E.Min = 0
                    and then E.Kind in Name | Group
                    and then Leads_With_Emit (Rules, Element_Vectors.To_Vector (E, 1))
                    and then (not Testable (First_Of (A, Rules, E))
                              or else El_Nullable (Rules, A.Nullable, Required (E)))
                  then
                     Refuse (R, "a part that may be absent begins with an %emit, and the next byte "
                             & "cannot tell whether it is there (it can begin with "
                             & (if Has_Any (First_Of (A, Rules, E)) then "text the generator cannot see into"
                                else Image (First_Of (A, Rules, E)))
                             & (if El_Nullable (Rules, A.Nullable, Required (E)) then ", and it can be empty" else "")
                             & ")");
                  end if;
                  if not Rolled and then E.Kind = Block and then E.Op in B_Not | B_And and then Bearing (E.Look) then
                     Refuse (R, "an %emit inside a lookahead");
                  end if;
                  if E.Kind = Group then
                     Walk (R, E.Items, Follow_After (A, Rules, V, B, P, FB), Rolled);
                  end if;
                  --  an option or a repetition that holds an emit: it must be left by the next
                  --  code point too, not by trying what follows at the start
                  if not Rolled and then E.Kind in Name | Group | Literal
                    and then (E.Max < 0 or else E.Max > E.Min)
                    and then Bearing_El (E) and then El_Fae (E)
                  then
                     declare
                        Once : Element_Vectors.Vector := V;
                        C    : constant Element_Access := new HBNF_Grammar.Element'(E.all);
                     begin
                        C.Min := 1;
                        C.Max := 1;
                        Once.Replace_Element (P, C);
                        declare
                           M : constant Cp_Set :=
                             Meet (First_Of (A, Rules, E),
                                   Follow_After (A, Rules, Once, B, P, FB));
                        begin
                           if not Is_Empty (M) then
                              Refuse (R, "a repeated or optional part that holds an %emit can "
                                      & "begin like what may follow it, with "
                                      & (if Has_Any (M) then "text the generator cannot see into"
                                         else Image (M)));
                           end if;
                        end;
                     end;
                  end if;
               end;
            end loop;
         end loop;
      end Walk;

      Any_Emit : Boolean := False;
   begin
      for I in 1 .. N loop
         Bears (I) := Has_Direct (Rules (I).Pattern);
         Any_Emit := Any_Emit or else Bears (I);
      end loop;
      if not Any_Emit then
         return;
      end if;
      --  a rule bears an emit when it uses a rule that does
      declare
         Changed : Boolean := True;
      begin
         while Changed loop
            Changed := False;
            for I in 1 .. N loop
               if not Bears (I) and then Bearing (Rules (I).Pattern) then
                  Bears (I) := True;
                  Changed := True;
               end if;
            end loop;
         end loop;
      end;
      declare
         Changed : Boolean := True;
      begin
         while Changed loop
            Changed := False;
            for I in 1 .. N loop
               if Bears (I) and then not FAE (I) then
                  for Br of Branches (Rules (I).Pattern) loop
                     if Branch_Fae (Rules (I).Pattern, Br) then
                        FAE (I) := True;
                        Changed := True;
                        exit;
                     end if;
                  end loop;
               end if;
            end loop;
         end loop;
      end;
      for I in 1 .. N loop
         if Bears (I) then
            Walk (I, Rules (I).Pattern, A.Follow (I),
                  Rolled => HBNF_Grammar.Rollback_State /= "" and then HBNF_Grammar.Runs_Emits (Rules (I)));
         end if;
      end loop;
      --  every emit is safe.  The code of an %emit goes out as it is written: the `language` line says which language it is in,
      --  and code of another language than the backend's is the author's to get right
      for I in 1 .. N loop
         if Has_Direct (Rules (I).Pattern) then
            if Backend not in "c" | "ada" | "zig" | "rust" then
               raise Parse_Error with
                 "rule `" & To_String (Rules (I).Name) & "` has an %emit, which only the C, Ada, Zig and Rust "
                 & "backends generate so far";
            end if;
         end if;
      end loop;
   end Check_Emits;

   --  `=> set += tag`, facts and `=> template` (CONTEXTS.md section 30) are generated by all four backends; Rust, Zig and
   --  Ada still refuse, by rule name, `hidden` / `hiding` and a template function `f(tag)`.  `->>` (the tree rewrite) is
   --  generated by Rust, Zig and Ada too, for the tree of nodes and a template of strings and tags only (a fact
   --  `tag.attr` or a function `f(tag)` in it is C only).
   procedure Check_Consequences
     (Rules   : HBNF_Grammar.Rule_Vectors.Vector;
      Backend : String) is

      function Has_Other (V : HBNF_Grammar.Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if (E.Kind = HBNF_Grammar.Block
                and then ((E.Op in HBNF_Grammar.B_Fact | HBNF_Grammar.B_Fact_Inc
                             | HBNF_Grammar.B_Fact_Test | HBNF_Grammar.B_Exit | HBNF_Grammar.B_Reread
                           and then Backend not in "rust" | "zig" | "ada")
                          or else (E.Op in HBNF_Grammar.B_Add | HBNF_Grammar.B_Remove and then Backend not in "rust" | "zig" | "ada")))
              or else (E.Kind = HBNF_Grammar.Block
                       and then ((E.Op in HBNF_Grammar.B_Test | HBNF_Grammar.B_Not_Test and then To_String (E.Ctx) = "hidden")
                                 or else (E.Op = HBNF_Grammar.B_Reread and then E.Ctx /= Null_Unbounded_String)))
              or else (E.Kind = HBNF_Grammar.Group and then Has_Other (E.Items))
            then
               return True;
            end if;
         end loop;
         return False;
      end Has_Other;

      --  A `->>` whose template is more than strings and tags: a word with a `.` or followed by `(`.
      function Has_Fancy_Tree (V : HBNF_Grammar.Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Tree then
               declare
                  T  : constant String := To_String (E.Code);
                  In_Str : Boolean := False;
                  K  : Natural := T'First;
               begin
                  while K <= T'Last loop
                     if T (K) = '"' then
                        In_Str := not In_Str;
                     elsif In_Str and then T (K) = '\' then
                        K := K + 1;
                     elsif not In_Str and then T (K) in '.' | '(' then
                        return True;
                     end if;
                     K := K + 1;
                  end loop;
               end;
            elsif E.Kind = HBNF_Grammar.Group and then Has_Fancy_Tree (E.Items) then
               return True;
            end if;
         end loop;
         return False;
      end Has_Fancy_Tree;

      --  the line of a part of a block that the one-line form of a template cannot say, 0 where all can be said
      function C_Block_Line (V : HBNF_Grammar.Element_Vectors.Vector) return Natural is
         use type HBNF_Grammar.Part_Kind;
      begin
         for E of V loop
            --  a `->` is written from its parts by the backends that have it, lines and all
            if E.Kind = HBNF_Grammar.Block and then not (E.Op = HBNF_Grammar.B_Yield and then Backend in "rust" | "zig" | "ada") then
               for P of E.Parts loop
                  if P.Standalone
                    or else (P.Kind = HBNF_Grammar.Part_Lit
                             and then (for some C of To_String (P.Text) =>
                                         C < ' ' and then C not in ASCII.LF | ASCII.HT | ASCII.CR))
                  then
                     return Natural'Max (P.Line, 1);
                  end if;
               end loop;
            elsif E.Kind = HBNF_Grammar.Group and then C_Block_Line (E.Items) > 0 then
               return C_Block_Line (E.Items);
            end if;
         end loop;
         return 0;
      end C_Block_Line;

      --  A `->` whose template is more than strings and tags
      function Has_Fancy_Yield (V : HBNF_Grammar.Element_Vectors.Vector) return Boolean is
         use type HBNF_Grammar.Part_Kind;
      begin
         return (for some E of V =>
                   (E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Yield
                    and then (for some P of E.Parts => P.Kind in HBNF_Grammar.Part_Fact | HBNF_Grammar.Part_Call))
                   or else (E.Kind = HBNF_Grammar.Group and then Has_Fancy_Yield (E.Items)));
      end Has_Fancy_Yield;

      function Has_Tree (V : HBNF_Grammar.Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if (E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Tree)
              or else (E.Kind = HBNF_Grammar.Group and then Has_Tree (E.Items))
            then
               return True;
            end if;
         end loop;
         return False;
      end Has_Tree;
   begin
      if Backend = "c" then
         return;
      end if;
      for R of Rules loop
         if C_Block_Line (R.Pattern) > 0 then
            raise Parse_Error with
              Integer'Image (C_Block_Line (R.Pattern)) & ": rule `" & To_String (R.Name) & "` has a block with a splice on a "
              & "line of its own, or a control character, which only the C backend generates";
         end if;
         if Has_Other (R.Pattern) then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has a consequence on a context, a fact or a rewrite (`=> set += tag`, `=> template`), "
              & "which only the C backend generates";
         elsif Backend in "rust" | "zig" | "ada" and then Has_Fancy_Yield (R.Pattern) then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has a `->` whose template has a fact or a function, which only the C backend "
              & "generates (this backend: strings and tags)";
         elsif Has_Fancy_Tree (R.Pattern) then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has a consequence on a context, a fact or a rewrite: its `->>` template has a "
              & "fact or a function, which only the C backend generates (this backend: strings and tags)";
         elsif Has_Tree (R.Pattern) and then Backend not in "rust" | "zig" | "ada" then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has a consequence on a context, a fact or a rewrite (`->> tree`), "
              & "which only the C, Rust, Zig and Ada backends generate";
         elsif Has_Tree (R.Pattern) and then HBNF_Grammar.Layout = "tape" then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has a `->>` and `layout tape`, which only the C backend has";
         end if;
      end loop;
   end Check_Consequences;

   --  `x where (col = 6)` (CONTEXTS.md section 24) is generated by the C, Rust, Zig and Ada backends.
   procedure Check_Col_Tests
     (Rules   : HBNF_Grammar.Rule_Vectors.Vector;
      Backend : String) is

      function Has (V : HBNF_Grammar.Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if (E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Col_Test)
              or else (E.Kind = HBNF_Grammar.Group and then Has (E.Items))
            then
               return True;
            end if;
         end loop;
         return False;
      end Has;
   begin
      if Backend in "c" | "rust" | "zig" | "ada" then
         return;
      end if;
      for R of Rules loop
         if Has (R.Pattern) then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has a `where (col ...)` test of the column, which only the C, Rust, Zig and Ada backends generate";
         end if;
      end loop;
   end Check_Col_Tests;

   --  Named scopes, `%scope(N)`, `x in types within N` and `%import N` (Phase 2, item 3), are generated by the C backend only so far:
   --  the others follow through the Phase 3 pipeline, and until then refuse, with the rule named.
   procedure Check_Scopes
     (Rules   : HBNF_Grammar.Rule_Vectors.Vector;
      Backend : String) is

      function Has (V : HBNF_Grammar.Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if (E.Kind = HBNF_Grammar.Block
                and then ((E.Op = HBNF_Grammar.B_Import)
                          or else (E.Op = HBNF_Grammar.B_Scope and then E.Path /= Null_Unbounded_String)
                          or else (E.Op in HBNF_Grammar.B_Test | HBNF_Grammar.B_Not_Test
                                   and then E.Path /= Null_Unbounded_String)))
              or else (E.Kind = HBNF_Grammar.Group and then Has (E.Items))
            then
               return True;
            end if;
         end loop;
         return False;
      end Has;
   begin
      if Backend = "c" then
         if HBNF_Grammar.Uses_Scopes and then HBNF_Grammar.Context_Count = 0 then
            raise Parse_Error with
              "a named scope holds the names of a `context`, and this grammar has none: write `context types` (or another name) "
              & "and bind into it";
         end if;
         return;
      end if;
      for R of Rules loop
         if Has (R.Pattern) then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` uses a named scope (`%scope(N)`, `within N` or `%import N`), "
              & "which only the C backend generates so far";
         end if;
      end loop;
   end Check_Scopes;

   --  `a intersect b` and `all of ( ... )` (CONTEXTS.md section 29) are generated by C, Rust, Zig and Ada; this refuses
   --  them for any other backend (tree-sitter).  `choose ... with replacement` is C only, refused by Rust, Zig and Ada themselves.
   procedure Check_Intersections
     (Rules   : HBNF_Grammar.Rule_Vectors.Vector;
      Backend : String) is

      function Has (V : HBNF_Grammar.Element_Vectors.Vector; Op : HBNF_Grammar.Block_Op) return Boolean is
      begin
         for E of V loop
            if (E.Kind = HBNF_Grammar.Block and then E.Op = Op)
              or else (E.Kind = HBNF_Grammar.Group and then Has (E.Items, Op))
            then
               return True;
            end if;
         end loop;
         return False;
      end Has;
   begin
      if Backend = "c" then
         return;
      end if;
      for R of Rules loop
         if Has (R.Pattern, HBNF_Grammar.B_Both) and then Backend not in "rust" | "zig" | "ada" then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has `intersect` (an intersection), which only the C, Rust, Zig and Ada backends generate";
         elsif Has (R.Pattern, HBNF_Grammar.B_Inside) then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has `in $R` (a guest rule over the text kept as R), which only the C backend generates";
         elsif Has (R.Pattern, HBNF_Grammar.B_Any_Order) and then Backend not in "rust" | "zig" | "ada" then
            raise Parse_Error with
              "rule `" & To_String (R.Name) & "` has `all of`, `some of`, `any of`, `choose` or `permute` (a group of members each taken once), which only the C, Rust, Zig and Ada backends generate";
         end if;
      end loop;
   end Check_Intersections;

   procedure Check_Names
     (Rules   : HBNF_Grammar.Rule_Vectors.Vector;
      Backend : String;
      Key     : Name_Key) is
      package Seen_Maps is new Ada.Containers.Indefinite_Hashed_Maps
        (Key_Type => String, Element_Type => String, Hash => Ada.Strings.Hash, Equivalent_Keys => "=");
      Seen : Seen_Maps.Map;
   begin
      for R of Rules loop
         declare
            N : constant String := To_String (R.Name);
            --  Ada does not tell `Foo` from `foo`
            K : constant String :=
              (if Backend = "ada" then Ada.Characters.Handling.To_Lower (Key (N)) else Key (N));
         begin
            if Seen.Contains (K) and then Seen.Element (K) /= N then
               raise Parse_Error with
                 "rules `" & Seen.Element (K) & "` and `" & N & "` both become `" & Key (N) & "` in the "
                 & Backend & " backend, which would make them one type: rename one of them (`-` and `_` "
                 & "are the same letter to the generated code)";
            end if;
            Seen.Include (K, N);
         end;
      end loop;
   end Check_Names;

   --  Which language a block of native code looks written in: "C", "Rust", "Zig" or "Ada", or "" when it is too short or too mixed to
   --  say.  Each marker is a thing only that language has (Rust's `let mut`, Zig's `@intCast`, Ada's `:=`, C's `NULL` and `->` with
   --  `size_t`), and a language needs two points and two more than any other: a guess made to warn, never to refuse.
   function Guess_Language (Code : String) return String is
      Scores : array (1 .. 4) of Natural := (others => 0);   --  C, Rust, Zig, Ada
      Names  : constant array (1 .. 4) of access constant String :=
        (new String'("C"), new String'("Rust"), new String'("Zig"), new String'("Ada"));

      procedure Mark (Lang : Positive; Marker : String; Points : Natural := 1) is
      begin
         if Ada.Strings.Fixed.Index (Code, Marker) > 0 then
            Scores (Lang) := Scores (Lang) + Points;
         end if;
      end Mark;

      Best, Second : Natural := 0;
      Pick : Natural := 0;
   begin
      Mark (1, "NULL"); Mark (1, "size_t"); Mark (1, "strlen"); Mark (1, "memcmp"); Mark (1, "memcpy"); Mark (1, "(void)");
      Mark (1, "sizeof"); Mark (1, "#include"); Mark (1, "unsigned "); Mark (1, "static int "); Mark (1, "static void ");
      Mark (1, "int "); Mark (1, "char *"); Mark (1, "const char");
      Mark (2, "let mut ", 2); Mark (2, "&mut "); Mark (2, "fn "); Mark (2, "unsafe "); Mark (2, "as usize"); Mark (2, "as i32");
      Mark (2, "as u8"); Mark (2, ".len()"); Mark (2, "Some("); Mark (2, "println!"); Mark (2, "impl "); Mark (2, "&str");
      Mark (3, "@intCast", 2); Mark (3, "@as("); Mark (3, "orelse"); Mark (3, "[]const u8", 2); Mark (3, ": usize"); Mark (3, "std.");
      Mark (3, "try "); Mark (3, "catch "); Mark (3, "pub fn "); Mark (3, ".len;"); Mark (3, "@");
      Mark (4, ":=", 2); Mark (4, "begin"); Mark (4, "end;"); Mark (4, " then"); Mark (4, " /= "); Mark (4, "'Length"); Mark (4, "elsif");
      Mark (4, "Natural"); Mark (4, "Boolean"); Mark (4, "and then"); Mark (4, "or else"); Mark (4, "procedure "); Mark (4, "'Image");
      for I in Scores'Range loop
         if Scores (I) > Best then
            Second := Best; Best := Scores (I); Pick := I;
         elsif Scores (I) > Second then
            Second := Scores (I);
         end if;
      end loop;
      if Best >= 2 and then Best >= Second + 2 then
         return Names (Pick).all;
      end if;
      return "";
   end Guess_Language;

   --  The reader finds the end of a block of code by the rules of the language the file says, so a block that looks written in
   --  another is likely a mistake the compiler of the generated file would only report later: say so, once per rule.  The code is
   --  generated as it is written all the same.
   procedure Check_Code_Language (Rules : HBNF_Grammar.Rule_Vectors.Vector) is
      File : constant String := HBNF_Grammar.Language;

      procedure Look (Rule, What, Code, Expect : String) is
         Got : constant String := Guess_Language (Code);
      begin
         if Got /= "" and then Got /= Expect then
            HBNF_Grammar.Warn
              (Rule, What & " looks like " & Got & ", and is generated as it is written, but the "
               & (if Expect = File then "file says `language " & File & "`" else "block is for " & Expect)
               & ": the layout is " & Expect & "'s, and the compiler of the generated file will say what does not fit");
         end if;
      end Look;

      procedure Walk (Rule : String; V : HBNF_Grammar.Element_Vectors.Vector) is
      begin
         for E of V loop
            if E.Kind = HBNF_Grammar.Block
              and then (E.Op in HBNF_Grammar.B_Emit | HBNF_Grammar.B_Where | HBNF_Grammar.B_Bind_Code
                        or else (E.Op = HBNF_Grammar.B_Exit and then E.Id in 0 | 1))
            then
               Look (Rule, (case E.Op is
                               when HBNF_Grammar.B_Emit => "an %emit",
                               when HBNF_Grammar.B_Where => "a %where",
                               when HBNF_Grammar.B_Exit =>
                                 (if E.Id = 1 then "an %exit %where" else "an %exit"),
                               when others => "a %bind { }"),
                     To_String (E.Code), File);
            elsif E.Kind = HBNF_Grammar.Group then
               Walk (Rule, E.Items);
            end if;
         end loop;
      end Walk;
   begin
      for R of Rules loop
         declare
            NM : constant String := To_String (R.Name);
         begin
            Walk (NM, R.Pattern);
            if R.Action_Code /= Null_Unbounded_String then
               Look (NM, "an %action", To_String (R.Action_Code), File);
            end if;
            if NM not in "word" | "int" | "str" | "ws" then
               if R.Jet_Code /= Null_Unbounded_String and then To_String (R.Jet_Code) /= HBNF_Grammar.No_C_Code then
                  Look (NM, "the scanner", To_String (R.Jet_Code), "C");
               end if;
               Look (NM, "the Rust scanner", HBNF_Grammar.Jet_Body (NM, HBNF_Grammar.Rust_Target), "Rust");
               Look (NM, "the Zig scanner", HBNF_Grammar.Jet_Body (NM, HBNF_Grammar.Zig_Target), "Zig");
               Look (NM, "the Ada scanner", HBNF_Grammar.Jet_Body (NM, HBNF_Grammar.Ada_Target), "Ada");
            end if;
         end;
      end loop;
   end Check_Code_Language;

   procedure Check
     (Rules   : HBNF_Grammar.Rule_Vectors.Vector;
      Backend : String) is
   begin
      if Natural (Rules.Length) = 0 then
         raise Parse_Error with "the schema defines no rules";
      end if;
      Shadowed := 0;
      Check_Consequences (Rules, Backend);
      Check_Col_Tests (Rules, Backend);
      Check_Scopes (Rules, Backend);
      if Backend /= "c" and then HBNF_Grammar.Root_Charset /= "" then
         raise Parse_Error with
           "`charset """ & HBNF_Grammar.Root_Charset
           & """`: the code page of the input is read by the C backend only (the others read UTF-8)";
      end if;
      if Backend not in "c" | "rust" | "zig" | "ada" then
         for R of Rules loop
            if (for some E of R.Pattern => E.Kind = HBNF_Grammar.Block and then E.Op = HBNF_Grammar.B_Yield) then
               raise Parse_Error with
                 "rule `" & To_String (R.Name) & "` has a `->` (the rule yields a text), which only the C, Rust, Zig and Ada backends generate; "
                 & "`->>` is the rewrite of the tree";
            end if;
         end loop;
      end if;
      if Backend /= "c" and then HBNF_Grammar.Nested_Rewrite_Rule /= "" then
         raise Parse_Error with
           "rule `" & HBNF_Grammar.Nested_Rewrite_Rule
           & "`: its rewrite tags something that another rewrite changes; a tag holding the rewritten text is built in the "
           & "C backend only";
      end if;
      Check_Intersections (Rules, Backend);
      Check_Emits (Rules, Backend);
      Check_Code_Language (Rules);

      --  A scanner written for other backends only matches nothing in this
      --  one, and the grammar parses differently here than where it was
      --  written: say so, and how to write it.  (`word`, `int`, `str` and
      --  `ws` have a built-in scanner in every backend.)
      for R of Rules loop
         declare
            NM : constant String := To_String (R.Name);
            Lang : constant String :=
              (if Backend = "rust" then "Rust" elsif Backend = "zig" then "Zig"
               elsif Backend = "ada" then "Ada" else "C");
            Target : constant HBNF_Grammar.Target :=
              (if Backend = "rust" then HBNF_Grammar.Rust_Target
               elsif Backend = "zig" then HBNF_Grammar.Zig_Target
               elsif Backend = "ada" then HBNF_Grammar.Ada_Target
               else HBNF_Grammar.C_Target);
         begin
            if R.Jet_Code /= Null_Unbounded_String
              and then NM not in "word" | "int" | "str" | "ws"
              and then (if Target = HBNF_Grammar.C_Target
                        then To_String (R.Jet_Code) = HBNF_Grammar.No_C_Code
                        else HBNF_Grammar.Jet_Body (NM, Target) = "")
            then
               HBNF_Grammar.Warn
                 (NM, "the scanner `" & NM & "` has no " & Lang & " code, "
                  & "so here it matches nothing and the grammar parses "
                  & "differently than where it was written.  Each backend "
                  & "has its own: `" & NM & " = " & Lang & " { ... }`");
            end if;
         end;
      end loop;

      --  A repeated bare literal at phrase level (`doc = *"a"`, `1*"a"`,
      --  `( *"a" )`, or `"k" *"a"`) is a list whose every entry holds
      --  nothing, and no backend represents it: C and Zig raised
      --  CONSTRAINT_ERROR on a discriminant check, and Rust and Ada emitted
      --  a parser referencing an entry type they never declared (rustc:
      --  "cannot find type `DocEntry`").  The backend contract says to
      --  reject during schema validation rather than let one backend crash
      --  and another emit code that does not compile, so it is refused here,
      --  once, for all four.  The two spellings that do work are named,
      --  since each is a character away.
      for R of Rules loop
         if not HBNF_Grammar.Is_Char_Rule (Rules, To_String (R.Name)) then
            for E of R.Pattern loop
               if E.Kind = HBNF_Grammar.Literal
                 and then (E.Min /= 1 or else E.Max /= 1)
               then
                  raise Parse_Error with
                    To_String (R.Name) & ": a repeated literal would make "
                    & "every list entry hold nothing, which no backend "
                    & "represents; group it (`*( " & '"' & To_String (E.Lit)
                    & '"' & " )`) for a list of entries, or make it a "
                    & "character rule (`0x41`, or a `'c'` literal) to repeat "
                    & "the character";
               end if;
            end loop;
         end if;
      end loop;

      --  A layout_ops block overrides hbnf's built-in list operation by
      --  operation.  The seven structural operations form one list, so a
      --  partial block (mixing overridden and built-in operations) would
      --  generate a list whose parts do not fit together.  Require all seven
      --  when any is given; relink stays optional.
      if Backend = "c" then
         declare
            Ops     : constant array (Positive range <>) of Unbounded_String :=
              (To_Unbounded_String ("head"), To_Unbounded_String ("entry"),
               To_Unbounded_String ("init"), To_Unbounded_String ("append"),
               To_Unbounded_String ("foreach"), To_Unbounded_String ("first"),
               To_Unbounded_String ("next"));
            Given   : Unbounded_String;
            Missing : Unbounded_String;
         begin
            for Op of Ops loop
               if List_Override (To_String (Op)) /= "" then
                  Append_Comma (Given, To_String (Op));
               else
                  Append_Comma (Missing, To_String (Op));
               end if;
            end loop;
            if Given /= Null_Unbounded_String
              and then Missing /= Null_Unbounded_String
            then
               raise Parse_Error with
                 "layout_ops: gives " & To_String (Given) & " but not "
                 & To_String (Missing)
                 & "; give all of head, entry, init, append, foreach, first, "
                 & "next (relink is optional)";
            end if;
         end;
      end if;

      --  `statements` reads the root list one entry per statement, so the
      --  root must be an unbounded, possibly empty list; `macros` and
      --  `includes` name rules the driver tries on each statement.
      if Statements or else Macros_Rule /= "" or else Includes_Rule /= ""
      then
         declare
            Root : constant Rule := Rules (1);
            RN   : constant String := To_String (Root.Name);

            procedure Need (Directive, Name : String) is
               J : constant Natural := Find (Rules, Name);
            begin
               if Name = "" then
                  return;
               end if;
               if J = 0 then
                  raise Parse_Error with
                    Directive & " " & Name & ": no rule `" & Name
                    & "` that the root uses";
               end if;
               if Rules (J).Jet_Code /= Null_Unbounded_String then
                  raise Parse_Error with
                    Directive & " " & Name & ": `" & Name
                    & "` must be a plain rule (not a jet)";
               end if;
            end Need;
         begin
            if not Statements then
               raise Parse_Error with
                 "`macros` and `includes` work on statements; add "
                 & "`statements`";
            end if;
            if not Is_List_Rule (Root)
              or else Root.Pattern (1).Min /= 0
              or else Root.Pattern (1).Max /= -1
            then
               raise Parse_Error with
                 "statements: the root rule `" & RN & "` must be a list "
                 & "`*( ... )`, one entry per statement";
            end if;
            Need ("macros", Macros_Rule);
            Need ("includes", Includes_Rule);
            if Backend /= "c" then
               Ada.Text_IO.Put_Line
                 (Ada.Text_IO.Standard_Error,
                  "hbnf: warning: statements, macros and includes are "
                  & "implemented by the C backend only; the " & Backend
                  & " backend parses the whole file and expands no macros");
            end if;
         end;
      end if;

      for R of Rules loop
         declare
            P : constant Element_Vectors.Vector := R.Pattern;
            N : constant String := To_String (R.Name);
         begin
            --  A char rule is a scanner, validated by the DNF builder below;
            --  these sequence-shape rejections are for phrase rules.
            --  A rule that runs emits is generated as written, whatever its shape.
            if not Is_Char_Rule (Rules, N) and then not HBNF_Grammar.Runs_Emits (R) then
               if R.Left_Bases > 0 then
                  --  A base and a tail are never tried at the same place, so
                  --  neither can shadow the other.
                  Walk (N, Base_Branches (R), False);
                  Walk (N, Tail_Branches (R), False);
               else
                  Walk (N, P, Natural (P.Length) = 1);
               end if;
            end if;
         end;
      end loop;

      --  A character rule the scanner cannot express -- a repetition followed
      --  by more elements, or a repetition of a repetition -- is diagnosed
      --  here, before emission, by running the DNF builder once (it raises).
      for R of Rules loop
         if Is_Char_Rule (Rules, To_String (R.Name))
           and then not Is_Dfa_Token (Rules, To_String (R.Name))
           and then HBNF_Grammar.Except_Operand (To_String (R.Name)) = ""
         then
            declare
               Dummy : constant Cp_Branch_Atom_Vectors.Vector :=
                 Char_DNF (Rules, To_String (R.Name));
               pragma Unreferenced (Dummy);
            begin
               null;
            end;
         end if;
      end loop;

      if HBNF_Grammar.Ws_Hook_Count > 0 and then Backend /= "c" then
         raise Parse_Error with
           "the white-space rule names `" & HBNF_Grammar.Ws_Hook (1) & "`, a rule that is parsed: only the C backend "
           & "runs a rule where white space is skipped";
      end if;

      --  The parser skips the whitespace rule by running a scanner over it,
      --  so it must be one: text, in a rule of characters (or a scanner action).
      --  Anything else would leave the parser calling a scanner that is not there.
      for R of Rules loop
         if R.Whitespace /= Null_Unbounded_String then
            declare
               W : constant String := To_String (R.Whitespace);
               J : constant Natural := Find (Rules, W);
            begin
               if J /= 0 and then Rules (J).Jet_Code = Null_Unbounded_String
                 and then not HBNF_Grammar.Is_Char_Rule (Rules, W)
               then
                  raise Parse_Error with
                    "the whitespace rule `" & W & "` is not a rule of characters, and "
                    & "the parser skips it by scanning it.  It may hold literals, `%x` "
                    & "ranges, rules of characters, a group of those, and `!` or `&` "
                    & "over those (and `bol`, `eol`), anywhere in it, but it may not "
                    & "name a built-in type (`word`, `int`, `str`) or a rule that does, "
                    & "its choices must not be able to match the same text (two that "
                    & "begin with the same literal, or a choice that can match nothing), "
                    & "and a letter is written as a code point (`%x53`), since a "
                    & "letter-led literal is a keyword in a grammar that has them.  "
                    & "Write it as a scanner action (`" & W & " = C { ... }`) if it "
                    & "needs more";
               end if;
            end;
            exit;     --  the first is the one the backends skip
         end if;
      end loop;

      Check_Left_Recursion (Rules);
      if Shadowed > 0 then
         raise Parse_Error with
           Natural'Image (Shadowed) & " alternative(s) can never match "
           & "(listed above)";
      end if;

      --  --werror: every warning in the schema has been reported by now, so
      --  failing here reports them all rather than stopping at the first.
      if HBNF_Grammar.Werror and then HBNF_Grammar.Warnings > 0 then
         raise Parse_Error with
           Natural'Image (HBNF_Grammar.Warnings)
           & " warning(s), and --werror (listed above)";
      end if;
   end Check;

   --  ----  the tree-type graph, and the one cycle detector  ----

   function Back_Edges (N : Natural; Edges : Edge_Vectors.Vector)
     return Edge_Vectors.Vector
   is
      --  Edges already broken, so the next pass does not see them.
      Broken : array (1 .. Natural (Edges.Length)) of Boolean :=
        (others => False);
      Result : Edge_Vectors.Vector;

      package Nat_Vectors is new Ada.Containers.Vectors (Positive, Natural);

      --  The edges on the cycle the last pass found, in path order.
      Cycle : Nat_Vectors.Vector;

      --  One depth-first pass over the edges that are not broken yet.  On a
      --  hit -- an edge into a node still on the path -- fills Cycle with the
      --  path's edges from that node back round, plus the edge that closed
      --  it, and returns True.
      function Find_Cycle return Boolean is
         White : constant := 0;
         Grey  : constant := 1;
         Black : constant := 2;
         Colour : array (1 .. N) of Natural := (others => White);
         --  The path being walked: the node, and the edge index that reached
         --  it (0 for the node the pass started from).
         Path_Node : Nat_Vectors.Vector;
         Path_Edge : Nat_Vectors.Vector;
         Found : Boolean := False;

         procedure Walk (I : Natural) is
         begin
            Colour (I) := Grey;
            for K in 1 .. Natural (Edges.Length) loop
               exit when Found;
               if not Broken (K) and then Edges (K).Owner = I then
                  declare
                     J : constant Natural := Edges (K).Target;
                  begin
                     if J in 1 .. N then
                        if Colour (J) = Grey then
                           --  A back edge into the path: everything from J
                           --  onward, plus this edge, is the cycle.
                           Found := True;
                           Cycle.Clear;
                           for P in 1 .. Natural (Path_Node.Length) loop
                              if Path_Node (P) = J then
                                 for Q in P .. Natural (Path_Node.Length) loop
                                    if Path_Edge (Q) /= 0 then
                                       Cycle.Append (Path_Edge (Q));
                                    end if;
                                 end loop;
                                 exit;
                              end if;
                           end loop;
                           Cycle.Append (K);
                        elsif Colour (J) = White then
                           Path_Node.Append (J);
                           Path_Edge.Append (K);
                           Walk (J);
                           Path_Node.Delete_Last;
                           Path_Edge.Delete_Last;
                        end if;
                     end if;
                  end;
               end if;
            end loop;
            Colour (I) := Black;
         end Walk;
      begin
         for I in 1 .. N loop
            exit when Found;
            if Colour (I) = White then
               Path_Node.Clear;
               Path_Edge.Clear;
               Path_Node.Append (I);
               Path_Edge.Append (0);
               Walk (I);
            end if;
         end loop;
         return Found;
      end Find_Cycle;
   begin
      loop
         Cycle.Clear;
         exit when not Find_Cycle;

         --  The field edge on this cycle to break.  A cycle of nothing but
         --  aliases has no field to point at, and is refused.
         declare
            Best : Natural := 0;
         begin
            for K of Cycle loop
               if Edges (K).Member /= Null_Unbounded_String then
                  if Best = 0
                    or else Edges (K).Owner < Edges (Best).Owner
                    or else (Edges (K).Owner = Edges (Best).Owner
                             and then Edges (K).Member < Edges (Best).Member)
                  then
                     Best := K;
                  end if;
               end if;
            end loop;
            if Best = 0 then
               raise Parse_Error with
                 "scalar cycle in schema: "
                 & "a cycle of scalar aliases has no field to make indirect, "
                 & "so a rule's value cannot be stopped from containing itself";
            end if;
            Broken (Best) := True;
            Result.Append (Edges (Best));
         end;
      end loop;
      return Result;
   end Back_Edges;

   function Partly_Held
     (Pattern : HBNF_Grammar.Element_Vectors.Vector; Nm : String)
      return Boolean
   is
      use HBNF_Grammar;

      function Mentions (Els : Element_Vectors.Vector) return Boolean is
      begin
         for E of Els loop
            if E.Kind = Name and then Ada.Strings.Unbounded.To_String (E.Name) = Nm then
               return True;
            elsif E.Kind = Group and then Mentions (E.Items) then
               return True;
            end if;
         end loop;
         return False;
      end Mentions;

      Alts : Natural := 1;
      Held : Natural := 0;
      Cur  : Element_Vectors.Vector;
   begin
      for E of Pattern loop
         if E.Kind = Alt then
            Alts := Alts + 1;
            if Mentions (Cur) then
               Held := Held + 1;
            end if;
            Cur.Clear;
         else
            Cur.Append (E);
         end if;
      end loop;
      if Mentions (Cur) then
         Held := Held + 1;
      end if;
      return Alts > 1 and then Held < Alts;
   end Partly_Held;

end HBNF_Compilable;
