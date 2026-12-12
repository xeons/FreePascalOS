// Web Locks: exclusive and shared grants in order, ifAvailable, steal,
// abort signals, query, option checks.
var events = [];
var locks = navigator.locks;
check("navigator.locks", locks instanceof LockManager && navigator.locks === locks);

var first = locks.request("res", function (lock) {
  events.push("first " + lock.name + " " + lock.mode);
  return new Promise(function (resolve) { setTimeout(function () { resolve("done"); }, 0); });
});
var second = locks.request("res", { mode: "shared" }, function (lock) { events.push("second " + lock.mode); return 7; });
var third = locks.request("res", { mode: "shared" }, function (lock) { events.push("third"); });
var outcomes = {};
locks.request("res", { ifAvailable: true }, function (lock) { outcomes.unavailable = lock; });
var controller = new AbortController();
locks.request("res", { signal: controller.signal }, function () { events.push("aborted ran"); })
  .catch(function (error) { outcomes.aborted = error.name; });
controller.abort();
second.then(function (value) { outcomes.secondValue = value; });

locks.query().then(function (state) { outcomes.query = state; });

// steal: the holder's request rejects with AbortError.
var stolenHolder = locks.request("steal-me", function () {
  setTimeout(function () {
    locks.request("steal-me", { steal: true }, function (lock) { outcomes.stealer = lock.name; });
  }, 0);
  return new Promise(function () {});
});
stolenHolder.catch(function (error) { outcomes.stolen = error.name; });
first.then(function (value) { outcomes.firstValue = value; });

var refused = {};
function note(name, promise) { promise.catch(function (error) { refused[name] = error.name; }); }
note("dash", locks.request("-reserved", function () {}));
note("stealShared", locks.request("x", { steal: true, mode: "shared" }, function () {}));
note("stealIfAvailable", locks.request("x", { steal: true, ifAvailable: true }, function () {}));
note("badMode", locks.request("x", { mode: "other" }, function () {}));
note("noCallback", locks.request("x"));

function after() {
  check("exclusive first, then the shared ones together", events.slice(0, 3).join(",") ===
    "first res exclusive,second shared,third");
  check("ifAvailable gets null when taken", outcomes.unavailable === null);
  check("an aborted request rejects with the signal's reason", outcomes.aborted === "AbortError" &&
    events.indexOf("aborted ran") < 0);
  check("request settles with the callback's result", outcomes.firstValue === "done" && outcomes.secondValue === 7);
  check("steal takes the lock and rejects the holder", outcomes.stealer === "steal-me" && outcomes.stolen === "AbortError");
  var query = outcomes.query;
  check("query lists held and pending", query !== undefined && query.held.length === 1 && query.held[0].name === "res" &&
    query.held[0].mode === "exclusive" && typeof query.held[0].clientId === "string" && query.pending.length >= 2);
  check("bad requests are refused", refused.dash === "NotSupportedError" && refused.stealShared === "NotSupportedError" &&
    refused.stealIfAvailable === "NotSupportedError" && refused.badMode === "TypeError" && refused.noCallback === "TypeError");
}
