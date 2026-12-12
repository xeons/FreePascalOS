// User activation (HTML Standard "User activation", after WPT's
// html/user-activation tests): navigator.userActivation, the
// activation triggering input events (userEvent() dispatches an event
// as the user's input would be: trusted), consumption by window.open
// and fullscreen, the frames' propagation, and the autoplay policy.
var activation = navigator.userActivation;
check("navigator.userActivation is a UserActivation, the same each time",
  activation instanceof UserActivation && navigator.userActivation === activation &&
  Object.getOwnPropertyDescriptor(Navigator.prototype, "userActivation").get !== undefined &&
  "isActive" in UserActivation.prototype && "hasBeenActive" in UserActivation.prototype);
check("UserActivation cannot be constructed", (function () {
  try { new UserActivation(); return false; } catch (e) { return e instanceof TypeError; }
})());
check("a new window has no activation", activation.isActive === false && activation.hasBeenActive === false);

document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "a", bubbles: true }));
document.body.dispatchEvent(new MouseEvent("mousedown", { bubbles: true }));
check("events script dispatches do not activate", !activation.isActive && !activation.hasBeenActive);

userEvent(document.body, new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
check("Escape does not activate", !activation.isActive);
userEvent(document.body, new MouseEvent("click", { bubbles: true }));
userEvent(document.body, new MouseEvent("mouseup", { bubbles: true }));
userEvent(document.body, new PointerEvent("pointerdown", { pointerType: "pen", bubbles: true }));
userEvent(document.body, new PointerEvent("pointerup", { pointerType: "mouse", bubbles: true }));
check("click, mouseup, a pen's pointerdown and a mouse's pointerup do not activate", !activation.isActive);

var seenDuringDispatch = null;
document.body.addEventListener("keydown", function () { seenDuringDispatch = navigator.userActivation.isActive; },
  { once: true });
userEvent(document.body, new KeyboardEvent("keydown", { key: "a", bubbles: true }));
check("a key press activates before its listeners run", seenDuringDispatch === true && activation.isActive &&
  activation.hasBeenActive);

function consumed() {
  return activation.hasBeenActive && !activation.isActive;
}

var opened = window.open("https://example.test/popup", "_blank");
check("window.open of a new window uses the activation up", opened === null && consumed());

function activates(makeEvent) {
  window.open("about:blank", "_blank");
  userEvent(document.body, makeEvent());
  return activation.isActive;
}
check("mousedown activates", activates(function () { return new MouseEvent("mousedown", { bubbles: true }); }));
check("a mouse's pointerdown activates",
  activates(function () { return new PointerEvent("pointerdown", { pointerType: "mouse", bubbles: true }); }));
check("a finger's or pen's pointerup activates",
  activates(function () { return new PointerEvent("pointerup", { pointerType: "touch", bubbles: true }); }) &&
  activates(function () { return new PointerEvent("pointerup", { pointerType: "pen", bubbles: true }); }));
check("touchend activates", activates(function () { return new Event("touchend", { bubbles: true }); }));
check("a press at the document activates",
  (window.open("about:blank", "_blank"), userEvent(document, new KeyboardEvent("keydown", { key: "x" })),
   activation.isActive));

transientActivationDuration(0);
userEvent(document.body, new KeyboardEvent("keydown", { key: "b", bubbles: true }));
check("transient activation expires", !activation.isActive && activation.hasBeenActive);
transientActivationDuration(5000);

// Fullscreen needs transient activation and uses it up.
screenModeAnswer("granted");
window.open("about:blank", "_blank");
var refusal = null;
document.body.requestFullscreen().catch(function (e) { refusal = e; });
check("fullscreen without activation is refused at once", document.fullscreenElement === null);
userEvent(document.body, new KeyboardEvent("keydown", { key: "f", bubbles: true }));
document.body.requestFullscreen();
check("fullscreen with activation is granted and uses the activation up",
  document.fullscreenElement === document.body && consumed());
document.exitFullscreen();

// Frames: a press in a frame activates its ancestors; a press in the
// parent activates its same origin frames; consumption anywhere ends
// every window's transient activation.
var frame = document.createElement("iframe");
document.body.appendChild(frame);
var child = frame.contentWindow;
window.open("about:blank", "_blank");
check("a new frame has no activation", child.navigator.userActivation.hasBeenActive === false);
userEvent(child.document.body, new child.KeyboardEvent("keydown", { key: "c", bubbles: true }));
check("a press in a frame activates the frame and its parent",
  child.navigator.userActivation.isActive && activation.isActive);
child.open("https://example.test/from-frame", "_blank");
check("a frame's pop-up uses up every window's activation", consumed() &&
  !child.navigator.userActivation.isActive && child.navigator.userActivation.hasBeenActive);
userEvent(document.body, new MouseEvent("mousedown", { bubbles: true }));
check("a press in the parent activates a same origin frame", child.navigator.userActivation.isActive);

// The autoplay policy: with audible autoplay blocked, media with sound
// in a window the user has not activated yet is refused; muted media
// plays, and so does media with sound once the window was activated.
autoplayPolicy(false);
var quiet = document.createElement("iframe");
document.body.appendChild(quiet);
var quietWindow = quiet.contentWindow;
var outcomes = { blocked: null, muted: null, activated: null };
function play(win, muted, key) {
  var audio = new win.Audio();
  audio.muted = muted;
  audio.play().catch(function (e) { outcomes[key] = e.name; });
}
play(quietWindow, false, "blocked");
play(quietWindow, true, "muted");
userEvent(quietWindow.document.body, new quietWindow.KeyboardEvent("keydown", { key: "p", bubbles: true }));
play(quietWindow, false, "activated");
autoplayPolicy(true);

function after() {
  check("media with sound is refused before the window's activation", outcomes.blocked === "NotAllowedError");
  check("muted media and media after an activation may play", outcomes.muted !== "NotAllowedError" &&
    outcomes.activated !== "NotAllowedError");
  quiet.remove();
  frame.remove();
}
