pragma Ada_2022;

with Interfaces.C;
with Interfaces.C.Strings;
with System;

package body HBNF_Layout is

   use HBNF_IR;
   use type Interfaces.C.int;

   --  The tree being made: the nodes that are open, innermost last, and the root.
   Open : Node_Vectors.Vector;
   Root : Node_Access;

   procedure Enter (Op : System.Address; N : Interfaces.C.size_t) with Convention => C;
   procedure Atom_In (S : System.Address; N : Interfaces.C.size_t; Quoted : Interfaces.C.int) with Convention => C;
   procedure Leave with Convention => C;

   function Text_At (A : System.Address; N : Interfaces.C.size_t) return String is
      S : String (1 .. Natural (N)) with Address => A, Import;
   begin
      return S;
   end Text_At;

   procedure Enter (Op : System.Address; N : Interfaces.C.size_t) is
      Node : constant Node_Access := Make (Text_At (Op, N));
   begin
      if Open.Is_Empty then
         Root := Node;
      else
         Add (Open.Last_Element, Node);
      end if;
      Open.Append (Node);
   end Enter;

   procedure Atom_In (S : System.Address; N : Interfaces.C.size_t; Quoted : Interfaces.C.int) is
   begin
      if Quoted /= 0 then
         Str (Open.Last_Element, Text_At (S, N));
      else
         Sym (Open.Last_Element, Text_At (S, N));
      end if;
   end Atom_In;

   procedure Leave is
   begin
      Open.Delete_Last;
   end Leave;

   function Run
     (Name : Interfaces.C.Strings.chars_ptr; Text : System.Address; Len : Interfaces.C.size_t;
      Enter_Fn : System.Address; Atom_Fn : System.Address; Leave_Fn : System.Address;
      Err : System.Address; Err_Len : Interfaces.C.size_t) return Interfaces.C.int
   with Import, Convention => C, External_Name => "hbnf_layout_run";

   function Exists (Name : String) return Boolean is
      function Has (Name : Interfaces.C.Strings.chars_ptr) return Interfaces.C.int
      with Import, Convention => C, External_Name => "hbnf_layout_has";
      C_Name : Interfaces.C.Strings.chars_ptr := Interfaces.C.Strings.New_String (Name);
      Found  : constant Boolean := Has (C_Name) /= 0;
   begin
      Interfaces.C.Strings.Free (C_Name);
      return Found;
   end Exists;

   function Apply (Name : String; Program : Node_Access) return Node_Access is
      Text : constant String := Image (Program);
      Err  : aliased String (1 .. 1024) := [others => ASCII.NUL];
      C_Name : Interfaces.C.Strings.chars_ptr := Interfaces.C.Strings.New_String (Name);
      Rc : Interfaces.C.int;
   begin
      Open.Clear;
      Root := null;
      Rc := Run (C_Name, Text'Address, Interfaces.C.size_t (Text'Length),
                 Enter'Address, Atom_In'Address, Leave'Address, Err'Address, Interfaces.C.size_t (Err'Length));
      Interfaces.C.Strings.Free (C_Name);
      if Rc /= 0 then
         declare
            Stop : Natural := Err'First;
         begin
            while Stop <= Err'Last and then Err (Stop) /= ASCII.NUL and then Err (Stop) /= ASCII.LF loop
               Stop := Stop + 1;
            end loop;
            raise Program_Error with "layout `" & Name & "` refused the IR: " & Err (Err'First .. Stop - 1);
         end;
      end if;
      return Root;
   end Apply;

end HBNF_Layout;
