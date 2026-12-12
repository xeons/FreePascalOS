// for await closes its iterator when the body throws, breaks or returns.
var log = [];
function iterable(name) {
  return { [Symbol.asyncIterator]() { return {
    next() { return Promise.resolve({ value: 1, done: false }); },
    return() { log.push(name + " return"); return Promise.resolve({ done: true }); } }; } };
}
(async function () {
  try {
    for await (const x of iterable("throw")) throw new Error("body");
  } catch (e) {
    log.push("caught " + e.message);
  }
  for await (const x of iterable("break")) break;
  await (async function () { for await (const x of iterable("return")) return; })();
  console.log(log.join(", "));
})();
/* expected
throw return, caught body, break return, return return
*/
