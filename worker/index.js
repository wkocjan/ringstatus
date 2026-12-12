// Serves the site (www redirects to the apex) and /download (the latest DMG on GitHub Releases), plus relays:
// /oauth/token adds the Oura client secret to the app's token requests so the app never ships it; tokens are not stored or logged.
// /analytics/script.js and /analytics/event proxy Plausible at the PLAUSIBLE_SCRIPT_URL secret; without it there is no analytics.

const forwardedFields = {
  authorization_code: ["code", "redirect_uri", "code_verifier"],
  refresh_token: ["refresh_token"],
};

export default {
  fetch(request, env) {
    const url = new URL(request.url);
    if (url.hostname.startsWith("www.")) {
      url.hostname = url.hostname.slice(4);
      url.protocol = "https:";
      return Response.redirect(url, 301);
    }
    if (url.pathname === "/download") return Response.redirect("https://github.com/wkocjan/ringstatus/releases/latest/download/RingStatus.dmg", 302);
    if (url.pathname === "/oauth/token") return relayToken(request, env);
    if (url.pathname === "/analytics/script.js") return analyticsScript(env);
    if (url.pathname === "/analytics/event") return relayAnalytics(request, url, env);
    return env.ASSETS.fetch(request);
  },
};

async function relayToken(request, env) {
  if (request.method !== "POST") return new Response(null, { status: 405, headers: { Allow: "POST" } });

  const form = new URLSearchParams(await request.text());
  const fields = forwardedFields[form.get("grant_type")];
  if (!fields) return Response.json({ error: "unsupported_grant_type" }, { status: 400 });

  const body = new URLSearchParams({
    grant_type: form.get("grant_type"),
    client_id: env.OURA_CLIENT_ID,
    client_secret: env.OURA_CLIENT_SECRET,
  });
  for (const field of fields) if (form.has(field)) body.set(field, form.get(field));

  const oura = await fetch("https://api.ouraring.com/oauth/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded", "User-Agent": "RingStatus-token" },
    body,
    // A followed 307/308 would resend the client secret to wherever it points.
    redirect: "manual",
  });
  if (oura.status >= 300 && oura.status < 400) return Response.json({ error: "upstream_redirect" }, { status: 502 });
  return new Response(oura.body, {
    status: oura.status,
    headers: { "Content-Type": oura.headers.get("Content-Type") ?? "application/json", "Cache-Control": "no-store" },
  });
}

async function analyticsScript(env) {
  if (!env.PLAUSIBLE_SCRIPT_URL) return new Response("", { headers: { "Content-Type": "text/javascript" } });
  const script = await fetch(env.PLAUSIBLE_SCRIPT_URL, { cf: { cacheTtl: 3600 } });
  return new Response(script.body, {
    status: script.status,
    headers: { "Content-Type": "text/javascript", "Cache-Control": "public, max-age=3600" },
  });
}

async function relayAnalytics(request, url, env) {
  if (request.method !== "POST") return new Response(null, { status: 405, headers: { Allow: "POST" } });
  if (request.headers.get("Origin") !== url.origin) return new Response(null, { status: 403 });
  const ip = request.headers.get("CF-Connecting-IP");
  if (!ip || !env.PLAUSIBLE_SCRIPT_URL) return new Response(null, { status: 204 });
  try {
    const upstream = await fetch(new URL("/api/event", env.PLAUSIBLE_SCRIPT_URL), {
      method: "POST",
      headers: {
        "Content-Type": request.headers.get("Content-Type") ?? "application/json",
        "User-Agent": request.headers.get("User-Agent") ?? "",
        "X-Plausible-IP": ip,
      },
      body: await request.text(),
      redirect: "manual",
    });
    await upstream.body?.cancel();
    const redirected = upstream.status >= 300 && upstream.status < 400;
    return new Response(null, { status: redirected ? 502 : upstream.status, headers: { "Cache-Control": "no-store" } });
  } catch {
    return new Response(null, { status: 502 });
  }
}
