// AWS Lambda: runs when a photo lands in the private S3 bucket (S3 ObjectCreated event,
// not an HTTP trigger). It reads the first bytes of the file, works out the image
// format and size, and reports the result back to the Azure API (cross-cloud call).
// The shared callback secret is read from AWS Secrets Manager, never from code.
import { S3Client, GetObjectCommand, HeadObjectCommand } from "@aws-sdk/client-s3";
import { SecretsManagerClient, GetSecretValueCommand } from "@aws-sdk/client-secrets-manager";
import { imageInfo } from "./imageinfo.mjs";

const s3 = new S3Client({});
const sm = new SecretsManagerClient({});
let cachedSecret;

async function callbackSecret() {
  if (!cachedSecret) {
    const res = await sm.send(new GetSecretValueCommand({ SecretId: process.env.CALLBACK_SECRET_ARN }));
    cachedSecret = res.SecretString;
  }
  return cachedSecret;
}

export const handler = async (event) => {
  const results = [];
  for (const record of event.Records ?? []) {
    const bucket = record.s3.bucket.name;
    const key = decodeURIComponent(record.s3.object.key.replace(/\+/g, " "));
    // keys look like uploads/<userId>/<photoId>.<ext>
    const photoId = key.split("/").pop().split(".")[0];

    const head = await s3.send(new HeadObjectCommand({ Bucket: bucket, Key: key }));
    const obj = await s3.send(new GetObjectCommand({ Bucket: bucket, Key: key, Range: "bytes=0-65535" }));
    const bytes = Buffer.from(await obj.Body.transformToByteArray());
    const info = imageInfo(bytes);

    const payload = {
      photoId,
      key,
      sizeBytes: head.ContentLength,
      contentType: head.ContentType,
      format: info.format,
      width: info.width,
      height: info.height,
      processedBy: `aws-lambda:${process.env.AWS_REGION}`,
      processedAt: new Date().toISOString(),
    };

    const res = await fetch(`${process.env.AZURE_API_URL}/api/photos/processed`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-callback-secret": await callbackSecret() },
      body: JSON.stringify(payload),
    });
    console.log(JSON.stringify({ msg: "callback sent", photoId, status: res.status, info }));
    if (!res.ok) throw new Error(`Azure API callback failed with HTTP ${res.status}`);
    results.push(payload);
  }
  return { processed: results.length };
};
