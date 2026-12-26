pragma Ada_2022;

with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Interfaces.C;         use Interfaces.C;
with Interfaces.C.Strings; use Interfaces.C.Strings;
with System;

package body HBNF_Lang is

   use HBNF_IR;
   use Ada.Strings.Unbounded;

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

   function C_Has (Name : char_array) return int with Import, Convention => C, External_Name => "hbnf_lang_has";
   function C_Run
     (Name : char_array; Text : System.Address; Len : size_t; Out_Text : access chars_ptr; Err : System.Address; Errlen : size_t)
      return int with Import, Convention => C, External_Name => "hbnf_lang_run";

   --  What the pass Name yields for Text.  The text is not copied to the stack: it is as long as the program's types.
   function Pass (Name : String; Text : Unbounded_String) return Unbounded_String is
      type Buffer_Access is access String;
      procedure Free is new Ada.Unchecked_Deallocation (String, Buffer_Access);
      Buffer : Buffer_Access := new String (1 .. Length (Text));
      Result : aliased chars_ptr := Null_Ptr;
      Err    : aliased char_array (1 .. 512) := [others => nul];
      Failed : int;
   begin
      for I in Buffer'Range loop
         Buffer (I) := Element (Text, I);
      end loop;
      Failed := C_Run (To_C (Name), Buffer.all'Address, size_t (Buffer'Length), Result'Access, Err'Address, Err'Length);
      Free (Buffer);
      if Failed /= 0 then
         raise Program_Error with "language pass " & Name & ": " & To_Ada (Err);
      end if;
      return Output : constant Unbounded_String := To_Unbounded_String (Value (Result)) do
         Free (Result);
      end return;
   end Pass;

   procedure Run (Name : String; Rules : HBNF_Grammar.Rule_Vectors.Vector; Program : Node_Access) is
   begin
      Texts.Clear;
      if C_Has (To_C (Name & "/ir")) = 0 then
         return;
      end if;
      declare
         Given   : constant Unbounded_String := To_Unbounded_String (Image (With_Names (Rules, Program)));
         --  a language may have a pass ahead of `ir`, which sets out what that one reads
         Ready   : constant Unbounded_String :=
           (if C_Has (To_C (Name & "/nodes")) /= 0 then Pass (Name & "/nodes", Given) else Given);
         Printed : constant Unbounded_String := Pass (Name & "/print", Pass (Name & "/ir", Ready));
         From    : Positive := 1;
      begin
         --  001, the type's name, 002, its source, 003; what stands between is the IR the passes left as it was
         loop
            declare
               Start : constant Natural := Index (Printed, [1 => ASCII.SOH], From);
            begin
               exit when Start = 0;
               declare
                  Mid  : constant Natural := Index (Printed, [1 => ASCII.STX], Start);
                  Stop : constant Natural := Index (Printed, [1 => ASCII.ETX], Mid);
               begin
                  Texts.Insert (Slice (Printed, Start + 1, Mid - 1), Slice (Printed, Mid + 1, Stop - 1));
                  From := Stop;
               end;
            end;
         end loop;
      end;
   end Run;

   function Has (Type_Name : String) return Boolean is (Texts.Contains (Type_Name));

   function Text (Type_Name : String) return String is (Texts.Element (Type_Name));

end HBNF_Lang;
