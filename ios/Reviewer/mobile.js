// Copyright: Anki Software, LLC and contributors
// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
(() => {
    const native = (action, fields = {}) => window.webkit.messageHandlers.review.postMessage({ action, ...fields });
    const replay = document.getElementById("replay");
    const error = document.getElementById("media-error");
    const videoArea = document.getElementById("mobile-video");
    let current;
    let answering = false;
    let generation = 0;
    let playback = 0;
    let stopVideo = () => {};

    function stopPlayback() {
        playback++;
        stopVideo();
        stopVideo = () => {};
        videoArea.replaceChildren();
        void native("stop");
    }

    function videoClip(filename) {
        return /\.(mp4|mov|m4v|webm|ogv|mkv|avi)$/i.test(filename);
    }

    function playVideo(filename) {
        return new Promise((resolve, reject) => {
            const video = document.createElement("video");
            video.controls = true;
            video.playsInline = true;
            video.src = encodeURIComponent(filename);
            videoArea.replaceChildren(video);
            video.onended = resolve;
            video.onerror = () => reject(new Error("Video could not be played."));
            stopVideo = () => {
                video.pause();
                resolve();
            };
            video.play().catch(reject);
        });
    }

    async function play(queue) {
        stopPlayback();
        const token = playback;
        error.textContent = "";
        for (const [side, index] of queue) {
            if (token !== playback) { return; }
            const clip = (side === "q" ? current.front : current.back).clips[index];
            try {
                if (clip.filename && videoClip(clip.filename)) { await playVideo(clip.filename); }
                else { await native("play", { side, index }); }
            } catch (reason) {
                if (token === playback) {
                    error.textContent = clip.filename
                        ? "Couldn’t play " + clip.filename + ". Check that media sync has finished."
                        : String(reason);
                }
            }
        }
    }

    function queue(side) {
        return (side === "q" ? current.front : current.back).clips.map((_, index) => [side, index]);
    }

    function replayAll() {
        const tracks = answering ? queue("a") : queue("q");
        if (answering && current.replayQuestion) { tracks.unshift(...queue("q")); }
        void play(tracks);
    }

    replay.onclick = replayAll;
    window.bridgeCommand = window.pycmd = (command, callback) => {
        const match = /^play:([qa]):(\d+)$/.exec(command);
        if (match) { void play([[match[1], Number(match[2])]]); }
        else if (command === "ans") { void native("answer"); }
        else if (command === "replay") { replayAll(); }
        if (typeof callback === "function") { callback(null); }
    };

    function controls(html) {
        return html.replace(/\[anki:play:([qa]):(\d+)\]/g, (_, side, index) => {
            if (current.hidePlayButtons) { return ""; }
            return `<a class="replay-button soundLink" href="#" aria-label="Play recording"
                onclick="pycmd('play:${side}:${index}'); return false;" draggable="false">
                <svg viewBox="0 0 64 64" aria-hidden="true"><circle cx="32" cy="32" r="29"/>
                <path d="M25 18v28l22-14z"/></svg></a>`;
        });
    }

    // Use the desktop update path for template scripts, image occlusion,
    // MathJax and onUpdateHook/onShownHook. Native owns collection and audio.
    window.showMobileCard = (card, answer) => {
        const token = ++generation;
        const typed = document.querySelector("input#typeans")?.value || "";
        stopPlayback();
        current = card;
        answering = answer;
        window.ankiPlatform = "ios";
        const bodyClass = "card card" + card.ordinal;
        document.body.className = bodyClass;
        _drawFlag(card.flag);
        _drawMark(card.marked);
        document.getElementById("notetype-css").textContent = card.css;
        error.textContent = "";
        const side = answer ? card.back : card.front;
        replay.hidden = !(side.clips.length || (answer && card.replayQuestion && card.front.clips.length));
        _queueAction(async () => {
            if (token !== generation) { return; }
            try {
                let replacement = "";
                if (card.typing?.expected) {
                    replacement = answer
                        ? await native("compare", { typed })
                        : "<input type=\"text\" id=\"typeans\" autocapitalize=\"off\" autocomplete=\"off\" autocorrect=\"off\">";
                }
                let html = side.html;
                if (answer && replacement && html.includes("<hr id=answer>") && html.includes("[[type:")) {
                    html = html.replace("<hr id=answer>", "");
                    replacement = "<hr id=answer>" + replacement;
                }
                html = controls(html.replace(/\[\[type:[^\]]+\]\]/g, () => replacement));
                await _updateQA(html, null, () => {
                    const input = document.querySelector("input#typeans");
                    if (input && card.typing) {
                        input.style.fontFamily = card.typing.font;
                        input.style.fontSize = card.typing.size + "px";
                        input.onkeydown = e => {
                            if (e.key === "Enter" && !e.isComposing) { void native("answer"); }
                        };
                    }
                }, () => {
                    if (generation !== token) { return; }
                    if (answer) { document.getElementById("answer")?.scrollIntoView(); }
                    else { window.scrollTo(0, 0); }
                    if (card.autoplay) { void play(queue(answer ? "a" : "q")); }
                });
            } catch (reason) {
                if (generation === token) { error.textContent = String(reason); }
            }
        });
    };
})();
