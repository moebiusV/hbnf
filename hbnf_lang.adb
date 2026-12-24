pragma Ada_2022;

with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;
with HBNF_Layout;

package body HBNF_Lang is

   use HBNF_IR;

   package Text_Maps is new Ada.Containers.Indefinite_Hashed_Maps (String, String, Ada.Strings.Hash, "=");

   Texts : Text_Maps.Map;

   --  The program as a language reads it: the table of spelled names, then the types.
   function With_Names (Rules : HBNF_Grammar.Rule_Vectors.Vector; Program : Node_Access) return Node_Access is
      Result : constant Node_Access := Make (Op (Program));
      Names  : constant Node_Access := Make ("names");
   begin
      for R of Rules loop
         declare
            N    : constant Node_Access := Make ("name");
            Rule : constant String := Ada.Strings.Unbounded.To_String (R.Name);
         begin
            Str (N, Rule);
            Str (N, HBNF_Grammar.Prefixed (Rule));
            Add (Names, N);
         end;
      end loop;
      Add (Result, Names);
      for K of Program.Kids loop
         Add (Result, K);
      end loop;
      return Result;
   end With_Names;

   --  The strings of a text node and of the nodes in it, in order.
   function Joined (N : Node_Access; First : Positive) return String is
      use Ada.Strings.Unbounded;
      Out_Text : Unbounded_String;
   begin
      for I in First .. Natural (N.Atoms.Length) loop
         Append (Out_Text, N.Atoms (I).Text);
      end loop;
      for K of N.Kids loop
         Append (Out_Text, Joined (K, 1));
      end loop;
      return To_String (Out_Text);
   end Joined;

   procedure Run (Name : String; Rules : HBNF_Grammar.Rule_Vectors.Vector; Program : Node_Access) is
   begin
      Texts.Clear;
      if not HBNF_Layout.Exists (Name & "/ir") then
         return;
      end if;
      declare
         Shaped  : constant Node_Access := HBNF_Layout.Apply (Name & "/ir", With_Names (Rules, Program));
         Printed : constant Node_Access := HBNF_Layout.Apply (Name & "/print", Shaped);
      begin
         for N of Printed.Kids loop
            if Op (N) = "text" then
               Texts.Insert (HBNF_IR.Text (N, 1), Joined (N, 2));
            end if;
         end loop;
      end;
   end Run;

   function Has (Type_Name : String) return Boolean is (Texts.Contains (Type_Name));

   function Text (Type_Name : String) return String is (Texts.Element (Type_Name));

end HBNF_Lang;
