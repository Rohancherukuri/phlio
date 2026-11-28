// Phlio website behaviour: reveals, hero tilt, nav, downloads, toast, QR.
(() => {
  const cfg = window.PHLIO || {};
  const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => [...r.querySelectorAll(s)];

  // -- Starfield -------------------------------------------------------------------------
  const stars = $(".stars");
  if (stars) {
    const n = window.innerWidth < 600 ? 22 : 44;
    for (let i = 0; i < n; i++) {
      const s = document.createElement("i");
      if (i % 9 === 0) s.className = "plus";
      s.style.cssText = `left:${Math.random() * 100}%;top:${Math.random() * 100}%;--s:${(Math.random() * 3 + 2).toFixed(1)}px;` +
        `--o:${(Math.random() * 0.18 + 0.06).toFixed(2)};--t:${(Math.random() * 20 + 18).toFixed(0)}s;` +
        `animation-delay:-${(Math.random() * 20).toFixed(1)}s`;
      stars.appendChild(s);
    }
  }

  // -- Reveal on scroll ----------------------------------------------------------------------
  const io = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (e.isIntersecting) {
        e.target.classList.add("in");
        io.unobserve(e.target);
      }
    }
  }, { threshold: 0.18, rootMargin: "0px 0px -6% 0px" });
  $$(".reveal").forEach((el) => (reduce ? el.classList.add("in") : io.observe(el)));

  // -- Nav: solid once you scroll; mobile sheet ------------------------------------------
  const nav = $("#nav");
  const onScroll = () => nav.classList.toggle("solid", window.scrollY > 24);
  onScroll();
  window.addEventListener("scroll", onScroll, { passive: true });

  const menu = $("#menuBtn"), sheet = $("#sheet");
  const setMenu = (open) => {
    menu.setAttribute("aria-expanded", String(open));
    menu.setAttribute("aria-label", open ? "Close menu" : "Open menu");
    sheet.hidden = !open;
    document.body.style.overflow = open ? "hidden" : "";
    nav.classList.toggle("solid", open || window.scrollY > 24);
  };
  menu.addEventListener("click", () => setMenu(menu.getAttribute("aria-expanded") !== "true"));
  $$("#sheet a").forEach((a) => a.addEventListener("click", () => setMenu(false)));
  window.addEventListener("keydown", (e) => e.key === "Escape" && setMenu(false));

  // -- Hero: phones tilt toward the pointer ----------------------------------------------
  const phones = $("#phones");
  if (phones && !reduce && window.matchMedia("(pointer: fine)").matches) {
    const hero = $(".hero");
    hero.addEventListener("pointermove", (e) => {
      const r = hero.getBoundingClientRect();
      const x = (e.clientX - r.left) / r.width - 0.5, y = (e.clientY - r.top) / r.height - 0.5;
      phones.style.setProperty("--ry", `${(x * 10).toFixed(2)}deg`);
      phones.style.setProperty("--rx", `${(-y * 8).toFixed(2)}deg`);
    });
    hero.addEventListener("pointerleave", () => {
      phones.style.setProperty("--ry", "0deg");
      phones.style.setProperty("--rx", "0deg");
    });
  }

  // -- Toast ---------------------------------------------------------------------------------
  const toast = $("#toast"), toastText = $("#toastText");
  let toastTimer;
  const say = (text, ms = 3800) => {
    toastText.textContent = text;
    toast.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toast.classList.remove("show"), ms);
  };

  // -- Downloads -----------------------------------------------------------------------------
  const apk = new URL(cfg.apkUrl || "downloads/phlio.apk", location.href).href;
  const ua = navigator.userAgent || "";
  const isIOS = /iPhone|iPad|iPod/i.test(ua) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
  const isAndroid = /Android/i.test(ua);
  $$(".js-version").forEach((el) => (el.textContent = `${cfg.minAndroid || "Android 8.0 or later"} · v${cfg.version || "0.1.0"}`));

  let available = null; // null = not checked yet
  const sameOrigin = new URL(apk).origin === location.origin;
  const check = async () => {
    if (available !== null) return available;
    if (!sameOrigin || location.protocol === "file:") return (available = true); // can't check other hosts; just try
    try {
      const r = await fetch(apk, { method: "HEAD", cache: "no-store" });
      available = r.ok;
    } catch { available = false; }
    return available;
  };

  $$(".js-android[data-apk]").forEach((a) => {
    a.href = apk;
    a.setAttribute("download", cfg.apkName || "Phlio.apk");
    a.addEventListener("click", async (e) => {
      e.preventDefault();
      if (isIOS) return say("This download is for Android phones. Phlio for iPhone is coming soon!");
      if (!(await check())) return say("The Android app is almost ready. Check back very soon!");
      say(isAndroid ? "Downloading Phlio… open it when it's done to install." : "Downloading the APK. Send it to your Android phone, or scan the QR code.");
      const link = document.createElement("a");
      link.href = apk;
      link.download = cfg.apkName || "Phlio.apk";
      document.body.appendChild(link);
      link.click();
      link.remove();
    });
  });
  $$(".js-ios").forEach((b) => b.addEventListener("click", () => say("Phlio for iPhone is coming soon. Foxy's on it!")));

  // On an iPhone, say so up front.
  if (isIOS) $$(".js-ios").forEach((b) => (b.innerHTML = b.innerHTML.replace("iPhone · soon", "iPhone · coming soon")));

  // -- QR code to the APK (desktop) ----------------------------------------------------------
  const drawQR = () => {
    const box = $("#qr");
    if (!box || typeof window.qrcode !== "function") { $("#qrCard")?.remove(); return; }
    const qr = window.qrcode(0, "M");
    qr.addData(apk);
    qr.make();
    box.innerHTML = qr.createSvgTag({ cellSize: 6, margin: 0, scalable: true });
  };
  if (document.readyState === "complete") drawQR(); else window.addEventListener("load", drawQR);

  // -- Foxy video: play while visible, pause button -------------------------------------
  const video = $("#foxyVideo"), play = $("#playBtn");
  if (video) {
    let userPaused = false;
    const vio = new IntersectionObserver(([e]) => {
      if (e.isIntersecting && !userPaused && !reduce) video.play().catch(() => {});
      else video.pause();
    }, { threshold: 0.3 });
    vio.observe(video);
    if (reduce) play.classList.add("paused");
    play.addEventListener("click", () => {
      if (video.paused) { userPaused = false; video.play().catch(() => {}); play.classList.remove("paused"); play.setAttribute("aria-label", "Pause Foxy's dance"); }
      else { userPaused = true; video.pause(); play.classList.add("paused"); play.setAttribute("aria-label", "Play Foxy's dance"); }
    });
  }

  $("#year").textContent = new Date().getFullYear();
})();
