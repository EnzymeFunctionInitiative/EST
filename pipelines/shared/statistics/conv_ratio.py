import argparse
import json
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

import pyarrow as pa
import pyarrow.parquet as pq

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFIDataError,
    EFINoInputError,
    run_cli,
)
from pyEFI.statistics import compute_conv_ratio


def create_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Compute convergence ratio for BLAST output")
    parser.add_argument("--blast-output", type=str, required=True, help="Path to transcoded BLAST parquet output parquet file from blastreduce")
    parser.add_argument("--fasta", type=str, required=True, help="Path to transcoded FASTA parquet file containing sequences")
    parser.add_argument("--output", type=str, required=True, help="Desired output filename")

    return parser


def check_args(args: argparse.Namespace) -> argparse.Namespace:
    if not os.path.exists(args.blast_output):
        raise EFINoInputError(f"BLAST output '{args.blast_output}' does not exist")
    if not os.path.exists(args.fasta):
        raise EFINoInputError(f"FASTA file '{args.fasta}' does not exist")

    args.blast_output = os.path.abspath(args.blast_output)
    args.fasta = os.path.abspath(args.fasta)
    return args


@run_cli
def main():
    args = check_args(create_parser().parse_args())
    try:
        edge_count = pq.ParquetFile(args.blast_output).metadata.num_rows
        node_count = pq.ParquetFile(args.fasta).metadata.num_rows
    except pa.lib.ArrowInvalid as e:
        raise EFIDataError(f"Invalid Parquet input file: {e}") from e

    try:
        conv_ratio = compute_conv_ratio(node_count, edge_count)
    except ValueError as e:
        raise EFIDataError(str(e)) from e

    output = {
        "convergence_ratio": conv_ratio,
        "num_blast_edges": edge_count,
        "num_unique_ids": node_count
    }

    try:
        with open(args.output, "w") as f:
            json.dump(output, f, indent=4)
            f.write("\n")
    except OSError as e:
        raise EFICantCreatError(f"Unable to write convergence ratio output '{args.output}': {e}") from e


if __name__ == "__main__":
    main()

