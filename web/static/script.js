/* VocaMac site behaviour.
   Every feature here is an enhancement: the page is complete without it. */

(function () {
  "use strict";

  var reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

  /* ---------- Sticky header hairline ---------- */

  var header = document.querySelector("[data-header]");

  if (header) {
    var setScrolled = function () {
      header.classList.toggle("is-scrolled", window.scrollY > 8);
    };

    setScrolled();
    window.addEventListener("scroll", setScrolled, { passive: true });
  }

  /* ---------- Mobile navigation ---------- */

  var toggle = document.querySelector("[data-nav-toggle]");
  var mobileNav = document.querySelector("[data-mobile-nav]");

  if (toggle && mobileNav) {
    var setOpen = function (open) {
      toggle.setAttribute("aria-expanded", open ? "true" : "false");
      mobileNav.hidden = !open;
    };

    setOpen(false);

    toggle.addEventListener("click", function () {
      setOpen(toggle.getAttribute("aria-expanded") !== "true");
    });

    mobileNav.addEventListener("click", function (event) {
      if (event.target.closest("a")) { setOpen(false); }
    });

    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && toggle.getAttribute("aria-expanded") === "true") {
        setOpen(false);
        toggle.focus();
      }
    });

    document.addEventListener("click", function (event) {
      if (toggle.getAttribute("aria-expanded") !== "true") { return; }
      if (toggle.contains(event.target) || mobileNav.contains(event.target)) { return; }
      setOpen(false);
    });

    window.addEventListener("resize", function () {
      if (window.innerWidth > 920) { setOpen(false); }
    });
  }

  /* ---------- Copy buttons ---------- */

  var canCopy = !!(navigator.clipboard && navigator.clipboard.writeText);
  var copyBlocks = document.querySelectorAll("[data-copy]");
  var copyStatus = null;

  if (canCopy && copyBlocks.length) {
    copyStatus = document.createElement("div");
    copyStatus.className = "sr-only";
    copyStatus.setAttribute("aria-live", "polite");
    copyStatus.setAttribute("aria-atomic", "true");
    document.body.appendChild(copyStatus);
  }

  var announceCopy = function (message) {
    if (!copyStatus) { return; }
    copyStatus.textContent = "";
    copyStatus.textContent = message;
  };

  // Generation advances on each click. Clipboard settlements and restore
  // timers ignore stale generations so out-of-order promises cannot wipe the
  // newest button or live-region feedback.
  var copyFeedbackToken = 0;
  var copyFeedbackTimer = null;
  var activeCopyButton = null;

  var restoreCopyButton = function (button) {
    button.textContent = "Copy";
    button.classList.remove("is-copied");
  };

  var clearCopyFeedbackTimer = function () {
    if (copyFeedbackTimer) {
      clearTimeout(copyFeedbackTimer);
      copyFeedbackTimer = null;
    }
  };

  var showCopyFeedback = function (button, label, token) {
    if (token !== copyFeedbackToken) { return; }
    if (activeCopyButton && activeCopyButton !== button) {
      restoreCopyButton(activeCopyButton);
    }
    activeCopyButton = button;
    button.textContent = label;
    if (label === "Copied") {
      button.classList.add("is-copied");
    } else {
      button.classList.remove("is-copied");
    }
    announceCopy(label);

    clearCopyFeedbackTimer();
    copyFeedbackTimer = setTimeout(function () {
      if (token !== copyFeedbackToken) { return; }
      restoreCopyButton(button);
      if (activeCopyButton === button) { activeCopyButton = null; }
      announceCopy("");
      copyFeedbackTimer = null;
    }, 2000);
  };

  copyBlocks.forEach(function (block) {
    var source = block.querySelector("code");
    if (!source || !canCopy) { return; }

    var button = document.createElement("button");
    button.type = "button";
    button.className = "copy-btn";
    button.textContent = "Copy";
    button.setAttribute("aria-label", "Copy commands to clipboard");

    button.addEventListener("click", function () {
      // Drop the shell prompts so the paste is runnable.
      var text = Array.prototype.map
        .call(source.childNodes, function (node) {
          return node.classList && node.classList.contains("prompt") ? "" : node.textContent;
        })
        .join("")
        .trim();

      var requestToken = ++copyFeedbackToken;
      clearCopyFeedbackTimer();

      navigator.clipboard.writeText(text).then(
        function () {
          showCopyFeedback(button, "Copied", requestToken);
        },
        function () {
          showCopyFeedback(button, "Press ⌘C", requestToken);
        }
      );
    });

    block.appendChild(button);
  });

  /* ---------- Optional reveals ---------- */

  var revealItems = document.querySelectorAll(".reveal");

  if (revealItems.length) {
    var reveal = function (element) { element.classList.add("is-visible"); };

    if (reduceMotion.matches || !("IntersectionObserver" in window)) {
      revealItems.forEach(reveal);
    } else {
      document.documentElement.classList.add("js-reveal");

      var safetyNet;

      var observer = new IntersectionObserver(
        function (entries) {
          // The observer reports, so the blanket fallback is no longer needed:
          // without this, everything below the fold un-hid after 800ms and the
          // reveal never actually played on scroll.
          clearTimeout(safetyNet);
          entries.forEach(function (entry) {
            if (!entry.isIntersecting) { return; }
            reveal(entry.target);
            observer.unobserve(entry.target);
          });
        },
        { rootMargin: "0px 0px -8% 0px", threshold: 0.05 }
      );

      revealItems.forEach(function (element) { observer.observe(element); });

      // Safety net: never leave content hidden if the observer never fires.
      safetyNet = setTimeout(function () { revealItems.forEach(reveal); }, 800);
    }
  }

  /* ---------- Table of contents highlighting ---------- */

  var toc = document.querySelector("[data-toc]");

  if (toc && "IntersectionObserver" in window) {
    var tocLinks = {};
    var headings = [];

    toc.querySelectorAll('a[href^="#"]').forEach(function (link) {
      var heading = document.getElementById(decodeURIComponent(link.hash.slice(1)));
      if (!heading) { return; }
      tocLinks[heading.id] = link;
      headings.push(heading);
    });

    if (headings.length) {
      var current = null;

      var setCurrent = function (id) {
        if (id === current) { return; }
        if (current && tocLinks[current]) { tocLinks[current].classList.remove("is-current"); }
        current = id;
        if (current && tocLinks[current]) { tocLinks[current].classList.add("is-current"); }
      };

      var visible = {};

      var tocObserver = new IntersectionObserver(
        function (entries) {
          entries.forEach(function (entry) {
            visible[entry.target.id] = entry.isIntersecting;
          });

          var first = headings.filter(function (heading) { return visible[heading.id]; })[0];
          if (first) { setCurrent(first.id); }
        },
        { rootMargin: "-12% 0px -70% 0px", threshold: 0 }
      );

      headings.forEach(function (heading) { tocObserver.observe(heading); });
      setCurrent(headings[0].id);
    }
  }

  /* ---------- Screenshot lightbox ---------- */

  var productTour = document.querySelector("[data-product-tour]");

  if (productTour) {
    var tourButtons = productTour.querySelectorAll("[data-tour-button]");
    var tourPanels = productTour.querySelectorAll("[data-tour-panel]");

    if (tourButtons.length === tourPanels.length && tourButtons.length > 0) {
      var showTourPanel = function (id) {
        tourButtons.forEach(function (button) {
          button.setAttribute("aria-pressed", button.getAttribute("aria-controls") === id ? "true" : "false");
        });
        tourPanels.forEach(function (panel) { panel.hidden = panel.id !== id; });
      };

      showTourPanel(tourButtons[0].getAttribute("aria-controls"));
      productTour.classList.add("js-tour");

      tourButtons.forEach(function (button) {
        button.addEventListener("click", function () {
          showTourPanel(button.getAttribute("aria-controls"));
        });
      });
    }
  }

  var shotImages = document.querySelectorAll(".shot-frame img, .prose img[src*='/screenshots/']");

  if (shotImages.length && typeof HTMLDialogElement === "function") {
    var lightbox = document.createElement("dialog");
    lightbox.className = "shot-lightbox";
    lightbox.setAttribute("aria-label", "Enlarged screenshot");
    lightbox.innerHTML =
      '<button type="button" class="shot-lightbox-close">Close</button>' +
      '<img alt="">' +
      '<p class="shot-lightbox-caption"><strong></strong><span></span></p>';
    document.body.appendChild(lightbox);

    var lightboxImage = lightbox.querySelector("img");
    var lightboxCaption = lightbox.querySelector(".shot-lightbox-caption");
    var lightboxTitle = lightboxCaption.querySelector("strong");
    var lightboxRest = lightboxCaption.querySelector("span");
    var lightboxClose = lightbox.querySelector(".shot-lightbox-close");

    var closeLightbox = function () {
      if (lightbox.open) { lightbox.close(); }
    };

    var openLightbox = function (img) {
      lightboxImage.src = img.currentSrc || img.src;
      lightboxImage.alt = img.alt || "";
      var title = "";
      var rest = "";
      var figure = img.closest("figure");
      if (figure) {
        var figcaption = figure.querySelector("figcaption");
        if (figcaption) {
          var heading = figcaption.querySelector("strong");
          title = heading ? heading.textContent.trim() : "";
          var clone = figcaption.cloneNode(true);
          var cloneHeading = clone.querySelector("strong");
          if (cloneHeading) { cloneHeading.remove(); }
          rest = clone.textContent.replace(/\s+/g, " ").trim();
        }
      }
      if (!title && !rest) { rest = img.alt || ""; }
      lightboxTitle.textContent = title;
      lightboxRest.textContent = rest;
      lightboxTitle.hidden = !title;
      lightboxRest.hidden = !rest;
      lightboxCaption.hidden = !title && !rest;
      lightbox.showModal();
      lightboxClose.focus();
    };

    shotImages.forEach(function (img) {
      var hit = img.closest(".shot-frame") || img;
      hit.classList.add("is-zoomable");
      hit.setAttribute("role", "button");
      hit.setAttribute("tabindex", "0");
      hit.setAttribute("aria-label", "Enlarge screenshot: " + (img.alt || "product image"));
      hit.addEventListener("click", function () { openLightbox(img); });
      hit.addEventListener("keydown", function (event) {
        if (event.key === "Enter" || event.key === " ") {
          event.preventDefault();
          openLightbox(img);
        }
      });
    });

    lightboxClose.addEventListener("click", closeLightbox);
    lightbox.addEventListener("click", function (event) {
      if (event.target === lightbox) { closeLightbox(); }
    });
  }

  /* ---------- Switches: privacy path, install method ---------- */

  // Without JavaScript every panel shows, one under the other, and the
  // controls stay hidden. Here the controls appear and one panel shows.
  document.querySelectorAll("[data-switch]").forEach(function (group) {
    var buttons = group.querySelectorAll("[data-switch-button]");
    var panels = group.querySelectorAll("[data-switch-panel]");
    var controls = group.querySelector("[data-switch-controls]");
    if (!buttons.length || buttons.length !== panels.length) { return; }

    var showPanel = function (id) {
      buttons.forEach(function (button) {
        button.setAttribute("aria-pressed", button.getAttribute("aria-controls") === id ? "true" : "false");
      });
      panels.forEach(function (panel) { panel.hidden = panel.id !== id; });
    };

    var initial = group.querySelector('[data-switch-button][aria-pressed="true"]') || buttons[0];
    showPanel(initial.getAttribute("aria-controls"));
    if (controls) { controls.hidden = false; }
    group.classList.add("js-switch");

    buttons.forEach(function (button) {
      button.addEventListener("click", function () {
        showPanel(button.getAttribute("aria-controls"));
      });
    });
  });

  /* ---------- Motion: hero scene and in-view loops ---------- */

  // Base markup and CSS are the final frame. Motion runs only while a piece is
  // on screen, the tab is visible, reduced motion is off, and Pause motion has
  // not been pressed. Without IntersectionObserver nothing moves at all.
  var demo = document.querySelector("[data-demo]");
  var animated = document.querySelectorAll("[data-animate]");
  var motionToggle = document.querySelector("[data-motion-toggle]");

  if ((demo || animated.length) && !reduceMotion.matches && "IntersectionObserver" in window) {
    var root = document.documentElement;
    var motionLabel = motionToggle ? motionToggle.querySelector("[data-motion-label]") : null;
    var motionPaused = false;

    var canAnimate = function () {
      return !reduceMotion.matches && !motionPaused && !document.hidden;
    };

    var demoState = demo ? demo.querySelector("[data-demo-state]") : null;
    var stateLabels = {
      ready: "Ready",
      listening: "Recording",
      transcribing: "Transcribing",
      typing: "Transcribing",
      done: "Text inserted"
    };
    // Phase and how long it holds, in milliseconds. "typing" lasts long
    // enough for the staggered word-in animation in style.css to finish.
    var scene = [["ready", 1100], ["listening", 2600], ["transcribing", 900], ["typing", 1900], ["done", 3200]];
    var demoTimer = null;
    var demoInView = false;

    var setPhase = function (phase) {
      demo.setAttribute("data-phase", phase);
      if (demoState) { demoState.textContent = stateLabels[phase]; }
    };

    var showFinalFrame = function () {
      clearTimeout(demoTimer);
      if (!demo) { return; }
      demo.classList.remove("is-playing");
      setPhase("done");
    };

    var runScene = function () {
      clearTimeout(demoTimer);
      if (!demo || !demoInView || !canAnimate()) {
        showFinalFrame();
        return;
      }
      demo.classList.add("is-playing");
      var step = 0;
      var next = function () {
        if (!demoInView || !canAnimate()) {
          showFinalFrame();
          return;
        }
        var current = scene[step];
        setPhase(current[0]);
        step = (step + 1) % scene.length;
        demoTimer = setTimeout(next, current[1]);
      };
      next();
    };

    // The ticker's second copy exists only while it scrolls, so readers and
    // no-JS visitors meet each engine name once.
    var setPlaying = function (node, playing) {
      if (playing && node.hasAttribute("data-ticker") && !node.querySelector(".ticker-copy")) {
        var track = node.querySelector(".ticker-track");
        if (track) {
          var copy = track.cloneNode(true);
          copy.classList.add("ticker-copy");
          copy.setAttribute("aria-hidden", "true");
          node.appendChild(copy);
        }
      }
      node.classList.toggle("is-playing", playing);
    };

    var refreshMotion = function () {
      if (root) { root.classList.toggle("motion-paused", motionPaused); }
      animated.forEach(function (node) {
        setPlaying(node, canAnimate() && node.getAttribute("data-in-view") === "true");
      });
      runScene();
    };

    var viewObserver = new IntersectionObserver(
      function (entries) {
        entries.forEach(function (entry) {
          if (entry.target === demo) {
            var wasInView = demoInView;
            demoInView = entry.isIntersecting;
            if (demoInView && !wasInView) { runScene(); }
            if (!demoInView) { showFinalFrame(); }
            return;
          }
          entry.target.setAttribute("data-in-view", entry.isIntersecting ? "true" : "false");
          setPlaying(entry.target, entry.isIntersecting && canAnimate());
        });
      },
      { threshold: 0.25 }
    );

    if (demo) { viewObserver.observe(demo); }
    animated.forEach(function (node) { viewObserver.observe(node); });

    document.addEventListener("visibilitychange", refreshMotion);
    if (reduceMotion.addEventListener) { reduceMotion.addEventListener("change", refreshMotion); }

    if (motionToggle) {
      motionToggle.hidden = false;
      motionToggle.addEventListener("click", function () {
        motionPaused = !motionPaused;
        motionToggle.setAttribute("aria-pressed", motionPaused ? "true" : "false");
        if (motionLabel) { motionLabel.textContent = motionPaused ? "Play motion" : "Pause motion"; }
        refreshMotion();
      });
    }
  }

  /* ---------- FAQ convenience ---------- */

  var faq = document.querySelector("[data-faq]");

  if (faq) {
    faq.addEventListener("toggle", function (event) {
      var target = event.target;
      if (target.tagName !== "DETAILS" || !target.open) { return; }

      faq.querySelectorAll("details[open]").forEach(function (other) {
        if (other !== target) { other.open = false; }
      });
    }, true);
  }
})();
