(() => {
  if (globalThis.__granolaAutostartMicHookInstalled) return;
  globalThis.__granolaAutostartMicHookInstalled = true;

  const EVENT_NAME = "__granola_autostart_mic__";
  const PING_EVENT = "__granola_autostart_mic_ping__";

  const liveTracks = new Set(); // WeakRef<MediaStreamTrack>
  const seenTracks = new WeakSet();
  const activeRecs = new Set(); // WeakRef<SpeechRecognition>
  const recRefs = new WeakMap();
  const hookedRecs = new WeakSet();
  let pendingRequests = 0;
  let lastActive = false;

  function pruneAndCheck() {
    for (const ref of liveTracks) {
      const t = ref.deref();
      if (!t || t.readyState !== "live") liveTracks.delete(ref);
    }
    for (const ref of activeRecs) {
      if (!ref.deref()) activeRecs.delete(ref);
    }
    const active = pendingRequests > 0 || liveTracks.size > 0 || activeRecs.size > 0;
    if (active !== lastActive) {
      lastActive = active;
      document.dispatchEvent(new CustomEvent(EVENT_NAME, { detail: active ? "1" : "0" }));
    }
  }

  function trackAudioTrack(track) {
    if (!track || track.kind !== "audio" || track.readyState !== "live") return;
    if (!seenTracks.has(track)) {
      seenTracks.add(track);
      liveTracks.add(new WeakRef(track));
      try {
        track.addEventListener("ended", pruneAndCheck, { once: true });
      } catch {}
    }
    pruneAndCheck();
  }

  function trackStream(stream) {
    if (!stream || typeof stream.getAudioTracks !== "function") return;
    for (const track of stream.getAudioTracks()) trackAudioTrack(track);
  }

  // MediaStreamTrack.stop() does not fire an "ended" event, so intercept stop() and clone().
  try {
    if (typeof MediaStreamTrack !== "undefined" && MediaStreamTrack.prototype) {
      const origStop = MediaStreamTrack.prototype.stop;
      if (typeof origStop === "function") {
        MediaStreamTrack.prototype.stop = function stop() {
          try {
            return origStop.apply(this, arguments);
          } finally {
            if (this && this.kind === "audio") pruneAndCheck();
          }
        };
      }
      const origClone = MediaStreamTrack.prototype.clone;
      if (typeof origClone === "function") {
        MediaStreamTrack.prototype.clone = function clone() {
          const cloned = origClone.apply(this, arguments);
          if (cloned && cloned.kind === "audio") trackAudioTrack(cloned);
          return cloned;
        };
      }
    }
  } catch {}

  // Hook modern navigator.mediaDevices.getUserMedia.
  try {
    const target =
      typeof MediaDevices !== "undefined" && MediaDevices.prototype && MediaDevices.prototype.getUserMedia
        ? MediaDevices.prototype
        : navigator.mediaDevices;
    if (target && typeof target.getUserMedia === "function") {
      const origGetUserMedia = target.getUserMedia;
      target.getUserMedia = function getUserMedia(constraints) {
        const wantsAudio = Boolean(constraints && constraints.audio);
        if (!wantsAudio) return origGetUserMedia.apply(this, arguments);
        pendingRequests += 1;
        pruneAndCheck();
        let promise;
        try {
          promise = origGetUserMedia.apply(this, arguments);
        } catch (err) {
          pendingRequests = Math.max(0, pendingRequests - 1);
          pruneAndCheck();
          throw err;
        }
        return Promise.resolve(promise).then(
          (stream) => {
            pendingRequests = Math.max(0, pendingRequests - 1);
            trackStream(stream);
            pruneAndCheck();
            return stream;
          },
          (err) => {
            pendingRequests = Math.max(0, pendingRequests - 1);
            pruneAndCheck();
            throw err;
          }
        );
      };
    }
  } catch {}

  // Hook legacy callback-based getUserMedia / webkitGetUserMedia.
  for (const prop of ["getUserMedia", "webkitGetUserMedia"]) {
    try {
      const orig = navigator[prop];
      if (typeof orig !== "function") continue;
      navigator[prop] = function legacyGetUserMedia(constraints, onSuccess, onError) {
        const wantsAudio = Boolean(constraints && constraints.audio);
        if (!wantsAudio) return orig.apply(this, arguments);
        pendingRequests += 1;
        pruneAndCheck();
        let settled = false;
        const done = () => {
          if (settled) return;
          settled = true;
          pendingRequests = Math.max(0, pendingRequests - 1);
        };
        const wrappedSuccess = (stream) => {
          done();
          trackStream(stream);
          pruneAndCheck();
          if (typeof onSuccess === "function") onSuccess(stream);
        };
        const wrappedError = (err) => {
          done();
          pruneAndCheck();
          if (typeof onError === "function") onError(err);
        };
        try {
          return orig.call(this, constraints, wrappedSuccess, wrappedError);
        } catch (err) {
          done();
          pruneAndCheck();
          throw err;
        }
      };
    } catch {}
  }

  // Hook Web Speech API (SpeechRecognition / webkitSpeechRecognition).
  const recCtors = new Set([window.SpeechRecognition, window.webkitSpeechRecognition].filter(Boolean));
  for (const Ctor of recCtors) {
    try {
      const proto = Ctor.prototype;
      if (!proto || typeof proto.start !== "function") continue;
      const activate = (inst) => {
        if (!hookedRecs.has(inst)) {
          hookedRecs.add(inst);
          const off = () => deactivate(inst);
          try {
            inst.addEventListener("end", off);
            inst.addEventListener("error", off);
          } catch {}
        }
        let ref = recRefs.get(inst);
        if (!ref) {
          ref = new WeakRef(inst);
          recRefs.set(inst, ref);
        }
        activeRecs.add(ref);
        pruneAndCheck();
      };
      const deactivate = (inst) => {
        const ref = recRefs.get(inst);
        if (ref) activeRecs.delete(ref);
        pruneAndCheck();
      };

      const origStart = proto.start;
      proto.start = function start() {
        const ref = recRefs.get(this);
        const wasActive = Boolean(ref && activeRecs.has(ref));
        activate(this);
        try {
          return origStart.apply(this, arguments);
        } catch (err) {
          if (!wasActive) deactivate(this);
          throw err;
        }
      };
      for (const stopName of ["stop", "abort"]) {
        const origStop = proto[stopName];
        if (typeof origStop === "function") {
          proto[stopName] = function stopOrAbort() {
            try {
              return origStop.apply(this, arguments);
            } finally {
              deactivate(this);
            }
          };
        }
      }
    } catch {}
  }

  document.addEventListener(PING_EVENT, pruneAndCheck);
})();
