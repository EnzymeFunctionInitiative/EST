#!/usr/bin/env python3

import argparse
from jinja2 import Environment, FileSystemLoader, TemplateError, TemplateNotFound, select_autoescape
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFIConfigError,
    EFINoInputError,
)

SCRIPT_NAME = "run_nextflow.sh"
PARAMS_NAME = "params.yml"
DEFAULT_TEMPLATE = "run_nextflow_cli.sh.jinja"

def add_args(parser: argparse.ArgumentParser, use_output_dir: bool = True):
    """
    Add arguments common to all pipeline parameters
    """
    if use_output_dir == True:
        parser.add_argument("--output-dir", required=True, type=str, help="Location for results. Will be created if it does not exist")
    parser.add_argument("--efi-config", required=True, type=str, help="EFI configuration file path")
    parser.add_argument("--efi-db", required=True, type=str, help="Name of the MySQL database to use (e.g. efi_202406) or name of the SQLite file")
    parser.add_argument("--nextflow-config", required=True, type=str, help="Path to the Nextflow configuration file to use (e.g. conf/docker.config)")
    parser.add_argument("--job-id", default=42, help="Identifier used to in the job name when submitting a Nextflow job to a scheduler")
    parser.add_argument("--workflow-def", help="Path to the Nextflow workflow definition file, relative to repository root (e.g. pipelines/est/est.nf)")

    # template args, for creating run scripts
    default_template_path = os.path.join(os.path.dirname(__file__), "templates")
    parser.add_argument("--templates-dir", type=str, default=default_template_path, help="Directory where job script templates are stored")
    # do not add a default value for --template because the create_nextflow_job.py script needs
    # to know if a template was specified or not
    parser.add_argument("--template", type=str, help="Name of template file to use -- must be one of those located in --templates-dir or bin/templates")

def check_args(args: argparse.Namespace) -> argparse.Namespace:
    """
    Test file paths and rewrite them to be absolute. Ensures target directory
    exists and is empty. Modifies ``args`` parameter.

    Raises EFIConfigError / EFINoInputError / EFICantCreatError on failure.
    """
    if not os.path.exists(args.nextflow_config):
        raise EFINoInputError(f"Nextflow config file '{args.nextflow_config}' does not exist")

    if not os.path.exists(args.efi_config):
        raise EFINoInputError(f"EFI config file '{args.efi_config}' does not exist")

    if os.path.exists(args.output_dir):
        if not os.path.isdir(args.output_dir):
            raise EFICantCreatError(f"Output path '{args.output_dir}' exists and is not a directory")
        try:
            existing_entries = os.listdir(args.output_dir)
        except OSError as e:
            raise EFICantCreatError(f"Could not inspect output directory '{args.output_dir}': {e}") from e
        if len(existing_entries) > 0:
            raise EFICantCreatError(
                f"Output directory '{args.output_dir}' is not empty, refusing to create params.yml"
            )
    else:
        try:
            os.makedirs(args.output_dir)
        except OSError as e:
            raise EFICantCreatError(f"Could not create output directory '{args.output_dir}': {e}") from e

    # set the default template
    if args.template is None:
        args.template = DEFAULT_TEMPLATE

    if args.workflow_def is not None:
        args.workflow_def = os.path.abspath(args.workflow_def)

    args.output_dir = os.path.abspath(args.output_dir)
    args.efi_config = os.path.abspath(args.efi_config)
    args.nextflow_config = os.path.abspath(args.nextflow_config)
    if os.path.exists(args.efi_db):
        args.efi_db = os.path.abspath(args.efi_db)
    return args

def save_run_script(args: argparse.Namespace, workflow_def: str, params_file: str):
    """
    Save the nextflow execution command to a file for easier use by the user.

    Parameters
    ----------
        args
            ArgumentParser containing all the arguments used to generate the params file
        workflow_def
            Path to a Nextflow workflow definition
        params_file
            Path to a file containing the parameters passed to a Nextflow workflow
    """
    if not os.path.isdir(args.templates_dir):
        raise EFIConfigError(f"Templates directory '{args.templates_dir}' does not exist")

    try:
        env = Environment(loader=FileSystemLoader(args.templates_dir), autoescape=select_autoescape())
        sh_template = env.get_template(args.template)
    except TemplateNotFound as e:
        raise EFIConfigError(
            f"Run script template '{args.template}' not found in '{args.templates_dir}'"
        ) from e
    except TemplateError as e:
        raise EFIConfigError(f"Failed to load run script template '{args.template}': {e}") from e

    pipeline_name = os.path.splitext(os.path.basename(workflow_def))[0]

    try:
        run_script = sh_template.render(workflow_definition=workflow_def,
                                        params_file=params_file,
                                        output_dir=args.output_dir,
                                        config_path=args.nextflow_config,
                                        jobtype=pipeline_name,
                                        job_id=args.job_id,
                                        report_file="report.html",
                                        timeline_file="timeline.html")
    except TemplateError as e:
        raise EFIConfigError(f"Failed to render run script template '{args.template}': {e}") from e

    startup_script = os.path.join(args.output_dir, SCRIPT_NAME)
    try:
        with open(startup_script, "w") as f:
            f.write(run_script)
            f.write("\n")
    except OSError as e:
        raise EFICantCreatError(f"Could not write Nextflow script '{startup_script}': {e}") from e
    print(f"Wrote Nextflow script to {startup_script}")


