(function () {
  if (window.__jengtube) return;
  window.__jengtube = true;

  // 1. Always "visible": stops YouTube pausing when the screen is off or the app is in the background.
  try {
    Object.defineProperty(Document.prototype, 'hidden', { get: function () { return false; }, configurable: true });
    Object.defineProperty(Document.prototype, 'webkitHidden', { get: function () { return false; }, configurable: true });
    Object.defineProperty(Document.prototype, 'visibilityState', { get: function () { return 'visible'; }, configurable: true });
    Object.defineProperty(Document.prototype, 'webkitVisibilityState', { get: function () { return 'visible'; }, configurable: true });
  } catch (e) {}
  var block = function (e) { e.stopImmediatePropagation(); };
  document.addEventListener('visibilitychange', block, true);
  document.addEventListener('webkitvisibilitychange', block, true);
  window.addEventListener('pagehide', block, true);
  window.addEventListener('blur', block, true);

  // 2. Player-only layout, no ads, no Shorts.
  var css = __CSS_JSON__;
  function addCss() {
    if (document.getElementById('jengtube-css')) return;
    var s = document.createElement('style');
    s.id = 'jengtube-css';
    s.textContent = css;
    (document.head || document.documentElement).appendChild(s);
  }
  addCss();
  document.addEventListener('DOMContentLoaded', addCss);

  // 3. Controls used by the app (notification, lock screen, mini player).
  var desiredRate = 1;
  var userPaused = false;
  var lastKicked = null;
  // Until this time, keep re-starting playback if something other than the user pauses it
  // (e.g. Android audio focus during a phone call, or muted-autoplay rules).
  var forcePlayUntil = 0;
  // During a phone call Android keeps pausing the page's media. While this is on (set by the
  // app during calls), any pause the user didn't make is undone.
  var keepPlaying = false;
  // Loop the current video (set by the app); YouTube's own autoplay never gets to run.
  var loopOn = false;
  // Pauses made by tapping YouTube's own controls count as the user's.
  var lastTouch = 0;
  var lastUserPauseAt = 0;
  // Only real finger input: our own button clicks (unmute, skip ad) have isTrusted = false and
  // used to make every pause look like the user's.
  // A touch only explains a pause if it hit a button (YouTube's play/pause) while the video was
  // playing, and only once: YouTube's page also pauses by itself every few seconds after the app
  // was minimized, and those pauses used to slip through right after any tap (e.g. on Play).
  var touchWasPlaying = false;
  function touched(e) {
    if (!e || !e.isTrusted) return;
    var t = e.target;
    if (!t || !t.closest || !t.closest('button, [role="button"], .player-control-play-pause-icon, .ytp-play-button')) return;
    var v = video();
    lastTouch = Date.now();
    touchWasPlaying = !!(v && !v.paused);
  }
  function touchPause() { return lastTouch && Date.now() - lastTouch < 1000 && touchWasPlaying; }
  document.addEventListener('touchstart', touched, true);
  document.addEventListener('click', touched, true);
  function debug(msg) { if (window.JengBridge && JengBridge.onDebug) JengBridge.onDebug(msg); }
  var lastTitle = '';
  document.addEventListener('pause', function (e) {
    if (e.target && e.target.tagName === 'VIDEO' && touchPause()) { userPaused = true; lastUserPauseAt = Date.now(); lastTouch = 0; }
    if (e.target && e.target.tagName === 'VIDEO') {
      debug('page pause event (touch ' + (lastTouch ? (Date.now() - lastTouch) + ' ms ago' : 'none') + ', userPaused=' + userPaused +
        ', yt=' + ytState() + ', by: ' + (lastPauseCaller || 'not a script (Chromium/system)') + ')');
      lastPauseCaller = '';
    }
  }, true);
  document.addEventListener('play', function (e) {
    if (e.target && e.target.tagName === 'VIDEO' && Date.now() - lastTouch < 1500) userPaused = false;
    if (e.target && e.target.tagName === 'VIDEO') debug('page play event');
  }, true);
  var lastSnapshot = 0;
  function video() { return document.querySelector('video.html5-main-video') || document.querySelector('video'); }
  // YouTube's player object: playing through it keeps YouTube's own state in step. Starting the
  // <video> directly left YouTube thinking it was paused, so it paused it again twice a second.
  function ytPlayer() { var p = document.getElementById('movie_player'); return p && typeof p.playVideo === 'function' ? p : null; }
  function ytState() { var p = ytPlayer(); try { return p && p.getPlayerState ? p.getPlayerState() : 'n/a'; } catch (e) { return 'err'; } }
  // YouTube player states: 1 = playing, 2 = paused, 3 = buffering.
  var lastYtSync = 0;
  function syncYtPlaying() {
    var yp = ytPlayer();
    if (!yp) return;
    var st;
    try { st = yp.getPlayerState ? yp.getPlayerState() : null; } catch (e) { return; }
    if (st !== 2) return;
    var now = Date.now();
    if (now - lastYtSync < 1000) return;
    lastYtSync = now;
    try { yp.playVideo(); } catch (e) {}
  }
  function startPlaying(v, onError) {
    var yp = ytPlayer();
    if (yp) { try { yp.playVideo(); } catch (e) {} }
    if (v && v.paused) { var p = v.play(); if (p && p.catch) p.catch(onError || function () {}); }
  }
  // YouTube's page pauses the video by itself when the app is minimized or in PiP (it calls its
  // own pauseVideo(), again after every restart). Pauses are only let through when someone meant
  // them: the app (notification, mini player, calls), a finger on the page, ads, or the end.
  var lastPauseCaller = '';
  var ourPauseUntil = 0;
  var lastBlockedLog = 0;
  function pauseAllowed(v) {
    var now = Date.now();
    return now < ourPauseUntil || touchPause() || userPaused || inAd || (v && v.ended);
  }
  function caller() {
    try {
      return (new Error().stack || '').split('\n').slice(3, 9).map(function (l) { return l.trim().replace(/https?:\/\/[^ )]*\//g, ''); }).join(' < ').substring(0, 500);
    } catch (e) { return ''; }
  }
  // YouTube's page keeps trying to pause (every 2 s on some videos): log the first one with where it
  // came from, then only a count every 30 s, so the playback log isn't drowned out.
  var blockedSince = 0;
  function blocked(what) {
    blockedSince++;
    var now = Date.now();
    if (lastBlockedLog === 0) {
      lastBlockedLog = now; blockedSince = 0;
      debug('blocked ' + what + ' by YouTube: ' + caller());
    } else if (now - lastBlockedLog > 30000) {
      debug('blocked ' + blockedSince + ' more pause attempt(s) by YouTube in ' + Math.round((now - lastBlockedLog) / 1000) + ' s');
      lastBlockedLog = now; blockedSince = 0;
    }
  }
  try {
    var realPause = HTMLMediaElement.prototype.pause;
    HTMLMediaElement.prototype.pause = function () {
      if (this.tagName === 'VIDEO' && !pauseAllowed(this)) { blocked('video.pause()'); setTimeout(syncYtPlaying, 50); return; }
      lastPauseCaller = caller();
      return realPause.apply(this, arguments);
    };
  } catch (e) {}
  function guardYtPlayer() {
    var yp = ytPlayer();
    if (!yp || yp.__jtGuarded) return;
    try {
      var realPauseVideo = yp.pauseVideo;
      yp.pauseVideo = function () {
        if (!pauseAllowed(video())) { blocked('pauseVideo()'); return; }
        return realPauseVideo.apply(this, arguments);
      };
      yp.__jtGuarded = true;
    } catch (e) {}
  }
  window.jt = {
    play: function () { userPaused = false; forcePlayUntil = Date.now() + 8000; startPlaying(video()); },
    pause: function () { userPaused = true; ourPauseUntil = Date.now() + 1500; var yp = ytPlayer(); if (yp && yp.pauseVideo) { try { yp.pauseVideo(); } catch (e) {} } var v = video(); if (v) v.pause(); },
    seek: function (s) { var v = video(); if (v) v.currentTime = s; },
    speed: function (r) { desiredRate = r; var v = video(); if (v && !inAd) v.playbackRate = r; },
    keep: function (on) { keepPlaying = !!on; },
    loop: function (on) { loopOn = !!on; var v = video(); if (v) v.loop = loopOn; },
    // The app's window changed (minimize, PiP, background): undo pauses that follow for a moment.
    // The finger that swiped the player down must not make the next pause count as the user's.
    hold: function (ms) {
      var v = video();
      lastTouch = 0;
      if (v && userPaused && Date.now() - lastUserPauseAt < 2000) userPaused = false;
      if (!userPaused && v) forcePlayUntil = Math.max(forcePlayUntil, Date.now() + ms);
    },
    tick: function () { tick(); }
  };

  // Mobile YouTube autoplays muted ("Tap to unmute"). Always undo that outside ads;
  // the phone's volume buttons are the volume control.
  function unmute(v) {
    var mp = document.getElementById('movie_player');
    var playerMuted = false;
    try { playerMuted = !!(mp && mp.isMuted && mp.isMuted()); } catch (e) {}
    if (!v.muted && !playerMuted) {
      if (v.volume < 1) v.volume = 1;
      return;
    }
    v.muted = false;
    if (v.volume < 1) v.volume = 1;
    try { if (playerMuted) { mp.unMute(); if (mp.setVolume) mp.setVolume(100); } } catch (e) {}
    // Only click "Tap to unmute" while actually muted, and only if it's on screen.
    var b = document.querySelector('.ytp-unmute, button.ytp-unmute, .ytmUnmuteButton, ytm-unmute-button button');
    if (b && b.offsetParent !== null) { try { b.click(); } catch (e) {} }
  }

  // 4. Ad skipping.
  var inAd = false;
  function handleAds() {
    var player = document.querySelector('#movie_player, .html5-video-player');
    var ad = !!player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting'));
    var buttons = document.querySelectorAll(
      '.ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button, ' +
      '.ytp-ad-skip-button-container button, button[class*="skip-ad"], button[id*="skip-button"], ' +
      '.ytp-ad-overlay-close-button');
    for (var i = 0; i < buttons.length; i++) { try { buttons[i].click(); } catch (e) {} }
    var v = video();
    if (v && ad) {
      v.muted = true;
      if (isFinite(v.duration) && v.duration > 0 && v.currentTime < v.duration - 0.2) v.currentTime = v.duration - 0.1;
      try { v.playbackRate = 16; } catch (e) {}
    } else if (v && inAd) {
      v.muted = false;
      v.playbackRate = desiredRate;
    }
    inAd = ad;
    return ad;
  }

  // 5. Report state to the app. Runs from this timer and also from the app every second,
  // because Chromium slows page timers down a lot while the app is in the background.
  var lastTick = 0;
  var lastPlayError = '';
  var stuckSince = 0;
  var stuckReported = null;
  function tick() {
    var now = Date.now();
    if (now - lastTick < 250) return;
    lastTick = now;
    addCss();
    guardYtPlayer();
    var ad = handleAds();
    var v = video();
    if (v && userPaused && !v.paused && !ad) v.pause();
    // New video: allow a few seconds of forced start (mobile YouTube does not always autoplay).
    if (v && v.currentSrc && v.currentSrc !== lastKicked) {
      lastKicked = v.currentSrc;
      if (!userPaused) forcePlayUntil = Date.now() + 8000;
    }
    if (v && !ad) unmute(v);
    if (v && !ad && v.loop !== loopOn) v.loop = loopOn;
    if (v && loopOn && v.ended && !ad) { v.currentTime = 0; startPlaying(v); }
    // YouTube's own pause attempts are blocked at the <video>, but its player has already marked
    // itself paused, so its controls showed "play" while the video kept playing (after minimizing
    // and expanding). Tell YouTube's player it's playing again whenever the two disagree.
    if (v && !userPaused && !v.paused && !v.ended && !ad) syncYtPlaying();
    if (v && !userPaused && v.paused && !v.ended && !ad && (keepPlaying || now < forcePlayUntil)) {
      startPlaying(v, function (e) { lastPlayError = (e && (e.name + ': ' + e.message)) || String(e); });
    }
    var title = (document.title || '').replace(/ - YouTube$/, '');
    if (title && title !== 'YouTube' && title !== lastTitle && window.JengBridge && JengBridge.onTitle) {
      lastTitle = title;
      JengBridge.onTitle(title);
    }
    if (v && now - lastSnapshot > 5000) {
      lastSnapshot = now;
      debug('page: paused=' + v.paused + ' t=' + (v.currentTime || 0).toFixed(1) + ' muted=' + v.muted +
        ' vol=' + v.volume + ' ready=' + v.readyState + ' userPaused=' + userPaused + ' ad=' + ad +
        ' vis=' + document.visibilityState + (lastPlayError ? ' playError=' + lastPlayError : ''));
    }
    // During a call: report once per video if playback stays paused despite retries.
    if (v && keepPlaying && !userPaused && v.paused && !v.ended && !ad) {
      if (!stuckSince) stuckSince = now;
      if (now - stuckSince > 10000 && stuckReported !== v.currentSrc && window.JengBridge && JengBridge.onDebug) {
        stuckReported = v.currentSrc;
        JengBridge.onDebug('Web player stays paused during a call. visibility=' + document.visibilityState +
          ', readyState=' + v.readyState + ', lastPlayError=' + (lastPlayError || 'none'));
      }
    } else {
      stuckSince = 0;
    }
    if (window.JengBridge) {
      if (v) {
        JengBridge.onState(!!v.paused, v.currentTime || 0, isFinite(v.duration) ? v.duration : -1,
          !!v.ended, v.readyState < 3 && !v.paused, ad, location.href);
      } else {
        JengBridge.onState(true, 0, -1, false, true, false, location.href);
      }
    }
  }
  setInterval(tick, 500);
})();
