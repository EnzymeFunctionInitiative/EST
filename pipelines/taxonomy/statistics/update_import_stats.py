import argparse
import json
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFIDataError,
    EFIIOError,
    EFINoInputError,
    run_cli,
)


def create_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Process taxonomy tool stats.")
    parser.add_argument("--stats-file", nargs="+", type=str, required=True, help="List of paths to stats files")
    parser.add_argument("--output", type=str, required=True, help="Desired output filename")

    return parser


def check_args(args: argparse.Namespace) -> argparse.Namespace:
    stats_files_list = []
    for stat_file in args.stats_file:
        if not os.path.exists(stat_file):
            raise EFINoInputError(f"Stats file '{stat_file}' does not exist")
        stats_files_list.append(os.path.abspath(stat_file))

    args.stats_file = stats_files_list
    return args


@run_cli
def main():
    args = check_args(create_parser().parse_args())

    combined = {}

    # loop over the stats files and update; detection of overwriting already
    # set values associated with keys is not currently implemented.
    for stats_file in args.stats_file:
        try:
            with open(stats_file, "r") as f:
                stats = json.load(f)
        except FileNotFoundError as e:
            raise EFINoInputError(f"Stats file '{stats_file}' not found") from e
        except OSError as e:
            raise EFIIOError(f"Unable to read stats file '{stats_file}': {e}") from e
        except json.JSONDecodeError as e:
            raise EFIDataError(f"Invalid JSON in stats file '{stats_file}': {e}") from e

        if not isinstance(stats, dict):
            raise EFIDataError(f"Stats file '{stats_file}' must contain a JSON object")
        print(stats)
        combined.update(stats)

    print(combined)
    # the website needs to have the number ids contained by the
    # sunburst_tax.json file set to the "num_unique_ids" key
    combined.update(
        {
            "num_unique_ids": combined.get("num_sunburst_ids", 0)
        }
    )
    print(combined)

    try:
        with open(args.output, "w") as f:
            json.dump(combined, f, indent=4)
            f.write("\n")
    except OSError as e:
        raise EFICantCreatError(f"Unable to write stats output '{args.output}': {e}") from e


if __name__ == "__main__":
    main()


