# myClick — Data Model Diagrams

Mermaid source for the rendered HTML at `docs/data-model-diagrams.html`. Regenerate with `node scripts/build-diagrams.mjs`. Open the HTML in a preview window. Updated as decisions lock.

## Architecture principle (locked)

The public protocol depends only on an abstract Storage Port; we inject the real implementation underneath it. Nothing reaches Postgres except through the `SECURITY DEFINER` RPC surface.

```mermaid
flowchart TB
    subgraph PUBLIC["PUBLIC · myclick-protocol repo"]
        direction TB
        core["Protocol core<br/>pure crypto — key gen, wrap/unwrap,<br/>group-key ratchet, embedding encrypt<br/>(opaque blobs only)"]
        port[["Storage Port<br/>abstract interface"]]
        core -->|calls| port
    end
    subgraph OURS["OUR SIDE · app + backend"]
        direction TB
        adapter["Adapter<br/>implements the Storage Port"]
        rpc["RPC surface<br/>SECURITY DEFINER functions<br/>the only door into Postgres"]
        adapter -->|calls| rpc
    end
    tables[("Postgres tables<br/>never addressed directly")]
    port -.->|injected implementation| adapter
    rpc -->|only door| tables

    classDef pub fill:#eef,stroke:#88a,color:#000;
    classDef priv fill:#efe,stroke:#8a8,color:#000;
    class core,port pub;
    class adapter,rpc priv;
```

## D1 — Core entity model (locked)

**UML class diagram — the full proposed core.** `Account` is the login/principal (one human, one account; `authProvider` = email magic link in v1, federated addable later with no schema change). `Person` is an enrolled human. `Guardianship` (Account ↔ Person) gives a Person **1..\*** guardian accounts, one `primary` (the enroller / vault-key holder) — this is what lets two parents co-manage their children, each on their own account. `Embedding` is a Person's encrypted face template. `Click` is the universal grouping primitive. `Membership` (Account ↔ Click) carries `canCapture` and `isAdmin`. `OptIn` (Person ↔ Click) is the recognition roster — `is_biometrically_enrolled` is **derived** (a Person is enrolled in a Click iff it has an approved OptIn), never a stored member flag.

```mermaid
classDiagram
    direction TB
    class Account {
        +UUID id
        +AuthProvider authProvider
        +String authRef
        +Bytes identityPublicKey
        +LicenceState licenceState
    }
    class Person {
        +UUID id
        +String displayName
        +Bool isSelf
        +AgeBand ageBand
    }
    class Guardianship {
        +GuardianRole role
    }
    class Embedding {
        +UUID id
        +Bytes ciphertext
    }
    class Click {
        +UUID id
        +String name
        +Category category
    }
    class Membership {
        +Bool canCapture
        +Bool isAdmin
        +MemberState state
    }
    class OptIn {
        +OptInState state
        +Timestamp optedInAt
    }
    Account "1 (guardian)" -- "0..* (guardianship)" Guardianship : holds
    Person "1 (ward)" -- "1..* (guardianship)" Guardianship : guardedBy
    Person "1 (subject)" *-- "0..* (template)" Embedding : has
    Account "1 (member)" -- "0..* (membership)" Membership : holds
    Click "1 (click)" -- "0..* (membership)" Membership : has
    Person "1 (face)" -- "0..* (optIn)" OptIn : has
    Click "1 (roster)" -- "0..* (optIn)" OptIn : includes
```

## D1 — Co-parents: both fully participate (UML object diagram)

The father enrolled the kids (`primary guardian`); the mother is a `co-guardian` — on her own account, with full management and capture. Both are members and capturers of the family Click. The mother recognises the kids via the family Click's shared key; she does not need to own them to photograph them.

```mermaid
classDiagram
    direction LR
    class faAccount["faAccount : Account (father)"]
    class moAccount["moAccount : Account (mother)"]
    class sam["sam : Person (child)"]
    class lily["lily : Person (child)"]
    class family["family : Click"]

    faAccount --> sam : primary guardian
    faAccount --> lily : primary guardian
    moAccount --> sam : co-guardian
    moAccount --> lily : co-guardian
    faAccount ..> family : member + capturer
    moAccount ..> family : member + capturer
    note for moAccount "keeps her own account; co-guardian of both kids; recognises them via the family Click's shared key. If the father ever leaves, she is promoted to primary."
```

## D1 — Faceless account & age-16 handover (UML object diagram)

A school mailbox is an Account that guards zero Persons (faceless / authenticated-only). At 16, a child becomes their own primary guardian — the primary guardianship moves to the child's new Account; the parents stay family-Click members.

```mermaid
classDiagram
    direction LR
    class parentAccount["parentAccount : Account"]
    class sam["sam : Person"]
    class schoolAccount["schoolAccount : Account"]
    schoolAccount : guards zero Persons (faceless)
    class samFuture["samFuture : Account (Sam at 16)"]

    parentAccount --> sam : primary guardian (today)
    sam ..> samFuture : at 16, Sam becomes his own primary guardian
```

## D1 — The opt-in refinement, concrete (UML object diagram)

Carl is a member of Greenfield 3B but **authenticated-only** (`canCapture`/`isAdmin` false, own face not opted in). Sam is opted in; Lily is not. The Click's recognition roster is therefore just `{Sam}` — shown by which Persons have an OptIn, not by any member flag.

```mermaid
classDiagram
    direction LR
    class carlAccount["carlAccount : Account"]
    class sam["sam : Person"]
    class lily["lily : Person"]
    class greenfield3b["greenfield3b : Click"]
    class carlMembership["carlMembership : Membership"]
    carlMembership : canCapture = false
    carlMembership : isAdmin = false
    class samOptIn["samOptIn : OptIn"]
    samOptIn : state = approved

    carlAccount --> sam : guardian
    carlAccount --> lily : guardian
    carlAccount --> carlMembership : holds
    carlMembership --> greenfield3b : in
    sam --> samOptIn : has
    samOptIn --> greenfield3b : roster
    note for lily "guarded by Carl, no OptIn — not in the roster"
    note for carlMembership "authenticated-only; Carl's own face not opted in"
```

## D2 — Key-wrapping model, concept (locked)

The wrap chain, mapping the protocol to storage. A **per-person content key** encrypts that person's six templates. The content key is wrapped twice over: under the **owner's vault key** (private access) and under **each Click's group key** the person is opted into (shared recognition). Each Click's group key is itself wrapped under **every current member's identity public key**. Only the embedding ciphertext and the wraps live on the server — never a plaintext content key or group key; the vault key is escrowed with Apple and the identity private key never leaves the Secure Enclave.

```mermaid
flowchart LR
    emb["Embedding ciphertext<br/>(6 templates / person)"]
    ck["Person content key<br/>(one per person)"]
    vault["Owner vault key<br/>(iCloud Keychain)"]
    gk["Click group key<br/>(one per Click, versioned)"]
    idk["Each member's<br/>identity public key<br/>(Secure Enclave)"]

    ck ==>|encrypts| emb
    vault ==>|wraps| ck
    gk ==>|wraps| ck
    idk ==>|wraps| gk

    classDef plain fill:#fff,stroke:#bbb,color:#000;
    classDef key fill:#eef,stroke:#88a,color:#000;
    class emb plain;
    class ck,vault,gk,idk key;
```

## D2 — Crypto-artifact entities (locked)

The server stores only ciphertext and wraps. `Embedding` holds one template's ciphertext (six per person). `ContentKeyWrap` holds the person's content key wrapped under either the owner's vault key or a Click group key (versioned). `GroupKeyVersion` is one generation of a Click's group key (rotation makes a new version); `GroupKeyWrap` is that version wrapped for one member. Plaintext content keys and group keys are never stored.

```mermaid
classDiagram
    direction TB
    class Person {
        +UUID id
    }
    class Embedding {
        +Int templateIndex
        +Bytes ciphertext
        +String modelVersion
    }
    class ContentKeyWrap {
        +WrapContext wrappedUnder
        +Bytes wrappedContentKey
    }
    class Click {
        +UUID id
    }
    class GroupKeyVersion {
        +Int version
        +Timestamp createdAt
    }
    class GroupKeyWrap {
        +Bytes wrappedGroupKey
    }
    class Account {
        +Bytes identityPublicKey
    }
    Person "1 (subject)" *-- "0..* (template)" Embedding : has
    Person "1 (subject)" *-- "1..* (wrap)" ContentKeyWrap : contentKeyWrappedAs
    Click "1 (click)" *-- "1..* (version)" GroupKeyVersion : keyHistory
    GroupKeyVersion "1 (version)" *-- "1..* (memberWrap)" GroupKeyWrap : wrappedForMembers
    Account "1 (member)" -- "0..* (memberWrap)" GroupKeyWrap : receives
    ContentKeyWrap "0..* (groupWrap)" --> "0..1 (version)" GroupKeyVersion : underVersion
    note for ContentKeyWrap "wrappedUnder = vaultKey (owner private) OR groupKey (per Click, references version)"
    note for GroupKeyVersion "rotation = new version on membership change; old version is then dead"
```

## D2 — Premises (locked)

A `Premises` is a geofence belonging to a Click — zero, one, or many. One table with a `kind` discriminator: **permanent** (always active) or **event** (bounded by `startAt`/`endAt`, auto-deactivates). The polygon is stored as GeoJSON; point-in-polygon runs on-device (no server-side geo engine in v1). Premises are server-visible plaintext in v1 (encryption is a v2 item per protocol §5.5). `EventExclusion` is a per-child opt-out of a specific event premises — default is opt-in (implicit consent extension), so an exclusion row is the exception.

```mermaid
classDiagram
    direction TB
    class Click {
        +UUID id
    }
    class Premises {
        +String label
        +PremisesKind kind
        +Json polygon
        +Timestamp startAt
        +Timestamp endAt
    }
    class Person {
        +UUID id
    }
    class EventExclusion {
        +Timestamp excludedAt
    }
    Click "1 (click)" *-- "0..* (premises)" Premises : scopedBy
    Premises "1 (eventPremises)" -- "0..* (exclusion)" EventExclusion : excludes
    Person "1 (ward)" -- "0..* (exclusion)" EventExclusion : excludedFrom
    note for Premises "kind = permanent (always active) OR event (startAt..endAt). Click is active when inside ANY active polygon — union semantics."
    note for EventExclusion "per-child opt-out of one event premises; default is opt-in"
```

## D3 — Commercial entities (locked)

Photographers pay; subjects don't. `Subscription` is the **provider-agnostic** billing truth for an owner account (how many paid seats, tier, renewal/trial) — `provider` records whether it came from Apple IAP, web, or invoice. `Licence` is one assignable seat: owned by the buyer, assigned to at most one assignee account (the human who captures). A `Membership` may only set `canCapture = true` if its account holds an applicable licence — `free_personal` (auto-created one per account by `create_account`; this row IS the signup trial, and while it sits inside `_signup_trial_window()` it is a photographer licence good for **any** Click, after which it grants nothing) or `paid` with `product = photographer` (any Click). A `paid` licence with `product = streaming` is a receive seat and confers no capture right anywhere. There is no permanent free capture right.

```mermaid
classDiagram
    direction TB
    class Account {
        +UUID id
    }
    class Subscription {
        +BillingProvider provider
        +String externalRef
        +Int paidSeatCount
        +PriceTier tier
        +Timestamp renewsAt
        +Timestamp trialEndsAt
    }
    class Licence {
        +LicenceKind kind
        +LicenceState state
        +CaptureScope scope
    }
    class Membership {
        +Bool canCapture
        +Bool isAdmin
    }
    class Click {
        +Category category
    }
    Account "1 (owner)" *-- "0..1 (subscription)" Subscription : bills
    Account "1 (owner)" *-- "0..* (licence)" Licence : owns
    Account "0..1 (assignee)" -- "0..* (assignedLicence)" Licence : assignedTo
    Subscription "1 (subscription)" -- "0..* (paidLicence)" Licence : funds
    Account "1 (member)" -- "0..* (membership)" Membership : holds
    Click "1 (click)" -- "0..* (membership)" Membership : has
    Membership "0..* (capturerMembership)" ..> "1 (licence)" Licence : canCapture requires
    note for Licence "kind = free_personal: the signup trial, one auto-created per Account, any Click while created_at is inside _signup_trial_window(), nothing after. OR kind = paid: product = photographer (any Click, includes streaming) / product = streaming (receive only, no capture anywhere)."
    note for Subscription "provider = apple_iap (consumer; Family Sharing to 6 iCloud members) | web | invoice (schools/bulk seats). Same seat model regardless. Apple seats verified via StoreKit; web/invoice via our billing."
```

## D4 — RPC surface shape (locked)

The data-access API. Every read and write goes through one of these `SECURITY DEFINER` function families — the tables are never addressed directly. The app/clients call the app-domain families; the **protocol adapter** calls only the key-distribution family, which traffics in opaque ciphertext + IDs (the public protocol never names a function). Conventions: idempotent and state-stamped (no exception-driven control flow); two-sided grants are `propose`/`accept` pairs; group-key rotation uses the version stamp for optimistic concurrency.

```mermaid
flowchart TB
    app["App / clients<br/>(iOS, future Android)"]
    adapter["Protocol adapter<br/>(implements the Storage Port)"]

    subgraph rpc["RPC surface — SECURITY DEFINER functions (the only door in or out)"]
      direction TB
      f1["Account &amp; identity<br/>create · close · export · publish key"]
      f2["Person &amp; enrolment<br/>enrol · add guardian · store embedding · re-enrol · handover"]
      f3["Click &amp; membership<br/>create · invite · join · propose+accept capture · set admin · leave"]
      f4["Opt-in &amp; roster<br/>opt-in · approve · reject · opt-out · event-exclude"]
      f5["Premises<br/>add · add-event · extend · delete"]
      f6["Key distribution — protocol-port<br/>distribute · rotate group key · fetch wraps · fetch roster ciphertext"]
      f7["Licences &amp; billing<br/>sync subscription · assign · accept · revoke · transfer"]
      f8["Approvals &amp; audit<br/>pending · approve · reject · audit log · export"]
    end
    tables[("Postgres tables")]

    app --> f1
    app --> f2
    app --> f3
    app --> f4
    app --> f5
    app --> f7
    app --> f8
    adapter --> f6
    f1 --> tables
    f2 --> tables
    f3 --> tables
    f4 --> tables
    f5 --> tables
    f6 --> tables
    f7 --> tables
    f8 --> tables

    classDef port fill:#eef,stroke:#88a,color:#000;
    class f6 port;
```

## D5 — Access control at the RPC layer (locked)

`SECURITY DEFINER` functions run privileged and bypass row-level security, so **each RPC self-checks an authorisation predicate** before acting. RLS on the tables is set to **deny-all** for clients as a backstop — clients only ever get `EXECUTE` on the functions, never table access. The predicate vocabulary is small: `is_self`, `is_guardian(person)`, `is_member(click)`, `is_admin(click)`, `is_licence_owner` / `is_assignee`. For the protocol-port fetches, access is **membership-gated** (are you a current member?) while secrecy beyond that is **crypto-gated**, not access-gated — a member can fetch their Click's roster ciphertext, but can only unwrap what is wrapped for them. Opt-in is gated by `is_guardian` — the biometric self-protection rule (you can only opt in a face you guard) enforced as code.

```mermaid
flowchart TB
    caller["Caller<br/>email magic link (Supabase) → account_id = auth.uid()"]
    subgraph guard["Every SECURITY DEFINER RPC self-checks one predicate"]
        direction TB
        p1["is_self — own account only"]
        p2["is_guardian(person) — primary or co-guardian"]
        p3["is_member(click)"]
        p4["is_admin(click)"]
        p5["is_licence_owner / is_assignee"]
    end
    pass{"predicate passes?"}
    tables[("Tables — RLS deny-all to clients<br/>only the definer role may touch them")]
    reject["reject — no row leak"]

    caller --> guard --> pass
    pass -->|yes| tables
    pass -->|no| reject

    classDef port fill:#eef,stroke:#88a,color:#000;
    class p3 port;
```

## Slice 1 — Recognition spike architecture (proposed)

Keepable-spike architecture. **Node fill:** amber = new myClick code; light-blue = the recognition pipeline reused from homefit, behind the `RecognitionPipeline` interface (the shared-lib seam). **Edge colour = path:** green = viewfinder (live recognition + obscure loop to the screen); blue = shutter (capture -> obscured photo to Photos; reuses the live trunk, diverging only at the output); orange = enrolment. The original frame is processed in memory; only the obscured output is written.

```mermaid
flowchart TB
    subgraph NEW["myClick spike — new code"]
        cam["Camera layer<br/>AVCaptureSession<br/>viewfinder frames + photo output"]
        enrol["Enrolment<br/>capture frames -> N templates / person"]
        store["Local store (plaintext)<br/>enrolled Persons + templates"]
        obscure["Obscuring<br/>CoreImage blur on non-matched faces<br/>fail-closed"]
        ui["Viewfinder + shutter (SwiftUI)"]
    end
    subgraph PIPE["RecognitionPipeline interface — the shared-lib seam"]
        detect["Face detection<br/>Vision VNDetectFaceRectangles"]
        embed["Embedder — REUSED from homefit<br/>MobileFaceNet CoreML -> 512-float"]
        match["Matcher — REUSED<br/>cosineSimilarity + threshold"]
    end
    photos[("Apple Photos<br/>obscured output only")]

    cam -->|frames| detect
    detect -->|face crops| embed
    embed -->|embeddings| match
    store -->|roster| match
    match -->|match / no-match| obscure
    cam -->|source frame| obscure
    obscure -->|live overlay| ui
    obscure -->|on shutter: full-res, original zeroed| photos
    enrol -->|face crops| embed
    embed -->|templates| store

    subgraph LEGEND["Legend — edge colour marks the path"]
        direction LR
        lv1(( )) -->|viewfinder / live| lv2(( ))
        ls1(( )) -->|shutter / capture| ls2(( ))
        le1(( )) -->|enrolment| le2(( ))
    end

    classDef reused fill:#e7f0ff,stroke:#58a,color:#000;
    classDef newc fill:#fff3d6,stroke:#caa,color:#000;
    classDef leg fill:none,stroke:none;
    class detect,embed,match reused;
    class cam,enrol,store,obscure,ui newc;
    class lv1,lv2,ls1,ls2,le1,le2 leg;

    linkStyle 0,1,2,3,4,5,6,10 stroke:#2e8b57,stroke-width:2px;
    linkStyle 7,11 stroke:#2a6fdb,stroke-width:2.5px;
    linkStyle 8,9,12 stroke:#cc7a00,stroke-width:2px;
```
