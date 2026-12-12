// User activation (HTML Standard "User activation"): navigator.
// userActivation, a UserActivation whose hasBeenActive is the window's
// sticky activation and isActive its transient activation, and the
// helpers the platform scripts gate their APIs with
// (internal.hasTransientActivation, internal.consumeUserActivation).
// The state is the window's (Web.Script.UserActivation): a trusted key
// or button press in its document, or in a frame below or above it,
// activates it before the event's listeners run.
(function (natives, global, internal) {
  "use strict";
  const token = internal.token;
  const StateSticky = 1;
  const StateTransient = 2;

  internal.hasTransientActivation = function () {
    return (natives.userActivationState() & StateTransient) !== 0;
  };
  internal.hasStickyActivation = function () {
    return (natives.userActivationState() & StateSticky) !== 0;
  };
  // True when the window had transient activation, now used up.
  internal.consumeUserActivation = function () {
    return natives.consumeUserActivation();
  };

  class UserActivation {
    constructor(key) {
      if (key !== token) internal.illegal();
    }
    get hasBeenActive() { return (natives.userActivationState() & StateSticky) !== 0; }
    get isActive() { return (natives.userActivationState() & StateTransient) !== 0; }
  }
  internal.finishInterface(UserActivation, "UserActivation");

  let userActivation = null;
  const descriptor = Object.getOwnPropertyDescriptor({
    get userActivation() {
      if (userActivation === null) userActivation = new UserActivation(token);
      return userActivation;
    }
  }, "userActivation");
  Object.defineProperty(global.Navigator.prototype, "userActivation", descriptor);
})
