// MessagePorts sent between realms (a frame and its parent are realms of
// one heap: the receiver gets a port of its own realm), ports in
// MessageChannel messages, and frames found by name (window[name]).
var frame = document.createElement("iframe");
frame.name = "kid";
document.body.appendChild(frame);
var child = frame.contentWindow;
check("a frame by its name", window.kid === child && window.frames.kid === child);
check("a name the window has already is not hidden", (function () {
  var other = document.createElement("iframe");
  other.name = "document";
  document.body.appendChild(other);
  var kept = window.document instanceof Document;
  other.remove();
  return kept;
})());

var received = null;
var trustedReplies = true;
var replies = [];
window.addEventListener("message", function (event) {
  if (event.data !== "port") return;
  received = event;
  var port = event.ports[0];
  port.onmessage = function (reply) {
    trustedReplies = trustedReplies && reply.isTrusted === true;
    replies.push(reply.data);
    if (reply.ports.length === 1) reply.ports[0].postMessage("x");
  };
  port.postMessage({ text: "ping" });
});
child.eval("var channel = new MessageChannel();" +
  "channel.port1.onmessage = function (event) {" +
  "  var inner = new MessageChannel();" +
  "  inner.port1.onmessage = function (e) { channel.port1.postMessage('inner ' + e.data); };" +
  "  channel.port1.postMessage('echo ' + event.data.text + ' ' + (Object.getPrototypeOf(event.data) === Object.prototype)," +
  "    [inner.port2]);" +
  "};" +
  "parent.postMessage('port', '*', [channel.port2]);");

var local = new MessageChannel();
var carried = null;
var throughMoved = null;
local.port2.onmessage = function (event) {
  carried = event;
  event.ports[0].onmessage = function (inner) { throughMoved = inner.data; };
  third.port2.postMessage("to the moved port");
};
var third = new MessageChannel();
local.port1.postMessage("with a port", [third.port1]);
var twice = false;
try {
  local.port1.postMessage("again", [third.port1]);
} catch (error) {
  twice = error.name === "DataCloneError";
}

// A port the message refers to as well as transfers: the receiver's data
// refers to the port it receives (postMessage({ port }, "*", [port])).
var referred = null;
window.addEventListener("message", function (event) {
  if (event.data !== null && typeof event.data === "object" && event.data.kind === "referred") referred = event;
});
child.eval("var carrier = new MessageChannel();" +
  "parent.postMessage({ kind: 'referred', port: carrier.port2 }, '*', [carrier.port2]);");
var sameRealm = null;
var inRealm = new MessageChannel();
var carriedPort = new MessageChannel();
inRealm.port2.onmessage = function (event) { sameRealm = event; };
inRealm.port1.postMessage({ port: carriedPort.port1 }, [carriedPort.port1]);
var untransferred = null;
try {
  inRealm.port1.postMessage({ port: carriedPort.port2 });
} catch (error) {
  untransferred = error.name;
}

var rounds = 0;
function after() {
  // The exchange takes several tasks: run them until it settles.
  while ((replies.length < 2 || referred === null || sameRealm === null) && rounds < 20) {
    rounds++;
    runTimers();
  }
  check("a port from another realm arrives as one of this realm", received !== null && received.ports.length === 1 &&
    received.ports[0] instanceof MessagePort && received.source === child);
  check("postMessage's and a port's message events are trusted (the user agent fires them)",
    received !== null && received.isTrusted === true && trustedReplies);
  check("script's own dispatch of a message event is not trusted", (function () {
    var seen = null;
    var listener = function (event) { seen = event.isTrusted; };
    window.addEventListener("message", listener);
    window.dispatchEvent(new MessageEvent("message", { data: "forged" }));
    window.removeEventListener("message", listener);
    return seen === false;
  })());
  check("messages both ways, cloned into the receiver's realm", replies[0] === "echo ping true");
  check("a port sent back through a received port", replies[1] === "inner x");
  check("a port in a channel message", carried !== null && carried.ports.length === 1 &&
    carried.ports[0] !== third.port1 && carried.data === "with a port" && throughMoved === "to the moved port");
  check("a transferred port cannot be sent again", twice);
  check("a port the message refers to is the port received (from another realm)", referred !== null &&
    referred.ports.length === 1 && referred.data.port === referred.ports[0] && referred.data.port instanceof MessagePort);
  check("a port the message refers to is the port received (through a channel)", sameRealm !== null &&
    sameRealm.ports.length === 1 && sameRealm.data.port === sameRealm.ports[0] &&
    sameRealm.data.port !== carriedPort.port1);
  check("a port the message refers to without transferring it cannot be cloned", untransferred === "DataCloneError");
}
