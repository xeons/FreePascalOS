// Streams: ByteLengthQueuingStrategy, CountQueuingStrategy and a
// ReadableStream measuring its queue with a strategy's size.
var bytes = new ByteLengthQueuingStrategy({ highWaterMark: 16 });
var count = new CountQueuingStrategy({ highWaterMark: 2 });
check("the strategies keep their high water marks", bytes.highWaterMark === 16 && count.highWaterMark === 2 &&
  Object.prototype.toString.call(bytes) === "[object ByteLengthQueuingStrategy]");
check("size measures a chunk", bytes.size(new Uint8Array(5)) === 5 && count.size("x") === 1 &&
  bytes.size === new ByteLengthQueuingStrategy({ highWaterMark: 1 }).size && bytes.size.length === 1 &&
  bytes.size.name === "size");
check("highWaterMark is required", (function () {
  try { new CountQueuingStrategy({}); return false; } catch (e) { return e instanceof TypeError; }
})());
var controller = null;
var readable = new ReadableStream({ start: function (c) { controller = c; } }, bytes);
controller.enqueue(new Uint8Array(10));
check("desiredSize counts the bytes queued", controller.desiredSize === 6);
controller.enqueue(new Uint8Array(10));
check("and may go below zero", controller.desiredSize === -4);
var readSize = null;
readable.getReader().read().then(function (result) { readSize = result.value.length; });
check("a negative high water mark is refused", (function () {
  try { new ReadableStream({}, { highWaterMark: -1 }); return false; } catch (e) { return e instanceof RangeError; }
})());
var badController = null;
new ReadableStream({ start: function (c) { badController = c; } }, { size: function () { return -1; } });
check("a negative chunk size errors the stream", (function () {
  try { badController.enqueue(1); return false; } catch (e) { return e instanceof RangeError && badController.desiredSize === null; }
})());
function after() {
  check("reading takes a chunk's size off the queue", readSize === 10 && controller.desiredSize === 6);
}
