# Bench vs app — what's actually shared

## Today: only the recognition MATH is shared; the pipeline around it is duplicated

```mermaid
flowchart TB
    subgraph RK["RecognitionKit — the shared Swift package (BOTH link it)"]
        M["MobileFaceNet model + embedder"]
        E["Embedding + cosine similarity"]
        MX["Matcher — max over poses"]
        FD["FaceDetector — rectangles"]
    end
    APP["APP capture path<br/>detects via FaceDetector,<br/>then its OWN crop + orientation"]
    BENCH["TEST BENCH<br/>its OWN detection (rectangles AND a<br/>landmarks path the app does NOT have),<br/>its OWN crop + OWN orientation"]
    APP -->|uses| RK
    BENCH -->|uses ONLY model / Embedding / Matcher| RK
```

## Target: the whole pipeline lives in RecognitionKit; both call the same code

```mermaid
flowchart TB
    subgraph RK2["RecognitionKit — ONE end-to-end pipeline"]
        P["recognise(image, roster):<br/>detect -> orient -> crop -> embed -> match"]
    end
    APP2["APP capture path"] -->|calls| P
    BENCH2["TEST BENCH"] -->|calls the SAME function| P
    OUT["No mirroring. No drift. The bench tests the real thing."]
    P --> OUT
```
