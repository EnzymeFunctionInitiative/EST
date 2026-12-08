import argparse
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI.exit_codes import EFINoInputError, run_cli
from pyEFI.transcode import fasta_to_parquet


def create_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser()
    parser.add_argument("--fasta", type=str, required=True, help="The FASTA file to transcode")
    parser.add_argument("--output", type=str, required=True, help="Output filename for transcoded FASTA")
    return parser


def check_args(args: argparse.Namespace) -> argparse.Namespace:
    if not os.path.exists(args.fasta):
        raise EFINoInputError(f"FASTA file '{args.fasta}' does not exist")
    args.fasta = os.path.abspath(args.fasta)
    return args


@run_cli
def main():
    args = check_args(create_parser().parse_args())
    print(fasta_to_parquet(args.fasta, args.output))


if __name__ == '__main__':
    main()

