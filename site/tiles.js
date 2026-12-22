// The feature tiles that need a script: the exercise figure and the notification stack.
addEventListener("DOMContentLoaded", () => {
  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const easeInOut = (t) => (1 - Math.cos(Math.PI * t)) / 2;

  // Joints in a 24 × 24 box: head, shoulder, elbow, hand, hip, knee, ankle, toe.
  // Every pose has the same joints, so one exercise can turn into the next.
  const poses = {
    stand: [13.8, -1.8, 12.8, 2, 13.6, 5.4, 16, 7.8, 12, 8.6, 13.6, 14.4, 13, 20.5, 16, 20.5],
    squat: [15.8, 5.4, 13, 8.6, 16.8, 9.6, 20.6, 9.4, 6.8, 13.8, 14.2, 13.8, 13, 20.5, 16, 20.5],
    pushUp: [20.2, 8.6, 17, 11.5, 17.2, 16, 17, 20.5, 10.5, 14.6, 6.5, 16.6, 2.5, 18.8, 3, 20.5],
    pushDown: [20.6, 14.6, 17, 16.4, 13.6, 15.2, 17, 20.5, 10.5, 17.4, 6.5, 18.1, 2.5, 18.8, 3, 20.5],
    plank: [20.4, 13, 17, 15.6, 16.6, 20.5, 21, 20.5, 10.5, 16.8, 6.5, 17.8, 2.5, 18.8, 3, 20.5],
  };
  const exercises = [
    { name: "10 squats", rest: poses.squat, effort: poses.stand, seconds: 3.4 },
    { name: "10 push-ups", rest: poses.pushUp, effort: poses.pushDown, seconds: 3.4 },
    { name: "30s plank", rest: poses.plank, seconds: 6 },
  ];
  const change = 0.5, rep = 1.7;
  const round = exercises.reduce((sum, { seconds }) => sum + change + seconds, 0);
  // How much each joint shakes in a long plank: the hips most, the hands and feet not at all.
  const shake = [0.6, 0.7, 0.3, 0, 1, 0.7, 0, 0];

  const workout = document.querySelector(".workout");
  const [legs, torso, arm] = workout.querySelectorAll("polyline");
  const head = workout.querySelector("circle"), label = workout.querySelector("b");
  const mix = (from, to, t) => from.map((value, i) => value + (to[i] - value) * t);
  const draw = (p) => {
    head.setAttribute("cx", p[0]);
    head.setAttribute("cy", p[1]);
    arm.setAttribute("points", p.slice(2, 8).join(" "));
    torso.setAttribute("points", [p[2], p[3], p[8], p[9]].join(" "));
    legs.setAttribute("points", p.slice(8).join(" "));
  };

  // Comic-style motion lines, one more pair as the plank gets harder.
  const shivers = workout.querySelectorAll(".shiver");
  const drawShivers = (time, seconds) => shivers.forEach((line, i) => {
    const visible = Math.min((time - 2 - i * 1.1) / 0.2, (seconds - time) / 0.2);
    line.style.opacity = 0.55 * Math.min(1, Math.max(0, visible));
  });

  const hold = (pose, time, seconds) => {
    const strength = 0.3 * (time / seconds) ** 2 * Math.min(1, (seconds - time) / 0.2);
    return pose.map((value, i) => {
      const joint = i >> 1, sideways = i % 2 === 0;
      const wave = Math.sin(time * 58 + joint) + 0.6 * Math.sin(time * 83 + joint * 2);
      return value + strength * shake[joint] * wave * (sideways ? 0.25 : 0.6);
    });
  };

  const drawWorkout = (time) => {
    let elapsed = time % round, index = 0;
    while (elapsed >= change + exercises[index].seconds) elapsed -= change + exercises[index++].seconds;
    const current = exercises[index], previous = exercises.at(index - 1), working = elapsed - change;
    const first = time < change;
    if (working < 0) draw(first ? current.rest : mix(previous.rest, current.rest, easeInOut(elapsed / change)));
    else if (current.effort) draw(mix(current.rest, current.effort, (1 - Math.cos(2 * Math.PI * working / rep)) / 2));
    else draw(hold(current.rest, working, current.seconds));
    drawShivers(current.effort ? 0 : working, current.seconds);
    // The label fades out at the end of an exercise and back in with the next name.
    label.style.opacity = Math.min(1, Math.max(0, (current.seconds - working) / 0.2), first ? 1 : elapsed / 0.3);
    if (label.textContent !== current.name) label.textContent = current.name;
  };

  // The figure moves only while it is on screen.
  if (!reduceMotion) {
    let frame = 0, time = 0, last = 0;
    const step = (now) => {
      // The first frame can carry a timestamp from before play started.
      time += Math.min(0.1, Math.max(0, now - last) / 1000);
      last = now;
      drawWorkout(time);
      frame = requestAnimationFrame(step);
    };
    new IntersectionObserver(([entry]) => {
      cancelAnimationFrame(frame);
      if (!entry.isIntersecting) return;
      last = performance.now();
      frame = requestAnimationFrame(step);
    }).observe(workout);
  }

  // Closing the top notification shows the next one with its own heading; the closed one returns at the back.
  const close = document.querySelector(".alert-close");
  const alerts = [...document.querySelectorAll(".alert")], order = [...alerts];
  const tile = document.querySelector(".tile-alerts"), headings = tile.querySelectorAll("h2 span");
  const place = () => {
    order.forEach((alert, depth) => {
      alert.dataset.depth = depth;
      alert.setAttribute("aria-hidden", depth > 0);
    });
    headings.forEach((heading, i) => {
      const current = alerts[i] === order[0];
      heading.classList.toggle("is-current", current);
      heading.setAttribute("aria-hidden", !current);
    });
    close.setAttribute("aria-label", `Close “${order[0].querySelector("b").textContent}”`);
  };
  close.addEventListener("click", (event) => {
    if (order[0].classList.contains("is-leaving")) return;
    const closed = order.shift();
    order.push(closed);
    // From the keyboard the change is instant.
    if (event.detail === 0) {
      tile.classList.add("is-instant");
      place();
      tile.offsetWidth;
      tile.classList.remove("is-instant");
      return;
    }
    closed.classList.add("is-leaving");
    place();
    setTimeout(() => {
      closed.classList.add("is-returning");
      closed.classList.remove("is-leaving");
      closed.offsetWidth;
      closed.classList.remove("is-returning");
    }, 220);
  });
  place();
});
