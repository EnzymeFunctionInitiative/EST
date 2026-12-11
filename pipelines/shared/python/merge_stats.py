import argparse
import json
import os
import sys
from typing import Any, Dict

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
    parser = argparse.ArgumentParser(description="Merge muliple json statistics files into one")
    parser.add_argument("--input", nargs="+", type=str, required=True, help="Paths to json files")
    parser.add_argument("--output", type=str, required=True, help="Desired output filename")

    return parser


def check_args(args: argparse.Namespace) -> argparse.Namespace:
    for filename in args.input:
        if not os.path.exists(filename):
            raise EFINoInputError(f"Input filename '{filename}' does not exist")
    return args


def deep_merge(base: Dict[Any, Any], update: Dict[Any, Any]) -> Dict[Any, Any]:
    """
    Recursively merges 'update' into 'base'.
    """
    if not isinstance(update, dict):
        raise EFIDataError(f"Expected JSON object (dict) when merging statistics, got {type(update).__name__}")
    for key, value in update.items():
        if key in base and isinstance(base[key], dict) and isinstance(value, dict):
            # Both are dicts, dive deeper
            deep_merge(base[key], value)
        else:
            # Not a dict or key doesn't exist, just assign/overwrite
            base[key] = value
    return base


@run_cli
def main():
    args = check_args(create_parser().parse_args())

    merged_data = {}

    for filename in args.input:
        try:
            with open(filename, 'r') as fh:
                data = json.load(fh)
        except FileNotFoundError as e:
            raise EFINoInputError(f"Input file '{filename}' does not exist") from e
        except OSError as e:
            raise EFIIOError(f"Unable to read input JSON file '{filename}': {e}") from e
        except json.JSONDecodeError as e:
            raise EFIDataError(f"Input file '{filename}' is not valid JSON: {e}") from e

        if not isinstance(data, dict):
            raise EFIDataError(f"Input JSON file '{filename}' must contain a top-level JSON object")
        deep_merge(merged_data, data)

    try:
        with open(args.output, 'w') as output_file:
            json.dump(merged_data, output_file, indent=4)
    except OSError as e:
        raise EFICantCreatError(f"Unable to write merged statistics to '{args.output}': {e}") from e


if __name__ == "__main__":
    main()

