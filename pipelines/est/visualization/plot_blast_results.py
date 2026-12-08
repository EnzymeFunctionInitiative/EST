import argparse
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

import pandas as pd

from pyEFI.cli import parse_proxies
from pyEFI.exit_codes import (
    EFIDataError,
    EFINoInputError,
    EFIProtocolError,
    run_cli,
)
from pyEFI.plot import draw_boxplot, draw_histogram
from pyEFI.processing import compute_outlying_groups, delete_outlying_groups


def create_parser():
    parser = argparse.ArgumentParser(description="Render plots from BLAST output")
    parser.add_argument("--boxplot-stats", type=str, required=True, help="Boxplot statistics parquet file")
    parser.add_argument("--job-id", required=True, help="Job ID number for BLAST output file")
    parser.add_argument(
        "--min-edges",
        type=int,
        default=10,
        help="Minimum number of edges needed to retain an alignment-score group",
    )
    parser.add_argument(
        "--min-groups",
        type=int,
        default=30,
        help="Minimum number of alignment-score groups to retain in output",
    )
    parser.add_argument(
        "--length-plot-filename",
        type=str,
        required=True,
        help="Filename, without extension, to write the alignment length boxplots to",
    )
    parser.add_argument(
        "--pident-plot-filename",
        type=str,
        required=True,
        help="Filename, without extension, to write the percent identity boxplots to",
    )
    parser.add_argument(
        "--edge-hist-filename",
        type=str,
        required=True,
        help="Filename, without extension, to write the edge count histograms to",
    )
    parser.add_argument("--output-type", type=str, default="png", choices=["png", "svg", "pdf"])
    parser.add_argument(
        "--proxies",
        metavar="KEY:VALUE",
        nargs="+",
        help="A list of key:value pairs for rendering smaller proxy images. Keys will be included in filenames, values should be less than 96",
    )

    return parser

def parse_args(parser):
    args = parser.parse_args()
    args.proxies = parse_proxies(args.proxies)

    # Validate input filepaths
    if not os.path.exists(args.boxplot_stats):
        raise EFINoInputError(f"BLAST output '{args.boxplot_stats}' does not exist")
    return args


def main(
    boxplot_stats,
    job_id,
    min_edges,
    min_groups,
    length_filename,
    pident_filename,
    edge_filename,
    output_format,
    proxies,
):
    # Compute groups and trim outliers
    print("Loading output data")
    try:
        df = pd.read_parquet(boxplot_stats)
    except ValueError as e:
        raise EFIDataError(f"Unable to parse boxplot stats Parquet '{boxplot_stats}': {e}") from e

    required_cols = {
        "alignment_score", "edge_count",
        "al_whislo", "al_q1", "al_med", "al_q3", "al_whishi",
        "pident_whislo", "pident_q1", "pident_med", "pident_q3", "pident_whishi",
    }
    missing_cols = sorted(required_cols - set(df.columns))
    if missing_cols:
        raise EFIProtocolError(
            f"Boxplot stats Parquet '{boxplot_stats}' missing required column(s): {', '.join(missing_cols)}"
        )

    df["_label"] = ""

    print("Computing groups to discard")
    groups_to_delete = compute_outlying_groups(df[["alignment_score", "edge_count"]], min_edges, min_groups)

    print(f"Removing {len(groups_to_delete)} groups")
    filtered_df = delete_outlying_groups(df, groups_to_delete)

    # If the filtered frame is not empty, then we use it to plot; otherwise use the original data
    if not filtered_df.empty:
        df = filtered_df
    else:
        print("Warning: all data groups were filtered out.  Using entire dataset for plots.")

    # Plot alignment_length
    print("Plotting alignment length")

    length_dd = df[["al_whislo", "al_q1", "al_med", "al_q3", "al_whishi","_label"]].rename(columns=lambda x: x.split("_")[1]).to_dict(orient="records")
    length_xpos = sorted(df["alignment_score"])

    draw_boxplot(
        length_dd,
        length_xpos,
        f"Alignment Length vs Alignment Score for Job {job_id}",
        "Alignment Score",
        "Alignment Length",
        length_filename,
        output_format,
        dpis=proxies,
    )

    # Percent identical box plot data
    print("Plotting percent identical")

    pident_dd = df[["pident_whislo", "pident_q1", "pident_med", "pident_q3", "pident_whishi"]].rename(columns=lambda x: x.split("_")[1]).to_dict(orient="records")
    pident_xpos = sorted(df["alignment_score"])

    draw_boxplot(
        pident_dd,
        pident_xpos,
        f"Percent Identical vs Alignment Score for Job {job_id}",
        "Alignment Score",
        "Percent Identical",
        pident_filename,
        output_format,
        dpis=proxies,
    )

    # Draw edge length histogram
    print("Extracting histogram data")

    xpos, heights = df["alignment_score"], df["edge_count"]

    draw_histogram(
        xpos,
        heights,
        f"Number of Edges at Alignment Score for Job {job_id}",
        "Alignment Score",
        "Number of Edges",
        edge_filename,
        output_format,
        dpis=proxies,
    )


@run_cli
def cli_main():
    args = parse_args(create_parser())
    main(
        args.boxplot_stats,
        args.job_id,
        args.min_edges,
        args.min_groups,
        args.length_plot_filename,
        args.pident_plot_filename,
        args.edge_hist_filename,
        args.output_type,
        args.proxies
    )


if __name__ == "__main__":
    cli_main()
