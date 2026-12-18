#!/bin/bash
set -e

TEST_RESULTS_DIR=$1
CONFIG_FILE=$2

self=$(basename "$0" .sh)
OUTPUT_DIR="$TEST_RESULTS_DIR/$self"

rm -rf $OUTPUT_DIR

family=$(<$EFI_TEST_FAMILY_ID)

./bin/create_est_nextflow_params.py family --output-dir $OUTPUT_DIR --efi-config $EFI_CONFIG_FILE --fasta-db $EFI_FASTA_DB --efi-db $EFI_DB_NAME --families $family --sequence-version uniprot --nextflow-config $CONFIG_FILE --all-by-all-engine diamond --all-by-all-sensitivity sensitive
bash $OUTPUT_DIR/run_nextflow.sh

for ext in phr pin psd psi psq; do
    if [[ ! -s "$OUTPUT_DIR/database.$ext" ]]; then
        echo "Test failed: missing binary BLAST database file database.$ext"
        exit 1
    fi
done

./bin/create_generatessn_nextflow_params.py auto --threshold-min-val 87 --ssn-name testssn --job-name test-ssn --est-output-dir $OUTPUT_DIR --nextflow-config $CONFIG_FILE --efi-config $EFI_CONFIG_FILE --efi-db $EFI_DB_NAME
bash $OUTPUT_DIR/ssn/run_nextflow.sh

if ! unzip -p "$OUTPUT_DIR/ssn/full_ssn.xgmml.zip" | grep -m1 -q '<edge'; then
    echo "Test failed: no edges in output SSN file"
    exit 1
fi
