# myClick

A native iOS camera that keeps your people visible and everyone else private.

myClick uses on-device face recognition to keep the people you've consented to recognise visible in your photos, while gently obscuring every other face. It's built for two related groups: parents who want to photograph their kids in public without filming other people's children, and schools that run photography on their premises and need to obscure children whose parents haven't opted in.

The product is built around one primitive — **a Click**: a private circle of people who consent to recognise each other's children at specified places. Your family is a Click. A class is a Click. A school's photo group is a Click. The same primitive scales from a household of four to a school of eight hundred.

## Privacy posture

- **On-device first.** Face matching runs on the iPhone's Neural Engine. Raw images of children's faces never reach our servers.
- **Originals never touch disk** (in-app capture). The unobscured frame exists in memory only, is processed in memory, and is zeroed immediately.
- **Embeddings only, never raw.** Face data is stored as encrypted vectors, never as photographs.
- **No persistent biometric for unconsented faces.** Faces we don't recognise are computed in memory and zeroed after the obscure-or-keep decision. We don't build a database of children we don't have consent to remember.
- **End-to-end encrypted.** The company holding the servers cannot decrypt anything sensitive.
- **No third-party SDKs.** No analytics, no crash reporters, no tracking.

## Open source

myClick is open-source by default. The iOS app, the server's end-to-end-encryption module, and the cryptographic protocol specification are publicly auditable. Public scrutiny is our trust mechanism — we'd rather you read the code than take our word for the privacy claims.

Licensed under the [Mozilla Public License 2.0](LICENSE). MPL is copyleft-lite: modifications to the privacy-critical files must themselves be published, which keeps any fork honest about what it changed.

## Status

Pre-launch. This repository is private during the founding period and will flip public around the time of the closed beta. Engineering has not yet begun — the current contents are product and design documentation.

## Security

Found a vulnerability? See [SECURITY.md](SECURITY.md). Please disclose responsibly to **security@myclick.camera** rather than opening a public issue.

## Contributing

myClick is open for *audit*, not for code contributions, during v1.0. The value of the open-source posture is that you can verify the privacy claims — not that the codebase is community-built. Security disclosures and protocol-spec feedback are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

---

*myClick is a separate product, brand, and company, spun out from homefit.studio. The brand name is conditional on trademark clearance in the launch jurisdictions.*
