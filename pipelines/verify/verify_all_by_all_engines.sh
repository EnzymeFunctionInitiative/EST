#!/bin/bash
set -euo pipefail

# Verify ALL_BY_ALL workflow across all four search engines (blast, blast+, diamond, mmseqs2),
# including unconditional binary BLAST database creation (fastacmd compatibility),
# output Parquet schema/invariants, sensitivity/max_hits controls, and input validation.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 <input.fasta> [nextflow_config] [work_output_dir]"
    exit 1
fi

INPUT_FASTA="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
CONFIG_FILE="${2:-${REPO_ROOT}/conf/default_params.config}"
OUT_BASE="${3:-$(mktemp -d)}"
mkdir -p "${OUT_BASE}"

run_case() {
    local name="$1"
    shift
    local out="${OUT_BASE}/case_${name}"
    rm -rf "${out}"
    mkdir -p "${out}"
    echo "=== Running ALL_BY_ALL case: ${name} ($*) ==="
    nextflow -C "${CONFIG_FILE}" -log "${out}/nextflow.log" \
        run "${SCRIPT_DIR}/verify_all_by_all_engines.nf" \
        --test_fasta "${INPUT_FASTA}" \
        --final_output_dir "${out}" \
        --num_fasta_shards 4 \
        --sequence_version uniprot \
        -w "${out}/work" \
        "$@"
}

run_case "blast"             --all_by_all_engine blast
run_case "blastplus"         --all_by_all_engine "blast+"
run_case "diamond_default"   --all_by_all_engine diamond
run_case "diamond_sensitive" --all_by_all_engine diamond --all_by_all_sensitivity sensitive
run_case "mmseqs2"           --all_by_all_engine mmseqs2
run_case "mmseqs2_maxhits5"  --all_by_all_engine mmseqs2 --all_by_all_max_hits 5

python3 - "${OUT_BASE}" <<'PY'
import os, subprocess, sys
import duckdb
import pyarrow.parquet as pq

base = sys.argv[1]
cases = ["blast", "blastplus", "diamond_default", "diamond_sensitive", "mmseqs2", "mmseqs2_maxhits5"]
expected_cols = [
    "qseqid", "sseqid", "pident", "alignment_length",
    "bitscore", "query_length", "subject_length", "alignment_score",
]

edge_counts = {}
for case in cases:
    out_dir = os.path.join(base, f"case_{case}")
    for ext in ("phr", "pin", "psd", "psi", "psq"):
        db_file = os.path.join(out_dir, f"database.{ext}")
        assert os.path.isfile(db_file) and os.path.getsize(db_file) > 0, f"Missing {db_file}"
    subprocess.run(["fastacmd", "-d", os.path.join(out_dir, "database"), "-I"], check=True, capture_output=True)

    pq_file = os.path.join(out_dir, "1.out.parquet")
    tbl = pq.read_table(pq_file)
    assert tbl.column_names == expected_cols, f"{case}: unexpected columns {tbl.column_names}"

    con = duckdb.connect(":memory:")
    n_edges, n_self, n_bad, min_pid, max_pid = con.execute(f"""
        SELECT
            COUNT(*),
            SUM(CASE WHEN qseqid = sseqid THEN 1 ELSE 0 END),
            SUM(CASE WHEN qseqid >= sseqid THEN 1 ELSE 0 END),
            MIN(pident),
            MAX(pident)
        FROM read_parquet('{pq_file}')
    """).fetchone()
    assert n_edges > 0, f"{case}: expected >0 edges"
    assert n_self == 0, f"{case}: found self-alignments"
    assert n_bad == 0, f"{case}: found qseqid >= sseqid"
    assert 0.0 < min_pid and max_pid <= 100.01, f"{case}: pident out of range [{min_pid}, {max_pid}]"
    edge_counts[case] = n_edges
    print(f"{case:18s}: edges={n_edges:7d}, pident=[{min_pid:.2f}, {max_pid:.2f}], fastacmd=OK")

assert edge_counts["mmseqs2_maxhits5"] < edge_counts["mmseqs2"], "all_by_all_max_hits did not cap hits"
print("All engine parity and database checks PASSED.")
PY

echo "=== Verifying invalid parameter rejection ==="
if nextflow -C "${CONFIG_FILE}" run "${SCRIPT_DIR}/verify_all_by_all_engines.nf" \
    --test_fasta "${INPUT_FASTA}" --final_output_dir "${OUT_BASE}/neg_engine" \
    --all_by_all_engine invalid_engine >/dev/null 2>&1; then
    echo "ERROR: invalid_engine should have failed"
    exit 1
fi

if nextflow -C "${CONFIG_FILE}" run "${SCRIPT_DIR}/verify_all_by_all_engines.nf" \
    --test_fasta "${INPUT_FASTA}" --final_output_dir "${OUT_BASE}/neg_sens" \
    --all_by_all_engine diamond --all_by_all_sensitivity invalid_sens >/dev/null 2>&1; then
    echo "ERROR: invalid_sens should have failed"
    exit 1
fi

echo "All ALL_BY_ALL multi-engine verification checks PASSED!"
