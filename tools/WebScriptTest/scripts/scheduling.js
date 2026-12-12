// Prioritized Task Scheduling: scheduler.postTask, scheduler.yield,
// TaskController, TaskSignal and TaskPriorityChangeEvent.
check("the interfaces", typeof Scheduler === "function" && scheduler instanceof Scheduler &&
  new TaskController().signal instanceof TaskSignal && TaskSignal.prototype instanceof AbortSignal &&
  TaskController.prototype instanceof AbortController && typeof TaskPriorityChangeEvent === "function");
check("Scheduler cannot be constructed", (function () {
  try { new Scheduler(); return false; } catch (e) { return e instanceof TypeError; }
})());

var order = [];
function post(id, priority) {
  return scheduler.postTask(function () { order.push(id); return id; }, { priority: priority });
}
var results = [];
post("B1", "background");
post("V1", "user-visible");
post("U1", "user-blocking").then(function (value) { results.push(value); });
post("B2", "background");
post("U2", "user-blocking");
scheduler.postTask(function () { order.push("default"); });

var thrown = null;
scheduler.postTask(function () { throw new RangeError("x"); }).catch(function (e) { thrown = e; });

var controller = new TaskController({ priority: "background" });
var moved = [];
var changeEvents = [];
controller.signal.onprioritychange = function (event) {
  changeEvents.push(event.previousPriority + ">" + controller.signal.priority);
};
scheduler.postTask(function () { moved.push("raised"); }, { signal: controller.signal });
scheduler.postTask(function () { moved.push("visible"); }, { priority: "user-visible" });
controller.setPriority("user-blocking");

var aborter = new TaskController();
var abortedWith = null;
var abortedRan = false;
scheduler.postTask(function () { abortedRan = true; }, { signal: aborter.signal })
  .catch(function (reason) { abortedWith = reason; });
aborter.abort("stop");

var alreadyAborted = null;
scheduler.postTask(function () {}, { signal: AbortSignal.abort("early") }).catch(function (r) { alreadyAborted = r; });

var delayOrder = [];
scheduler.postTask(function () { delayOrder.push("delayed"); }, { delay: 30, priority: "user-blocking" });
scheduler.postTask(function () { delayOrder.push("background"); }, { priority: "background" });

var yieldOrder = [];
scheduler.postTask(async function () {
  yieldOrder.push("start");
  scheduler.postTask(function () { yieldOrder.push("other"); }, { priority: "user-blocking" });
  await scheduler.yield();
  yieldOrder.push("continued");
}, { priority: "user-blocking" });

var awaitOrder = [];
scheduler.postTask(async function () {
  await Promise.resolve();
  scheduler.postTask(function () { awaitOrder.push("task"); }, { priority: "user-visible" });
  await scheduler.yield();
  awaitOrder.push("continuation");
}, { priority: "background" });

check("setPriority checks the priority", (function () {
  try { new TaskController().setPriority("urgent"); return false; } catch (e) { return e instanceof TypeError; }
})());
var any = TaskSignal.any([controller.signal], { priority: controller.signal });
check("TaskSignal.any follows a signal's priority", any.priority === "user-blocking");
var recursive = new TaskController();
var recursiveError = null;
recursive.signal.onprioritychange = function () {
  try { recursive.setPriority("user-blocking"); } catch (e) { recursiveError = e.name; }
};
recursive.setPriority("background");
check("setPriority inside prioritychange throws", recursiveError === "NotAllowedError");
check("the event's previousPriority is required", (function () {
  try { new TaskPriorityChangeEvent("prioritychange", {}); return false; } catch (e) { return e instanceof TypeError; }
})());


function after() {
  check("tasks run by priority, then in posting order", order.join() === "U1,U2,V1,default,B1,B2");
  check("postTask resolves with the callback's result", results[0] === "U1");
  check("and rejects with what it threw", thrown instanceof RangeError);
  check("a task moves with its signal's priority", moved.join() === "raised,visible" &&
    changeEvents.join() === "background>user-blocking");
  check("an aborted task does not run and rejects with the reason", !abortedRan && abortedWith === "stop" &&
    alreadyAborted === "early");
  check("a delayed task waits for its delay", delayOrder.join() === "background,delayed");
  check("yield continues before tasks of the same priority", yieldOrder.join() === "start,continued,other");
  check("yield inherits the task's priority across await", awaitOrder.join() === "task,continuation");
  window.scheduler = 5;
  check("scheduler is replaceable", window.scheduler === 5);
}
