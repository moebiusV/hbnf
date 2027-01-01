pragma Ada_2022;

--  Copyright (c) 2026 David Walther
--
--  Permission to use, copy, modify, and/or distribute this software for any
--  purpose with or without fee is hereby granted, provided that the above
--  copyright notice and this permission notice appear in all copies.

with Ada.Strings.Fixed;
with Ada.Characters.Latin_1;
with Ada.Containers.Indefinite_Holders;
with Ada.Containers.Vectors;
with HBNF_Lookahead;
with HBNF_Compilable;
with HBNF_Shape;
with HBNF_Wire;

package body HBNF_IR is

   use Ada.Strings.Unbounded;
   use HBNF_Grammar;

   LF : constant Character := Ada.Characters.Latin_1.LF;

   function Img (N : Integer) return String is
      S : constant String := Integer'Image (N);
   begin
      return (if S (S'First) = ' ' then S (S'First + 1 .. S'Last) else S);
   end Img;

   function Make (Op : String) return Node_Access is
   begin
      return new Node'(Op => To_Unbounded_String (Op), others => <>);
   end Make;

   procedure Sym (N : Node_Access; Text : String) is
   begin
      N.Atoms.Append (Atom'(Text => To_Unbounded_String (Text), Quoted => False));
   end Sym;

   procedure Str (N : Node_Access; Text : String) is
   begin
      N.Atoms.Append (Atom'(Text => To_Unbounded_String (Text), Quoted => True));
   end Str;

   procedure Num (N : Node_Access; Value : Integer) is
   begin
      Sym (N, Img (Value));
   end Num;

   procedure Add (N : Node_Access; Kid : Node_Access) is
   begin
      N.Kids.Append (Kid);
   end Add;

   function Op (N : Node_Access) return String is (To_String (N.Op));

   function Text (N : Node_Access; I : Positive) return String is
     (if I <= Natural (N.Atoms.Length) then To_String (N.Atoms (I).Text) else "");

   function Has (N : Node_Access; S : String) return Boolean is
     (for some A of N.Atoms => not A.Quoted and then To_String (A.Text) = S);

   --  Where a literal may end: see Literal_Choice.  Phrase: it is in a rule that skips white space.
   function Match_Of (Lit : String; Phrase : Boolean) return String is
     (if Keyword_Literal (Lit) then "word" elsif Phrase and then Boundary_Literal (Lit) then "boundary" else "bytes");

   function Literal_Choice (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      R : constant Rule := Rules (Idx);
      N : Node_Access;
   begin
      if R.Jet_Code /= Null_Unbounded_String
        or else not HBNF_Shape.Is_Pure_Literal_Alt (R.Pattern)
        or else Is_Char_Rule (Rules, To_String (R.Name))
      then
         return null;
      end if;
      N := Make ("literals");
      for E of R.Pattern loop
         if E.Kind = Literal then
            declare
               L : constant Node_Access := Make ("lit");
               S : constant String := To_String (E.Lit);
            begin
               Str (L, S);
               if E.No_Case then
                  Sym (L, "nocase");
               end if;
               Sym (L, Match_Of (S, R.Whitespace /= Null_Unbounded_String));
               Add (N, L);
            end;
         end if;
      end loop;
      return N;
   end Literal_Choice;

   --  A rule with a `->` yields text: its type is always a struct, never an alias, a list, an enum or a union, so that it
   --  has the member `str`
   function Yields (R : Rule) return Boolean is
     (for some E of R.Pattern => E.Kind = Block and then E.Op = B_Yield);

   function Make_Enum_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      Lits : constant Node_Access := Literal_Choice (Rules, Idx);
      N    : Node_Access;
   begin
      if Yields (Rules (Idx)) then
         return null;
      end if;
      if Lits = null or else HBNF_Grammar.Value_Type (To_String (Rules (Idx).Name)) /= "" then
         return null;
      end if;
      N := Make ("enum");
      if HBNF_Grammar.Is_Enum_Field_Target (To_String (Rules (Idx).Name)) then
         Sym (N, "field-target");   --  a bit field is typed by it: a backend reads and writes it by number
      end if;
      for L of Lits.Kids loop
         declare
            V : constant Node_Access := Make ("variant");
            Value : constant Integer := HBNF_Grammar.Enum_Value (To_String (Rules (Idx).Name), Text (L, 1));
         begin
            Str (V, Text (L, 1));
            if Value >= 0 then
               Num (V, Value);
            end if;
            Add (N, V);
         end;
      end loop;
      return N;
   end Make_Enum_Type;

   function Make_Scalar_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      R : constant Rule := Rules (Idx);
      P : constant Element_Vectors.Vector := R.Pattern;
   begin
      if Yields (Rules (Idx)) then
         return null;
      end if;
      if HBNF_Grammar.Runs_Emits (R) then
         return null;
      elsif R.Jet_Code /= Null_Unbounded_String or else Is_Char_Rule (Rules, To_String (R.Name)) then
         return Make ("text");
      elsif Natural (P.Length) = 1 and then P (1).Min = 1 and then P (1).Max = 1 and then P (1).Kind /= Group then
         if P (1).Kind = Name then
            declare
               N : constant Node_Access := Make ("ref");
            begin
               Sym (N, To_String (P (1).Name));
               return N;
            end;
         end if;
         return Make ("text");
      end if;
      return null;
   end Make_Scalar_Type;

   --  The flat elements, with Alt separators, of the rule whose entry is one of several alternatives.
   function Alt_Elements (R : Rule) return Element_Vectors.Vector is
      P : constant Element_Vectors.Vector := R.Pattern;
   begin
      if Natural (P.Length) = 1 then
         if P (1).Kind = Group then
            return P (1).Items;
         end if;
         return Element_Vectors.Empty_Vector;
      end if;
      return P;
   end Alt_Elements;

   --  `(alt (field NAME [list])...)` for each alternative of Els, when Els has more than one.
   procedure Add_Alts (N : Node_Access; Els : Element_Vectors.Vector) is
      Cur : Element_Vectors.Vector;

      procedure Flush is
         Ms   : HBNF_Shape.Member_Vectors.Vector;
         Lits : HBNF_Shape.String_Vectors.Vector;
         Ha   : Boolean := False;
         A    : constant Node_Access := Make ("alt");
      begin
         HBNF_Shape.Collect (Cur, Ms, Lits, Ha);
         for M of Ms loop
            declare
               F : constant Node_Access := Make ("field");
            begin
               Sym (F, To_String (M.Name));
               if M.Is_List then
                  Sym (F, "list");
               end if;
               Add (A, F);
            end;
         end loop;
         Add (N, A);
         Cur.Clear;
      end Flush;
   begin
      if not (for some E of Els => E.Kind = Alt) then
         return;
      end if;
      for E of Els loop
         if E.Kind = Alt then
            Flush;
         else
            Cur.Append (E);
         end if;
      end loop;
      Flush;
   end Add_Alts;

   function Union_Refs (Els : Element_Vectors.Vector) return HBNF_Shape.String_Vectors.Vector is
      Refs    : HBNF_Shape.String_Vectors.Vector;
      Has_Alt : Boolean := False;
      Named   : Boolean := False;   --  the branch has its name already
   begin
      for E of Els loop
         if E.Kind = Alt then
            Has_Alt := True;
            Named := False;
         elsif E.Kind = Name and then not Named and then E.Min = 1 and then E.Max = 1 then
            Named := True;
            Refs.Append (E.Name);
         else
            return HBNF_Shape.String_Vectors.Empty_Vector;
         end if;
      end loop;
      return (if Has_Alt then Refs else HBNF_Shape.String_Vectors.Empty_Vector);
   end Union_Refs;

   function Names_Only (P : Element_Vectors.Vector) return Boolean is (not Union_Refs (P).Is_Empty);

   function Make_Union_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      R : constant Rule := Rules (Idx);
      Refs : constant HBNF_Shape.String_Vectors.Vector := Union_Refs (R.Pattern);
      N : Node_Access;
   begin
      if Yields (Rules (Idx)) then
         return null;
      end if;
      if Refs.Is_Empty or else HBNF_Grammar.Runs_Emits (R) or else R.Jet_Code /= Null_Unbounded_String
        or else Is_Char_Rule (Rules, To_String (R.Name)) or else Natural (R.Pattern.Length) = 1
      then
         return null;
      end if;
      N := Make ("union");
      for X of Refs loop
         declare
            Item : constant Node_Access := Make ("ref");
         begin
            Sym (Item, To_String (X));
            if HBNF_Compilable.Partly_Held (R.Pattern, To_String (X)) then
               Sym (Item, "partial");
            end if;
            Add (N, Item);
         end;
      end loop;
      Add_Alts (N, R.Pattern);
      return N;
   end Make_Union_Type;

   function Make_Struct_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      R : constant Rule := Rules (Idx);
      P : constant Element_Vectors.Vector := R.Pattern;
      Members : HBNF_Shape.Member_Vectors.Vector;
      Lits    : HBNF_Shape.String_Vectors.Vector;
      Has_Alt : Boolean := False;
      N       : Node_Access;
   begin
      if HBNF_Grammar.Runs_Emits (R) or else R.Jet_Code /= Null_Unbounded_String or else Is_Char_Rule (Rules, To_String (R.Name)) then
         return null;
      elsif Natural (P.Length) = 1 then
         if P (1).Kind /= Group or else P (1).Min /= 1 or else P (1).Max /= 1 then
            return null;
         end if;
         HBNF_Shape.Collect (P (1).Items, Members, Lits, Has_Alt);
      else
         if not Yields (R) and then (HBNF_Shape.Is_Pure_Literal_Alt (P) or else Names_Only (P)) then
            return null;
         end if;
         HBNF_Shape.Collect (P, Members, Lits, Has_Alt);
      end if;
      N := Make ("struct");
      for M of Members loop
         declare
            F : constant Node_Access := Make ("field");
         begin
            Sym (F, To_String (M.Name));
            if M.Is_List then
               Sym (F, "list");
            elsif HBNF_Compilable.Partly_Held (R.Pattern, To_String (M.Name)) then
               Sym (F, "partial");
            end if;
            Add (N, F);
         end;
      end loop;
      --  the text a `->` yields is a member of the node, of the built-in type `str` (Collect_Fields refuses a rule that
      --  names `str` itself)
      if Yields (R) and then not HBNF_Shape.Contains (Members, To_Unbounded_String ("str")) then
         declare
            F : constant Node_Access := Make ("field");
         begin
            Sym (F, "str");
            Add (N, F);
         end;
      end if;
      Add_Alts (N, Alt_Elements (R));
      return N;
   exception
      when Parse_Error =>
         return null;
   end Make_Struct_Type;

   function Make_List_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      R : constant Rule := Rules (Idx);
      P : constant Element_Vectors.Vector := R.Pattern;
      N : Node_Access;
      Item : Node_Access;
   begin
      if Yields (Rules (Idx)) then
         return null;
      end if;
      if HBNF_Grammar.Runs_Emits (R) or else R.Jet_Code /= Null_Unbounded_String or else Is_Char_Rule (Rules, To_String (R.Name))
        or else Natural (P.Length) /= 1 or else (P (1).Min = 1 and then P (1).Max = 1)
      then
         return null;
      end if;
      N := Make ("list");
      if P (1).Kind = Name then
         Item := Make ("ref");
         Sym (Item, To_String (P (1).Name));
      elsif P (1).Kind = Group then
         declare
            Members : HBNF_Shape.Member_Vectors.Vector;
            Lits    : HBNF_Shape.String_Vectors.Vector;
            Has_Alt : Boolean := False;
         begin
            HBNF_Shape.Collect (P (1).Items, Members, Lits, Has_Alt);
            Item := Make ("struct");
            for M of Members loop
               declare
                  F : constant Node_Access := Make ("field");
               begin
                  Sym (F, To_String (M.Name));
                  if M.Is_List then
                     Sym (F, "list");
                  end if;
                  Add (Item, F);
               end;
            end loop;
            Add_Alts (Item, Alt_Elements (R));
         end;
      else
         Item := Make ("text");
      end if;
      Add (N, Item);
      return N;
   exception
      when Parse_Error =>
         return null;
   end Make_List_Type;

   function Item_Op (List : Node_Access) return String is (Op (List.Kids.First_Element));

   --  ---- The program tree: the type of every rule, built once by Use_Program.
   package Type_Vectors is new Ada.Containers.Vectors (Positive, Node_Access);
   package Count_Vectors is new Ada.Containers.Vectors (Positive, Natural);
   Cache_On    : Boolean := False;
   Cache_Names : HBNF_Shape.String_Vectors.Vector;
   Cache_Sizes : Count_Vectors.Vector;
   Cache_Types : Type_Vectors.Vector;
   package Flag_Holders is new Ada.Containers.Indefinite_Holders (HBNF_Lookahead.Flags, HBNF_Lookahead."=");
   Empties : Flag_Holders.Holder;   --  which rules of the installed program can match nothing

   function Cached (Rules : Rule_Vectors.Vector; Idx : Positive) return Boolean is
     (Cache_On and then Natural (Rules.Length) = Natural (Cache_Types.Length)
      and then Rules (Idx).Name = Cache_Names (Idx)
      and then Natural (Rules (Idx).Pattern.Length) = Cache_Sizes (Idx));

   --  The type of rule Idx, whichever kind: the one the program holds, or made.
   function Type_Of (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      T : Node_Access;
   begin
      if Cached (Rules, Idx) then
         return Cache_Types (Idx);
      end if;
      T := Make_Enum_Type (Rules, Idx);
      if T = null then
         T := Make_Scalar_Type (Rules, Idx);
      end if;
      if T = null then
         T := Make_Struct_Type (Rules, Idx);
      end if;
      if T = null then
         T := Make_List_Type (Rules, Idx);
      end if;
      if T = null then
         T := Make_Union_Type (Rules, Idx);
      end if;
      return T;
   end Type_Of;

   function Of_Kind (T : Node_Access; A, B : String := "") return Node_Access is
     (if T /= null and then (Op (T) = A or else (B /= "" and then Op (T) = B)) then T else null);

   function Enum_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
     (if Cached (Rules, Idx) then Of_Kind (Cache_Types (Idx), "enum") else Make_Enum_Type (Rules, Idx));
   function Scalar_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
     (if Cached (Rules, Idx) then Of_Kind (Cache_Types (Idx), "text", "ref") else Make_Scalar_Type (Rules, Idx));
   function Struct_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
     (if Cached (Rules, Idx) then Of_Kind (Cache_Types (Idx), "struct") else Make_Struct_Type (Rules, Idx));
   function List_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
     (if Cached (Rules, Idx) then Of_Kind (Cache_Types (Idx), "list") else Make_List_Type (Rules, Idx));
   function Union_Type (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
     (if Cached (Rules, Idx) then Of_Kind (Cache_Types (Idx), "union") else Make_Union_Type (Rules, Idx));

   Chosen    : HBNF_Shape.String_Vectors.Vector;   --  the options the command line gave
   Installed : HBNF_Shape.String_Vectors.Vector;   --  the options of the installed program

   function Has_Word (V : HBNF_Shape.String_Vectors.Vector; Name : String) return Boolean is
     (for some W of V => To_String (W) = Name);

   procedure Set_Option (Name : String; On : Boolean := True) is
   begin
      if On and then not Has_Word (Chosen, Name) then
         Chosen.Append (To_Unbounded_String (Name));
      elsif not On then
         for I in reverse 1 .. Natural (Chosen.Length) loop
            if To_String (Chosen (I)) = Name then
               Chosen.Delete (I);
            end if;
         end loop;
      end if;
   end Set_Option;

   function Option (Name : String) return Boolean is (Has_Word ((if Cache_On then Installed else Chosen), Name));

   --  `(options NAME...)`, or null when there is none.
   function Options_Node (V : HBNF_Shape.String_Vectors.Vector) return Node_Access is
      N : Node_Access;
   begin
      if V.Is_Empty then
         return null;
      end if;
      N := Make ("options");
      for W of V loop
         Sym (N, To_String (W));
      end loop;
      return N;
   end Options_Node;

   function Program_Types (Rules : Rule_Vectors.Vector) return Node_Access is
      Result : constant Node_Access := Make ("types");
      Opts   : constant Node_Access := Options_Node (Chosen);
   begin
      Cache_On := False;
      if Opts /= null then
         Add (Result, Opts);
      end if;
      for Idx in 1 .. Natural (Rules.Length) loop
         declare
            Body_Of : constant Node_Access := Type_Of (Rules, Idx);
         begin
            if Body_Of /= null then
               declare
                  T : constant Node_Access := Make ("type");
               begin
                  Sym (T, To_String (Rules (Idx).Name));
                  Add (T, Body_Of);
                  Add (Result, T);
               end;
            end if;
         end;
      end loop;
      return Result;
   end Program_Types;

   procedure Install_Program (Rules : Rule_Vectors.Vector; Types : Node_Access) is
      Found : Type_Vectors.Vector;
   begin
      Empties.Replace_Element (HBNF_Lookahead.Nullable_Set (Rules));
      Cache_On := False;
      Cache_Names.Clear;
      Cache_Sizes.Clear;
      for Idx in 1 .. Natural (Rules.Length) loop
         Found.Append (null);
         Cache_Names.Append (Rules (Idx).Name);
         Cache_Sizes.Append (Natural (Rules (Idx).Pattern.Length));
      end loop;
      Installed.Clear;
      for T of Types.Kids loop
         declare
            Name : constant String := (if Op (T) = "type" then Text (T, 1) else "");
         begin
            if Op (T) = "options" then
               for K in 1 .. Natural (T.Atoms.Length) loop
                  Installed.Append (To_Unbounded_String (Text (T, K)));
               end loop;
            end if;
            for Idx in 1 .. (if Op (T) = "type" then Natural (Rules.Length) else 0) loop
               if To_String (Rules (Idx).Name) = Name and then Found (Idx) = null then
                  Found.Replace_Element (Idx, T.Kids.First_Element);
                  exit;
               end if;
            end loop;
         end;
      end loop;
      Cache_Types := Found;
      Cache_On := True;
   end Install_Program;

   procedure Use_Program (Rules : Rule_Vectors.Vector) is
   begin
      Install_Program (Rules, Program_Types (Rules));
   end Use_Program;

   procedure Collect_Fields
     (Rules   : Rule_Vectors.Vector;
      Idx     : Positive;
      Els     : Element_Vectors.Vector;
      Members : in out HBNF_Shape.Member_Vectors.Vector;
      Lits    : in out HBNF_Shape.String_Vectors.Vector;
      Has_Alt : in out Boolean)
   is
      Ty : constant Node_Access := Struct_Type (Rules, Idx);
      Li : constant Node_Access := (if Ty = null then List_Type (Rules, Idx) else null);
      Un : constant Node_Access := (if Ty = null and then Li = null then Union_Type (Rules, Idx) else null);
   begin
      if Un /= null then
         --  one field for each name, once, and none for a name hidden from the tree
         for Item of Un.Kids loop
            declare
               Nm : constant Unbounded_String := To_Unbounded_String (Text (Item, 1));
            begin
               if Op (Item) = "ref" and then not HBNF_Grammar.Is_Hidden (To_String (Nm)) and then not HBNF_Shape.Contains (Members, Nm) then
                  Members.Append (HBNF_Shape.Member'(Name => Nm, Is_List => False, Partial => Text (Item, 2) = "partial"));
               end if;
            end;
         end loop;
      elsif Ty = null and then (Li = null or else Item_Op (Li) /= "struct") then
         HBNF_Shape.Collect (Els, Members, Lits, Has_Alt);
      else
         declare
            Src : constant Node_Access := (if Ty /= null then Ty else Li.Kids.First_Element);
         begin
            for F of Src.Kids loop
               if Op (F) = "field" then
                  Members.Append (HBNF_Shape.Member'(Name => To_Unbounded_String (Text (F, 1)), Is_List => Text (F, 2) = "list",
                                                  Partial => Text (F, 2) = "partial"));
               end if;
            end loop;
         end;
      end if;
      --  `-> template`: the text the rule yields is a member of its node, of the built-in type `str`
      if (for some E of Els => E.Kind = Block and then E.Op = B_Yield) then
         declare
            Str : constant Unbounded_String := To_Unbounded_String ("str");
         begin
            declare
               Named : HBNF_Shape.Member_Vectors.Vector;
               Lits2 : HBNF_Shape.String_Vectors.Vector;
               Alt2  : Boolean := False;
            begin
               HBNF_Shape.Collect (Els, Named, Lits2, Alt2);
               if HBNF_Shape.Contains (Named, Str) then
                  raise Parse_Error with
                 "rule `" & To_String (Rules (Idx).Name) & "` has a `->` and names `str`, which is the member that holds "
                    & "the text it yields: call that part of the pattern by another rule's name";
               end if;
            end;
            if not HBNF_Shape.Contains (Members, Str) then
               Members.Append (HBNF_Shape.Member'(Name => Str, Is_List => False, Partial => False));
            end if;
         end;
      end if;
   end Collect_Fields;

   function Branch_Members (Rules : Rule_Vectors.Vector; Idx : Positive) return HBNF_Shape.Branch_Vectors.Vector is
      Res : HBNF_Shape.Branch_Vectors.Vector;
      Ty  : Node_Access := Struct_Type (Rules, Idx);
      Src : Node_Access;
   begin
      if Ty /= null then
         Src := Ty;
      else
         Ty := List_Type (Rules, Idx);
         if Ty /= null and then Item_Op (Ty) = "struct" then
            Src := Ty.Kids.First_Element;
         else
            Src := Union_Type (Rules, Idx);
         end if;
      end if;
      if Src /= null and then (for some K of Src.Kids => Op (K) = "alt") then
         for K of Src.Kids loop
            if Op (K) = "alt" then
               declare
                  Ms : HBNF_Shape.Member_Vectors.Vector;
               begin
                  for F of K.Kids loop
                     Ms.Append (HBNF_Shape.Member'(Name => To_Unbounded_String (Text (F, 1)), Is_List => Text (F, 2) = "list",
                                                   Partial => False));
                  end loop;
                  Res.Append (Ms);
               end;
            end if;
         end loop;
      else
         --  no alternative: one branch holding every member, as `Collect` of the whole pattern gives
         declare
            Ms   : HBNF_Shape.Member_Vectors.Vector;
            Lits : HBNF_Shape.String_Vectors.Vector;
            Ha   : Boolean := False;
         begin
            HBNF_Shape.Collect (Alt_Elements (Rules (Idx)), Ms, Lits, Ha);
            Res.Append (Ms);
         end;
      end if;
      return Res;
   end Branch_Members;

   function Variant_Literals (Enum : Node_Access) return HBNF_Shape.String_Vectors.Vector is
      R : HBNF_Shape.String_Vectors.Vector;
   begin
      for V of Enum.Kids loop
         R.Append (To_Unbounded_String (Text (V, 1)));
      end loop;
      return R;
   end Variant_Literals;

   function Variant_Value (Enum : Node_Access; K : Positive) return Integer is
      Num : constant String := Text (Enum.Kids (K), 2);
   begin
      return (if Num = "" then -1 else Integer'Value (Num));
   end Variant_Value;

   function Core_Type (Name : String) return Boolean renames HBNF_Grammar.Core_Type_Name;

   function Core_Kind (Name : String) return String is
   begin
      if not Core_Type (Name) then
         return "";
      elsif Name = "str" then
         return "string";
      elsif Name in "atom" | "word" then
         return "bareword";
      elsif Name in "bool" | "flag" then
         return "boolean";
      elsif Name = "int" then
         return "signed 64";
      end if;
      if HBNF_Grammar.Int_Bits (Name) = 0 then   --  (1 to 64, or a diagnostic)
         raise Program_Error;
      end if;
      return (if Name (Name'First) = 'u' then "unsigned " else "signed ") & Name (Name'First + 1 .. Name'Last);
   end Core_Kind;

   function Switched (Rules : Rule_Vectors.Vector; Name : String) return Node_Access is
      N : Node_Access;
   begin
      if not HBNF_Grammar.Uses_Switch or else HBNF_Grammar.Grammar_Of (Name) /= 0 then
         return null;
      end if;
      for K in 1 .. HBNF_Grammar.Switch_Count loop
         if HBNF_Grammar.Is_Switch_Target (K) then
            declare
               Full : constant String := HBNF_Grammar.Switch_Prefix (K) & "--" & Name;
               Img  : constant String := Natural'Image (K);
            begin
               if HBNF_Grammar.Is_Token_Override (Rules, Full) then
                  if N = null then
                     N := Make ("switched");
                  end if;
                  Sym (N, Img (Img'First + 1 .. Img'Last));
                  Sym (N, Full);
               end if;
            end;
         end if;
      end loop;
      return N;
   end Switched;

   function Frame_Call (Owner, Name, Args : String) return Node_Access is
      Callee : constant HBNF_Grammar.Frame_Info := HBNF_Grammar.Frame_Of (Name);
      N      : constant Node_Access := Make ("frame");
      Slots  : Natural := 1;
      Start  : Natural := Args'First;
      Depth  : Natural := 0;

      procedure One (A : String) is
         Arg   : constant Node_Access := Make ("arg");
         I     : Natural := A'First;
         Plain : Natural := A'First;   --  where the text not yet added begins

         procedure Text_Up_To (Last : Natural) is
         begin
            if Last >= Plain then
               declare
                  T : constant Node_Access := Make ("text");
               begin
                  Str (T, A (Plain .. Last));
                  Add (Arg, T);
               end;
            end if;
         end Text_Up_To;
      begin
         while I <= A'Last loop
            if A (I) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
               declare
                  J : Natural := I;
                  V : constant Node_Access := Make ("var");
               begin
                  while J <= A'Last and then A (J) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' loop
                     J := J + 1;
                  end loop;
                  Text_Up_To (I - 1);
                  Num (V, Natural'Max (0, HBNF_Grammar.Slot_Of (Owner, A (I .. J - 1))));
                  Add (Arg, V);
                  I := J;
                  Plain := J;
               end;
            else
               I := I + 1;
            end if;
         end loop;
         Text_Up_To (A'Last);
         Add (N, Arg);
      end One;
   begin
      if Length (Callee.Slots) = 0 or else Callee.Shares then
         return null;
      end if;
      for C of To_String (Callee.Slots) loop
         if C = ' ' then
            Slots := Slots + 1;
         end if;
      end loop;
      Num (N, Slots);
      Num (N, Callee.Arity);
      for I in Args'Range loop
         if Args (I) = '(' then
            Depth := Depth + 1;
         elsif Args (I) = ')' then
            Depth := Depth - 1;
         elsif Args (I) = ',' and then Depth = 0 then
            One (Args (Start .. I - 1));
            Start := I + 1;
         end if;
      end loop;
      if Args'Length > 0 then
         One (Args (Start .. Args'Last));
      end if;
      return N;
   end Frame_Call;

   function Reference_Step
     (Rules : Rule_Vectors.Vector; Owner, Name, Args : String; Kept : Boolean := True) return Node_Access
   is
      Core : constant Boolean := Core_Type (Name);
      N    : constant Node_Access := Make ((if Core then "scan" else "call"));

      function Empty return Boolean is
         Flags : constant HBNF_Lookahead.Flags :=
           (if not Empties.Is_Empty and then Empties.Element'Length = Natural (Rules.Length) then Empties.Element
            else HBNF_Lookahead.Nullable_Set (Rules));
      begin
         return (for some I in 1 .. Natural (Rules.Length) => To_String (Rules (I).Name) = Name and then Flags (I));
      end Empty;
   begin
      Sym (N, Name);
      if Core then
         declare
            Kind  : constant String := Core_Kind (Name);
            Space : Natural := Kind'First;
         begin
            while Space <= Kind'Last and then Kind (Space) /= ' ' loop
               Space := Space + 1;
            end loop;
            Sym (N, Kind (Kind'First .. Space - 1));
            if Space < Kind'Last then
               Sym (N, Kind (Space + 1 .. Kind'Last));
            end if;
         end;
      else
         Sym (N, (if Is_Char_Rule (Rules, Name) then "text" else "tree"));
         Sym (N, (if Empty then "may-be-empty" else "never-empty"));
         declare
            Framed : constant Node_Access := Frame_Call (Owner, Name, Args);
         begin
            if Framed /= null then
               Add (N, Framed);
            end if;
         end;
         if Is_Char_Rule (Rules, Name) then
            declare
               Others_In_Force : constant Node_Access := Switched (Rules, Name);
            begin
               if Others_In_Force /= null then
                  Add (N, Others_In_Force);
               end if;
            end;
         end if;
      end if;
      if Kept and then (Core or else not Is_Hidden (Name)) then
         Sym (N, "into");
         Sym (N, Name);
      end if;
      if Args /= "" then
         Str (N, Args);
      end if;
      return N;
   end Reference_Step;

   function Alias_Of (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      R : constant Rule := Rules (Idx);
      N : Node_Access;
   begin
      if R.Jet_Code /= Null_Unbounded_String
        or else Natural (R.Pattern.Length) /= 1
        or else R.Pattern (1).Kind /= Name
        or else R.Pattern (1).Min /= 1
        or else R.Pattern (1).Max /= 1
        or else Is_Char_Rule (Rules, To_String (R.Name))
      then
         return null;
      end if;
      N := Make ("alias");
      declare
         E      : constant Element_Access := R.Pattern (1);
         Except : constant String := Except_Operand (To_String (R.Name));
      begin
         Sym (N, To_String (E.Name));
         Sym (N, (if Core_Type (To_String (E.Name)) then "core" else "rule"));
         if E.Args /= Null_Unbounded_String then
            Str (N, To_String (E.Args));
         end if;
         if Except /= "" and then not Core_Type (To_String (E.Name)) then
            Sym (N, "except");
            Sym (N, Except);
         end if;
      end;
      return N;
   end Alias_Of;

   function Quoted_Text (N : Node_Access) return String is
   begin
      for A of N.Atoms loop
         if A.Quoted then
            return To_String (A.Text);
         end if;
      end loop;
      return "";
   end Quoted_Text;

   function Word_After (N : Node_Access; S : String) return String is
   begin
      for I in 1 .. Natural (N.Atoms.Length) - 1 loop
         if not N.Atoms (I).Quoted and then To_String (N.Atoms (I).Text) = S then
            return To_String (N.Atoms (I + 1).Text);
         end if;
      end loop;
      return "";
   end Word_After;

   --  A string as irops.hbnf reads it: `"` and `\` and the control characters escaped, bytes of 0x80 and over as they are.
   function Quote (S : String) return String is
      Hex : constant String := "0123456789abcdef";
      R   : Unbounded_String := To_Unbounded_String ("""");
   begin
      for C of S loop
         case C is
            when '"'            => Append (R, "\""");
            when '\'            => Append (R, "\\");
            when LF             => Append (R, "\n");
            when Ada.Characters.Latin_1.HT => Append (R, "\t");
            when Ada.Characters.Latin_1.CR => Append (R, "\r");
            when Character'Val (0) .. Character'Val (8) | Character'Val (11) | Character'Val (12)
               | Character'Val (14) .. Character'Val (31) | Character'Val (127) =>
               Append (R, "\x" & Hex (Character'Pos (C) / 16 + 1) & Hex (Character'Pos (C) mod 16 + 1));
            when others         => Append (R, C);
         end case;
      end loop;
      Append (R, '"');
      return To_String (R);
   end Quote;

   --  A name as a symbol: the characters irops.hbnf allows in one; anything else (a rule can be named almost anything) is `\x`-escaped.
   function Symbol (S : String) return String is
      Hex : constant String := "0123456789abcdef";
      R   : Unbounded_String;
   begin
      if S = "" then
         return "\e";
      end if;
      for C of S loop
         if C in '!' | '#' .. '''  | '*' .. ':' | '<' .. '[' | ']' .. '~' or else Character'Pos (C) >= 128 then
            Append (R, C);
         else
            Append (R, "\x" & Hex (Character'Pos (C) / 16 + 1) & Hex (Character'Pos (C) mod 16 + 1));
         end if;
      end loop;
      return To_String (R);
   end Symbol;

   procedure Put (N : Node_Access; Depth : Natural; Buf : in out Unbounded_String) is
      Pad : constant String (1 .. 2 * Depth) := (others => ' ');
   begin
      Append (Buf, Pad & "(" & To_String (N.Op));
      for A of N.Atoms loop
         Append (Buf, ' ' & (if A.Quoted then Quote (To_String (A.Text)) else Symbol (To_String (A.Text))));
      end loop;
      if N.Kids.Is_Empty then
         Append (Buf, ")");
      else
         for K of N.Kids loop
            Append (Buf, LF);
            Put (K, Depth + 1, Buf);
         end loop;
         Append (Buf, ")");
      end if;
   end Put;

   function Hex_Digit (C : Character) return Natural is
     (if C in '0' .. '9' then Character'Pos (C) - Character'Pos ('0') else Character'Pos (C) - Character'Pos ('a') + 10);

   function Image (N : Node_Access) return String is
      Buf : Unbounded_String;
   begin
      Put (N, 0, Buf);
      Append (Buf, LF);
      return To_String (Buf);
   end Image;

   ------------------------------------------------------------------------
   --  Dump
   ------------------------------------------------------------------------

   function Elements (Els : Element_Vectors.Vector; Owner_Ws : Boolean) return Node_Access;

   --  A Block_Op as a word: `B_Not_Test` is `not-test`.
   function Op_Word (Op : Block_Op) return String is
      S : String := Block_Op'Image (Op);
   begin
      for C of S loop
         if C = '_' then
            C := '-';
         elsif C in 'A' .. 'Z' then
            C := Character'Val (Character'Pos (C) + 32);
         end if;
      end loop;
      return S (S'First + 2 .. S'Last);   --  without `b-`
   end Op_Word;

   --  One element, with its repeat count.
   function Element (E : Element_Access; Owner_Ws : Boolean) return Node_Access is
      Core : Node_Access;
   begin
      case E.Kind is
         when Literal =>
            Core := Make ("lit");
            Str (Core, To_String (E.Lit));
            if E.No_Case then
               Sym (Core, "nocase");
            end if;
            if E.Has_Value then
               Sym (Core, "value");
               Num (Core, E.Value);
            end if;
         when Name =>
            Core := Make ("call");
            Sym (Core, To_String (E.Name));
            if E.Fold then
               Sym (Core, "fold");
            end if;
            if E.Args /= Null_Unbounded_String then
               Str (Core, To_String (E.Args));
            end if;
         when Group =>
            Core := Elements (E.Items, Owner_Ws);
         when Char_Range =>
            Core := Make ("range");
            Num (Core, E.Lo);
            Num (Core, E.Hi);
         when Negation =>
            Core := Make ("not-in");
            Add (Core, Elements (E.Operand, Owner_Ws));
         when Alt =>
            Core := Make ("alt");   --  never reached: Elements splits on Alt
         when Bit_Field =>
            Core := Make ("bits");
            Sym (Core, HBNF_Wire.Item_Kind'Image (E.F_Kind));
            if E.F_Name /= Null_Unbounded_String then
               Sym (Core, To_String (E.F_Name));
            end if;
            Num (Core, E.F_Bits);
            if E.F_Expr /= Null_Unbounded_String then
               Str (Core, To_String (E.F_Expr));
            end if;
            if E.F_Ref /= Null_Unbounded_String then
               Sym (Core, "of");
               Sym (Core, To_String (E.F_Ref));
            end if;
            if not E.F_Alts.Is_Empty then
               Add (Core, Elements (E.F_Alts, Owner_Ws));
            end if;
         when Block =>
            Core := Make ("block");
            Sym (Core, Op_Word (E.Op));
            if E.Ctx /= Null_Unbounded_String then
               Sym (Core, "ctx");
               Str (Core, To_String (E.Ctx));
            end if;
            if E.Path /= Null_Unbounded_String then
               Sym (Core, "path");
               Str (Core, To_String (E.Path));
            end if;
            if E.Id /= 0 then
               Sym (Core, "id");
               Num (Core, E.Id);
            end if;
            if E.Code /= Null_Unbounded_String then
               Sym (Core, "code");
               Str (Core, To_String (E.Code));
            end if;
            if not E.Look.Is_Empty then
               Add (Core, Elements (E.Look, Owner_Ws));
            end if;
      end case;
      if E.Kind in Alt | Block then
         return Core;
      elsif E.Min = 0 and then E.Max = 1 then
         declare
            O : constant Node_Access := Make ("opt");
         begin
            Add (O, Core);
            return O;
         end;
      elsif E.Min /= 1 or else E.Max /= 1 then
         declare
            R : constant Node_Access := Make ("repeat");
         begin
            Num (R, E.Min);
            if E.Max < 0 then
               Sym (R, "inf");
            else
               Num (R, E.Max);
            end if;
            Add (R, Core);
            return R;
         end;
      end if;
      return Core;
   end Element;

   --  A flat list with `Alt` splits: a `choice` of `seq`s, or one `seq`.
   function Elements (Els : Element_Vectors.Vector; Owner_Ws : Boolean) return Node_Access is
      Alts : Node_Vectors.Vector;
      Cur  : Node_Access := Make ("seq");
      Union : Boolean := False;
   begin
      for E of Els loop
         if E.Kind = Alt then
            if E.Union then
               Union := True;
            end if;
            if E.Guard /= 0 then
               Sym (Cur, "guard");
               Num (Cur, E.Guard);
            end if;
            Alts.Append (Cur);
            Cur := Make ("seq");
         else
            Add (Cur, Element (E, Owner_Ws));
         end if;
      end loop;
      if Alts.Is_Empty then
         return Cur;
      end if;
      Alts.Append (Cur);
      declare
         C : constant Node_Access := Make (if Union then "union" else "choice");
      begin
         for A of Alts loop
            Add (C, A);
         end loop;
         return C;
      end;
   end Elements;

   function Scanner (Rules : Rule_Vectors.Vector; Idx : Positive; May_Be_Empty : Boolean) return Node_Access is
      R : constant Rule := Rules (Idx);
      N : Node_Access;
   begin
      if R.Jet_Code /= Null_Unbounded_String then
         N := Make ("native");
         Sym (N, "c");
         Str (N, To_String (R.Jet_Code));
      elsif Is_Char_Rule (Rules, To_String (R.Name)) then
         N := Make ("token");
         if May_Be_Empty then
            Sym (N, "may-be-empty");
         end if;
         if Is_Hidden (To_String (R.Name)) then
            Sym (N, "hidden");
         end if;
         Add (N, Elements (R.Pattern, False));
      end if;
      return N;
   end Scanner;

   --  A rule that is one repetition that may match nothing (`*x`, `[ x ]`) skips white space before each item, so a skip before
   --  the call would only carry an empty one past blanks a later step should still see.
   function Skips_Itself (Rules : Rule_Vectors.Vector; Name : String) return Boolean is
   begin
      for R of Rules loop
         if To_String (R.Name) = Name then
            return R.Jet_Code = Null_Unbounded_String
              and then Natural (R.Pattern.Length) = 1
              and then R.Pattern (1).Min = 0
              and then not Is_Char_Rule (Rules, Name);
         end if;
      end loop;
      return False;
   end Skips_Itself;

   function Look_Of (Rules : Rule_Vectors.Vector; R : Rule; E : Element_Access) return Node_Access is
      Phrase : constant Boolean := R.Whitespace /= Null_Unbounded_String;
      N      : constant Node_Access := Make ((if E.Op = B_Not then "not" else "ahead"));
      Alt    : Node_Access := Make ("seq");
      First  : Boolean := True;
   begin
      for X of E.Look loop
         if X.Kind = HBNF_Grammar.Alt then
            Add (N, Alt);
            Alt := Make ("seq");
            First := True;
         else
            if not First and then Phrase then
               Add (Alt, Make ("skip"));
            end if;
            First := False;
            if X.Kind = Literal then
               declare
                  Step : constant Node_Access := Make ("lit");
               begin
                  Str (Step, To_String (X.Lit));
                  if X.No_Case then
                     Sym (Step, "nocase");
                  end if;
                  Sym (Step, Match_Of (To_String (X.Lit), Phrase));
                  Add (Alt, Step);
               end;
            else
               Add (Alt, Reference_Step
                             (Rules, To_String (R.Name), To_String (X.Name), To_String (X.Args), Kept => False));
            end if;
         end if;
      end loop;
      Add (N, Alt);
      return N;
   end Look_Of;

   --  An element a plain run may hold: a literal or a name, once, or a test of where the position is (`bol`, `eol`).
   function Plain_Element (E : Element_Access) return Boolean is
     ((E.Kind in Literal | Name and then E.Min = 1 and then E.Max = 1)
      or else (E.Kind = Block and then E.Op in B_Bol | B_Eol | B_Where | B_Bind_Code | B_Reread)
      --  a nested rewrite needs where its alternative began, which these steps do not say
      or else (E.Kind = Block and then E.Op in B_Tree | B_Yield)
      --  `with replacement` counts what each member's rule made: not said here
      or else (E.Kind = Block and then E.Op = B_Any_Order and then HBNF_Grammar.Pick_Kind (E) /= 'S')
      or else (E.Kind = Block and then E.Op in B_Test | B_Not_Test and then E.Path = Null_Unbounded_String
               and then To_String (E.Ctx) /= "hidden")
      or else (E.Kind = Block and then E.Op in B_Add | B_Remove and then HBNF_Grammar.Up_Level (To_String (E.Ctx)) < 0)
      or else (E.Kind = Block and then E.Op = B_Bind)
      or else (E.Kind = Block and then E.Op = B_Val_Test)
      or else (E.Kind = Block and then E.Op in B_Fact | B_Fact_Inc | B_Fact_Test
               and then HBNF_Grammar.Up_Level (To_String (E.Ctx)) < 0
               and then (E.Op /= B_Fact or else HBNF_Grammar.Up_Level (To_String (E.Code)) < 0))
      or else (E.Kind = Block and then E.Op = B_Scope and then E.Path = Null_Unbounded_String)
      or else (E.Kind = Block and then E.Op = B_As and then HBNF_Grammar.Up_Level (To_String (E.Ctx)) < 0)
      or else (E.Kind = Block and then E.Op in B_Same | B_Spaces | B_Guard | B_Col | B_Num | B_Col_Test
                                           | B_Switch | B_Grammar_Is | B_Both | B_Exit)
      or else (E.Kind = Block and then E.Op in B_Not | B_And
               and then (for all X of E.Look => X.Kind in Literal | Name | HBNF_Grammar.Alt)));

   --  The steps of the elements First .. Last of Els, in rule R: literals and names, each once.
   function Elements (Seq : Node_Access) return Node_Vectors.Vector is
      V : Node_Vectors.Vector;
   begin
      for S of Seq.Kids loop
         if Op (S) /= "skip" then
            V.Append (S);
            if Op (S) = "any-order" then
               for M of S.Kids loop
                  V.Append_Vector (Elements (M.Kids (1)));
               end loop;
            end if;
         end if;
      end loop;
      return V;
   end Elements;

   function Fact_Step (E : HBNF_Grammar.Element_Access) return Node_Access is
      N : constant Node_Access := Make (case E.Op is when B_Fact => "fact", when B_Fact_Inc => "fact-inc",
                                                     when B_Fact_Test => "fact-test", when others => "value-test");
   begin
      if E.Op /= B_Val_Test then
         Str (N, To_String (E.Path));
         Str (N, To_String (E.Ctx));
      end if;
      if E.Op = B_Fact_Test then
         Str (N, (case E.Id is when 0 => "==", when 1 => "!=", when 2 => "<", when 3 => "<=", when 4 => ">", when others => ">="));
      end if;
      Str (N, To_String (if E.Op = B_Val_Test then E.Path else E.Code));
      return N;
   end Fact_Step;

   function Frame_Step (E : HBNF_Grammar.Element_Access) return Node_Access is
      N : constant Node_Access := Make (case E.Op is when B_Spaces => "spaces", when B_Guard => "guard", when B_Col => "column",
                                                     when B_Num => "number", when others => "column-test");
   begin
      Str (N, To_String (if E.Op = B_Col_Test then E.Path else E.Ctx));
      return N;
   end Frame_Step;

   function Switch_Step (E : HBNF_Grammar.Element_Access) return Node_Access is
      function Call (X : Element_Access) return Node_Access is
         C : constant Node_Access := Make ("call");
      begin
         Str (C, To_String (X.Name));
         Str (C, To_String (X.Args));
         return C;
      end Call;
      N : Node_Access;
   begin
      if E.Op = B_Switch then
         N := Make (if E.Path = Null_Unbounded_String then "switch" else "switch-tag");
         Str (N, To_String (E.Ctx));
      elsif E.Op = B_Grammar_Is then
         N := Make ("grammar-is");
         if E.Path /= Null_Unbounded_String then
            Sym (N, "not");
         end if;
         Str (N, To_String (E.Ctx));
      elsif E.Look.First_Element.Kind = Group then
         N := Make ("one-of");
         for X of E.Look.First_Element.Items loop
            if X.Kind = Literal then
               declare
                  L : constant Node_Access := Make ("lit");
               begin
                  Str (L, To_String (X.Lit));
                  if X.No_Case then
                     Sym (L, "nocase");
                  end if;
                  Add (N, L);
               end;
            elsif X.Kind = Name then
               Add (N, Call (X));
            end if;
         end loop;
      else
         N := Make ("intersect");
         Add (N, Call (E.Look.First_Element));
      end if;
      return N;
   end Switch_Step;

   function Exit_Step (E : HBNF_Grammar.Element_Access) return Node_Access is
      N    : constant Node_Access := Make ("exit");
      Mode : constant Natural := E.Id mod 4;
      NLk  : constant Natural := Natural (E.Look.Length);

      --  `N.attr <op> K`
      function Count (Op : String; C : Element_Access) return Node_Access is
         T : constant Node_Access := Make (Op);
      begin
         Str (T, To_String (C.Path));
         Str (T, (case C.Id is when 0 => "==", when 1 => "!=", when 2 => "<", when 3 => "<=", when 4 => ">", when others => ">="));
         Str (T, To_String (C.Code));
         return T;
      end Count;
   begin
      Str (N, To_String (E.Ctx));
      if NLk >= (if Mode = 2 then 2 else 1) then
         Add (N, Count ("filter", E.Look (1)));
      end if;
      if Mode = 2 then
         Add (N, Count ("counts", E.Look (NLk)));
      else
         declare
            T : constant Node_Access := Make (if Mode = 0 then "does" else "holds");
         begin
            Num (T, E.Id / 4);    --  the number of the function C makes of the code
            Str (T, To_String (E.Code));
            Add (N, T);
         end;
      end if;
      return N;
   end Exit_Step;

   --  The parts of a template, as the kids of N.
   procedure Add_Parts (N : Node_Access; E : HBNF_Grammar.Element_Access) is
   begin
      for P of E.Parts loop
         declare
            K : constant Node_Access :=
              Make (case P.Kind is
                      when HBNF_Grammar.Part_Lit => "text", when HBNF_Grammar.Part_Tag => "tag",
                      when HBNF_Grammar.Part_Fact => "fact", when HBNF_Grammar.Part_Param => "param",
                      when HBNF_Grammar.Part_Call => "call");
         begin
            Str (K, To_String (P.Text));
            Str (K, To_String (P.Arg));
            if P.Standalone then
               Sym (K, "own-line");
               Str (K, To_String (P.Indent));
               if not P.Newline then
                  Sym (K, "no-newline");
               end if;
            end if;
            Add (N, K);
         end;
      end loop;
   end Add_Parts;

   function Template_Step (E : HBNF_Grammar.Element_Access) return Node_Access is
      N : constant Node_Access := Make (if E.Op = B_Tree then "tree" else "yield");
   begin
      Add_Parts (N, E);
      return N;
   end Template_Step;

   function Reread_Step (E : HBNF_Grammar.Element_Access) return Node_Access is
      N : constant Node_Access := Make ("reread");
      W : constant String := To_String (E.Path);    --  `tag.attr = tag2`
   begin
      Sym (N, (if E.Id = 1 then "restart" else "continue"));
      Add_Parts (N, E);
      if W /= "" then
         declare
            Eq : constant Natural := Ada.Strings.Fixed.Index (W, "=");
            L  : constant String := Ada.Strings.Fixed.Trim (W (W'First .. Eq - 1), Ada.Strings.Both);
            D  : constant Natural := Ada.Strings.Fixed.Index (L, ".", Ada.Strings.Backward);
            K  : constant Node_Access := Make ("with");
         begin
            Str (K, L (L'First .. D - 1));
            Str (K, L (D + 1 .. L'Last));
            Str (K, Ada.Strings.Fixed.Trim (W (Eq + 1 .. W'Last), Ada.Strings.Both));
            Add (N, K);
         end;
      end if;
      if E.Ctx /= Null_Unbounded_String then
         declare
            K : constant Node_Access := Make ("hiding");
         begin
            Str (K, To_String (E.Ctx));
            Add (N, K);
         end;
      end if;
      return N;
   end Reread_Step;

   function Steps
     (Rules : Rule_Vectors.Vector; R : Rule; Els : Element_Vectors.Vector; First, Last : Natural) return Node_Access
   is
      Phrase : constant Boolean := R.Whitespace /= Null_Unbounded_String;
      N      : constant Node_Access := Make ("seq");
      Rewrites : constant Boolean := (for some X of R.Pattern => X.Kind = Block and then X.Op in B_Tree | B_Yield);
      Done_To : Natural := 0;   --  the members of an any-order group are read with its marker
   begin
      for I in First .. Last loop
         if I <= Done_To then
            null;
         elsif Els (I).Kind = Block and then Els (I).Op in B_Test | B_Not_Test then
            declare
               Step : constant Node_Access := Make ((if Els (I).Op = B_Test then "in-ctx" else "not-in-ctx"));
            begin
               Sym (Step, To_String (Els (I).Ctx));
               Add (N, Step);
            end;
         elsif Els (I).Kind = Block and then Els (I).Op in B_Add | B_Remove then
            declare
               Step : constant Node_Access := Make ((if Els (I).Op = B_Add then "add" else "remove"));
            begin
               Sym (Step, To_String (Els (I).Path));
               Sym (Step, To_String (Els (I).Ctx));
               Add (N, Step);
            end;
         elsif Els (I).Kind = Block and then Els (I).Op = B_Scope then
            Add (N, Make ("scope"));
         elsif Els (I).Kind = Block and then Els (I).Op in B_Where | B_Bind_Code then
            declare
               Step : constant Node_Access := Make ((if Els (I).Op = B_Where then "where" else "do"));
            begin
               Num (Step, Els (I).Id);    --  the number of the function C makes of the code
               Str (Step, To_String (Els (I).Code));
               Add (N, Step);
            end;
         elsif Els (I).Kind = Block and then Els (I).Op in B_Fact | B_Fact_Inc | B_Fact_Test | B_Val_Test then
            Add (N, Fact_Step (Els (I)));
         elsif Els (I).Kind = Block and then Els (I).Op in B_Spaces | B_Guard | B_Col | B_Num | B_Col_Test then
            Add (N, Frame_Step (Els (I)));
         elsif Els (I).Kind = Block and then Els (I).Op in B_Switch | B_Grammar_Is | B_Both then
            Add (N, Switch_Step (Els (I)));
         elsif Els (I).Kind = Block and then Els (I).Op = B_Exit then
            Add (N, Exit_Step (Els (I)));
         elsif Els (I).Kind = Block and then Els (I).Op = B_Any_Order then
            declare
               Mark : constant Element_Access := Els (I);
               Pk   : constant Character := HBNF_Grammar.Pick_Kind (Mark);
               Step : constant Node_Access := Make ("any-order");
            begin
               Sym (Step, (if Pk = 'C' then "choose" elsif Pk = 'P' then "permute" elsif Mark.Code /= Null_Unbounded_String
                           then "some" else "each"));
               Num (Step, HBNF_Grammar.Pick_Min (Mark));
               Num (Step, HBNF_Grammar.Pick_Max (Mark));
               for J in 1 .. Mark.Id loop
                  declare
                     M : constant Node_Access := Make ("member");
                  begin
                     Sym (M, (if Ada.Strings.Unbounded.Element (Mark.Path, J) = '1' then "required" else "optional"));
                     Add (M, Steps (Rules, R, Els, I + J, I + J));
                     Add (Step, M);
                  end;
               end loop;
               Add (N, Step);
               Done_To := I + Mark.Id;
            end;
         elsif Els (I).Kind = Block and then Els (I).Op in B_Tree | B_Yield then
            Add (N, Template_Step (Els (I)));
         elsif Els (I).Kind = Block and then Els (I).Op = B_Reread then
            Add (N, Reread_Step (Els (I)));
         elsif Els (I).Kind = Block and then Els (I).Op = B_Bind then
            declare
               Step : constant Node_Access := Make ("bind");
            begin
               Sym (Step, To_String (Els (I).Ctx));
               Str (Step, To_String (Els (I).Path));
               Add (N, Step);
            end;
         elsif Els (I).Kind = Block and then Els (I).Op = B_As then
            declare
               Step : constant Node_Access := Make ("as");
            begin
               Sym (Step, To_String (Els (I).Ctx));
               if Els (I).Id = 1 then
                  Sym (Step, "shared");   --  a rule below reads it too: it goes in the frame
               end if;
               Add (N, Step);
            end;
         elsif Els (I).Kind = Block and then Els (I).Op = B_Same then
            declare
               Step : constant Node_Access := Make ("same");
            begin
               --  white space is passed before the text again unless the text kept was the white space itself
               if Phrase and then not Is_Blanks_Capture (Rules, To_String (Els (I).Ctx)) then
                  Add (N, Make ("skip"));
               end if;
               Sym (Step, To_String (Els (I).Ctx));
               if HBNF_Grammar.Up_Level (To_String (Els (I).Ctx)) >= 0 then
                  Sym (Step, "up");   --  a rule above kept it
               end if;
               if Els (I).Path /= Null_Unbounded_String then
                  Sym (Step, "front");
                  Str (Step, To_String (Els (I).Path));
                  Sym (Step, (if Keyword_Literal (To_String (Els (I).Path)) then "word" else "bytes"));
               end if;
               if Els (I).Id = 2 then
                  Sym (Step, "nocase");
               end if;
               Add (N, Step);
            end;
         elsif Els (I).Kind = Block and then Els (I).Op in B_Not | B_And then
            Add (N, Look_Of (Rules, R, Els (I)));
         elsif Els (I).Kind = Block then
            Add (N, Make ((if Els (I).Op = B_Bol then "bol" else "eol")));
         else
         declare
            E      : constant Element_Access := Els (I);
            Blanks : constant Boolean := Is_Blanks_Element (R, E);
            Own    : constant Boolean :=
              Phrase and then E.Kind = Name and then not Core_Type (To_String (E.Name))
              --  a test or code of the author's after it asks where it began: nothing is taken back
              and then not (I < Last and then Els (I + 1).Kind = Block
                            and then Els (I + 1).Op in B_Where | B_Bind_Code | B_Val_Test | B_Num | B_Both)
              and then Skips_Itself (Rules, To_String (E.Name))
              --  where a `->` or `->>` follows, only a list takes its skip back, as the rewrite's own path has it
              and then (not Rewrites
                        or else ((for some Q of Rules => To_String (Q.Name) = To_String (E.Name) and then Q.Pattern (1).Max /= 1)
                                 and then not (I < Last and then Els (I + 1).Kind = Block
                                               and then Els (I + 1).Op in B_As | B_Test | B_Not_Test | B_Num | B_Val_Test | B_Both)));
            Step   : Node_Access;
         begin
            if Phrase and then (Own or else not Blanks) then
               Add (N, Make ("skip"));
            end if;
            if E.Kind = Literal then
               Step := Make ("lit");
               Str (Step, To_String (E.Lit));
               if E.No_Case then
                  Sym (Step, "nocase");
               end if;
               Sym (Step, Match_Of (To_String (E.Lit), Phrase));
            else
               Step := Reference_Step (Rules, To_String (R.Name), To_String (E.Name), To_String (E.Args));
               if Own then
                  Sym (Step, "skip-back-if-empty");
               end if;
            end if;
            Add (N, Step);
         end;
         end if;
      end loop;
      return N;
   end Steps;

   function Plain_Sequence (Rules : Rule_Vectors.Vector; Idx : Positive) return Node_Access is
      R      : constant Rule := Rules (Idx);
      --  a rule that is one group, once, reads as what the group holds
      Wrapped : constant Boolean :=
        Natural (R.Pattern.Length) = 1 and then R.Pattern (1).Kind = Group and then R.Pattern (1).Min = 1
        and then R.Pattern (1).Max = 1 and then (for all E of R.Pattern (1).Items => E.Kind /= Alt);
      Els : constant Element_Vectors.Vector := (if Wrapped then R.Pattern (1).Items else R.Pattern);
   begin
      if R.Jet_Code /= Null_Unbounded_String
        or else Els.Is_Empty
        or else Is_Char_Rule (Rules, To_String (R.Name))
        or else not (for all E of Els => Plain_Element (E))
        or else (Els (1).Kind = Block and then Els (1).Op in B_As | B_Test | B_Not_Test | B_Where | B_Bind_Code)
        or else (Natural (Els.Length) = 1 and then Els (1).Kind = Name)
      then
         return null;
      end if;
      return Steps (Rules, R, Els, 1, Natural (Els.Length));
   end Plain_Sequence;

   function Image_Of (T : Byte_Set) return String is
      Hex : constant String := "0123456789abcdef";
      function H (V : Natural) return String is (Hex (V / 16 + 1) & Hex (V mod 16 + 1));
      R : Unbounded_String;
      V : Natural := 0;
   begin
      while V <= 255 loop
         if T (V) then
            declare
               W : Natural := V;
            begin
               while W < 255 and then T (W + 1) loop
                  W := W + 1;
               end loop;
               Append (R, (if Length (R) = 0 then "" else " ") & H (V) & (if W > V then "-" & H (W) else ""));
               V := W;
            end;
         end if;
         V := V + 1;
      end loop;
      return To_String (R);
   end Image_Of;

   function Set_Of (Text : String) return Byte_Set is
      T : Byte_Set := [others => False];
      I : Natural := Text'First;
      function H (K : Natural) return Natural is
        (16 * Hex_Digit (Text (K)) + Hex_Digit (Text (K + 1)));
   begin
      while I + 1 <= Text'Last loop
         if Text (I) = ' ' then
            I := I + 1;
         else
            declare
               Lo : constant Natural := H (I);
               Hi : Natural := Lo;
            begin
               I := I + 2;
               if I + 2 <= Text'Last and then Text (I) = '-' then
                  Hi := H (I + 1);
                  I := I + 3;
               end if;
               T (Lo .. Hi) := [others => True];
            end;
         end if;
      end loop;
      return T;
   end Set_Of;

   function Both_Cases (T : Byte_Set) return Byte_Set is
      R : Byte_Set := T;
   begin
      for V in Character'Pos ('a') .. Character'Pos ('z') loop
         if T (V) or else T (V - 32) then
            R (V) := True;
            R (V - 32) := True;
         end if;
      end loop;
      return R;
   end Both_Cases;

   procedure Branch_Bytes
     (Rules : Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis;
      Els : Element_Vectors.Vector; B : HBNF_Lookahead.Bounds;
      Starts : out Byte_Set; Has_Starts : out Boolean; Guard : out Byte_Set; Has_Guard : out Boolean;
      Second : out Byte_Set; Has_Second : out Boolean)
   is
      Set         : HBNF_Lookahead.Cp_Set;
      Null_Branch : Boolean;
      --  a branch that reads what an earlier element kept can begin with anything
      Reads_Kept  : constant Boolean :=
        (for some K in B.First .. B.Last => Els (K).Kind = Block and then Els (K).Op in B_Same | B_Spaces);

      function Rule_Named (Nm : String) return Natural is
      begin
         for I in 1 .. Natural (Rules.Length) loop
            if To_String (Rules (I).Name) = Nm then
               return I;
            end if;
         end loop;
         return 0;
      end Rule_Named;

      procedure Add (T : in out Byte_Set; V : Natural) is
      begin
         if V <= 255 then
            T (V) := True;
            T := Both_Cases (T);
         end if;
      end Add;

      --  the bytes of a set of code points: ASCII as it is, any other code point as any byte of 128 and over
      procedure Of_Set (S : HBNF_Lookahead.Cp_Set; T : in out Byte_Set) is
      begin
         for R in 1 .. HBNF_Lookahead.Range_Count (S) loop
            for V in HBNF_Lookahead.Range_Lo (S, R) .. Natural'Min (127, HBNF_Lookahead.Range_Hi (S, R)) loop
               T (V) := True;
            end loop;
            if HBNF_Lookahead.Range_Hi (S, R) >= 128 then
               T (128 .. 255) := [others => True];
            end if;
         end loop;
      end Of_Set;

      --  The bytes that can follow the first byte of V (F .. L), when its first element is a literal or a rule that begins with one:
      --  `"<" qname`, `"<![CDATA["`.
      procedure After_First (V : Element_Vectors.Vector; F, L, Depth : Natural; T : out Byte_Set; Known : out Boolean) is
      begin
         T := [others => True];
         Known := False;
         if F > L or else Depth > 4 or else V (F).Min /= 1 or else V (F).Max /= 1 then
            return;
         end if;
         case V (F).Kind is
            when Literal =>
               declare
                  Lt : constant String := To_String (V (F).Lit);
               begin
                  if Lt'Length >= 2 then
                     T := [others => False];
                     Add (T, Character'Pos (Lt (Lt'First + 1)));
                     Known := True;
                  elsif Lt'Length = 1 and then F < L
                    and then V (F + 1).Kind in Name | Group | Literal
                    and then V (F + 1).Min >= 1
                    and then not HBNF_Lookahead.El_Nullable (Rules, La.Nullable, V (F + 1))
                  then
                     declare
                        S : constant HBNF_Lookahead.Cp_Set := HBNF_Lookahead.First_Of (La, Rules, V (F + 1));
                     begin
                        T := [others => False];
                        Known := not (HBNF_Lookahead.Has_Any (S) or else HBNF_Lookahead.Is_Empty (S));
                        if Known then
                           Of_Set (S, T);
                           T := Both_Cases (T);
                        end if;
                     end;
                  end if;
               end;
            when Name =>
               declare
                  J : constant Natural := Rule_Named (To_String (V (F).Name));
               begin
                  if J /= 0 and then Rules (J).Jet_Code = Null_Unbounded_String
                    and then not Rules (J).Pattern.Is_Empty
                    and then not (for some X of Rules (J).Pattern => X.Kind = Alt)
                  then
                     After_First (Rules (J).Pattern, 1, Natural (Rules (J).Pattern.Length), Depth + 1, T, Known);
                  end if;
               end;
            when others =>
               null;
         end case;
      end After_First;
   begin
      Starts := [others => False];
      Guard := [others => True];
      Second := [others => True];
      Has_Starts := False;
      Has_Guard := False;
      Has_Second := False;
      HBNF_Lookahead.Branch_First (La, Rules, Els, B, Set, Null_Branch);
      Has_Starts := not (Null_Branch or else HBNF_Lookahead.Has_Any (Set) or else Reads_Kept);
      if Has_Starts then
         Of_Set (Set, Starts);
      end if;
      if B.Last < B.First then
         return;
      end if;
      if Has_Starts and then not HBNF_Lookahead.Is_Empty (Set) then
         Guard := Both_Cases (Starts);
         Has_Guard := (for some V in Guard'Range => not Guard (V));
      end if;
      After_First (Els, B.First, B.Last, 0, Second, Has_Second);
      Has_Second := Has_Second and then (for some V in Second'Range => not Second (V));
   end Branch_Bytes;

   --  The unit U of the plan of rule R's alternatives, as an item of a `choose`.
   function Unit_Node
     (Rules : Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis; R : Rule; Els : Element_Vectors.Vector;
      Pl : HBNF_Lookahead.Plan; Bs : HBNF_Lookahead.Bounds_Vectors.Vector; U : Positive; Offset : Natural) return Node_Access
   is
      Nd : constant HBNF_Lookahead.Unit := Pl.Units (U);
   begin
      if Nd.Kind in HBNF_Lookahead.Run then
         declare
            N : constant Node_Access := Make ("shared");
         begin
            Add (N, Steps (Rules, R, Els, Nd.First, Nd.Last));
            for K of Nd.Kids loop
               Add (N, Unit_Node (Rules, La, R, Els, Pl, Bs, K, Offset));
            end loop;
            return N;
         end;
      end if;
      declare
         Br                              : constant Node_Access := Make ("branch");
         Starts, Guard, Second           : Byte_Set;
         Has_Starts, Has_Guard, Has_Then : Boolean;
      begin
         Num (Br, Offset + Nd.Br);
         --  the bytes are those of the whole alternative, shared steps and all
         Branch_Bytes (Rules, La, Els, Bs (Nd.Br), Starts, Has_Starts, Guard, Has_Guard, Second, Has_Then);
         if Has_Starts then
            Sym (Br, "starts");
            Str (Br, Image_Of (Starts));
         end if;
         if Has_Then then
            Sym (Br, "then");
            Str (Br, Image_Of (Second));
         end if;
         --  a guard: the branch is taken only if what follows can follow the choice
         if Bs (Nd.Br).Last < Natural (Els.Length) and then Els (Bs (Nd.Br).Last + 1).Kind = Alt
           and then Els (Bs (Nd.Br).Last + 1).Guard /= 0
         then
            Sym (Br, "follow");
            Num (Br, Els (Bs (Nd.Br).Last + 1).Guard);
         end if;
         Add (Br, Steps (Rules, R, Els, Nd.First, Nd.Last));
         return Br;
      end;
   end Unit_Node;

   function Flattened (Choice : Node_Access) return Node_Access is
      Flat : constant Node_Access := Make ("choose");

      procedure Walk (Item : Node_Access; Before : Node_Vectors.Vector) is
         All_Steps : Node_Vectors.Vector := Before;
      begin
         if Op (Item) = "shared" then
            All_Steps.Append (Item.Kids (1).Kids);
            for K in 2 .. Natural (Item.Kids.Length) loop
               Walk (Item.Kids (K), All_Steps);
            end loop;
         else
            declare
               Br  : constant Node_Access := Make ("branch");
               Seq : constant Node_Access := Make ("seq");
            begin
               Br.Atoms := Item.Atoms;
               All_Steps.Append (Item.Kids (1).Kids);
               Seq.Kids := All_Steps;
               Add (Br, Seq);
               Add (Flat, Br);
            end;
         end if;
      end Walk;
   begin
      for Item of Choice.Kids loop
         Walk (Item, Node_Vectors.Empty_Vector);
      end loop;
      return Flat;
   end Flattened;

   --  The alternatives Els of rule R as a `choose`, or null when a part is not a plain run.  Offset: how many alternatives of
   --  the rule are written before these.
   function Choice_Of
     (Rules : Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis; R : Rule; Els : Element_Vectors.Vector;
      Offset : Natural := 0) return Node_Access
   is
   begin
      if (for some E of Els => E.Kind /= Alt and then not Plain_Element (E)) then
         return null;
      end if;
      declare
         Bs : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (Els);
         Pl : constant HBNF_Lookahead.Plan := HBNF_Lookahead.Factor (Els);
         N  : constant Node_Access := Make ("choose");
      begin
         if (for some B of Bs => B.Last >= B.First and then Els (B.First).Kind = Block
               and then Els (B.First).Op in B_As | B_Test | B_Not_Test | B_Where | B_Bind_Code)
         then
            return null;
         end if;
         for U of Pl.Top loop
            Add (N, Unit_Node (Rules, La, R, Els, Pl, Bs, U, Offset));
         end loop;
         return N;
      end;
   end Choice_Of;

   function Plain_Choice (Rules : Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis; Idx : Positive) return Node_Access is
      R : constant Rule := Rules (Idx);
   begin
      if R.Jet_Code /= Null_Unbounded_String
        or else not (for some E of R.Pattern => E.Kind = Alt)
        or else HBNF_Shape.Is_Pure_Literal_Alt (R.Pattern)
        or else Is_Char_Rule (Rules, To_String (R.Name))
      then
         return null;
      end if;
      return Choice_Of (Rules, La, R, R.Pattern);
   end Plain_Choice;

   function Plain_List (Rules : Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis; Idx : Positive) return Node_Access is
      R : constant Rule := Rules (Idx);
   begin
      if R.Jet_Code /= Null_Unbounded_String
        or else Natural (R.Pattern.Length) /= 1
        or else (R.Pattern (1).Min = 1 and then R.Pattern (1).Max = 1)
        or else Is_Char_Rule (Rules, To_String (R.Name))
      then
         return null;
      end if;
      declare
         E    : constant Element_Access := R.Pattern (1);
         N    : constant Node_Access := Make ("list");
         Item : Node_Access;
      begin
         if E.Kind = Name and then not Is_Hidden (To_String (E.Name)) then
            declare
               Step : constant Node_Access :=
                 Reference_Step (Rules, To_String (R.Name), To_String (E.Name), To_String (E.Args), Kept => False);
            begin
               Item := Make ("seq");
               if R.Whitespace /= Null_Unbounded_String then
                  Add (Item, Make ("skip"));
               end if;
               Add (Item, Step);
            end;
         elsif E.Kind = Group and then R.Left_Bases > 0 then
            declare
               Base : constant Node_Access := Choice_Of (Rules, La, R, Base_Branches (R));
               Tail : constant Node_Access := Choice_Of (Rules, La, R, Tail_Branches (R), R.Left_Bases);
            begin
               if Base /= null and then Tail /= null then
                  Item := Make ("left-loop");
                  Add (Item, Base);
                  Add (Item, Tail);
               end if;
            end;
         elsif E.Kind = Group then
            Item := Choice_Of (Rules, La, R, E.Items);
         end if;
         if Item = null then
            return null;
         end if;
         Num (N, E.Min);
         if E.Max < 0 then
            Sym (N, "inf");
         else
            Num (N, E.Max);
         end if;
         if HBNF_Compilable.Repeated_Body_Nullable (Rules, E) then
            Sym (N, "empty-ok");
         end if;
         Add (N, Item);
         return N;
      end;
   end Plain_List;

   function Valued_Body
     (Rules : Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis; Idx : Positive; Parts : in out Element_Vectors.Vector)
      return Node_Access
   is
      use HBNF_Lookahead;
      R    : constant Rule := Rules (Idx);
      Seen : Element_Vectors.Vector;
      Top  : constant Node_Access := Make ("valued");

      procedure Locals (V : Element_Vectors.Vector) is
      begin
         for E of V loop
            if E.Kind = Group then
               Locals (E.Items);
            elsif E.Kind = Name and then not (for some S of Seen => S.Name = E.Name) then
               Seen.Append (E);
               declare
                  L : constant Node_Access := Make ("local");
               begin
                  Str (L, To_String (E.Name));
                  Add (Top, L);
               end;
            end if;
         end loop;
      end Locals;

      function Opaque (V : Element_Vectors.Vector; F, N : Positive) return Node_Access is
         X : constant Node_Access := Make ("element");
      begin
         Num (X, Natural (Parts.Length) + 1);
         Num (X, N);
         for K in F .. F + N - 1 loop
            Parts.Append (V (K));
         end loop;
         return X;
      end Opaque;

      procedure Ranges (X : Node_Access; Set : Cp_Set) is
      begin
         for Q in 1 .. Range_Count (Set) loop
            Num (X, Range_Lo (Set, Q));
            Num (X, Range_Hi (Set, Q));
         end loop;
      end Ranges;

      --  a set of ASCII characters, neither anything nor the end of the input
      function Plain_Set (Set : Cp_Set) return Boolean is
        (not Is_Empty (Set) and then not Has_Any (Set) and then not Has_Eoi (Set)
         and then Range_Hi (Set, Range_Count (Set)) <= 127);

      function Gen (V : Element_Vectors.Vector; F, L : Natural) return Node_Access;

      function One (E : Element_Access) return Node_Access is
         Once : constant Element_Access := new HBNF_Grammar.Element'(E.all);
         X    : Node_Access;
      begin
         Once.Min := 1;
         Once.Max := 1;
         case E.Kind is
            when Group =>
               return Gen (E.Items, 1, Natural (E.Items.Length));
            when Literal | Name =>
               if E.Kind = Literal then
                  X := Make ("lit");
                  Str (X, To_String (E.Lit));
                  if E.No_Case then
                     Sym (X, "nocase");
                  end if;
               else
                  X := Make ("name");
                  Str (X, To_String (E.Name));
                  Str (X, To_String (E.Args));
               end if;
               Add (X, Steps (Rules, R, Element_Vectors.To_Vector (Once, 1), 1, 1));
               return X;
            when Block =>
               if E.Op = B_Emit then
                  X := Make ("emit");
                  Str (X, To_String (E.Code));
                  return X;
               end if;
            when others =>
               null;
         end case;
         return Opaque (Element_Vectors.To_Vector (E, 1), 1, 1);
      end One;

      --  E as often as its bounds say.  (enter ...): the characters that say it is there, where the part leads with an emit,
      --  which must not run on a part that is not.
      function Elem (E : Element_Access) return Node_Access is
         X : constant Node_Access := Make ("repeat");
      begin
         if E.Min = 1 and then E.Max = 1 then
            return One (E);
         end if;
         Num (X, E.Min);
         if E.Max < 0 then
            Sym (X, "inf");
         else
            Num (X, Natural (E.Max));
         end if;
         if E.Kind in Name | Group and then HBNF_Compilable.Leads_With_Emit (Rules, Element_Vectors.To_Vector (E, 1)) then
            declare
               Req : constant Element_Access := new HBNF_Grammar.Element'(E.all);
               Set : constant Cp_Set := First_Of (La, Rules, E);
            begin
               Req.Min := 1;
               Req.Max := 1;
               if Plain_Set (Set) and then not El_Nullable (Rules, La.Nullable, Req) then
                  declare
                     En : constant Node_Access := Make ("enter");
                  begin
                     Ranges (En, Set);
                     Add (X, En);
                  end;
               end if;
            end;
         end if;
         Add (X, One (E));
         return X;
      end Elem;

      function Seq_Of (V : Element_Vectors.Vector; St, En : Natural) return Node_Access is
         N : constant Node_Access := Make ("seq");
         K : Natural := St;
      begin
         while K <= En loop
            if V (K).Kind = Block and then V (K).Op = B_Scope then
               --  what the rest of this sequence binds ends with it
               declare
                  Sc : constant Node_Access := Make ("scope");
               begin
                  Add (Sc, Seq_Of (V, K + 1, En));
                  Add (N, Sc);
               end;
               return N;
            elsif V (K).Kind = Block and then V (K).Op = B_Any_Order and then HBNF_Grammar.Pick_Kind (V (K)) /= 'S' then
               declare
                  Mark : constant Element_Access := V (K);
                  Pk   : constant Character := HBNF_Grammar.Pick_Kind (Mark);
                  A    : constant Node_Access := Make ("any-order");
               begin
                  Sym (A, (if Pk = 'C' then "choose" elsif Pk = 'P' then "permute" elsif Mark.Code /= Null_Unbounded_String
                           then "some" else "each"));
                  Num (A, HBNF_Grammar.Pick_Min (Mark));
                  Num (A, HBNF_Grammar.Pick_Max (Mark));
                  for J in 1 .. Mark.Id loop
                     declare
                        M : constant Node_Access := Make ("member");
                     begin
                        Sym (M, (if Ada.Strings.Unbounded.Element (Mark.Path, J) = '1' then "required" else "optional"));
                        Add (M, Elem (V (K + J)));
                        Add (A, M);
                     end;
                  end loop;
                  Add (N, A);
                  K := K + 1 + Mark.Id;
               end;
            elsif K < En and then V (K + 1).Kind = Block and then V (K + 1).Op in B_Test | B_Not_Test | B_As | B_Num | B_Val_Test | B_Both
            then
               Add (N, Opaque (V, K, 2));   --  the element and what is asked about it
               K := K + 2;
            else
               Add (N, Elem (V (K)));
               K := K + 1;
            end if;
         end loop;
         return N;
      end Seq_Of;

      function Gen (V : Element_Vectors.Vector; F, L : Natural) return Node_Access is
         Alts : Natural := 1;
      begin
         for K in F .. L loop
            if V (K).Kind = Alt then
               Alts := Alts + 1;
            end if;
         end loop;
         if Alts = 1 then
            return Seq_Of (V, F, L);
         end if;
         declare
            Bs   : constant Bounds_Vectors.Vector := Branches (V);
            Sets : array (1 .. Natural (Bs.Length)) of Cp_Set;

            --  the alternatives begin with different characters and none can be empty: the first one says which
            function Dispatchable return Boolean is
               Null_Branch : Boolean;
            begin
               if Natural (Bs.Length) /= Alts or else F /= 1 or else L /= Natural (V.Length) then
                  return False;
               end if;
               for K in Sets'Range loop
                  Branch_First (La, Rules, V, Bs (K), Sets (K), Null_Branch);
                  if Null_Branch or else not Plain_Set (Sets (K)) then
                     return False;
                  end if;
               end loop;
               return (for all K in Sets'Range => (for all J in K + 1 .. Sets'Last => Is_Empty (Meet (Sets (K), Sets (J)))));
            end Dispatchable;

            Dispatch : constant Boolean := Dispatchable;
            Pl       : constant Plan := Factor (V, F, L, Enable => not Dispatch);
            N        : constant Node_Access := Make ("alts");

            function Unit_Of (Un : Positive) return Node_Access is
               Nd : constant HBNF_Lookahead.Unit := Pl.Units (Un);
               X  : constant Node_Access := Make (if Nd.Kind in Leaf then "branch" else "shared");
            begin
               if Nd.Kind in Leaf and then Dispatch then
                  declare
                     On : constant Node_Access := Make ("on");
                  begin
                     Ranges (On, Sets (Nd.Br));
                     Add (X, On);
                  end;
               end if;
               Add (X, Seq_Of (V, Nd.First, Nd.Last));
               if Nd.Kind not in Leaf then
                  for Kid of Nd.Kids loop
                     Add (X, Unit_Of (Kid));
                  end loop;
               end if;
               return X;
            end Unit_Of;
         begin
            for U of Pl.Top loop
               Add (N, Unit_Of (U));
            end loop;
            return N;
         end;
      end Gen;
   begin
      if not HBNF_Grammar.Runs_Emits (R) then
         return null;
      end if;
      Locals (R.Pattern);
      Add (Top, Gen (R.Pattern, 1, Natural (R.Pattern.Length)));
      return Top;
   end Valued_Body;

   function Patterns (Rules : Rule_Vectors.Vector) return Node_Access is
      All_Rules : constant Node_Access := Make ("rules");
   begin
      for R of Rules loop
         declare
            N      : constant Node_Access := Make ("rule");
            Phrase : constant Boolean := R.Whitespace /= Null_Unbounded_String;
         begin
            Sym (N, To_String (R.Name));
            if Phrase then
               Sym (N, "phrase");
            end if;
            if R.Left_Bases > 0 then
               declare
                  Left : constant Node_Access := Make ("left");
               begin
                  Add (Left, Elements (Base_Branches (R), Phrase));
                  Add (Left, Elements (Tail_Branches (R), Phrase));
                  Add (N, Left);
               end;
            else
               Add (N, Elements (R.Pattern, Phrase));
            end if;
            Add (All_Rules, N);
         end;
      end loop;
      return All_Rules;
   end Patterns;

   function Dump (Rules : Rule_Vectors.Vector) return Node_Access is
      Prog : constant Node_Access := Make ("program");
      Nullable : constant HBNF_Lookahead.Flags := HBNF_Lookahead.Nullable_Set (Rules);
      La       : constant HBNF_Lookahead.Analysis := HBNF_Lookahead.Analyze (Rules);
   begin
      for Idx in 1 .. Natural (Rules.Length) loop
         declare
            R : constant Rule := Rules (Idx);
            N : constant Node_Access := Make ("rule");
            Choice_Of_Literals : constant Node_Access := Literal_Choice (Rules, Idx);
            Alias              : constant Node_Access := Alias_Of (Rules, Idx);
            Scanned            : constant Node_Access := Scanner (Rules, Idx, Nullable (Idx));
            Sequence           : constant Node_Access := Plain_Sequence (Rules, Idx);
            Choice             : constant Node_Access := Plain_Choice (Rules, La, Idx);
            Repetition         : constant Node_Access := Plain_List (Rules, La, Idx);
         begin
            Sym (N, To_String (R.Name));
            if R.Whitespace /= Null_Unbounded_String then
               Sym (N, "phrase");
               Sym (N, To_String (R.Whitespace));
            end if;
            if R.Left_Bases /= 0 then
               Sym (N, "left-bases");
               Num (N, R.Left_Bases);
            end if;
            if HBNF_Grammar.Runs_Emits (R) then
               declare
                  Parts : Element_Vectors.Vector;
               begin
                  Add (N, Valued_Body (Rules, La, Idx, Parts));
               end;
            elsif Scanned /= null then
               Add (N, Scanned);
            elsif Choice_Of_Literals /= null then
               Add (N, Choice_Of_Literals);
            elsif Alias /= null then
               Add (N, Alias);
            elsif Sequence /= null then
               Add (N, Sequence);
            elsif Choice /= null then
               Add (N, Choice);
            elsif Repetition /= null then
               Add (N, Repetition);
            else
               Add (N, Elements (R.Pattern, R.Whitespace /= Null_Unbounded_String));
            end if;
            if R.Action_Code /= Null_Unbounded_String then
               declare
                  A : constant Node_Access := Make ("action");
               begin
                  Str (A, To_String (R.Action_Code));
                  Add (N, A);
               end;
            end if;
            Add (Prog, N);
         end;
      end loop;
      for Idx in 1 .. Natural (Rules.Length) loop
         declare
            Enum : constant Node_Access := Enum_Type (Rules, Idx);
            Scalar : constant Node_Access := (if Enum /= null then null else Scalar_Type (Rules, Idx));
            Body_Of : constant Node_Access :=
              (if Enum /= null then Enum elsif Scalar /= null then Scalar
               elsif Struct_Type (Rules, Idx) /= null then Struct_Type (Rules, Idx)
               elsif List_Type (Rules, Idx) /= null then List_Type (Rules, Idx) else Union_Type (Rules, Idx));
         begin
            if Body_Of /= null then
               declare
                  T : constant Node_Access := Make ("type");
               begin
                  Sym (T, To_String (Rules (Idx).Name));
                  Add (T, Body_Of);
                  Add (Prog, T);
               end;
            end if;
         end;
      end loop;
      declare
         Opts : constant Node_Access := Options_Node (if Cache_On then Installed else Chosen);
      begin
         if Opts /= null then
            Add (Prog, Opts);
         end if;
      end;
      return Prog;
   end Dump;

end HBNF_IR;
