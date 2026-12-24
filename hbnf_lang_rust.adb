pragma Ada_2022;

with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

package body HBNF_Lang_Rust is

   use Ada.Strings.Unbounded;
   use HBNF_IR;

   function Enum_Item
     (Name : String; Field_Target : Boolean; Variants : Variant_Vectors.Vector) return Node_Access
   is
      N : constant Node_Access := Make ("rust-enum");
      D : constant Node_Access := Make ("derive");
   begin
      Sym (N, Name);
      if Field_Target then
         --  a record of bits holds it, and that derives Debug, Clone and PartialEq
         Sym (D, "Debug");
         Sym (D, "Clone");
         Sym (D, "Copy");
         Sym (D, "PartialEq");
      end if;
      Sym (D, "Default");
      Add (N, D);
      for V of Variants loop
         declare
            X : constant Node_Access := Make ("variant");
         begin
            Sym (X, To_String (V.Ident));
            if V.Value /= Integer'First then
               Sym (X, "value");
               Num (X, V.Value);
            end if;
            Add (N, X);
         end;
      end loop;
      return N;
   end Enum_Item;

   function Struct_Item (Name : String; Fields : Field_Vectors.Vector) return Node_Access is
      N : constant Node_Access := Make ("rust-struct");
   begin
      Sym (N, Name);
      for F of Fields loop
         declare
            X : constant Node_Access := Make ("field");
         begin
            Sym (X, To_String (F.Name));
            Sym (X, To_String (F.Rust_Type));
            Add (N, X);
         end;
      end loop;
      return N;
   end Struct_Item;

   function Alias_Item (Name, Target : String) return Node_Access is
      N : constant Node_Access := Make ("rust-alias");
   begin
      Sym (N, Name);
      Sym (N, Target);
      return N;
   end Alias_Item;

   function Enum_Numbers (Name : String; Arms : Variant_Vectors.Vector) return Node_Access is
      N : constant Node_Access := Make ("rust-enum-numbers");
   begin
      Sym (N, Name);
      for A of Arms loop
         declare
            X : constant Node_Access := Make ("arm");
         begin
            Num (X, A.Value);
            Sym (X, To_String (A.Ident));
            Add (N, X);
         end;
      end loop;
      return N;
   end Enum_Numbers;

   function Img (X : Integer) return String is
     (Ada.Strings.Fixed.Trim (Integer'Image (X), Ada.Strings.Both));

   LF : constant Character := Character'Val (10);

   function Print_Enum (N : Node_Access) return String is
      Buf : Unbounded_String;
      Derives : Unbounded_String;
      Has_Default : Boolean := False;
      First : Boolean := True;
   begin
      for K of N.Kids loop
         if Op (K) = "derive" then
            for I in 1 .. Natural (K.Atoms.Length) loop
               if Length (Derives) > 0 then
                  Append (Derives, ", ");
               end if;
               Append (Derives, Text (K, I));
               if Text (K, I) = "Default" then
                  Has_Default := True;
               end if;
            end loop;
         end if;
      end loop;
      Append (Buf, "#[derive(" & To_String (Derives) & ")]" & LF & "pub enum " & Text (N, 1) & " {" & LF);
      for K of N.Kids loop
         if Op (K) = "variant" then
            if First and then Has_Default then
               Append (Buf, "    #[default]" & LF);
            end if;
            First := False;
            Append (Buf, "    " & Text (K, 1));
            if Natural (K.Atoms.Length) >= 3 then
               Append (Buf, " =" & Integer'Image (Integer'Value (Text (K, 3))));
            end if;
            Append (Buf, "," & LF);
         end if;
      end loop;
      Append (Buf, "}");
      return To_String (Buf);
   end Print_Enum;

   function Print_Numbers (N : Node_Access) return String is
      Name : constant String := Text (N, 1);
      From_Arms, To_Arms : Unbounded_String;
   begin
      for A of N.Kids loop
         From_Arms := From_Arms & "            " & Text (A, 1) & " => Some(" & Name & "::" & Text (A, 2) & ")," & LF;
         To_Arms := To_Arms & "            " & Name & "::" & Text (A, 2) & " => " & Text (A, 1) & "," & LF;
      end loop;
      return LF & "#[allow(dead_code)]" & LF & "impl " & Name & " {" & LF
        & "    pub fn from_u64(v: u64) -> Option<" & Name & "> {" & LF
        & "        match v {" & LF & To_String (From_Arms)
        & "            _ => None," & LF & "        }" & LF & "    }" & LF
        & "    pub fn to_u64(&self) -> u64 {" & LF
        & "        match self {" & LF & To_String (To_Arms) & "        }" & LF & "    }" & LF
        & "}" & LF;
   end Print_Numbers;

   function Print (N : Node_Access) return String is
   begin
      if Op (N) = "rust-enum" then
         return Print_Enum (N);
      elsif Op (N) = "rust-struct" then
         declare
            Buf : Unbounded_String := To_Unbounded_String ("#[derive(Default)]" & LF & "pub struct " & Text (N, 1) & " {" & LF);
         begin
            for F of N.Kids loop
               Append (Buf, "    pub " & Text (F, 1) & ": " & Text (F, 2) & "," & LF);
            end loop;
            Append (Buf, "}");
            return To_String (Buf);
         end;
      elsif Op (N) = "rust-alias" then
         return "pub type " & Text (N, 1) & " = " & Text (N, 2) & ";";
      elsif Op (N) = "rust-enum-numbers" then
         return Print_Numbers (N);
      end if;
      raise Program_Error with "HBNF_Lang_Rust.Print: no printer for " & Op (N);
   end Print;

end HBNF_Lang_Rust;
