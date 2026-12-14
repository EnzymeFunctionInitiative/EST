import argparse
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyarrow import csv
import pyarrow as pa

from pyEFI.exit_codes import EFINoInputError, run_cli
from pyEFI.transcode import csv_to_parquet


def create_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Transcode BLAST output files to Parquet")
    parser.add_argument("--blast-output", type=str, nargs="+", required=True, help="BLAST output files")

    return parser


def check_args(args: argparse.Namespace) -> argparse.Namespace:
    # validate input filepaths
    missing = [p for p in args.blast_output if not os.path.exists(p)]
    if missing:
        raise EFINoInputError(f"BLAST output file(s) do not exist: {', '.join(missing)}")
    return args


# https://edwards.flinders.edu.au/blast-output-8/
read_options = csv.ReadOptions(
    column_names=[
        "qseqid",
        "sseqid",
        "pident",
        "alignment_length",
        "mismatches",
        "gap_openings",
        "qstart",
        "qend",
        "sstart",
        "send",
        "evalue",
        "bitscore",
    ]
)
parse_options = csv.ParseOptions(delimiter="\t")
convert_options = csv.ConvertOptions(
    column_types={
        "qseqid": pa.string(),
        "sseqid": pa.string(),
        "pident": pa.float32(),
        "alignment_length": pa.int32(),
        "mismatches": pa.int32(),
        "gap_openings": pa.int32(),
        "qstart": pa.int32(),
        "qend": pa.int32(),
        "sstart": pa.int32(),
        "send": pa.int32(),
        "evalue": pa.float32(),
        "bitscore": pa.float32(),
    },
    include_columns=["qseqid", "sseqid", "pident", "alignment_length", "bitscore"]
)


@run_cli
def main():
    args = check_args(create_parser().parse_args())
    for blast_output in args.blast_output:
        csv_to_parquet(blast_output, read_options, parse_options, convert_options)


if __name__ == "__main__":
    main()

