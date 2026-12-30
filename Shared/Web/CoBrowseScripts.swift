import Foundation

/// 100% App Store compliant Co-Browsing & HTML5 Video Sync script.
/// Runs inside `WKContentWorld.defaultClient` (isolated from untrusted webpage JavaScript).
/// - ZERO video stream sniffing, ZERO downloading, ZERO ad-blocking, ZERO page-world monkey-patching.
/// - Syncs only: normalized scroll position, deliberate-tap partner pointer halo,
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

        function collectVideos(root, out, depth) {
            if (!root || depth > 4) return;
            try {
                var vids = root.querySelectorAll('video');
                for (var i = 0; i < vids.length; i++) out.push(vids[i]);
                var all = root.querySelectorAll('*');
                var limit = Math.min(all.length, 400);
                for (var j = 0; j < limit; j++) {
                    if (all[j].shadowRoot) {
                        collectVideos(all[j].shadowRoot, out, depth + 1);
                    }
                }
            } catch (e) {}
        }

        function findPrimaryVideo() {
            var vids = [];
            collectVideos(document, vids, 0);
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

        function findPrimaryVideoIframe() {
            if (window !== window.top) return null;
            var frames = document.querySelectorAll('iframe');
            var best = null;
            var bestArea = 0;
            for (var i = 0; i < frames.length; i++) {
                var f = frames[i];
                var r = f.getBoundingClientRect ? f.getBoundingClientRect() : null;
                if (!r || r.width < 200 || r.height < 120) continue;
                var area = r.width * r.height;
                if (area > bestArea) {
                    bestArea = area;
                    best = f;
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

        // 1. Co-Browsing Scroll & Deliberate-Tap Pointer Observer (main frame only)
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

        // 2. HTML5 Video Event Observer
        function emitMedia(v, force) {
            if (!v || v.tagName !== 'VIDEO') return;
            var now = Date.now();
            if (now < remoteSuppressUntil) return;
            if (!force && (now - lastMediaEmit) < 280) return;
            var primary = findPrimaryVideo();
            if (primary && v !== primary) return;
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
                var primary = findPrimaryVideo();
                if (primary && e.target === primary) {
                    postNative({ type: 'videoReady' });
                }
            }
        }, true);

        // 3. Translucent Partner Pointer Halo (co-browsing presence)
        function showPartnerPointer(nx, ny) {
            if (window !== window.top) return;
            if (typeof nx !== 'number' || typeof ny !== 'number' || !isFinite(nx) || !isFinite(ny) || nx < 0 || ny < 0) return;
            var cx = Math.min(Math.max(nx, 0), 1);
            var cy = Math.min(Math.max(ny, 0), 1);
            try {
                var dot = document.getElementById('__sideview_partner_dot');
                if (!dot) {
                    dot = document.createElement('div');
                    dot.id = '__sideview_partner_dot';
                    dot.style.cssText = 'position:fixed;width:26px;height:26px;margin-left:-13px;margin-top:-13px;border-radius:50%;pointer-events:none;z-index:2147483645;background:rgba(245,166,35,0.28);border:2.5px solid #F5A623;box-shadow:0 0 14px rgba(245,166,35,0.65);transition:left 0.14s ease-out,top 0.14s ease-out,opacity 0.25s ease;';
                    (document.body || document.documentElement).appendChild(dot);
                }
                dot.style.left = (cx * 100).toFixed(2) + 'vw';
                dot.style.top = (cy * 100).toFixed(2) + 'vh';
                dot.style.opacity = '1';
                if (pointerFadeTimer) clearTimeout(pointerFadeTimer);
                pointerFadeTimer = setTimeout(function() {
                    if (dot) dot.style.opacity = '0';
                }, 2400);
            } catch (e) {}
        }

        function postChildFrames(payload) {
            try {
                var frames = document.querySelectorAll('iframe');
                for (var i = 0; i < frames.length; i++) {
                    if (frames[i].contentWindow) frames[i].contentWindow.postMessage(payload, '*');
                }
            } catch (e) {}
        }

        function applyRemoteVideo(targetSec, shouldPause, targetRate, toleranceSec) {
            var v = findPrimaryVideo();
            if (v) {
                try {
                    var didMutate = false;
                    var tol = (typeof toleranceSec === 'number' && isFinite(toleranceSec) && toleranceSec > 0.4) ? toleranceSec : 1.8;
                    var rate = (typeof targetRate === 'number' && isFinite(targetRate) && targetRate > 0) ? Math.min(Math.max(targetRate, 0.5), 3.0) : 1.0;

                    var needsRate = Math.abs((v.playbackRate || 1.0) - rate) > 0.05;
                    var needsSeek = false;
                    var clampedTarget = 0;
                    if (typeof targetSec === 'number' && isFinite(targetSec) && targetSec >= 0 && v.readyState >= 1) {
                        var dur = (typeof v.duration === 'number' && isFinite(v.duration)) ? v.duration : 0;
                        clampedTarget = dur > 2 ? Math.min(targetSec, dur - 1) : targetSec;
                        var cur = (typeof v.currentTime === 'number' && isFinite(v.currentTime)) ? v.currentTime : 0;
                        needsSeek = Math.abs(cur - clampedTarget) > tol;
                    }
                    var needsPause = shouldPause && !v.paused;
                    var needsPlay = !shouldPause && v.paused;

                    if (needsRate || needsSeek || needsPause || needsPlay) {
                        didMutate = true;
                        remoteSuppressUntil = Date.now() + 900;
                        if (needsRate) {
                            if ('preservesPitch' in v) v.preservesPitch = true;
                            if ('webkitPreservesPitch' in v) v.webkitPreservesPitch = true;
                            v.defaultPlaybackRate = rate;
                            v.playbackRate = rate;
                        }
                        if (needsSeek) {
                            v.currentTime = clampedTarget;
                        }
                        if (needsPause) {
                            v.pause();
                        } else if (needsPlay) {
                            safePlay(v, true);
                        }
                    }
                    return { mutated: didMutate, state: readVideoState(v) };
                } catch (e) {}
            }
            if (window === window.top) {
                postChildFrames({
                    __sideViewRemoteVideo: {
                        targetSec: targetSec,
                        shouldPause: !!shouldPause,
                        targetRate: targetRate,
                        toleranceSec: toleranceSec
                    }
                });
            }
            return { mutated: false, state: null };
        }

        function setPlaybackRateLocked(rate) {
            var clamped = Math.min(Math.max(Number(rate) || 1.0, 0.5), 3.0);
            var v = findPrimaryVideo();
            if (v) {
                try {
                    remoteSuppressUntil = Date.now() + 800;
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
            if (window === window.top) {
                postChildFrames({ __sideViewSetRate: clamped });
            }
            return null;
        }

        function enterCinemaZoomLocal() {
            if (window !== window.top) return false;
            if (document.getElementById('__sideview_cinema_css')) return true;
            var target = findPrimaryVideo() || findPrimaryVideoIframe();
            if (!target) return false;

            target.setAttribute('data-sv-zoom', '1');
            var anc = target.parentElement;
            while (anc && anc !== document.documentElement) {
                anc.setAttribute('data-sv-anc', '1');
                anc = anc.parentElement;
            }
            var st = document.createElement('style');
            st.id = '__sideview_cinema_css';
            st.textContent = '[data-sv-anc="1"]{transform:none!important;-webkit-transform:none!important;filter:none!important;backdrop-filter:none!important;-webkit-backdrop-filter:none!important;perspective:none!important;contain:none!important;overflow:visible!important;will-change:auto!important;isolation:auto!important;z-index:2147483646!important;} [data-sv-zoom="1"]{position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;max-width:none!important;max-height:none!important;border:0!important;z-index:2147483647!important;background:#000!important;object-fit:contain!important;} html,body{overflow:hidden!important;}';
            (document.head || document.documentElement).appendChild(st);
            return true;
        }

        function exitCinemaZoomLocal() {
            if (window !== window.top) return true;
            var css = document.getElementById('__sideview_cinema_css');
            if (css && css.parentNode) css.parentNode.removeChild(css);
            var zs = document.querySelectorAll('[data-sv-zoom="1"]');
            for (var i = 0; i < zs.length; i++) zs[i].removeAttribute('data-sv-zoom');
            var as = document.querySelectorAll('[data-sv-anc="1"]');
            for (var j = 0; j < as.length; j++) as[j].removeAttribute('data-sv-anc');
            return true;
        }

        // Strict top->child one-way frame messaging: top frame NEVER accepts commands from untrusted child iframes.
        if (window !== window.top) {
            window.addEventListener('message', function(ev) {
                if (!ev || ev.source !== window.parent || !ev.data || typeof ev.data !== 'object') return;
                if (ev.data.__sideViewRemoteVideo) {
                    var rv = ev.data.__sideViewRemoteVideo;
                    applyRemoteVideo(rv.targetSec, rv.shouldPause, rv.targetRate, rv.toleranceSec);
                } else if (typeof ev.data.__sideViewSetRate === 'number') {
                    setPlaybackRateLocked(ev.data.__sideViewSetRate);
                }
            });
        }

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
                if (typeof ratioY !== 'number' || !isFinite(ratioY)) return;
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
