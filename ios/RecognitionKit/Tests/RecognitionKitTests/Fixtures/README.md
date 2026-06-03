# Recognition test fixtures (local only — never committed)

The recognition tests (embedder, detector, pipeline integration) need a few
real face images. **Nothing in this folder is committed** — the `.gitignore`
excludes all image formats so real faces stay out of git history. When these
images are absent, the recognition tests **skip** (the suite still passes);
when present, they run real assertions.

## Drop these files here

| File | What it is |
|---|---|
| `personA_1.jpg` | A consenting adult (e.g. yourself), face clearly visible. |
| `personA_2.jpg` | The **same** person, different angle/lighting. |
| `personB_1.jpg` | A **different** consenting adult, face clearly visible. |
| `noface.jpg` | Any photo with **no** human face (object, landscape). |

Tips: a roughly head-and-shoulders framing works best. `personA_1.jpg` must
contain exactly one detectable face (used by the single-face detector test).
The A/B split must be two genuinely different people so same-person similarity
clearly beats different-person similarity.
