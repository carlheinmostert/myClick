// These guard the bug that made A-T5 fail on the first live run: the browser was
// handed base64url strings where WebAuthn requires binary buffers, and threw --
// which the console reported as "cancelled or timed out".

import { test } from "node:test";
import assert from "node:assert/strict";
import {
  base64urlToBytes,
  bytesToBase64url,
  toRequestOptions,
  toAssertionJson,
} from "../../web/console/webauthn.js";

test("base64url decoding round-trips", () => {
  const bytes = new Uint8Array([0, 1, 250, 255, 128, 64]);
  assert.deepEqual(base64urlToBytes(bytesToBase64url(bytes)), bytes);
});

test("base64url uses the URL alphabet and drops padding", () => {
  const encoded = bytesToBase64url(new Uint8Array([251, 255, 190]));
  assert.ok(!encoded.includes("+"), "must not contain +");
  assert.ok(!encoded.includes("/"), "must not contain /");
  assert.ok(!encoded.includes("="), "must not be padded");
});

test("a real server challenge decodes to 32 bytes", () => {
  // Captured verbatim from passkey-login-begin.
  const bytes = base64urlToBytes("GIPQMtK9xs4KFhWZVOqPVrf0gkaW-cuGxVdfklh4aHs");
  assert.equal(bytes.length, 32);
  assert.ok(bytes instanceof Uint8Array);
});

test("the challenge becomes a buffer, not a string -- this is the bug that broke sign-in", () => {
  const options = toRequestOptions({
    challenge: "GIPQMtK9xs4KFhWZVOqPVrf0gkaW-cuGxVdfklh4aHs",
    rpId: "myclick.camera",
    allowCredentials: [{ id: "AQIDBA", type: "public-key" }],
    userVerification: "required",
  });
  assert.ok(options.challenge instanceof Uint8Array, "challenge must be binary");
  assert.ok(options.allowCredentials[0].id instanceof Uint8Array, "credential id must be binary");
  assert.equal(typeof options.challenge, "object");
});

test("converting options preserves every other field the authenticator needs", () => {
  const options = toRequestOptions({
    challenge: "AQID",
    rpId: "myclick.camera",
    timeout: 60000,
    userVerification: "required",
    allowCredentials: [{ id: "AQID", type: "public-key", transports: ["internal"] }],
  });
  assert.equal(options.rpId, "myclick.camera");
  assert.equal(options.timeout, 60000);
  assert.equal(options.userVerification, "required");
  assert.equal(options.allowCredentials[0].type, "public-key");
  assert.deepEqual(options.allowCredentials[0].transports, ["internal"]);
});

test("options with no allowCredentials do not crash the conversion", () => {
  const options = toRequestOptions({ challenge: "AQID", rpId: "myclick.camera" });
  assert.ok(options.challenge instanceof Uint8Array);
  assert.equal(options.allowCredentials, undefined);
});

function fakeCredential(withUserHandle) {
  return {
    id: "cred-abc",
    type: "public-key",
    rawId: new Uint8Array([1, 2, 3, 4]),
    getClientExtensionResults: () => ({}),
    response: {
      clientDataJSON: new Uint8Array([5, 6]),
      authenticatorData: new Uint8Array([7, 8]),
      signature: new Uint8Array([9, 10]),
      userHandle: withUserHandle ? new Uint8Array([11, 12]) : null,
    },
  };
}

test("the assertion serialises to the shape the server verifies", () => {
  const json = toAssertionJson(fakeCredential(true));
  assert.equal(json.id, "cred-abc");
  assert.equal(json.type, "public-key");
  assert.equal(typeof json.rawId, "string");
  assert.equal(typeof json.response.clientDataJSON, "string");
  assert.equal(typeof json.response.authenticatorData, "string");
  assert.equal(typeof json.response.signature, "string");
  assert.equal(json.response.userHandle, bytesToBase64url(new Uint8Array([11, 12])));
});

test("an absent userHandle is omitted, not sent as null", () => {
  const json = toAssertionJson(fakeCredential(false));
  assert.ok(!("userHandle" in json.response));
});

test("the serialised assertion actually survives JSON.stringify", () => {
  // A raw PublicKeyCredential stringifies to "{}" -- its fields are prototype
  // getters and its buffers do not serialise. That silent emptiness is the
  // second half of the same bug.
  const json = JSON.parse(JSON.stringify(toAssertionJson(fakeCredential(true))));
  assert.equal(json.id, "cred-abc");
  assert.ok(json.response.signature.length > 0);
});
