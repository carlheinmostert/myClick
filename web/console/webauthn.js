// Translation between the wire format and the browser's WebAuthn API.
//
// This module exists because of a real failure. passkey-login-begin returns
// base64url STRINGS -- challenge, and each allowCredentials[].id -- because that
// is what travels over JSON. But navigator.credentials.get() requires actual
// binary buffers, and throws if handed a string. The iOS client never needed
// this layer because Swift decodes the strings itself, so the gap only appeared
// the first time a browser tried.
//
// The reverse is just as sharp. A PublicKeyCredential cannot be JSON.stringify'd
// -- its fields are getters on a prototype and its buffers are ArrayBuffers, so
// it serialises to "{}". The server verifies with @simplewebauthn, which expects
// the AuthenticationResponseJSON shape: base64url strings throughout.
//
// Newer browsers ship both conversions natively
// (PublicKeyCredential.parseRequestOptionsFromJSON, credential.toJSON). Those are
// used when present; the hand-rolled paths below are the fallback and are what
// the tests exercise, since Node has neither.

export function base64urlToBytes(value) {
  const padded = String(value).replace(/-/g, "+").replace(/_/g, "/");
  const binary = atob(padded + "=".repeat((4 - (padded.length % 4)) % 4));
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

export function bytesToBase64url(buffer) {
  const bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

// JSON options -> the form navigator.credentials.get() accepts.
export function toRequestOptions(json) {
  const options = { ...json, challenge: base64urlToBytes(json.challenge) };
  if (Array.isArray(json.allowCredentials)) {
    options.allowCredentials = json.allowCredentials.map((c) => ({
      ...c,
      id: base64urlToBytes(c.id),
    }));
  }
  return options;
}

// PublicKeyCredential -> the AuthenticationResponseJSON the server verifies.
export function toAssertionJson(credential) {
  const r = credential.response;
  const json = {
    id: credential.id,
    rawId: bytesToBase64url(credential.rawId),
    type: credential.type,
    clientExtensionResults:
      typeof credential.getClientExtensionResults === "function"
        ? credential.getClientExtensionResults()
        : {},
    response: {
      clientDataJSON: bytesToBase64url(r.clientDataJSON),
      authenticatorData: bytesToBase64url(r.authenticatorData),
      signature: bytesToBase64url(r.signature),
    },
  };
  // Omitted rather than null when absent: the verifier treats the key's presence
  // as meaningful.
  if (r.userHandle) json.response.userHandle = bytesToBase64url(r.userHandle);
  return json;
}
