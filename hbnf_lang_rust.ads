pragma Ada_2022;

--  Copyright (c) 2026 David Walther
--
--  Permission to use, copy, modify, and/or distribute this software for any
--  purpose with or without fee is hereby granted, provided that the above
--  copyright notice and this permission notice appear in all copies.

with Ada.Containers.Vectors;
with HBNF_IR;

--  HBNF_Lang_Rust: the Rust half of a backend as ROADMAP 3.3 has it (the author, 2026-12-23): the backend turns the neutral IR into IR shaped
--  for Rust (names spelled as Rust spells them, derives chosen, the order of the items fixed), and the text it writes is that IR printed in
--  Rust.  Nothing else decides the output.  The nodes of the Rust-shaped IR are not the neutral IR's and are not in `--backend=ir`:
--
--    (rust-enum NAME (derive WORD...) (variant IDENT [value N])...)        an enum; the first variant is `#[default]` when Default is derived
--    (rust-enum-numbers NAME (arm N IDENT)...)                              `from_u64` and `to_u64` for an enum that a bit field is typed by
--
--    (rust-alias NAME TYPE)                                                 `pub type NAME = TYPE;`
--    (rust-struct NAME (field NAME TYPE)...)                                a `Default` struct of public fields
--
--  Step one of the port: the enum.  The printer is Ada here; it can become a grammar's writer later without the transforms changing.
package HBNF_Lang_Rust is

   --  The item of an enum: Name, its derives, and the variants as (identifier, value) with a value of Integer'First for none.
   type Variant is record
      Ident : HBNF_IR.U;
      Value : Integer := Integer'First;
   end record;
   package Variant_Vectors is new Ada.Containers.Vectors (Positive, Variant);

   function Enum_Item
     (Name : String; Field_Target : Boolean; Variants : Variant_Vectors.Vector) return HBNF_IR.Node_Access;

   type Field is record
      Name      : HBNF_IR.U;
      Rust_Type : HBNF_IR.U;
   end record;
   package Field_Vectors is new Ada.Containers.Vectors (Positive, Field);

   function Struct_Item (Name : String; Fields : Field_Vectors.Vector) return HBNF_IR.Node_Access;

   function Alias_Item (Name, Target : String) return HBNF_IR.Node_Access;

   --  `from_u64` and `to_u64`, from the values in the order the variants were declared; Arms.Value is the number.
   function Enum_Numbers (Name : String; Arms : Variant_Vectors.Vector) return HBNF_IR.Node_Access;

   --  The Rust text of a node of the Rust-shaped IR.
   function Print (N : HBNF_IR.Node_Access) return String;

end HBNF_Lang_Rust;
