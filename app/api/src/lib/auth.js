// Validates the Microsoft Entra ID access token sent by the browser.
// Checks signature (tenant JWKS), issuer, audience (our API app) and expiry.
import { createRemoteJWKSet, jwtVerify } from "jose";

const tenantId = process.env.ENTRA_TENANT_ID;
const audience = process.env.ENTRA_API_CLIENT_ID;
const jwks = createRemoteJWKSet(new URL(`https://login.microsoftonline.com/${tenantId}/discovery/v2.0/keys`));

export class AuthError extends Error {}

export async function requireUser(request) {
  const header = request.headers.get("authorization") || "";
  const token = header.startsWith("Bearer ") ? header.slice(7) : null;
  if (!token) throw new AuthError("missing bearer token");
  try {
    const { payload } = await jwtVerify(token, jwks, {
      issuer: `https://login.microsoftonline.com/${tenantId}/v2.0`,
      audience,
    });
    if (!String(payload.scp || "").split(" ").includes("access_as_user")) {
      throw new AuthError("token lacks access_as_user scope");
    }
    return {
      id: payload.oid || payload.sub,
      name: payload.name || payload.preferred_username || "user",
    };
  } catch (err) {
    if (err instanceof AuthError) throw err;
    throw new AuthError(`invalid token: ${err.code || err.message}`);
  }
}
