import argparse
import json
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFINoInputError,
    EFIUsageError,
    run_cli,
)
from pyEFI.processing import count_lengths


def create_parser():
    """Creates the command-line argument parser."""
    parser = argparse.ArgumentParser(
        description="Generate a Plotly-compatible JSON file for a length histogram."
    )
    parser.add_argument(
        "--lengths",
        type=str,
        required=True,
        help="Tab-separated file containing lengths and counts.",
    )
    parser.add_argument(
        "--output-json-filename",
        type=str,
        required=True,
        help="Filename for the output Plotly JSON configuration.",
    )
    parser.add_argument(
        "--frac",
        type=float,
        default=1.0,
        help="Fraction of total length counts to include in the plot (0.0 to 1.0).",
    )
    parser.add_argument(
        "--title-extra",
        type=str,
        default="",
        help="Extra text to include in the plot title."
    )
    parser.add_argument(
        "--job-id",
        type=int,
        default=0,
        help="Scheduler job ID"
    )
    return parser


def parse_args(parser):
    """Parses command-line arguments and validates input files."""
    args = parser.parse_args()
    if not os.path.exists(args.lengths):
        raise EFINoInputError(f"Input file '{args.lengths}' does not exist")
    if not (0.0 <= args.frac <= 1.0):
        raise EFIUsageError("--frac must be between 0.0 and 1.0")
    return args


def write_json_file(data: dict, filename: str):
    """Writes dictionary data to a JSON file."""
    print(f"Writing Plotly configuration to {filename}")
    try:
        with open(filename, 'w') as f:
            json.dump(data, f, indent=2)
    except OSError as e:
        raise EFICantCreatError(f"Unable to write JSON file '{filename}': {e}") from e


@run_cli
def main():
    """Main execution function."""
    parser = create_parser()
    args = parse_args(parser)

    print(f"Reading lengths from '{args.lengths}'...")
    df = count_lengths(args.lengths, args.frac)

    # --- Create the complete Plotly configuration object ---
    title = "Number of Sequences at Each Length"
    if args.job_id:
        title += f" for Job ID {args.job_id}"
    if args.title_extra:
        title += f" {args.title_extra}"

    if df.empty:
        print(
            "Warning: No data remaining after processing; writing empty Plotly JSON output.",
            file=sys.stderr,
        )
        x_vals = []
        y_vals = []
    else:
        x_vals = df["length"].tolist()
        y_vals = df["count"].tolist()

    plotly_config = {
        "data": [{
            "type": "bar",
            "x": x_vals,
            "y": y_vals,
        }],
        "layout": {
            "title": title,
            "xaxis": {"title": "Sequence Length"},
            "yaxis": {"title": "Number of Sequences"},
        }
    }

    write_json_file(plotly_config, args.output_json_filename)
    print("\nJSON generation complete.")


if __name__ == "__main__":
    main()


