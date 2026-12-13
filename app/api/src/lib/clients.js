// Shared clients. All secret values arrive as Key Vault references in the
// Function App settings, so they never appear in code or in plain settings.
import { CosmosClient } from "@azure/cosmos";
import { S3Client, PutObjectCommand, GetObjectCommand } from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";

const cosmos = new CosmosClient({ endpoint: process.env.COSMOS_ENDPOINT, key: process.env.COSMOS_KEY });
export const photos = cosmos.database(process.env.COSMOS_DATABASE).container(process.env.COSMOS_CONTAINER);

// AWS credentials come from AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY (Key Vault references).
// That IAM user may only put/get objects under uploads/ in the uploads bucket.
// WHEN_REQUIRED: do not bake a checksum of an empty body into browser upload URLs.
const s3 = new S3Client({
  region: process.env.UPLOADS_BUCKET_REGION,
  requestChecksumCalculation: "WHEN_REQUIRED",
  responseChecksumValidation: "WHEN_REQUIRED",
});
const bucket = process.env.UPLOADS_BUCKET;

export function uploadUrl(key, contentType) {
  return getSignedUrl(s3, new PutObjectCommand({ Bucket: bucket, Key: key, ContentType: contentType }), { expiresIn: 300 });
}

export function viewUrl(key) {
  return getSignedUrl(s3, new GetObjectCommand({ Bucket: bucket, Key: key }), { expiresIn: 900 });
}
