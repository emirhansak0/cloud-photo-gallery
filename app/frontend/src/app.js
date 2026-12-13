import { PublicClientApplication } from "@azure/msal-browser";

const cfg = window.APP_CONFIG;
const $ = (id) => document.getElementById(id);

// ---- Google Analytics 4 ----
window.dataLayer = window.dataLayer || [];
function gtag() { window.dataLayer.push(arguments); }
window.gtag = gtag;
if (cfg.gaMeasurementId) {
  const s = document.createElement("script");
  s.async = true;
  s.src = `https://www.googletagmanager.com/gtag/js?id=${cfg.gaMeasurementId}`;
  document.head.appendChild(s);
  gtag("js", new Date());
  gtag("config", cfg.gaMeasurementId);
}

// ---- Microsoft Entra ID sign-in (MSAL) ----
const msal = new PublicClientApplication({
  auth: {
    clientId: cfg.clientId,
    authority: `https://login.microsoftonline.com/${cfg.tenantId}`,
    redirectUri: window.location.origin + "/",
  },
  cache: { cacheLocation: "sessionStorage" },
});
const scopes = [cfg.apiScope];

async function token() {
  const account = msal.getActiveAccount();
  try {
    return (await msal.acquireTokenSilent({ scopes, account })).accessToken;
  } catch {
    await msal.acquireTokenRedirect({ scopes, account });
  }
}

async function api(path, options = {}) {
  const res = await fetch(`${cfg.apiUrl}${path}`, {
    ...options,
    headers: { ...(options.headers || {}), authorization: `Bearer ${await token()}`, "content-type": "application/json" },
  });
  if (!res.ok && res.status !== 204) throw new Error(`${res.status} ${await res.text()}`);
  return res.status === 204 ? null : res.json();
}

function setStatus(text) { $("status").textContent = text; }

function render(items) {
  $("count").textContent = items.length;
  $("grid").innerHTML = "";
  for (const p of items) {
    const el = document.createElement("div");
    el.className = "photo";
    const m = p.metadata;
    el.innerHTML = `
      <div class="img" ${p.url ? `style="background-image:url('${p.url}')"` : ""}>${p.url ? "" : "waiting for AWS Lambda…"}</div>
      <div class="body">
        <span class="badge ${p.status}">${p.status}</span>
        <div class="title"></div>
        <div class="meta">${m ? `${m.format?.toUpperCase()} · ${m.width ?? "?"}×${m.height ?? "?"} px · ${(m.sizeBytes / 1024).toFixed(1)} KB<br>by ${m.processedBy}` : new Date(p.createdAt).toLocaleString()}</div>
        <button class="ghost del" type="button">Delete</button>
      </div>`;
    el.querySelector(".title").textContent = p.title;
    el.querySelector(".del").onclick = async () => {
      await api(`/api/photos/${p.id}`, { method: "DELETE" });
      gtag("event", "delete_photo");
      load();
    };
    $("grid").appendChild(el);
  }
}

async function load() {
  const data = await api("/api/photos");
  render(data.items);
  // poll while a photo is still being processed by the Lambda
  if (data.items.some((p) => p.status !== "processed")) setTimeout(load, 3000);
}

$("uploadForm").onsubmit = async (e) => {
  e.preventDefault();
  const file = $("file").files[0];
  if (!file) return;
  try {
    setStatus("Requesting upload URL from Azure API…");
    const { uploadUrl } = await api("/api/photos", {
      method: "POST",
      body: JSON.stringify({ title: $("title").value || file.name, fileName: file.name, contentType: file.type }),
    });
    setStatus("Uploading directly to the private Amazon S3 bucket…");
    const put = await fetch(uploadUrl, { method: "PUT", body: file, headers: { "content-type": file.type } });
    if (!put.ok) throw new Error(`Upload failed: ${put.status}`);
    // GA4 custom event
    gtag("event", "upload_photo", { file_type: file.type, file_size_kb: Math.round(file.size / 1024) });
    setStatus("Uploaded. AWS Lambda is processing the photo…");
    $("uploadForm").reset();
    load();
  } catch (err) {
    setStatus(`Error: ${err.message}`);
  }
};
$("refresh").onclick = load;
$("signIn").onclick = () => msal.loginRedirect({ scopes });
$("signOut").onclick = () => msal.logoutRedirect();

(async () => {
  await msal.initialize();
  const result = await msal.handleRedirectPromise();
  if (result?.account) {
    msal.setActiveAccount(result.account);
    gtag("event", "login", { method: "entra_id" });
  }
  const account = msal.getActiveAccount() || msal.getAllAccounts()[0];
  if (!account) return;
  msal.setActiveAccount(account);
  $("userName").textContent = account.name || account.username;
  $("signIn").hidden = true;
  $("signOut").hidden = false;
  $("welcome").hidden = true;
  $("app").hidden = false;
  load().catch((err) => setStatus(`Error: ${err.message}`));
})();
