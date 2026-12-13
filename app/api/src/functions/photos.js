import { app } from "@azure/functions";
import { randomUUID, timingSafeEqual } from "node:crypto";
import { requireUser, AuthError } from "../lib/auth.js";
import { photos, uploadUrl, viewUrl } from "../lib/clients.js";

const ALLOWED_TYPES = { "image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp" };

function fail(err, context) {
  if (err instanceof AuthError) return { status: 401, jsonBody: { error: err.message } };
  context.error(err);
  return { status: 500, jsonBody: { error: "internal error" } };
}

// Health check (no auth) - used by the pipeline after deploy.
app.http("health", {
  route: "health",
  methods: ["GET"],
  authLevel: "anonymous",
  handler: async () => ({ jsonBody: { ok: true, service: "photo-gallery-api", time: new Date().toISOString() } }),
});

// GET /api/photos  -> the signed-in user's photos
// POST /api/photos -> create a photo record and return a pre-signed S3 upload URL
app.http("photos", {
  route: "photos",
  methods: ["GET", "POST"],
  authLevel: "anonymous", // authentication is the Entra ID bearer token checked below
  handler: async (request, context) => {
    try {
      const user = await requireUser(request);

      if (request.method === "GET") {
        const { resources } = await photos.items
          .query({
            query: "SELECT * FROM c WHERE c.userId = @u ORDER BY c.createdAt DESC",
            parameters: [{ name: "@u", value: user.id }],
          }, { partitionKey: user.id })
          .fetchAll();
        const items = await Promise.all(resources.map(async (p) => ({
          id: p.id,
          title: p.title,
          status: p.status,
          createdAt: p.createdAt,
          metadata: p.metadata || null,
          url: p.status === "processed" ? await viewUrl(p.key) : null,
        })));
        return { jsonBody: { user: user.name, items } };
      }

      const body = await request.json().catch(() => ({}));
      const ext = ALLOWED_TYPES[body.contentType];
      if (!ext) return { status: 400, jsonBody: { error: "only jpeg, png, gif or webp images are allowed" } };
      const id = randomUUID();
      const key = `uploads/${user.id}/${id}.${ext}`;
      const item = {
        id,
        userId: user.id,
        title: String(body.title || body.fileName || "Untitled").slice(0, 100),
        fileName: String(body.fileName || "").slice(0, 200),
        contentType: body.contentType,
        key,
        status: "uploading",
        createdAt: new Date().toISOString(),
      };
      await photos.items.create(item);
      return { status: 201, jsonBody: { id, uploadUrl: await uploadUrl(key, body.contentType) } };
    } catch (err) {
      return fail(err, context);
    }
  },
});

// DELETE /api/photos/{id}
app.http("photoDelete", {
  route: "photos/{id}",
  methods: ["DELETE"],
  authLevel: "anonymous",
  handler: async (request, context) => {
    try {
      const user = await requireUser(request);
      await photos.item(request.params.id, user.id).delete();
      return { status: 204 };
    } catch (err) {
      if (err.code === 404) return { status: 404 };
      return fail(err, context);
    }
  },
});

// POST /api/photos/processed  <- called by the AWS Lambda after it analysed the upload.
// Protected by a shared secret kept in Azure Key Vault and AWS Secrets Manager.
app.http("photoProcessed", {
  route: "photos/processed",
  methods: ["POST"],
  authLevel: "anonymous",
  handler: async (request, context) => {
    const given = Buffer.from(request.headers.get("x-callback-secret") || "");
    const expected = Buffer.from(process.env.CALLBACK_SECRET || "");
    if (!expected.length || given.length !== expected.length || !timingSafeEqual(given, expected)) {
      return { status: 401, jsonBody: { error: "bad callback secret" } };
    }
    const body = await request.json();
    const userId = String(body.key || "").split("/")[1];
    if (!userId || !body.photoId) return { status: 400, jsonBody: { error: "photoId and key are required" } };
    try {
      const { resource } = await photos.item(body.photoId, userId).read();
      if (!resource) return { status: 404, jsonBody: { error: "unknown photo" } };
      resource.status = "processed";
      resource.metadata = {
        format: body.format,
        width: body.width,
        height: body.height,
        sizeBytes: body.sizeBytes,
        processedBy: body.processedBy,
        processedAt: body.processedAt,
      };
      await photos.item(body.photoId, userId).replace(resource);
      context.log(`photo ${body.photoId} processed by ${body.processedBy}`);
      return { jsonBody: { ok: true } };
    } catch (err) {
      return fail(err, context);
    }
  },
});
