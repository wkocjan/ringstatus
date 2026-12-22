// The hero panel as a working demo of the app: the same sample week, menus and breaks as the fixtures in OuraStore.swift.
addEventListener("DOMContentLoaded", () => {
  const $ = (selector, root = document) => root.querySelector(selector);
  const svg = (inner, viewBox = "0 0 24 24", className = "") => `<svg class="${className}" viewBox="${viewBox}" aria-hidden="true">${inner}</svg>`;
  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;

  const panel = $("#panel");
  const ringItem = $("#ring-item");
  const gear = $("#gear");
  const menu = $("#gear-menu");
  const home = $("#p-body");
  const breakView = $("#p-break");
  const signedOut = $("#p-signed-out");

  // Dates and times as the visitor's own Mac shows them, in English like the app.
  const locale = navigator.language.startsWith("en") ? navigator.language : "en-GB";
  const clock = $(".clock");
  const tick = () => {
    const now = new Date();
    const date = now.toLocaleDateString(locale, { weekday: "short", day: "numeric", month: "short" }).replaceAll(",", "");
    clock.textContent = `${date}\u2002${now.toLocaleTimeString(locale, { hour: "numeric", minute: "2-digit" })}`;
    setTimeout(tick, 60000 - (now % 60000));
  };
  tick();

  // Seven days ending today.
  const weekdays = Array.from({ length: 7 }, (_, index) => {
    const day = new Date();
    day.setDate(day.getDate() - 6 + index);
    return day.toLocaleDateString("en", { weekday: "long" });
  });
  const metrics = [
    { title: "Readiness", color: "var(--readiness)", values: [78, 84, 71, 80, 86, 75, 82] },
    { title: "Sleep", color: "var(--sleep)", values: [81, 88, 66, 79, 85, 72, 84] },
    { title: "Activity", color: "var(--activity)", values: [74, 69, 82, 90, 77, 68, 71] },
  ];

  // Same maths as Sparkline in MenuPanel.swift: 64 × 18, range min−4 to max+4.
  const sparkPoint = (values, index) => {
    const low = Math.min(...values) - 4, high = Math.max(...values) + 4;
    return [index * 64 / (values.length - 1), 2 + 14 * (1 - (values[index] - low) / (high - low))];
  };

  for (const metric of metrics) {
    const last = metric.values.length - 1;
    const line = metric.values.map((_, i) => sparkPoint(metric.values, i).map((n) => n.toFixed(1)).join(",")).join(" ");
    const column = document.createElement("div");
    column.className = "score";
    column.style.setProperty("--tone", metric.color);
    column.innerHTML = `
      <div class="score-ring">${svg('<circle class="track" cx="29" cy="29" r="24"/><circle class="value" cx="29" cy="29" r="24" pathLength="100"/>', "0 0 58 58")}<span></span></div>
      <span class="caption"></span>
      <div class="spark">${svg(`<polyline points="${line}"/><circle r="2.5"/>`, "0 0 64 18")}</div>`;
    $("#scores").append(column);

    const ringValue = $(".value", column), number = $(".score-ring span", column), caption = $(".caption", column), dot = $(".spark circle", column);
    const show = (index) => {
      const score = metric.values[index];
      ringValue.style.strokeDasharray = `${score} 100`;
      number.textContent = score;
      caption.textContent = index === last ? metric.title : weekdays[index];
      column.classList.toggle("is-past", index !== last);
      const [x, y] = sparkPoint(metric.values, index);
      dot.setAttribute("cx", x);
      dot.setAttribute("cy", y);
    };
    show(last);

    const spark = $(".spark", column);
    spark.addEventListener("pointermove", (event) => {
      const box = spark.getBoundingClientRect();
      show(Math.min(last, Math.max(0, Math.floor((event.clientX - box.left) / box.width * metric.values.length))));
    });
    spark.addEventListener("pointerleave", () => show(last));
  }

  // Panel and menu.

  const setPanelOpen = (open) => {
    if (!open) { setMenuOpen(false); if (!breakView.hidden) showView(home); }
    panel.classList.toggle("is-closed", !open);
    panel.inert = !open;
    ringItem.setAttribute("aria-expanded", open);
  };
  const isPanelOpen = () => !panel.classList.contains("is-closed");

  const setMenuOpen = (open) => {
    menu.hidden = !open;
    gear.setAttribute("aria-expanded", open);
    // The menu itself, as focus on its first item would open the submenu.
    if (open) menu.focus({ preventScroll: true });
  };

  ringItem.addEventListener("click", () => setPanelOpen(!isPanelOpen()));
  gear.addEventListener("click", () => setMenuOpen(menu.hidden));

  document.addEventListener("click", (event) => {
    if (!menu.hidden && !event.target.closest(".gear-wrap")) setMenuOpen(false);
  });
  document.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    if (!menu.hidden) { setMenuOpen(false); gear.focus(); }
    else if (panel.contains(document.activeElement)) { setPanelOpen(false); ringItem.focus(); }
  });

  // Arrow keys move through the menu, as in a native one.
  menu.addEventListener("keydown", (event) => {
    if (!["ArrowDown", "ArrowUp"].includes(event.key)) return;
    event.preventDefault();
    const items = [...event.target.closest(".menu").querySelectorAll(":scope > button, :scope > .sub > button")];
    const index = items.indexOf(event.target);
    const next = event.key === "ArrowDown" ? index + 1 : (index < 0 ? items.length : index) - 1;
    items[(next + items.length) % items.length]?.focus();
  });

  let finishBreak = () => {};
  panel.addEventListener("click", (event) => {
    const control = event.target.closest("button");
    if (!control) return;
    if (control.dataset.exercise) { setMenuOpen(false); startBreak(control.dataset.exercise); return; }
    switch (control.dataset.action) {
      case "breathe": setMenuOpen(false); startBreak(); break;
      case "exercise-menu": control.nextElementSibling.querySelector("button").focus(); break;
      case "toggle": control.setAttribute("aria-checked", control.getAttribute("aria-checked") !== "true"); break;
      case "sign-out": setMenuOpen(false); showView(signedOut); break;
      case "sign-in": case "end": showView(home); break;
      case "done": finishBreak(); break;
      case "close": setMenuOpen(false); break;
      case "quit": setPanelOpen(false); ringItem.focus(); break;
      case "dismiss": $("#now").remove(); break;
    }
  });

  let stopBreak = () => {};
  const showView = (view) => {
    stopBreak();
    for (const each of [home, breakView, signedOut]) each.hidden = each !== view;
    panel.classList.toggle("is-signed-out", view === signedOut);
  };

  // Breaks, ported from Breaks.swift.

  const exercises = {
    squats: { goal: "10 squats", head: [13, 4.5], limbs: ["11.5,8 7,13.5 14,14 13,20.5 16,20.5", "11.5,8.5 19,9.5"] },
    pushUps: { goal: "10 push-ups", head: [20, 9], limbs: ["17,11.5 2.5,17.5", "17,11.5 17,19.5"] },
    plank: { goal: "30s plank", head: [20, 12.5], limbs: ["17,15 2.5,18.5", "17,15 16.5,19.5 21,19.5"], seconds: 30 },
  };
  const doneLines = {
    breathe: ["Feeling better, right?", "Good reset.", "That was a good minute.", "Calmer already.", "Easier now?"],
    move: ["Blood’s moving again.", "Feeling better, right?", "That counts. Nice.", "Wide awake now.", "Good one."],
  };
  const countdown = (seconds) => { const whole = Math.ceil(seconds); return `${Math.floor(whole / 60)}:${String(whole % 60).padStart(2, "0")}`; };
  const chip = (label, action) => `<button type="button" class="chip" data-action="${action}">${label}</button>`;
  const setText = (element, text) => { if (element.textContent !== text) element.textContent = text; };

  // No exercise means a breathing break.
  function startBreak(exercise) {
    showView(breakView);
    const item = exercises[exercise];
    const kind = item ? "move" : "breathe";
    const total = item ? item.seconds : 60;
    const startedAt = performance.now();

    breakView.innerHTML = `
      <div class="break-run is-${kind}">
        <div class="break-symbol">
          ${item
            ? (total ? svg('<circle cx="62" cy="62" r="59" pathLength="100"/>', "0 0 124 124", "timer") : "")
              + svg(item.limbs.map((points) => `<polyline points="${points}"/>`).join("") + `<circle cx="${item.head[0]}" cy="${item.head[1]}" r="2.3"/>`, undefined, "figure")
            : '<i class="breath"></i><b class="breath-text">Breathe in</b>'}
        </div>
        ${item ? `<b class="goal">${item.goal}</b>` : ""}
        ${total ? '<span class="left"></span>' : ""}
        <div class="chips">${item ? chip("Done", "done") + chip("Skip", "end") : chip("Stop", "end")}</div>
      </div>`;

    const left = $(".left", breakView), breath = $(".breath", breakView), breathText = $(".breath-text", breakView), timer = $(".timer circle", breakView);
    let frame = 0, closeTimer = 0, finished = false;
    const tick = (now) => {
      const elapsed = (now - startedAt) / 1000;
      const remaining = Math.max(0, total - elapsed);
      setText(left, countdown(remaining));
      if (timer) timer.style.strokeDasharray = `${remaining / total * 100} 100`;
      if (breath) {
        const cycle = elapsed % 10, inhaling = cycle < 4;
        const progress = inhaling ? cycle / 4 : 1 - (cycle - 4) / 6;
        breath.style.transform = `scale(${reduceMotion ? 0.7 : 0.45 + 0.55 * (0.5 - Math.cos(progress * Math.PI) / 2)})`;
        setText(breathText, inhaling ? "Breathe in" : "Breathe out");
      }
      if (remaining === 0) finishBreak();
      else frame = requestAnimationFrame(tick);
    };
    // Rep exercises have no clock: they wait for Done.
    if (total) frame = requestAnimationFrame(tick);

    finishBreak = () => {
      if (finished) return;
      finished = true;
      cancelAnimationFrame(frame);
      const lines = doneLines[kind];
      const done = document.createElement("div");
      done.className = `break-done is-${kind}`;
      done.innerHTML = `
        <div class="done-symbol">${kind === "breathe"
          ? '<i class="ripple spread"></i><i class="ripple big"></i><i class="ripple small"></i>' + svg('<path d="M12 0C15 6.8 24 11.2 24 22A12 12 0 0 1 0 22C0 11.2 9 6.8 12 0Z"/>', "0 0 24 34", "drop")
          : svg('<circle class="track" cx="31" cy="31" r="27.5"/><circle class="value" cx="31" cy="31" r="27.5" pathLength="100"/>', "0 0 62 62") + svg('<path d="M20 6 9 17l-5-5"/>', undefined, "check")}</div>
        <b class="done-line">${lines[Math.floor(Math.random() * lines.length)]}</b>
        <div class="chips done-continue">${chip("Continue", "end")}</div>`;
      $(".break-run", breakView).classList.add("is-done");
      breakView.append(done);
      closeTimer = setTimeout(() => showView(home), 30000);
    };
    stopBreak = () => {
      cancelAnimationFrame(frame);
      clearTimeout(closeTimer);
      breakView.replaceChildren();
      stopBreak = finishBreak = () => {};
    };
    $(".chip", breakView).focus({ preventScroll: true });
  }
});
