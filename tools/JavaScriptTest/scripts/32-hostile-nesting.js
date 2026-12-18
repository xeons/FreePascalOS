// Nesting far past anything real (a hostile page's) is an error, not a
// stack overflow; real depths still work.
function attempt(f) { try { return String(f()); } catch (e) { return e.constructor.name; } }
let deep = [];
for (let i = 0; i < 100000; i++) deep = [deep];
console.log(attempt(() => JSON.stringify(deep).length));
let object = {};
for (let i = 0; i < 100000; i++) object = { o: object };
console.log(attempt(() => JSON.stringify(object).length));
let shallow = [];
for (let i = 0; i < 100; i++) shallow = [shallow];
console.log(JSON.stringify(shallow).length);
console.log(attempt(() => new RegExp("(".repeat(100000) + "a" + ")".repeat(100000))));
console.log(attempt(() => new RegExp("(?:".repeat(100000) + "a" + ")".repeat(100000))));
console.log(new RegExp("(".repeat(50) + "a" + ")".repeat(50)).test("a"));
/* expected
RangeError
RangeError
202
SyntaxError
SyntaxError
true
*/
