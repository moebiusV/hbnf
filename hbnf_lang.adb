pragma Ada_2022;

with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Strings.Hash;
with HBNF_Layout;

package body HBNF_Lang is

   use HBNF_IR;

   package Text_Maps is new Ada.Containers.Indefinite_Hashed_Maps (String, String, Ada.Strings.Hash, "=");

   Texts : Text_Maps.Map;

   procedure Run (Name : String; Program : Node_Access) is
   begin
      Texts.Clear;
      if not HBNF_Layout.Exists (Name & "/ir") then
         return;
      end if;
      declare
         Shaped  : constant Node_Access := HBNF_Layout.Apply (Name & "/ir", Program);
         Printed : constant Node_Access := HBNF_Layout.Apply (Name & "/print", Shaped);
      begin
         for N of Printed.Kids loop
            if Op (N) = "text" then
               Texts.Insert (HBNF_IR.Text (N, 1), HBNF_IR.Text (N, 2));
            end if;
         end loop;
      end;
   end Run;

   function Has (Type_Name : String) return Boolean is (Texts.Contains (Type_Name));

   function Text (Type_Name : String) return String is (Texts.Element (Type_Name));

end HBNF_Lang;
