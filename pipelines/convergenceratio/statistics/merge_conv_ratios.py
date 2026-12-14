import argparse
import json
import math
import os
import re
import sys
from typing import Any, Dict, List

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFIDataError,
    EFIIOError,
    EFINoInputError,
    EFIUsageError,
    run_cli,
)


def create_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Merge individual convergence ratio JSON files into a single tab-separated file.")
    parser.add_argument('--ssn-conv-ratio', required=True, help="Path to the SSN cluster-based convergence ratio file from the colorssn shared workflow.")
    parser.add_argument('--output', required=True, help="Path to the output .tab file")
    parser.add_argument('--stats', nargs='*', help="List of input JSON files. If not provided, globs *_conv_ratio.json in the current directory.")
    return parser


def check_args(args: argparse.Namespace) -> argparse.Namespace:
    if not args.stats:
        raise EFIUsageError("No input JSON files provided via --stats")
    if not os.path.isfile(args.ssn_conv_ratio):
        raise EFINoInputError(f"SSN convergence ratio file '{args.ssn_conv_ratio}' does not exist")
    for json_file in args.stats:
        if not os.path.isfile(json_file):
            raise EFINoInputError(f"Convergence ratio JSON file '{json_file}' does not exist")
    return args


def load_blast_conv_files(input_files: List[str]) -> Dict[int, Dict[str, Any]]:
    """
    Load the BLAST-based convergence ratios from the given files.

    Parameters
    ----------
        input_files
            A list of paths to JSON files containing convergence ratio data, one per cluster

    Returns
    -------
        A dictionary of dictionaries, mapping cluster ID to data for that cluster
    """

    blast_data = {}
    for json_file in input_files:
        filename = os.path.basename(json_file)

        # Extract the cluster number
        match = re.search(r'Cluster_(\d+)_conv_ratio\.json', filename)
        if match:
            cluster_num = int(match.group(1))
        else:
            raise EFIDataError(f"Invalid convergence ratio filename format '{filename}'")

        try:
            with open(json_file, 'r') as fh:
                data = json.load(fh)
        except FileNotFoundError as e:
            raise EFINoInputError(f"Convergence ratio file '{json_file}' not found") from e
        except OSError as e:
            raise EFIIOError(f"Unable to read convergence ratio file '{json_file}': {e}") from e
        except json.JSONDecodeError as e:
            raise EFIDataError(f"Invalid JSON in convergence ratio file '{json_file}': {e}") from e

        if not isinstance(data, dict):
            raise EFIDataError(f"Convergence ratio file '{json_file}' must contain a JSON object")

        conv_ratio = data.get('convergence_ratio', None)
        edges = data.get('num_blast_edges', None)
        nodes = data.get('num_unique_ids', None)

        if conv_ratio is not None:
            try:
                conv_ratio = float(conv_ratio)
            except (TypeError, ValueError) as e:
                raise EFIDataError(
                    f"Invalid numeric 'convergence_ratio' ({conv_ratio!r}) in '{json_file}'"
                ) from e

        blast_data[cluster_num] = {
            'ratio': conv_ratio,
            'edges': edges,
            'nodes': nodes
        }

    return blast_data


def load_ssn_conv_data(data_file: str) -> Dict[int, Dict[str, str]]:
    """
    Load the convergence ratio data from the SSN-based table.

    Parameters
    ----------
        data_file
            Path to the SSN-based convergence ratio table file

    Returns
    -------
        A dictionary of dictionaries, mapping cluster ID to data for that cluster
    """

    ssn_data = {}
    try:
        with open(data_file, 'r') as fh:
            try:
                next(fh)
            except StopIteration as e:
                raise EFIDataError(f"SSN convergence ratio file '{data_file}' is empty") from e

            for line_no, raw_line in enumerate(fh, start=2):
                line = raw_line.strip()
                if not line:
                    continue
                parts = re.split(r'\t', line)
                if len(parts) != 5:
                    raise EFIDataError(
                        f"Malformed row at line {line_no} in '{data_file}': expected 5 tab-separated fields"
                    )
                cluster_num, conv_ratio, num_nodes, num_ids, num_edges = parts
                try:
                    cnum_int = int(cluster_num)
                except ValueError as e:
                    raise EFIDataError(
                        f"Invalid integer cluster number '{cluster_num}' at line {line_no} in '{data_file}'"
                    ) from e
                ssn_data[cnum_int] = {
                    'ratio': conv_ratio,
                    'edges': num_edges,
                    'nodes': num_nodes,
                }
    except FileNotFoundError as e:
        raise EFINoInputError(f"SSN convergence ratio data file '{data_file}' not found") from e
    except OSError as e:
        raise EFIIOError(f"Error reading SSN convergence ratio data file '{data_file}': {e}") from e

    return ssn_data


def calc_sig_figs(blast_conv_data: Dict[int, Any]) -> int:
    """
    Compute the number of significant figures that are used for formatting.

    Parameters
    ----------
        blast_conv_data
            Dictionary of dictionaries, mapping cluster ID to data

    Returns
    -------
        Int, representing the number of digits to use when formatting the output convergence ratio
    """

    # Extract only the valid floats from our nested dictionaries
    valid_ratios = [v['ratio'] for v in blast_conv_data.values() if isinstance(v['ratio'], float)]

    digits = 2
    if valid_ratios:
        max_val = max(valid_ratios)
        min_val = min(valid_ratios)
        diff = max_val - min_val

        if diff > 1e10:
            digits = -int(math.log(diff) - 0.5) + 2

        digits = max(0, digits)

    return digits


def save_merged_data(output: str, blast_conv_data: Dict[int, Any], ssn_conv_data: Dict[int, Any], digits: int):
    """
    Merge the individual convergence ratio data into one file.

    Parameters
    ----------
        output
            Path to the output file
        blast_conv_data
            Dictionary of dictionaries, mapping cluster ID to BLAST-based data
        ssn_conv_data
            Dictionary of dictionaries, mapping cluster ID to SSN-based data
        digits:
            The number of digits to use when formatting the output convergence ratio
    """

    try:
        with open(output, 'w') as f_out:
            f_out.write("\t".join(["Cluster Number", "Convergence Ratio", "Number of IDs", "Number of BLAST Matches", "SSN Cluster Convergence Ratio", "Number of Nodes", "Number of Edges"]) + "\n")

            # Iterate through the dictionary and write the formatted rows
            for cluster_num, metrics in sorted(blast_conv_data.items()):
                blast_conv_ratio = metrics['ratio']
                blast_conv_ratio_fmt = f"{blast_conv_ratio:.{digits}e}" if isinstance(blast_conv_ratio, float) else str(blast_conv_ratio)

                ssn_metrics = ssn_conv_data.get(cluster_num)
                if ssn_metrics is None:
                    raise EFIDataError(
                        f"Unable to find cluster ID {cluster_num} in SSN convergence ratio data"
                    )
                ssn_conv_ratio = ssn_metrics['ratio']
                ssn_conv_ratio_fmt = f"{ssn_conv_ratio:.{digits}e}" if isinstance(ssn_conv_ratio, float) else str(ssn_conv_ratio)

                # Write all columns separated by tabs
                f_out.write("\t".join([str(cluster_num), blast_conv_ratio_fmt, str(metrics['nodes']), str(metrics['edges']), ssn_conv_ratio_fmt, str(ssn_metrics['nodes']), str(ssn_metrics['edges'])]) + "\n")
    except OSError as e:
        raise EFICantCreatError(f"Error writing to output file '{output}': {e}") from e


@run_cli
def main():
    args = check_args(create_parser().parse_args())

    blast_conv_data = load_blast_conv_files(args.stats)

    ssn_conv_data = load_ssn_conv_data(args.ssn_conv_ratio)

    digits = calc_sig_figs(blast_conv_data)

    # Output the data to a tab-separated file
    save_merged_data(args.output, blast_conv_data, ssn_conv_data, digits)


if __name__ == "__main__":
    main()


