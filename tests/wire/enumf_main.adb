--  An enum-typed bit field: the nibble is read as the enum of the text rule it names; a value the enum has no word for is refused.
with Ada.Text_IO; use Ada.Text_IO;
with Ada.Exceptions;
with Enumf;
with Enumf.Parser; use Enumf.Parser;

procedure Enumf_Main is
   use Enumf;

   function Img (N : Long_Long_Integer) return String is
      S : constant String := Long_Long_Integer'Image (N);
   begin
      return (if S (S'First) = ' ' then S (S'First + 1 .. S'Last) else S);
   end Img;

   LF : constant Character := Character'Val (10);

   procedure Show (What : String; Text : String) is
      Out_R : Msg_Type;
   begin
      Out_R := Parse_Text (Text);
      Put_Line (What & ": sub=" & Img (Long_Long_Integer (Op_code_Type'Enum_Rep (Out_R.Instr.Sub)))
                & " reg=" & Img (Long_Long_Integer (Out_R.Instr.Reg))
                & (if Out_R.Instr.Sub = Op_code_LDU then " (LDU)" else ""));
   exception
      when E : Parse_Error =>
         Put_Line (What & ": error" & LF & Ada.Exceptions.Exception_Message (E));
   end Show;

begin
   Show ("add", "I:" & Character'Val (16#03#) & ";");
   Show ("sub", "I:" & Character'Val (16#1F#) & ";");
   Show ("ldu", "I:" & Character'Val (16#45#) & ";");
   Show ("two", "I:" & Character'Val (16#23#) & ";");
   Show ("five", "I:" & Character'Val (16#50#) & ";");
end Enumf_Main;
