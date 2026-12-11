// The window: location, navigator, history and timers through the
// environment, console, queueMicrotask.
check("location", location.href === "https://example.test/dir/page.html" && location.protocol === "https:" &&
  location.host === "example.test" && location.pathname === "/dir/page.html" && String(location) === location.href &&
  document.location === location && window.location === location);
location.assign("other.html");
check("location.assign goes to the environment", lastNavigation() === "https://example.test/dir/other.html");
check("navigator", typeof navigator.userAgent === "string" && navigator.userAgent.indexOf("Mozilla/5.0") === 0 &&
  navigator.language === "en-US" && navigator.languages[0] === "en-US" && navigator.onLine === true &&
  navigator === window.navigator);
check("viewport", innerWidth === 800 && innerHeight === 600 && devicePixelRatio === 1);
check("origin", origin === "https://example.test" && isSecureContext === true);
history.pushState({ page: 2 }, "", "page2.html");
check("pushState changes the URL", document.URL === "https://example.test/dir/page2.html" &&
  history.state.page === 2 && lastNavigation() === "history https://example.test/dir/page2.html");
var historyError = null;
try { history.back(); } catch (e) { historyError = e; }
check("what the environment cannot do is a NotSupportedError", historyError instanceof DOMException &&
  historyError.name === "NotSupportedError");
var style = getComputedStyle(document.body);
check("getComputedStyle answers (read only)", style instanceof CSSStyleDeclaration);

var log = [];
var first = setTimeout(function (a, b) { log.push("first " + a + b); }, 10, "x", "y");
setTimeout(function () { log.push("zero"); });
var cleared = setTimeout(function () { log.push("cleared"); }, 5);
clearTimeout(cleared);
var count = 0;
var interval = setInterval(function () { count++; if (count === 3) clearInterval(interval); }, 1);
setTimeout("log.push('string handler')", 20);
check("timer ids", typeof first === "number" && first > 0);
check("timers wait for the event loop", log.length === 0);
runTimers();
check("timers run in order of their timeouts", log.join(",") === "zero,first xy,string handler");
check("setInterval repeats until cleared", count === 3);
check("no timers are left", runTimers() === 0);

var micro = [];
queueMicrotask(function () { micro.push("queued"); });
Promise.resolve().then(function () { micro.push("promise"); });
check("microtasks wait for the script to end", micro.length === 0);
function after() {
  check("microtasks ran after the script", micro.join(",") === "queued,promise");
  check("each timer task ends with a microtask checkpoint", nested.join(",") === "outer,outer microtask,inner");
}
console.log("from", "console", 1);
check("console goes to the host", consoleText().indexOf("from console 1") >= 0);
clearConsole();
var nested = [];
setTimeout(function () {
  nested.push("outer");
  Promise.resolve().then(function () { nested.push("outer microtask"); });
  setTimeout(function () { nested.push("inner"); });
}, 0);
// Location's setters navigate (HTML 7.2.4).
location.href = "page2.html";
check("location.href = navigates", lastNavigation().indexOf("page2.html") > 0);
window.location = "page3.html";
check("window.location = navigates (PutForwards href)", lastNavigation().indexOf("page3.html") > 0);
location.search = "?q=1";
check("location.search = navigates with the new query", lastNavigation().indexOf("?q=1") > 0);
var namedTarget = document.createElement("div");
namedTarget.id = "namedAccessTarget";
document.body.appendChild(namedTarget);
check("the window's named properties find an element by id", window.namedAccessTarget === namedTarget &&
  namedAccessTarget === namedTarget && "namedAccessTarget" in window &&
  !Object.prototype.hasOwnProperty.call(window, "namedAccessTarget"));
namedTarget.remove();
check("a removed element leaves the window's named properties", window.namedAccessTarget === undefined);
check("the window's own members win over named elements", (function () {
  var shadow = document.createElement("div");
  shadow.id = "location";
  document.body.appendChild(shadow);
  var kept = window.location !== shadow;
  shadow.remove();
  return kept;
})());
var reported = null;
function catchReported(event) { reported = event; event.preventDefault(); }
addEventListener("error", catchReported);
var reportedError = new TypeError("reported on purpose");
reportError(reportedError);
removeEventListener("error", catchReported);
check("reportError fires an ErrorEvent at the window", reported instanceof ErrorEvent &&
  reported.error === reportedError && reported.message === "Uncaught TypeError: reported on purpose" &&
  reported.lineno > 0 && reported.cancelable);
var onerrorArguments = null;
window.onerror = function (message, source, line, column, error) {
  onerrorArguments = [message, typeof source, typeof line, error];
  return true;
};
reportError(reportedError);
window.onerror = null;
check("the window's onerror gets (message, source, lineno, colno, error)", onerrorArguments !== null &&
  onerrorArguments[0] === "Uncaught TypeError: reported on purpose" && onerrorArguments[1] === "string" &&
  onerrorArguments[2] === "number" && onerrorArguments[3] === reportedError);
check("ErrorEvent's constructor", new ErrorEvent("error", { message: "m", lineno: 3 }).lineno === 3 &&
  new ErrorEvent("x").message === "");
var bodyHandler = function () {};
document.body.onhashchange = bodyHandler;
check("a body's window-reflecting handlers are the window's", window.onhashchange === bodyHandler &&
  document.body.onhashchange === bodyHandler);
window.onhashchange = null;
var otherBody = document.implementation.createHTMLDocument("").body;
otherBody.onload = bodyHandler;
check("a windowless document's body has no window handlers", otherBody.onload === null);
check("the media and newer event handler attributes exist", "oncanplay" in document.body &&
  "onbeforetoggle" in window && "onpagereveal" in window && "onmessageerror" in document.body);
var hashEvent = new HashChangeEvent("hashchange", { oldURL: "http://a.test/#x", newURL: "http://a.test/#y" });
check("HashChangeEvent", hashEvent instanceof Event && hashEvent.oldURL === "http://a.test/#x" &&
  hashEvent.newURL === "http://a.test/#y");
var stateObject = { page: 2 };
check("PopStateEvent and PageTransitionEvent", new PopStateEvent("popstate", { state: stateObject }).state === stateObject &&
  new PopStateEvent("popstate").state === null && new PageTransitionEvent("pageshow", { persisted: true }).persisted &&
  typeof BeforeUnloadEvent === "function");
check("createEvent of the navigation events", document.createEvent("HashChangeEvent") instanceof HashChangeEvent);
var rejectionReasons = [], handledReasons = [];
var skippedPromise;
window.addEventListener("unhandledrejection", function (event) {
  rejectionReasons.push(event.reason + (event.promise instanceof Promise ? "" : "?"));
  if (event.reason === "quiet") event.preventDefault();
  if (event.reason === "loud") skippedPromise.catch(function () {});
});
window.addEventListener("rejectionhandled", function (event) {
  handledReasons.push(event.reason + (event.promise === quietPromise ? "" : "?"));
});
Promise.reject("loud");
var quietPromise = Promise.reject("quiet");
skippedPromise = Promise.reject("skipped");
Promise.reject("handled").catch(function () {});
setTimeout(function () {
  check("unhandledrejection fires at the window for each unhandled rejection",
    rejectionReasons.join(",") === "loud,quiet");
  check("one no listener cancels reaches the console", consoleText().indexOf("Uncaught (in promise) 'loud'") >= 0 &&
    consoleText().indexOf("quiet") < 0 && consoleText().indexOf("skipped") < 0);
  clearConsole();
  check("PromiseRejectionEvent's constructor", new PromiseRejectionEvent("x", { promise: Promise.resolve(), reason: 1 })
    .reason === 1);
  check("no rejectionhandled for a promise handled before its unhandledrejection task", handledReasons.length === 0);
  quietPromise.catch(function () {});
  setTimeout(function () {
    check("rejectionhandled fires when a reported promise gets a handler", handledReasons.join(",") === "quiet");
  }, 10);
}, 50);
