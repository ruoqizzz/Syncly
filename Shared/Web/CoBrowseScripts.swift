import Foundation

/// 100% App Store compliant Co-Browsing & HTML5 Video Sync script.
/// - ZERO video stream sniffing, ZERO downloading, ZERO ad-blocking.
/// - Syncs only: SPA URL changes, normalized scroll position, deliberate-tap partner pointer halo,
///   and standard HTML5 `<video>` play/pause/timestamp/playbackRate state.
enum CoBrowseScripts {
    static let script: String = """
    (function() {
        if (window.__sideViewInstalled) return;
        window.__sideViewInstalled = true;

        var remoteSuppressUntil = 0;
        var lastScrollEmit = 0;
        var lastMediaEmit = 0;
        var pointerFadeTimer = null;
        var downX = 0, downY = 0, downAt = 0;

        function postNative(payload) {
            try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.sideView) {
                    window.webkit.messageHandlers.sideView.postMessage(payload);
                }
            } catch (e) {}
        }

        function safePlay(v, notifyIfBlocked) {
            if (!v || typeof v.play !== 'function') return;
            try {
                var p = v.play();
                if (p && typeof p.catch === 'function') {
                    p.catch(function() {
                        if (notifyIfBlocked) {
                            postNative({ type: 'autoplayBlocked' });
                        }
                    });
                }
            } catch (e) {}
        }

        function findPrimaryVideo() {
            var vids = document.querySelectorAll('video');
            var best = null;
            var bestScore = -1;
            for (var i = 0; i < vids.length; i++) {
                var v = vids[i];
                var r = v.getBoundingClientRect ? v.getBoundingClientRect() : null;
                if (!r || r.width < 120 || r.height < 80) continue;
                var score = (r.width * r.height) + (v.paused ? 0 : 1e9) + (v.readyState >= 1 ? 1e8 : 0);
                if (score > bestScore) {
                    bestScore = score;
                    best = v;
                }
            }
            return best;
        }

        function readVideoState(v) {
            if (!v) return null;
            var cur = (typeof v.currentTime === 'number' && isFinite(v.currentTime)) ? v.currentTime : 0;
            var dur = (typeof v.duration === 'number' && isFinite(v.duration)) ? v.duration : 0;
            var rate = (typeof v.playbackRate === 'number' && isFinite(v.playbackRate) && v.playbackRate > 0) ? v.playbackRate : 1.0;
            return { current: cur, duration: dur, paused: !!v.paused, rate: rate, readyState: v.readyState || 0 };
        }

        function currentScrollRatioY() {
            var docEl = document.documentElement || document.body;
            var maxScroll = Math.max(1, (docEl.scrollHeight || 0) - (window.innerHeight || 1));
            var y = window.scrollY || window.pageYOffset || 0;
            return Math.min(Math.max(y / maxScroll, 0), 1);
        }

        // 1. SPA Route Observer (main frame only)
        if (window === window.top && window.history) {
            var lastHref = window.location.href;
            function checkHref() {
                var nowHref = window.location.href;
                if (nowHref !== lastHref) {
                    lastHref = nowHref;
                    postNative({ type: 'spaNavigate', url: nowHref, title: document.title || '' });
                }
            }
            if (typeof window.history.pushState === 'function') {
                var oPush = window.history.pushState;
                window.history.pushState = function() {
                    var res = oPush.apply(this, arguments);
                    checkHref();
                    return res;
                };
            }
            if (typeof window.history.replaceState === 'function') {
                var oRep = window.history.replaceState;
                window.history.replaceState = function() {
                    var res = oRep.apply(this, arguments);
                    checkHref();
                    return res;
                };
            }
            window.addEventListener('popstate', checkHref);
        }

        // 2. Co-Browsing Scroll & Deliberate-Tap Pointer Observer (main frame only)
        if (window === window.top) {
            window.addEventListener('scroll', function() {
                var now = Date.now();
                if (now < remoteSuppressUntil || (now - lastScrollEmit) < 160) return;
                lastScrollEmit = now;
                postNative({ type: 'scroll', ratioY: currentScrollRatioY() });
            }, { passive: true });

            document.addEventListener('pointerdown', function(e) {
                downX = e.clientX || 0;
                downY = e.clientY || 0;
                downAt = Date.now();
            }, { passive: true, capture: true });

            document.addEventListener('pointerup', function(e) {
                var now = Date.now();
                if (now < remoteSuppressUntil) return;
                var dx = Math.abs((e.clientX || 0) - downX);
                var dy = Math.abs((e.clientY || 0) - downY);
                if (dx > 12 || dy > 12 || (now - downAt) > 350) return;
                var w = Math.max(window.innerWidth || 1, 1);
                var h = Math.max(window.innerHeight || 1, 1);
                postNative({
                    type: 'pointer',
                    nx: Math.min(Math.max((e.clientX || 0) / w, 0), 1),
                    ny: Math.min(Math.max((e.clientY || 0) / h, 0), 1)
                });
            }, { passive: true, capture: true });
        }

        // 3. HTML5 Video Event Observer
        function emitMedia(v, force) {
            if (!v || v.tagName !== 'VIDEO') return;
            var now = Date.now();
            if (now < remoteSuppressUntil) return;
            if (!force && (now - lastMediaEmit) < 280) return;
            lastMediaEmit = now;
            var st = readVideoState(v);
            if (!st) return;
            postNative({
                type: 'videoEvent',
                current: st.current,
                duration: st.duration,
                paused: st.paused,
                rate: st.rate
            });
        }

        document.addEventListener('play', function(e) { emitMedia(e.target, true); }, true);
        document.addEventListener('pause', function(e) { emitMedia(e.target, true); }, true);
        document.addEventListener('seeked', function(e) { emitMedia(e.target, true); }, true);
        document.addEventListener('ratechange', function(e) { emitMedia(e.target, false); }, true);
        document.addEventListener('loadedmetadata', function(e) {
            if (e.target && e.target.tagName === 'VIDEO') {
                postNative({ type: 'videoReady' });
            }
        }, true);

        // 4. Translucent Partner Pointer Halo (Figma-like co-browsing presence)
        function showPartnerPointer(nx, ny) {
            if (window !== window.top) return;
            if (typeof nx !== 'number' || typeof ny !== 'number' || nx < 0 || ny < 0) return;
            try {
                var dot = document.getElementById('__sideview_partner_dot');
                if (!dot) {
                    dot = document.createElement('div');
                    dot.id = '__sideview_partner_dot';
                    dot.style.cssText = 'position:fixed;width:26px;height:26px;margin-left:-13px;margin-top:-13px;border-radius:50%;pointer-events:none;z-index:2147483645;background:rgba(245,166,35,0.28);border:2.5px solid #F5A623;box-shadow:0 0 14px rgba(245,166,35,0.65);transition:left 0.14s ease-out,top 0.14s ease-out,opacity 0.25s ease;';
                    (document.body || document.documentElement).appendChild(dot);
                }
                dot.style.left = (nx * 100).toFixed(2) + 'vw';
                dot.style.top = (ny * 100).toFixed(2) + 'vh';
                dot.style.opacity = '1';
                if (pointerFadeTimer) clearTimeout(pointerFadeTimer);
                pointerFadeTimer = setTimeout(function() {
                    if (dot) dot.style.opacity = '0';
                }, 2400);
            } catch (e) {}
        }

        function postFrames(payload) {
            try {
                var frames = document.querySelectorAll('iframe');
                for (var i = 0; i < frames.length; i++) {
                    if (frames[i].contentWindow) frames[i].contentWindow.postMessage(payload, '*');
                }
            } catch (e) {}
        }

        function applyRemoteVideo(targetSec, shouldPause, targetRate, toleranceSec) {
            remoteSuppressUntil = Date.now() + 1200;
            var v = findPrimaryVideo();
            if (v) {
                try {
                    var tol = (typeof toleranceSec === 'number' && isFinite(toleranceSec) && toleranceSec > 0.4) ? toleranceSec : 1.8;
                    var rate = (typeof targetRate === 'number' && isFinite(targetRate) && targetRate > 0) ? Math.min(Math.max(targetRate, 0.5), 3.0) : 1.0;
                    if (Math.abs((v.playbackRate || 1.0) - rate) > 0.05) {
                        if ('preservesPitch' in v) v.preservesPitch = true;
                        if ('webkitPreservesPitch' in v) v.webkitPreservesPitch = true;
                        v.defaultPlaybackRate = rate;
                        v.playbackRate = rate;
                    }
                    if (typeof targetSec === 'number' && isFinite(targetSec) && targetSec >= 0 && v.readyState >= 1) {
                        var dur = (typeof v.duration === 'number' && isFinite(v.duration)) ? v.duration : 0;
                        var clamped = dur > 2 ? Math.min(targetSec, dur - 1) : targetSec;
                        var cur = (typeof v.currentTime === 'number' && isFinite(v.currentTime)) ? v.currentTime : 0;
                        if (Math.abs(cur - clamped) > tol) {
                            v.currentTime = clamped;
                        }
                    }
                    if (shouldPause) {
                        if (!v.paused) v.pause();
                    } else if (v.paused) {
                        safePlay(v, true);
                    }
                    return readVideoState(v);
                } catch (e) {}
            }
            postFrames({
                __sideViewRemoteVideo: {
                    targetSec: targetSec,
                    shouldPause: !!shouldPause,
                    targetRate: targetRate,
                    toleranceSec: toleranceSec
                }
            });
            return null;
        }

        function setPlaybackRateLocked(rate) {
            var clamped = Math.min(Math.max(Number(rate) || 1.0, 0.5), 3.0);
            remoteSuppressUntil = Date.now() + 900;
            var v = findPrimaryVideo();
            if (v) {
                try {
                    var wasPlaying = !v.paused && !v.ended;
                    if ('preservesPitch' in v) v.preservesPitch = true;
                    if ('webkitPreservesPitch' in v) v.webkitPreservesPitch = true;
                    if (wasPlaying) v.pause();
                    v.defaultPlaybackRate = clamped;
                    v.playbackRate = clamped;
                    if (wasPlaying) {
                        var resume = function() {
                            try { v.playbackRate = clamped; safePlay(v, false); } catch (e) {}
                        };
                        if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(resume);
                        else setTimeout(resume, 16);
                    }
                    var st = readVideoState(v);
                    if (st) { st.paused = !wasPlaying; st.rate = clamped; }
                    return st;
                } catch (e) {}
            }
            postFrames({ __sideViewSetRate: clamped });
            return null;
        }

        function enterCinemaZoomLocal() {
            if (document.getElementById('__sideview_cinema_css')) return true;
            var best = findPrimaryVideo();
            if (!best) {
                postFrames({ __sideViewCinemaZoom: true });
                return false;
            }
            best.setAttribute('data-sv-zoom', '1');
            var anc = best.parentElement;
            while (anc && anc !== document.documentElement) {
                anc.setAttribute('data-sv-anc', '1');
                anc = anc.parentElement;
            }
            var st = document.createElement('style');
            st.id = '__sideview_cinema_css';
            st.textContent = '[data-sv-anc="1"]{transform:none!important;-webkit-transform:none!important;overflow:visible!important;will-change:auto!important;isolation:auto!important;z-index:2147483646!important;} [data-sv-zoom="1"]{position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;z-index:2147483647!important;background:#000!important;object-fit:contain!important;} html,body{overflow:hidden!important;}';
            (document.head || document.documentElement).appendChild(st);
            return true;
        }

        function exitCinemaZoomLocal() {
            var css = document.getElementById('__sideview_cinema_css');
            if (css && css.parentNode) css.parentNode.removeChild(css);
            var zs = document.querySelectorAll('[data-sv-zoom="1"]');
            for (var i = 0; i < zs.length; i++) zs[i].removeAttribute('data-sv-zoom');
            var as = document.querySelectorAll('[data-sv-anc="1"]');
            for (var j = 0; j < as.length; j++) as[j].removeAttribute('data-sv-anc');
            postFrames({ __sideViewCinemaZoom: false });
            return true;
        }

        window.addEventListener('message', function(ev) {
            if (!ev || !ev.data) return;
            if (ev.data.__sideViewRemoteVideo) {
                var rv = ev.data.__sideViewRemoteVideo;
                applyRemoteVideo(rv.targetSec, rv.shouldPause, rv.targetRate, rv.toleranceSec);
            } else if (typeof ev.data.__sideViewSetRate === 'number') {
                setPlaybackRateLocked(ev.data.__sideViewSetRate);
            } else if (ev.data.__sideViewCinemaZoom === true) {
                enterCinemaZoomLocal();
            } else if (ev.data.__sideViewCinemaZoom === false) {
                exitCinemaZoomLocal();
            }
        });

        window.__sideView = {
            getSnapshot: function() {
                var v = readVideoState(findPrimaryVideo());
                return {
                    scrollY: currentScrollRatioY(),
                    hasVideo: !!v,
                    current: v ? v.current : 0,
                    duration: v ? v.duration : 0,
                    paused: v ? v.paused : false,
                    rate: v ? v.rate : 1.0
                };
            },
            applyRemoteScroll: function(ratioY) {
                if (window !== window.top) return;
                remoteSuppressUntil = Date.now() + 700;
                var docEl = document.documentElement || document.body;
                var maxScroll = Math.max(0, (docEl.scrollHeight || 0) - (window.innerHeight || 1));
                var targetY = Math.min(Math.max(ratioY, 0), 1) * maxScroll;
                if (Math.abs((window.scrollY || 0) - targetY) > 24) {
                    window.scrollTo({ top: targetY, behavior: 'auto' });
                }
            },
            showPartnerPointer: showPartnerPointer,
            applyRemoteVideo: applyRemoteVideo,
            setPlaybackRate: setPlaybackRateLocked,
            enterCinemaZoom: enterCinemaZoomLocal,
            exitCinemaZoom: exitCinemaZoomLocal
        };
    })();
    """
}
