// SuppressedError (explicit resource management).
var inner = new TypeError("inner");
var e = new SuppressedError(inner, "earlier", "both failed");
var ok = e instanceof SuppressedError && e instanceof Error && e.error === inner && e.suppressed === "earlier" &&
  e.message === "both failed" && e.name === "SuppressedError" && SuppressedError.length === 3 &&
  Object.getPrototypeOf(SuppressedError) === Error && !Object.keys(e).includes("error") &&
  Object.getOwnPropertyDescriptor(e, "suppressed").writable && !("cause" in new SuppressedError(1, 2, "m", { cause: 1 })) &&
  SuppressedError(1, 2) instanceof SuppressedError && !("message" in Object.getOwnPropertyNames(new SuppressedError(1, 2)));
console.log(ok, String(e), e.stack.split("\n")[0]);

/* expected
true SuppressedError: both failed SuppressedError: both failed
*/
