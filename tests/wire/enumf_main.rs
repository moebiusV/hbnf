// An enum-typed bit field: the nibble is read as the enum of the text rule it names; a value the enum has no word for is refused.
#[allow(dead_code)]
mod enumf;
use enumf::*;

fn show(what: &str, text: &[u8]) {
    match parse_text(text) {
        Ok(out) => println!("{}: sub={} reg={}{}", what, out.instr.sub.to_u64(), out.instr.reg,
            if out.instr.sub.to_u64() == 4 { " (LDU)" } else { "" }),
        Err(e) => println!("{}: error\n{}", what, e.msg),
    }
}

fn main() {
    show("add", b"I:\x03;");
    show("sub", b"I:\x1f;");
    show("ldu", b"I:\x45;");
    show("two", b"I:\x23;");
    show("five", b"I:\x50;");
}
