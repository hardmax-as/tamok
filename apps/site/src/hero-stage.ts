// Hero stage: real Tamok Workspace and Tamok for iPhone captures (Demo Mode) kept in full sync
// across Live tour, Inbox, Approve & Reply (with live iPhone -> Mac terminal typing), and Diff & CI.
type View = "tour" | "inbox" | "approve" | "diff";
type MacLayer = "terminal" | "inbox" | "diff";
type State = "idle" | "waiting" | "allowed" | "denied" | "replying" | "sent";

interface Step {
  mac: MacLayer;
  caption: string;
  link: string;
  callout: string;
  tone: "calm" | "needs" | "ok" | "stop";
  dwell: number;
}

const STEPS: Record<View, Step> = {
  tour: {
    mac: "terminal",
    caption:
      "Real Demo Mode recording: open a waiting Claude session on iPhone while it runs locally in rosta on your Mac.",
    link: "Tailscale · direct · 12 ms",
    callout: "polar-ui · fix/login-redirect · live in rosta",
    tone: "calm",
    dwell: 16000,
  },
  inbox: {
    mac: "inbox",
    caption:
      "Inbox stays in lockstep on Mac and iPhone — every agent grouped by Needs you, Working, Failed, and Idle.",
    link: "2 sessions need you · synced Mac ↔ iPhone",
    callout: "Workspace Inbox · Fix login redirect loop waiting",
    tone: "needs",
    dwell: 5400,
  },
  approve: {
    mac: "terminal",
    caption:
      "Tap Allow once or Deny — or type into the iPhone reply box and watch your text mirror live into the Mac terminal.",
    link: "Waiting for your tap · live typing ready",
    callout: "Claude paused · tap Allow or type on iPhone",
    tone: "needs",
    dwell: 7600,
  },
  diff: {
    mac: "diff",
    caption:
      "Review syntax-highlighted diffs, inline comments, and PR #128 CI checks on both Mac and iPhone.",
    link: "PR #128 · lint ✓ · unit ✓ · e2e running",
    callout: "Changes & Diff · src/auth/redirect.ts (+7 −2)",
    tone: "ok",
    dwell: 5600,
  },
};
const ORDER: View[] = ["tour", "inbox", "approve", "diff"];

const stage = document.querySelector<HTMLElement>("#hero-stage");

if (stage) {
  const q = <T extends Element>(sel: string) => stage.querySelector<T>(sel)!;
  const stepButtons = Array.from(
    stage.querySelectorAll<HTMLButtonElement>("[data-hs-step]"),
  );
  const videos = Array.from(
    stage.querySelectorAll<HTMLVideoElement>("[data-hs-video]"),
  );
  const playButton = q<HTMLButtonElement>("[data-hs-play]");
  const allowButton = q<HTMLButtonElement>("[data-hs-allow]");
  const denyButton = q<HTMLButtonElement>("[data-hs-deny]");
  const replyModeButton = stage.querySelector<HTMLButtonElement>("[data-hs-open-reply]");
  const replyForm = stage.querySelector<HTMLFormElement>("[data-hs-reply-form]");
  const replyInput = stage.querySelector<HTMLInputElement>("[data-hs-reply-input]");
  const quickChips = Array.from(
    stage.querySelectorAll<HTMLButtonElement>("[data-hs-quick]"),
  );
  const macLiveLine = stage.querySelector<HTMLElement>("[data-hs-mac-live]");
  const macLiveText = stage.querySelector<HTMLElement>("[data-hs-mac-live-text]");
  const macReplyLog = stage.querySelector<HTMLElement>("[data-hs-mac-reply-log]");
  const phoneSentBubble = stage.querySelector<HTMLElement>("[data-hs-phone-sent]");
  const toast = q<HTMLElement>("[data-hs-toast]");
  const caption = q<HTMLElement>("[data-hs-caption]");
  const linkText = q<HTMLElement>("[data-hs-link-text]");
  const calloutText = q<HTMLElement>("[data-hs-callout-text]");
  const motionButton = document.querySelector<HTMLButtonElement>("#motion");
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");

  let view: View = "tour";
  let state: State = "idle";
  let autoCycle = true;
  let inView = true;
  let timer = 0;
  let followUp = 0;
  let typingTimer = 0;
  let playRefused = false;

  const motionOn = () =>
    !reduced.matches &&
    (motionButton ? motionButton.getAttribute("aria-pressed") !== "false" : true);
  const scene = () =>
    document.documentElement.dataset.scene === "dawn" ? "dawn" : "night";
  const activeVideo = () =>
    videos.find((v) =>
      v.classList.contains(scene() === "dawn" ? "media-dawn" : "media-night"),
    )!;

  function setTone(step: Pick<Step, "callout" | "link" | "tone">) {
    stage!.dataset.tone = step.tone;
    calloutText.textContent = step.callout;
    linkText.textContent = step.link;
  }

  function clearLiveMirror() {
    window.clearInterval(typingTimer);
    if (replyInput) replyInput.value = "";
    if (macLiveText) macLiveText.textContent = "";
    if (macLiveLine) macLiveLine.hidden = true;
    if (macReplyLog) {
      macReplyLog.textContent = "";
      macReplyLog.hidden = true;
    }
    if (phoneSentBubble) {
      phoneSentBubble.textContent = "";
      phoneSentBubble.hidden = true;
    }
  }

  function mirrorDraftToMac(text: string) {
    if (!macLiveLine || !macLiveText) return;
    const trimmed = text.slice(0, 64);
    macLiveText.textContent = trimmed;
    macLiveLine.hidden = trimmed.length === 0 && state !== "replying";
    if (trimmed.length > 0) {
      setTone({
        link: "Live typing → Mac terminal · Tailscale",
        callout: `Mirroring from iPhone: "${trimmed.slice(0, 28)}${trimmed.length > 28 ? "…" : ""}"`,
        tone: "ok",
      });
    }
  }

  function syncVideo() {
    const target = activeVideo();
    const shouldPlay = view === "tour" && motionOn() && inView && !document.hidden;
    for (const video of videos) {
      if (video !== target && !video.paused) video.pause();
    }
    target.loop = !autoCycle;
    playButton.hidden = view !== "tour" || (motionOn() && !playRefused);
    if (shouldPlay) {
      if (target.preload === "none") target.preload = "metadata";
      target.play().then(
        () => (playButton.hidden = true),
        () => {
          playRefused = true;
          playButton.hidden = view !== "tour";
        },
      );
    } else if (!target.paused) {
      target.pause();
    }
  }

  function schedule() {
    window.clearTimeout(timer);
    if (!autoCycle || !motionOn() || !inView) return;
    timer = window.setTimeout(() => {
      const next = ORDER[(ORDER.indexOf(view) + 1) % ORDER.length]!;
      show(next);
    }, STEPS[view].dwell);
  }

  function show(next: View) {
    window.clearTimeout(followUp);
    clearLiveMirror();
    view = next;
    const step = STEPS[next];
    stage!.dataset.view = next;
    stage!.dataset.mac = step.mac;
    state = next === "approve" ? "waiting" : "idle";
    stage!.dataset.state = state;
    toast.textContent = "";
    setTone(step);
    caption.textContent = step.caption;
    for (const button of stepButtons) {
      button.setAttribute("aria-pressed", String(button.dataset.hsStep === next));
    }
    const interactive = next === "approve";
    allowButton.tabIndex = interactive ? 0 : -1;
    denyButton.tabIndex = interactive ? 0 : -1;
    if (replyModeButton) replyModeButton.tabIndex = interactive ? 0 : -1;
    if (next === "tour") {
      const video = activeVideo();
      if (autoCycle && video.readyState > 0) video.currentTime = 0;
    }
    syncVideo();
    schedule();
  }

  function stopAuto() {
    autoCycle = false;
    window.clearTimeout(timer);
  }

  function signal() {
    stage!.classList.remove("is-signal");
    void stage!.offsetWidth;
    stage!.classList.add("is-signal");
  }

  function enterReplyMode(focusField = true) {
    stopAuto();
    window.clearTimeout(followUp);
    if (view !== "approve") show("approve");
    state = "replying";
    stage!.dataset.state = state;
    toast.textContent = "";
    if (macLiveLine) macLiveLine.hidden = false;
    setTone({
      link: "Live typing active · keystrokes mirror to Mac",
      callout: "Type on iPhone — watch it appear in Mac terminal",
      tone: "ok",
    });
    caption.textContent =
      "Type in the iPhone composer (or pick a quick prompt) — every character mirrors live into the Mac terminal prompt. Enter sends it.";
    if (focusField && replyInput) {
      replyInput.focus({ preventScroll: true });
    }
  }

  function submitReply(rawText: string) {
    const text = rawText.trim().slice(0, 64);
    if (!text) return;
    stopAuto();
    window.clearInterval(typingTimer);
    state = "sent";
    stage!.dataset.state = state;
    signal();
    if (replyInput) replyInput.value = "";
    if (macLiveLine) macLiveLine.hidden = true;
    if (macLiveText) macLiveText.textContent = "";
    if (phoneSentBubble) {
      phoneSentBubble.textContent = text;
      phoneSentBubble.hidden = false;
    }
    if (macReplyLog) {
      macReplyLog.textContent = `> ${text}\n● Claude running on Mac · updating src/auth/redirect.ts…`;
      macReplyLog.hidden = false;
    }
    toast.textContent = "Sent to Mac · Claude is running it now";
    setTone({
      link: "Reply → Mac terminal · 12 ms over Tailscale",
      callout: "Delivered from iPhone · Claude working in rosta",
      tone: "ok",
    });
  }

  function typeAnimatedPrompt(promptText: string) {
    enterReplyMode(false);
    window.clearInterval(typingTimer);
    if (reduced.matches) {
      if (replyInput) replyInput.value = promptText;
      mirrorDraftToMac(promptText);
      return;
    }
    let idx = 0;
    typingTimer = window.setInterval(() => {
      idx += 1;
      const slice = promptText.slice(0, idx);
      if (replyInput) replyInput.value = slice;
      mirrorDraftToMac(slice);
      if (idx >= promptText.length) {
        window.clearInterval(typingTimer);
        followUp = window.setTimeout(() => submitReply(promptText), 650);
      }
    }, 34);
  }

  function decide(allow: boolean) {
    if (state !== "waiting") return;
    stopAuto();
    state = allow ? "allowed" : "denied";
    stage!.dataset.state = state;
    signal();
    if (allow) {
      toast.textContent = "Allowed once · running on your Mac";
      if (macReplyLog) {
        macReplyLog.textContent = "✓ Allowed once from iPhone · 48 tests passed (2.4 s)";
        macReplyLog.hidden = false;
      }
      setTone({
        link: "Allow once → Mac · 12 ms over Tailscale",
        callout: "Allowed from iPhone · running tests in rosta",
        tone: "ok",
      });
      followUp = window.setTimeout(
        () => {
          enterReplyMode(false);
          if (macReplyLog) {
            macReplyLog.textContent = "✓ 48 tests passed — ready for your next reply from iPhone";
            macReplyLog.hidden = false;
          }
        },
        reduced.matches ? 900 : 1600,
      );
    } else {
      toast.textContent = "Denied · the command never ran";
      if (macReplyLog) {
        macReplyLog.textContent = "✕ Denied on iPhone · command blocked before execution";
        macReplyLog.hidden = false;
      }
      setTone({
        link: "Deny → Mac · blocked before running",
        callout: "Denied on iPhone · nothing ran",
        tone: "stop",
      });
    }
  }

  for (const button of stepButtons) {
    button.addEventListener("click", () => {
      stopAuto();
      show(button.dataset.hsStep as View);
    });
  }
  allowButton.addEventListener("click", () => decide(true));
  denyButton.addEventListener("click", () => decide(false));
  replyModeButton?.addEventListener("click", () => enterReplyMode(true));

  replyInput?.addEventListener("focus", () => {
    stopAuto();
    if (state !== "replying") enterReplyMode(false);
  });
  replyInput?.addEventListener("input", () => {
    window.clearInterval(typingTimer);
    if (state !== "replying") {
      state = "replying";
      stage!.dataset.state = state;
    }
    mirrorDraftToMac(replyInput.value);
  });
  replyForm?.addEventListener("submit", (event) => {
    event.preventDefault();
    if (replyInput) submitReply(replyInput.value);
  });
  for (const chip of quickChips) {
    chip.addEventListener("click", () => {
      const prompt = chip.dataset.hsQuick ?? "";
      if (prompt) typeAnimatedPrompt(prompt);
    });
  }

  playButton.addEventListener("click", () => {
    stopAuto();
    const video = activeVideo();
    video.loop = true;
    if (video.preload === "none") video.preload = "metadata";
    video.play().then(
      () => (playButton.hidden = true),
      () => {},
    );
  });
  for (const video of videos) {
    video.addEventListener("ended", () => {
      if (autoCycle && view === "tour") show("inbox");
    });
  }

  let lastScene = scene();
  new MutationObserver(() => {
    const now = scene();
    if (now === lastScene) return;
    const from = videos.find((v) =>
      v.classList.contains(lastScene === "dawn" ? "media-dawn" : "media-night"),
    );
    lastScene = now;
    const to = activeVideo();
    if (from && to !== from && from.readyState > 0) {
      if (to.preload === "none") to.preload = "metadata";
      const time = from.currentTime;
      const apply = () => {
        try {
          to.currentTime = Math.min(time, (to.duration || time) - 0.1);
        } catch {
          // Seeking before metadata is ready is harmless.
        }
      };
      if (to.readyState > 0) apply();
      else to.addEventListener("loadedmetadata", apply, { once: true });
    }
    syncVideo();
  }).observe(document.documentElement, {
    attributes: true,
    attributeFilter: ["data-scene"],
  });

  const onMotion = () => {
    if (!motionOn()) window.clearTimeout(timer);
    syncVideo();
    schedule();
  };
  motionButton?.addEventListener("click", () => window.setTimeout(onMotion, 0));
  reduced.addEventListener("change", onMotion);
  document.addEventListener("visibilitychange", syncVideo);

  new IntersectionObserver(
    ([entry]) => {
      inView = entry?.isIntersecting ?? true;
      syncVideo();
      schedule();
    },
    { threshold: 0.12 },
  ).observe(stage);

  show("tour");
}
