import { test } from "node:test";
import assert from "node:assert/strict";
import { imageInfo } from "./imageinfo.mjs";

test("reads PNG size", () => {
  const b = Buffer.alloc(24);
  b.writeUInt32BE(0x89504e47, 0);
  b.writeUInt32BE(640, 16);
  b.writeUInt32BE(480, 20);
  assert.deepEqual(imageInfo(b), { format: "png", width: 640, height: 480 });
});

test("reads GIF size", () => {
  const b = Buffer.alloc(10);
  b.write("GIF89a", 0, "ascii");
  b.writeUInt16LE(32, 6);
  b.writeUInt16LE(16, 8);
  assert.deepEqual(imageInfo(b), { format: "gif", width: 32, height: 16 });
});

test("reads JPEG SOF0 size", () => {
  const b = Buffer.from([0xff, 0xd8, 0xff, 0xc0, 0x00, 0x11, 0x08, 0x01, 0xe0, 0x02, 0x80, 0, 0, 0, 0, 0, 0]);
  assert.deepEqual(imageInfo(b), { format: "jpeg", width: 640, height: 480 });
});

test("unknown data", () => {
  assert.equal(imageInfo(Buffer.from("hello world")).format, "unknown");
});
