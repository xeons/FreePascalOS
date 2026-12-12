// Property caches that see a property nowhere on the chain, getters on
// the prototype, length of objects that are not arrays and methods of
// primitive strings: each must notice the chain changing.

function readX(o) { return o.x; }
function Point() {}
var p = new Point();
var seen = [];
for (var i = 0; i < 5; i++) seen.push(readX(p));
Point.prototype.x = 'proto';
seen.push(readX(p));
Object.prototype.x = 'object';
seen.push(readX({}));
delete Point.prototype.x;
seen.push(readX(p));
delete Object.prototype.x;
seen.push(readX(p));
p.x = 'own';
seen.push(readX(p));
console.log(seen.map(String).join(' '));

// The chain itself changes.
var q = Object.create({});
var before = [];
for (var i = 0; i < 4; i++) before.push(readX(q));
Object.setPrototypeOf(Object.getPrototypeOf(q), { x: 'swapped' });
before.push(readX(q));
console.log(before.map(String).join(' '));

// A prototype without Object.prototype at its end.
var bare = Object.create(Object.create(null));
var bareSeen = [];
for (var i = 0; i < 3; i++) bareSeen.push(readX(bare));
Object.getPrototypeOf(bare).x = 'late';
bareSeen.push(readX(bare));
console.log(bareSeen.map(String).join(' '));

// Getters on the direct prototype.
class Box {
  constructor(v) { this.v = v; }
  get doubled() { return this.v * 2; }
}
function readDoubled(b) { return b.doubled; }
var got = [];
for (var i = 1; i <= 3; i++) got.push(readDoubled(new Box(i)));
Object.defineProperty(Box.prototype, 'doubled', { get: function () { return -this.v; }, configurable: true });
got.push(readDoubled(new Box(4)));
Object.defineProperty(Box.prototype, 'doubled', { value: 'data', configurable: true, writable: true });
got.push(readDoubled(new Box(5)));
console.log(got.map(String).join(' '));

// length of all sorts at one site.
function lengthOf(o) { return o.length; }
var lengths = [];
var things = [function (a, b) {}, { length: 7 }, [1, 2, 3], 'four', Object.create([1, 2]),
  new Uint8Array(5), (function () { return arguments; })(1, 2, 3, 4, 5, 6), {}, Object.create({ length: 9 })];
for (var round = 0; round < 3; round++)
  for (var i = 0; i < things.length; i++) lengths.push(lengthOf(things[i]));
console.log(lengths.slice(0, things.length).map(String).join(' '));
console.log(lengths.slice(things.length * 2).map(String).join(' '));
var arrayLike = Object.create([1, 2]);
var growing = [];
for (var i = 0; i < 3; i++) growing.push(lengthOf(arrayLike));
Object.getPrototypeOf(arrayLike).push(3);
growing.push(lengthOf(arrayLike));
var counted = { get length() { return 11; } };
growing.push(lengthOf(counted), lengthOf(counted));
console.log(growing.map(String).join(' '));

// Methods of primitive strings.
function upper(s) { return s.toUpperCase(); }
function custom(s) { return s.custom; }
var strings = [];
for (var i = 0; i < 3; i++) strings.push(upper('ab' + i), custom('x'));
String.prototype.custom = 'added';
var saved = String.prototype.toUpperCase;
String.prototype.toUpperCase = function () { return 'patched ' + this; };
strings.push(upper('cd'), custom('y'));
String.prototype.toUpperCase = saved;
delete String.prototype.custom;
strings.push(upper('ef'), custom('z'), upper.call(null, String.prototype) === '');
console.log(strings.map(String).join(' '));
/* expected
undefined undefined undefined undefined undefined proto object object undefined own
undefined undefined undefined undefined swapped
undefined undefined undefined late
2 4 6 -4 data
2 7 3 4 2 5 6 undefined 9
2 7 3 4 2 5 6 undefined 9
2 2 2 3 11 11
AB0 undefined AB1 undefined AB2 undefined patched cd added EF undefined true
*/
