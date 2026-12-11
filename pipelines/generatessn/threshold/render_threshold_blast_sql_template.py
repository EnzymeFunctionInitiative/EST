import argparse
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI import sql_template_render
from pyEFI.exit_codes import EFINoInputError, run_cli


def add_custom_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--blast-output",
        type=str,
        required=True,
        help="Path to directory containing the reduced BLAST output file"
    )
    parser.add_argument(
        "--output-file",
        type=str,
        required=True,
        help="The final output file the thresholded BLAST output should be written to. Will be tab-separated"
    )
    parser.add_argument(
        "--filtered-ids-file",
        type=str,
        required=True,
        help="The master set of IDs to limit output results to"
    )
    parser.add_argument(
        "--threshold-metric",
        type=str,
        required=True,
        choices=["pident", "bitscore", "alignment_score"],
        help="The threshold metric to use to separate the SSN into clusters"
    )
    parser.add_argument(
        "--threshold-min-val",
        type=float,
        required=True,
        help="The minimum value for the selected threshold metric. Values below are not kept"
    )
    parser.add_argument(
        "--min-length",
        type=int,
        default=0,
        help="Minimum sequence length required to retain row"
    )
    parser.add_argument(
        "--max-length",
        type=int,
        default=0,
        help="Maximum sequence length allowed in retained rows"
    )


def create_parser() -> argparse.ArgumentParser:
    parser = sql_template_render.create_sql_template_render_parser(
        "../templates/thresholdblast-template.sql",
        "Filter reduced BLAST output on specified parameter",
        sql_output_file="thresholdblast.sql"
    )
    return parser


def check_args(args: argparse.Namespace) -> argparse.Namespace:
    if not os.path.exists(args.blast_output):
        raise EFINoInputError(f"BLAST output '{args.blast_output}' does not exist")
    if not os.path.exists(args.filtered_ids_file):
        raise EFINoInputError(f"Filtered IDs file '{args.filtered_ids_file}' does not exist")

    args.blast_output = os.path.abspath(args.blast_output)
    args.filtered_ids_file = os.path.abspath(args.filtered_ids_file)
    return args


@run_cli
def main():
    parser = create_parser()
    add_custom_arguments(parser)
    args = check_args(parser.parse_args())
    mapping = {
        "mem_limit": args.duckdb_memory_limit,
        "n_threads": args.duckdb_n_threads,
        "duckdb_temp_dir": args.duckdb_temp_dir,
        "blast_output": args.blast_output,
        "threshold_metric": args.threshold_metric,
        "threshold_min_val": args.threshold_min_val,
        "min_length": args.min_length,
        "max_length": args.max_length,
        "thresholded_blast_output": args.output_file,
        "compression": "zstd",
        "filtered_ids_file": args.filtered_ids_file,
    }
    sql_template_render.render(args.sql_template, mapping, args.sql_output_file)


if __name__ == "__main__":
    main()

