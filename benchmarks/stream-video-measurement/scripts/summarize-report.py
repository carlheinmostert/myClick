#!/usr/bin/env python3
import argparse
import hashlib
import json
import math
from collections import defaultdict
from pathlib import Path


def percentile(values, quantile):
    if not values:
        return None
    ordered = sorted(values)
    index = max(0, math.ceil(quantile * len(ordered)) - 1)
    return ordered[index]


def operation_records(record):
    for name in ("seal", "open", "sidecarSeal", "sidecarOpen"):
        operation = record.get(name)
        if operation:
            yield name, operation


def main():
    parser = argparse.ArgumentParser(
        description="Summarize raw Stream whole-MOV measurement JSONL."
    )
    parser.add_argument("report", type=Path)
    parser.add_argument("--jetsam-threshold-bytes", type=int)
    parser.add_argument("--p99-timeout-ms", type=float)
    parser.add_argument("--required-cycles", type=int, default=100)
    args = parser.parse_args()

    raw = args.report.read_bytes()
    records = [
        json.loads(line)
        for line in raw.splitlines()
        if line.strip()
    ]
    groups = defaultdict(list)
    for record in records:
        key = (
            record["boundaryCaseID"],
            record["runMode"],
            record["scenarioID"],
            record.get("expectedThermalState"),
        )
        groups[key].append(record)

    summaries = []
    gate_reasons = []
    all_peaks = []
    all_wall_ms = []
    revisions = {record["harnessRevision"] for record in records}
    plan_hashes = {record["planSHA256"] for record in records}
    devices = {
        (
            record["device"]["productType"],
            record["device"]["operatingSystemVersion"],
            record["device"]["operatingSystemBuild"],
        )
        for record in records
    }

    for key, group in sorted(groups.items(), key=lambda item: str(item[0])):
        walls = []
        peaks = []
        for record in group:
            for _, operation in operation_records(record):
                walls.append(operation["wallNanoseconds"] / 1_000_000)
                peak = operation.get("sampledPeakFootprintBytes")
                if peak is not None:
                    peaks.append(peak)
        all_peaks.extend(peaks)
        all_wall_ms.extend(walls)
        rejected = sum(record["outcome"] != "passed" for record in group)
        warnings = sum(record["memoryWarningCount"] for record in group)
        cleanup_failures = sum(
            not record["custody"]["ciphertextRemoved"]
            or record["custody"]["clearOutputMaterialized"]
            or record["custody"]["residualTransientItems"] != 0
            for record in group
        )
        summaries.append(
            {
                "boundaryCaseID": key[0],
                "runMode": key[1],
                "scenarioID": key[2],
                "expectedThermalState": key[3],
                "cycles": len(group),
                "rejected": rejected,
                "memoryWarnings": warnings,
                "cleanupFailures": cleanup_failures,
                "maxPeakFootprintBytes": max(peaks) if peaks else None,
                "p99OperationWallMilliseconds": percentile(walls, 0.99),
            }
        )

    baseline_classes = {
        (record["boundaryCaseID"], record["runMode"])
        for record in records
        if record["scenarioID"] == "baseline" and record["runMode"] in ("cold", "warm")
    }
    boundary_ids = {record["boundaryCaseID"] for record in records}
    for boundary in boundary_ids:
        for mode in ("cold", "warm"):
            matching = [
                record
                for record in records
                if record["boundaryCaseID"] == boundary
                and record["runMode"] == mode
                and record["scenarioID"] == "baseline"
            ]
            if len(matching) < args.required_cycles:
                gate_reasons.append(
                    f"{boundary} {mode} baseline has {len(matching)} cycles; "
                    f"{args.required_cycles} required"
                )

    for record in records:
        if record["outcome"] != "passed":
            gate_reasons.append(f"{record['runID']} outcome={record['outcome']}")
        if record["memoryWarningCount"] != 0:
            gate_reasons.append(f"{record['runID']} recorded a memory warning")
        if not record["device"]["isMinimumDeviceClass"]:
            gate_reasons.append(f"{record['runID']} was not measured on iPhone 12/A14")
        if not record["device"]["isMinimumOSVersion"]:
            gate_reasons.append(f"{record['runID']} was not measured on the minimum OS")
        if not record["malformedCiphertextRejected"]:
            gate_reasons.append(f"{record['runID']} authenticated malformed ciphertext")
        if not record["plaintextDigestMatched"]:
            gate_reasons.append(f"{record['runID']} plaintext digest mismatch")
        if not record["thermalStateMatched"]:
            gate_reasons.append(f"{record['runID']} thermal band mismatch")

    if len(revisions) != 1:
        gate_reasons.append("report mixes harness revisions")
    if len(plan_hashes) != 1:
        gate_reasons.append("report mixes measurement plans")
    if len(devices) != 1:
        gate_reasons.append("report mixes device or OS builds")

    measured_peak = max(all_peaks) if all_peaks else None
    measured_p99 = percentile(all_wall_ms, 0.99)
    if args.jetsam_threshold_bytes is None:
        gate_reasons.append("no separately measured jetsam threshold supplied")
    elif measured_peak is None or measured_peak * 2 >= args.jetsam_threshold_bytes:
        gate_reasons.append(
            "measured peak is not below one half of the lowest jetsam threshold"
        )
    if args.p99_timeout_ms is None:
        gate_reasons.append("no reviewed p99 operation timeout supplied")
    elif measured_p99 is None or measured_p99 > args.p99_timeout_ms:
        gate_reasons.append("measured p99 exceeds the supplied operation timeout")

    summary = {
        "schemaVersion": 1,
        "reportSHA256": hashlib.sha256(raw).hexdigest(),
        "recordCount": len(records),
        "harnessRevisions": sorted(revisions),
        "planSHA256Values": sorted(plan_hashes),
        "devices": [
            {"productType": item[0], "osVersion": item[1], "osBuild": item[2]}
            for item in sorted(devices)
        ],
        "measuredMaxPeakFootprintBytes": measured_peak,
        "measuredP99OperationWallMilliseconds": measured_p99,
        "groups": summaries,
        "measurementGateResult": "clearable" if not gate_reasons else "rejected",
        "rejectionReasons": sorted(set(gate_reasons)),
        "note": (
            "Clearable means the physical measurement evidence passed. "
            "Protocol/security review and a reviewed wire-version decision are still required."
        ),
    }
    print(json.dumps(summary, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
