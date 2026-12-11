#!/usr/bin/env python3

import argparse
import glob
import json
import os

import shared_args
from pyEFI.exit_codes import EFICantCreatError, EFINoInputError, run_cli

NXF_SCRIPT = "pipelines/convergenceratio/convergenceratio.nf"

def add_args(parser: argparse.ArgumentParser):
    """
    Add arguments for Convergence Ratio pipeline to ``parser``
    """
    parser.add_argument("--ascore", required=False, type=int, default=5, help="The alignment score to use for the BLAST computations; this is converted to an e-value")
    parser.add_argument("--ssn-input", required=True, type=str, help="The SSN file to use for computing convergence ratios")
    parser.add_argument("--fasta-db", type=str, required=True, help="FASTA file or BLAST database to retrieve sequences from")
    shared_args.add_args(parser)

def check_args(args: argparse.Namespace) -> argparse.Namespace:
    """
    Test file paths and rewrite them to be absolute
    """
    # Check for shared args validity
    args = shared_args.check_args(args)

    if not os.path.exists(args.ssn_input):
        raise EFINoInputError(f"SSN Input file '{args.ssn_input}' does not exist")

    if len(glob.glob(f"{args.fasta_db}.*")) == 0:
        raise EFINoInputError(f"FASTA database '{args.fasta_db}' not found")

    if args.workflow_def is None:
        args.workflow_def = os.path.abspath(NXF_SCRIPT)

    args.ssn_input = os.path.abspath(args.ssn_input)
    args.fasta_db = os.path.abspath(args.fasta_db)
    return args

def create_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Render params.yml for GND nextflow pipeline")
    add_args(parser)
    return parser

def render_params(ssn_input, ascore, efi_config, efi_db, fasta_db, output_dir, **kwargs: dict):
    evalue = f"1e-{ascore}"
    params = {
        "blast_evalue": evalue,
        "efi_config": efi_config,
        "efi_db": efi_db,
        "fasta_db": fasta_db,
        "final_output_dir": output_dir,
        "ssn_input": ssn_input,
    }

    # Handle kwargs dict, assuming each entry is a parameter to be added to params
    params.update(kwargs)

    # Remove parameter keys with None values
    params = {key: value for key, value in params.items() if value != None}

    params_file = os.path.join(output_dir, shared_args.PARAMS_NAME)
    try:
        with open(params_file, "w") as f:
            json.dump(params, f, indent=4)
    except OSError as e:
        raise EFICantCreatError(f"Could not write params file '{params_file}': {e}") from e
    print(f"Wrote params to '{params_file}'")
    return params_file


@run_cli
def main():
    args = check_args(create_parser().parse_args())
    params_file = render_params(**vars(args))
    shared_args.save_run_script(args, workflow_def=args.workflow_def, params_file=params_file)


if __name__ == "__main__":
    main()

