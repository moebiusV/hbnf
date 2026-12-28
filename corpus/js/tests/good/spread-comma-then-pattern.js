// a spread followed by a comma is legal in a literal; a later argument that is a pattern does not change that (V8 refuses it)
f([...a,], [] = 0);
f({...v, b() {}}, {} = 0);
