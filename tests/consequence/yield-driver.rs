// yield-driver.rs: appended to the Rust parser of a `->` grammar (root `doc`): prints what the root yields.
fn main() {
    let a: Vec<String> = std::env::args().collect();
    if a.len() < 2 { std::process::exit(2); }
    match parse_text(&a[1]) { Ok(v) => print!("{}", v.str), Err(_) => print!("error") }
}
