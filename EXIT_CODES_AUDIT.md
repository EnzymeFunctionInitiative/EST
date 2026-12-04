# Phase 1 Error-Handling & Documentation Audit (`EXIT_CODES_AUDIT.md`)

**Audit Scope:** Strictly read-only Phase 1 inventory of exit/failure paths across `.pl`, `.pm`, `.py`, `.nf`, and Nextflow `.config` files, plus POD and user/developer documentation gaps.  
**Excluded Directories:** `.git/`, `work/`, `tests/test_data/`, `test_results*/`, `efi-env/`, `lib/pyEFI/build/`, `old/`, `legacy_est/` (legacy archive), and vendored third-party `database_tools/mirror/` (summarized separately).

---

## Executive Summary

1. **Exit Codes Are Nearly Monolithic (`0` or `1` / `die`):**
   - Almost all Perl `.pl` scripts use bare `die "..."` (exiting `255` or `$!`, often without consistent `STDERR` formatting) or `exit(1)` / `exit(not $optParser->wantHelp())` (`0` on `--help`, `1` on CLI parse failure). One script (`pipelines/gnd/convert_metadata_to_id_list.pl:56`) calls `exit(-1)` (wrapping to `255` in POSIX) without printing the generated help text.
   - Almost all Python scripts call `exit(1)` or `sys.exit(1)` and print error messages to **`stdout`** instead of `sys.stderr`. Two scripts (`merge_shortbred.py:131`, `get_connectivity.py:24`) pass strings to `sys.exit("...")` (which prints to `stderr` and exits `1`).
   - `bin/shared_args.py:64` returns `None` on validation failure; callers (`bin/create_*_nextflow_params.py`) generally handle this, but `create_nextflow_job.py` only exposes 5 of the 11 `create_*_nextflow_params.py` pipelines.
   - Nextflow workflows only define `errorStrategy` in one file (`pipelines/clusteranalysis/subworkflows/msa.nf`: lines 34–37 and 143); `conf/slurm.config`, `conf/pbspro.config`, `conf/pbstorque.config`, `conf/docker.config`, and `conf/singularity.config` define no shared retry/termination policy.
2. **POD & Documentation Coverage:**
   - Out of **160** active `.pl`/`.pm` files audited (excluding `database_tools/mirror/`):
     - **0** files contain a `DIAGNOSTICS` POD section.
     - **61** files have partial POD (`NAME`, `SYNOPSIS`, `DESCRIPTION`, and for `.pm` files `METHODS`/`SCHEMA`), but **all 17** `.pl` files with POD omit `OPTIONS` and `DIAGNOSTICS`.
     - **99** files have **no POD at all**, including **18** active pipeline `.pl` scripts and **39** `lib/EFI/**` modules (plus **14** legacy `lib/` modules, **10** root/`scripts`/`util` `.pl` scripts, and **18** non-mirror `database_tools/` files).
   - Multiple mismatches exist between `docs/getting_started.rst` (and linked guides) and the actual repository (missing tools from `Dockerfile`, broken test script example filename, `--config-file` vs `--efi-config`, `download_efi_db.sh` vs `download_efi_dbs.sh`, `src/` vs `pipelines/`, and `conf/est/docker.config` vs `conf/docker.config`).

---

## 1. Proposed Standardized Exit-Code Taxonomy

Aligned with POSIX conventions and `<sysexits.h>` (`64–78`), designed to work uniformly across Perl (`EFI::ExitCodes`), Python (`pyEFI.exit_codes`), and Nextflow `errorStrategy`:

| Exit Code | Symbolic Constant | Category | Meaning / When to Use | Nextflow `errorStrategy` Mapping |
| :--- | :--- | :--- | :--- | :--- |
| `0` | `EX_OK` | Success | Normal completion, `--help`, `--version`, or intentional no-op (e.g., empty DB table skip). | Success (continue DAG) |
| `1` | `EX_FAILURE` | General Runtime Error | Uncategorized runtime failure or verification test assertion mismatch (`diff` failed). Avoid when a specific code below applies. | `terminate` |
| `2` | `EX_USAGE_CLI` | CLI Usage / Bad Invocation | Unknown flags, missing required CLI options, mutually exclusive flags violated, invalid CLI numeric/enum value (matches `argparse` & POSIX shell convention). | `terminate` |
| `64` | `EX_USAGE` | Command Line Usage (`sysexits.h`) | Optional strict `sysexits.h` alias; prefer `2` at CLI entry points so `argparse` and Perl `EFI::Options` match without remapping. | `terminate` |
| `65` | `EX_DATAERR` | Input Data / Validation Error | Malformed FASTA/XGMML/JSON/CD-HIT/TSV, sequence count too low (`<= 1`), 0 BLAST hits, empty cluster map, edges > `--max-edges`, checksum mismatch, invalid GNN/sequence type. | `terminate` |
| `66` | `EX_NOINPUT` | Missing / Unreadable Input | Required input file or directory does not exist, or `open(<)` fails (`ENOENT`/`EACCES` on input path). | `terminate` |
| `69` | `EX_UNAVAILABLE` | External Service / Tool Unavailable | Missing external binary (`blastall`, `duckdb`, `unzip`, `convert`), unreachable DB server, failed HTTP/FTP download, missing runtime dependency. | `terminate` (or `retry` once if network download) |
| `70` | `EX_SOFTWARE` | Internal Software Error | Missing required constructor args in `.pm` libraries, unexpected internal state, SQL `prepare()` failure, XML parser initialization bug. | `terminate` |
| `71` | `EX_OSERR` | Operating System Error | `fork()` / `exec()` failure, `STDERR` redirection failure, unexpected OS resource error. | `terminate` |
| `73` | `EX_CANTCREAT` | Cannot Create Output | Output file `open(>)`, `make_path()`/`mkdir()`, `copy()`, `unlink()`, `rmtree()`, or SQLite GND DB creation failure. | `terminate` |
| `74` | `EX_IOERR` | I/O Read/Write Error | Read/write failure on an already-opened stream, pipe (`-|`), or disk write (`IOError`). | `terminate` |
| `75` | `EX_TEMPFAIL` | Temporary / Transient Failure | Transient HPC/Slurm glitch, SQLite lock/busy, transient network timeout. Safe to retry. | `retry` (`maxRetries = 2`) |
| `78` | `EX_CONFIG` | Configuration Error | Missing/unparseable `efi.config`, invalid `dbi` type, missing required environment variable (`EFISHARED`, `EFI_DB`, `EFI_DB_DIR`, `BLASTDB`, `EFIDBHOME`). | `terminate` |
| `137, 139, 140, 143` | *(POSIX/Slurm signals)* | Resource Limit / Signal | OOM (`137`), segfault (`139`), Slurm/walltime timeout (`140`), `SIGTERM` (`143`). | Process-specific: `ignore` for optional per-cluster stages (e.g., `muscle3_align`) or `retry` with higher memory/time |

### Implementation Conventions for Phase 2
- **Perl `.pm` Modules:** Libraries should throw structured exceptions (or `Carp::croak` with typed error metadata / `EFI::Exception` or `die { code => ..., message => ... }`) instead of calling `exit()`. Libraries must never mask missing constructor parameters with raw `die` without caller catchability.
- **Perl `.pl` CLI Scripts:** Catch library exceptions (or check return status), print a single structured `ERROR [<code>]: <message>\n` to `STDERR` (never `STDOUT` for errors), and call `exit($EXIT_CODE)`. Replace `exit(not $optParser->wantHelp())` with `exit($optParser->wantHelp() ? EX_OK : EX_USAGE_CLI)` (`0` vs `2`).
- **Python CLI Scripts:** Print validation/runtime errors to `sys.stderr` (`print(..., file=sys.stderr)` or `logging`), and call `sys.exit(EX_*)` instead of bare `exit(1)` or `sys.exit("msg")`.
- **Nextflow Processes:** Emit shell errors to `>&2`, exit with `65`/`66`/`69`/`78` instead of bare `exit 1`, and add a shared `errorStrategy` closure in `conf/slurm.config` (and `pbspro.config`/`pbstorque.config`) that retries `75` and terminates on `2, 65, 66, 70, 78`.

---

## 2. File-by-File Failure & Exit Mapping Table

### 2.1 Nextflow Workflows & Configuration (`.nf`, `.config`)

| File | Line | Current Call | Failure Condition | Recommended Exit Code / Action |
| :--- | :--- | :--- | :--- | :--- |
| `conf/pbspro.config` | 38 | `throw new IllegalArgumentException(...)` | Unsupported type passed to `convertResourceAllocation()` | Keep (`IllegalArgumentException` at config parse time); extract shared helper to `pipelines/shared/nextflow/util.nf` or config include |
| `conf/pbstorque.config` | 38 | `throw new IllegalArgumentException(...)` | Unsupported type passed to `convertResourceAllocation()` | Keep (`IllegalArgumentException` at config parse time) |
| `conf/slurm.config` | 38 | `throw new IllegalArgumentException(...)` | Unsupported type passed to `convertResourceAllocation()` | Keep (`IllegalArgumentException` at config parse time); add global `errorStrategy` handling `75` (`retry`) vs `2,65,66,70,78` (`terminate`) |
| `pipelines/clusteranalysis/subworkflows/msa.nf` | 34–37 | `errorStrategy { task.exitStatus in [137, 139, 140] ? 'ignore' : 'terminate' }` | `muscle3_align` OOM (`137`), segfault (`139`), or timeout (`140`) | Keep (already documented); optionally include `75` (`retry` before `ignore`) |
| `pipelines/clusteranalysis/subworkflows/msa.nf` | 143 | `errorStrategy 'ignore'` | `run_clustal_omega` failure (non-crucial optional output) | Keep (explicitly documented as non-fatal) |
| `pipelines/est/subworkflows/import.nf` | 19 | `echo "ERROR: ..."; exit 1;` | `all_sequences.fasta` empty after `blast` merge | Send to `>&2` and `exit 65` (`EX_DATAERR`) |
| `pipelines/est/subworkflows/import.nf` | 26 | `echo "ERROR: ..."; exit 1;` | `all_sequences.fasta` empty after merge | Send to `>&2` and `exit 65` (`EX_DATAERR`) |
| `pipelines/est/subworkflows/import.nf` | 92 | `.ifEmpty { error "No FASTA sequences were retrieved..." }` | Empty FASTA channel before `cat_fasta_files` | Keep Nextflow `error` (workflow-level fail-fast) |
| `pipelines/gnd/gnd.nf` | 84 | `echo "BLAST did not return any matches..." \| tee /dev/stderr; exit 1` | `init_blast.out` empty (0 BLAST hits, likely nucleotide query) | `exit 65` (`EX_DATAERR`) |
| `pipelines/gnd/gnd.nf` | 188 | `error "Mode '${params.import_mode}' is invalid"` | Invalid `params.import_mode` | Keep Nextflow `error` (workflow config validation) |
| `pipelines/shared/nextflow/sequence.nf` | 124 | `error "Mode '${params.import_mode}' not yet implemented"` | Unsupported `params.import_mode` | Keep Nextflow `error` |
| `pipelines/shared/nextflow/sequence.nf` | 183 | `echo "BLAST did not return any matches..."; exit 1` | `init_blast.out` empty in `get_source_ids_blast` | Redirect message to `>&2` and `exit 65` (`EX_DATAERR`) |
| `pipelines/shared/nextflow/sequence.nf` | 239 | `echo "User input fasta file does not have enough sequences..."; exit 1` | Cleaned FASTA has `<= 1` sequences in `validate_fasta_file` | Redirect message to `>&2` and `exit 65` (`EX_DATAERR`) |
| `pipelines/shared/nextflow/util.nf` | 11 | `throw new IllegalArgumentException(...)` | Unsupported type in `convertResourceAllocation()` | Keep |
| `pipelines/shared/nextflow/util.nf` | 204 | `error "params.final_output_dir must be set..."` | Missing `params.final_output_dir` in `writeRunStart` | Keep Nextflow `error` |
| `pipelines/verify/verify_cluster_expand.nf` | 8, 11 | `error "❌ Error: --blast_input / --cdhit_input parameter is missing..."` | Missing required verification parameters | Keep Nextflow `error` (note usage text says `verify_cluster_expand_mux.nf`, mismatching filename `verify_cluster_expand.nf`) |
| `pipelines/verify/verify_cluster_expand.nf` | 58 | `exit 1` | `diff` mismatch between Perl and Python cluster expansion | Keep `1` (`EX_FAILURE` for verification check) or emit message to `>&2` |

---

### 2.2 Python CLI Scripts & `pyEFI` Library (`.py`)

| File | Line | Current Call | Failure Condition | Recommended Exit Code / Action |
| :--- | :--- | :--- | :--- | :--- |
| `bin/create_cgfpidentify_nextflow_params.py` | 59 | `exit(1)` | Validation failure (`fail` or `shared_args.check_args` returned `None`) | Print to `sys.stderr`; `sys.exit(2)` (`EX_USAGE_CLI`) or `66`/`78` per failure |
| `bin/create_cgfpquantify_nextflow_params.py` | 61 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/create_clusteranalysis_nextflow_params.py` | 80 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/create_colorssn_nextflow_params.py` | 46 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/create_conv_ratio_nextflow_params.py` | 47 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/create_est_nextflow_params.py` | 105 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/create_generatessn_nextflow_params.py` | 57 | `exit(1)` | `--est-output-dir` does not exist in `auto` mode | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `bin/create_generatessn_nextflow_params.py` | 112 | `exit(1)` | Missing input files or invalid `shared_args` | Print to `sys.stderr`; `sys.exit(66)` / `2` |
| `bin/create_gnd_nextflow_params.py` | 61 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/create_gnt_nextflow_params.py` | 60 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/create_nb_conn_nextflow_params.py` | 41 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/create_nextflow_job.py` | 43 | `exit(1)` | Unknown `args.pipeline` subcommand | Print to `sys.stderr`; `sys.exit(2)` (`EX_USAGE_CLI`) |
| `bin/create_taxonomy_nextflow_params.py` | 76 | `exit(1)` | Validation failure in `check_args` | Print to `sys.stderr`; `sys.exit(2)` |
| `bin/download_file.py` | 226, 248 | `sys.exit(1)` | HTTP download failed (`download_file != True`) | Print to `sys.stderr`; `sys.exit(75)` (`EX_TEMPFAIL`) or `69` (`EX_UNAVAILABLE`) |
| `bin/download_file.py` | 231, 258 | `sys.exit(1)` | Downloaded file MD5 checksum mismatch | Print to `sys.stderr`; `sys.exit(65)` (`EX_DATAERR`) |
| `bin/download_file.py` | 253 | `sys.exit(1)` | Remote checksum retrieval returned `None` | Print to `sys.stderr`; `sys.exit(75)` / `69` |
| `lib/pyEFI/pyEFI/BioHMMLogo.py` | 59 | `raise FileNotFoundError(...)` | HMM file missing on disk | Keep exception (library); callers exit `66` (`EX_NOINPUT`) |
| `lib/pyEFI/pyEFI/BioHMMLogo.py` | 64 | `raise ValueError(...)` | HMM file lacks required alignment map | Keep exception (library); callers exit `65` (`EX_DATAERR`) |
| `lib/pyEFI/pyEFI/cli.py` | 24, 35 | `exit(1)` | `--proxies` arg not in `KEY:VALUE` format or non-integer DPI | Raise `ValueError` in library (or `sys.exit(2)` in `argparse` type validator) instead of bare `exit(1)` |
| `lib/pyEFI/pyEFI/statistics.py` | 21 | `raise ValueError(...)` | Edge count exceeds theoretical maximum for node count | Keep exception (library) |
| `pipelines/cgfpquantify/shortbred/merge_shortbred.py` | 131 | `sys.exit("Unable to open: ...")` | `open()` failed in `try_open()` (bare `except:` swallows cause) | Catch `OSError` specifically; print to `sys.stderr`; `sys.exit(66)` (read) or `73` (write) |
| `pipelines/convergenceratio/statistics/merge_conv_ratios.py` | 21 | `exit(1)` | `--stats` has no input JSON files | `sys.exit(2)` (`EX_USAGE_CLI`) or `66` (`EX_NOINPUT`) |
| `pipelines/convergenceratio/statistics/merge_conv_ratios.py` | 48 | `raise Exception(f"Invalid filename format '{filename}'")` | JSON filename does not match `Cluster_(\d+)_conv_ratio\.json` | Raise `ValueError`; catch in `__main__` and `sys.exit(65)` (`EX_DATAERR`) |
| `pipelines/convergenceratio/statistics/merge_conv_ratios.py` | 103 | `sys.exit(1)` | `IOError` reading `--ssn-conv-ratio` table | `sys.exit(66)` (`EX_NOINPUT`) / `74` (`EX_IOERR`) |
| `pipelines/convergenceratio/statistics/merge_conv_ratios.py` | 171 | `sys.exit(1)` | Cluster ID missing in SSN convergence ratio data (`KeyError`) | `sys.exit(65)` (`EX_DATAERR`) |
| `pipelines/convergenceratio/statistics/merge_conv_ratios.py` | 175 | `sys.exit(1)` | `IOError` writing output file | `sys.exit(73)` (`EX_CANTCREAT`) / `74` (`EX_IOERR`) |
| `pipelines/est/statistics/render_boxplotstats_sql_template.py` | 41 | `exit(1)` | `--blast-output` file does not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/est/visualization/export_blast_results_plot_json.py` | 53 | `exit(1)` | `--boxplot-stats` file does not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/est/visualization/plot_blast_results.py` | 66 | `exit(1)` | `--boxplot-stats` file does not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/generatessn/threshold/render_threshold_blast_sql_template.py` | 67 | `exit(1)` | Input file validation failed (`check_args`) | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/axa_blast/render_prereduce_sql_template.py` | 30 | `exit(1)` | Input file validation failed (`check_args`) | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/axa_blast/transcode_blast.py` | 22 | `exit(1)` | One or more `--blast-output` files do not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/blastreduce/render_reduce_sql_template.py` | 35 | `exit(1)` | Input file validation failed (`check_args`) | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/blastreduce/transcode_fasta_lengths.py` | 19 | `exit(1)` | Input file validation failed (`check_args`) | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/condense/render_restore_sql_template.py` | 21 | `exit(1)` | Input file validation failed (`check_args`) | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/condense/transcode_restored_blast.py` | 21 | `exit(1)` | Input file validation failed (`check_args`) | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/connectivity/get_connectivity.py` | 24 | `sys.exit("Error: Need --input-blast ... OR --input-xgmml ...")` | Neither `--input-blast` nor `--input-xgmml` provided | Print to `sys.stderr`; `sys.exit(2)` (`EX_USAGE_CLI`) |
| `pipelines/shared/python/merge_stats.py` | 22 | `exit(1)` | One or more `--input` files do not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/statistics/conv_ratio.py` | 28 | `exit(1)` | `--blast-output` or `--fasta` does not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/visualization/compute_length_histogram.py` | 49, 115, 147 | `sys.exit(1)` | `FileNotFoundError` reading ID, FASTA, or length mapping file | `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/visualization/compute_length_histogram.py` | 231 | `sys.exit(1)` | Neither `--fasta-file` nor `--length-mapping-file` provided | `sys.exit(2)` (`EX_USAGE_CLI`) |
| `pipelines/shared/visualization/export_length_histogram_json.py` | 51 | `exit(1)` | `--lengths` file does not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/visualization/export_length_histogram_json.py` | 54 | `exit(1)` | `--frac` out of range `[0.0, 1.0]` | Print to `sys.stderr`; `sys.exit(2)` (`EX_USAGE_CLI`) |
| `pipelines/shared/visualization/plot_length_data.py` | 50 | `exit(1)` | `--lengths` file does not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |
| `pipelines/taxonomy/statistics/update_import_stats.py` | 23 | `exit(1)` | One or more `--stats-file` paths do not exist | Print to `sys.stderr`; `sys.exit(66)` (`EX_NOINPUT`) |

---

### 2.3 Perl Pipeline Entry-Point Scripts (`pipelines/**/*.pl`)

| File | Line | Current Call | Failure Condition | Recommended Exit Code / Action |
| :--- | :--- | :--- | :--- | :--- |
| `pipelines/cgfpidentify/create/create_identify_ssn.pl` | 60 | `open ... or die` | Cannot read ShortBRED marker data file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/cgfpidentify/create/create_identify_ssn.pl` | 99 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/cgfpidentify/create/create_identify_ssn.pl` | 109 | `exit(1)` | Invalid `--input` path (`not -f`) | Print errors to `STDERR`; `exit(66)` (`EX_NOINPUT`) |
| `pipelines/cgfpidentify/prep/get_id_list.pl` | 40 | `open ... or die` | Cannot write `--id-list` output file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/cgfpidentify/prep/get_id_list.pl` | 71 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/cgfpidentify/prep/make_cdhit_table.pl` | 39 | `open ... or die` | Cannot write `--table-file` output | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/cgfpidentify/prep/make_cdhit_table.pl` | 79 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/cgfpidentify/prep/make_identify_stats.pl` | 69 | `open ... or die` | Cannot read marker/input file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/cgfpidentify/prep/make_identify_stats.pl` | 93 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/cgfpquantify/create/create_quantify_ssn.pl` | 64 | `open ... or die` | Cannot write metagenome description file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/cgfpquantify/create/create_quantify_ssn.pl` | 98, 126 | `open ... or die` | Cannot read protein file or cluster file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/cgfpquantify/create/create_quantify_ssn.pl` | 171 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/cgfpquantify/create/create_quantify_ssn.pl` | 181 | `exit(1)` | Invalid `--input` path | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/cgfpquantify/prep/get_cluster_mapping.pl` | 30 | `open ... or die` | Cannot write ShortBRED cluster mapping file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/cgfpquantify/prep/get_cluster_mapping.pl` | 68 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/cgfpquantify/prep/make_quantify_stats.pl` | 50 | `open ... or die` | Cannot read quantify input file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/cgfpquantify/prep/make_quantify_stats.pl` | 78 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/clusteranalysis/conv_ratio/collect_aa_ids.pl` | 16–18 | `die "Need ..."` | Missing/invalid CLI args (`aa-count-file`, `id-mapping`, `output-dir`) | `STDERR` + `exit(2)` or `66` (`EX_NOINPUT`) |
| `pipelines/clusteranalysis/conv_ratio/collect_aa_ids.pl` | 42 | `open ... or die` | Cannot write `count_<N>.txt` | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/clusteranalysis/conv_ratio/collect_aa_ids.pl` | 46, 71 | `open ... or die` | Cannot read ID mapping or count file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/clusteranalysis/conv_ratio/count_msa_aa.pl` | 20–24 | `die "Need ..."` | Missing/invalid CLI args (`msa-dir`, `logo-dir`, `aa`, `count-file`, `pct-file`) | `STDERR` + `exit(2)` / `66` |
| `pipelines/clusteranalysis/conv_ratio/count_msa_aa.pl` | 53, 54 | `open ... or die` | Cannot write count or pct file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/clusteranalysis/conv_ratio/count_msa_aa.pl` | 77, 97 | `open ... or die` | Cannot read MSA or logo file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/clusteranalysis/conv_ratio/make_summary_tables.pl` | 20–23 | `die "Need ..."` | Missing CLI arguments/files | `STDERR` + `exit(2)` / `66` |
| `pipelines/clusteranalysis/conv_ratio/make_summary_tables.pl` | 52, 80, 147 | `open ... or die` | Cannot read input/master file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/clusteranalysis/conv_ratio/make_summary_tables.pl` | 101, 102 | `open ... or die` | Cannot write position or percentage summary file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/est/import/append_blast_query.pl` | 23 | `open ... or die` | Cannot read `--blast-query-file` | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/est/import/append_blast_query.pl` | 24 | `open ... or die` | Cannot append to `--output-sequence-file` | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/est/import/append_blast_query.pl` | 51 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/est/import/import_fasta.pl` | 27 | `exit(not $status)` | `EFI::Import::Config::FastaImport` validation failure vs `--help` | `exit($status ? 0 : 2)` |
| `pipelines/est/import/import_fasta.pl` | 49 | `open ... or die` | Cannot read `--uploaded-fasta` | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/est/import/import_fasta.pl` | 50 | `open ... or die` | Cannot write `--output-sequence-file` | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/est/import/import_fasta.pl` | 102 | `open ... or die` | Cannot read sequence mapping file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/est/split_fasta/split_fasta.pl` | 28 | `exit 0` | `--help` requested | Keep `exit(0)` (`EX_OK`) |
| `pipelines/est/split_fasta/split_fasta.pl` | 31, 32 | `die "..."` | Invalid/missing `--source` or `--parts` | `STDERR` + `exit(66)` (missing `--source`) / `exit(2)` (missing `--parts`) |
| `pipelines/est/split_fasta/split_fasta.pl` | 40 | `open ... or die` | Cannot create `fracfile-<N>.fa` (note `$outputDir` is uninitialized in error msg) | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/est/split_fasta/split_fasta.pl` | 45 | `open ... or die` | Cannot open `--source` FASTA | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/est/visualization/retrieve_sequence_lengths.pl` | 30 | `die("Error connecting to database...")` | Database connection failed | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) or `78` (`EX_CONFIG`) |
| `pipelines/est/visualization/retrieve_sequence_lengths.pl` | 49, 59 | `open ... or die` | Cannot write fasta or merged lengths output | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/est/visualization/retrieve_sequence_lengths.pl` | 100 | `open my $reader, "-|", $duckdbCommand or die` | Failed to spawn `duckdb` command | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/est/visualization/retrieve_sequence_lengths.pl` | 130 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI option parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/generatessn/annotations/get_annotations.pl` | 33, 36–38 | `die "Missing ..."` | Missing/invalid `--config`, `--meta-file`, `--out`, `--db-name` | `STDERR` + `exit(2)` / `66` / `78` |
| `pipelines/generatessn/annotations/get_annotations.pl` | 45 | `die "Error connecting to database..."` | Database connection failed | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/generatessn/create/create_ssn.pl` | 30 | `exit(1)` | BLAST edge count exceeds `--max-edges` | `STDERR` + `exit(65)` (`EX_DATAERR`) |
| `pipelines/generatessn/create/create_ssn.pl` | 120 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/generatessn/create/create_ssn.pl` | 153, 225 | `open ... or die` | Cannot open input BLAST file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/generatessn/filter/filter_fasta.pl` | 28, 73 | `open ... or die` | Cannot open input FASTA or ID list file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/generatessn/filter/filter_fasta.pl` | 29 | `open ... or die` | Cannot write output FASTA | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/generatessn/stats/stats.pl` | 14 | `open ... or die` | Cannot write stats output file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/gnd/convert_metadata_to_id_list.pl` | 42 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/gnd/convert_metadata_to_id_list.pl` | 56 | `exit(-1)` | Invalid `--source-meta-file` or `--source-ids-file` (drops `$help` without printing!) | Print `$help` to `STDERR`; `exit(66)` (`EX_NOINPUT`) |
| `pipelines/gnd/create_gnd.pl` | 31 | `die "Invalid database ..."` | `$dbh` falsy (renders lines 32–34 dead code!) | Remove duplicate check; `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/gnd/create_gnd.pl` | 33 | `die "Error connecting to database..."` | Unreachable duplicate DB connection check | Merge with line 31 (`exit(69)`) |
| `pipelines/gnd/create_gnd.pl` | 80 | `die "Unable to save GND to ..."` | `$gnd->save()` returned falsy | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/gnd/create_gnd.pl` | 109 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/gnd/create_gnd.pl` | 118, 137 | `open ... or die` | Cannot open source sequence or BLAST hits file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/gnt/color_gnt_xgmml.pl` | 153 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/gnt/color_gnt_xgmml.pl` | 168 | `exit(1)` | Invalid input file paths (`--ssn`, `--cluster-map`, etc.) | Print to `STDERR`; `exit(66)` (`EX_NOINPUT`) |
| `pipelines/gnt/create_gnns.pl` | 39 | `die "Error connecting to database..."` | Database connection failed | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/gnt/create_gnns.pl` | 49 | `die "Input --cluster-map file was empty\n"` | Empty `--cluster-map` input | `STDERR` + `exit(65)` (`EX_DATAERR`) |
| `pipelines/gnt/create_gnns.pl` | 115 | `die "Unable to save GND to ..."` | `$gnd->save()` failed | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/gnt/create_gnns.pl` | 170 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/neighborhoodconnectivity/color/color_ssn.pl` | 52 | `open ... or die` | Cannot open `--color-map` file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/neighborhoodconnectivity/color/color_ssn.pl` | 107 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/neighborhoodconnectivity/color/color_ssn.pl` | 118 | `exit(1)` | Invalid `--input` or `--color-map` path | Print to `STDERR`; `exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/import/filter_ids.pl` | 34 | `exit(not $status)` | Option validation failure vs `--help` | `exit($status ? 0 : 2)` |
| `pipelines/shared/import/filter_ids.pl` | 42 | `die("Error connecting to database...")` | Database connection failed | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/shared/import/filter_ids.pl` | 128, 136 | `open ... or die` | Cannot write retrieval or master IDs file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/shared/import/get_sequence_ids.pl` | 26 | `exit(not $status)` | Option validation failure vs `--help` | `exit($status ? 0 : 2)` |
| `pipelines/shared/import/get_sequence_ids.pl` | 37 | `die "\n"` | Database connection failed (after `$logger->error(...)`) | `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/shared/import/get_sequence_ids.pl` | 48 | `die "\n"` | `createSource()` failed (unknown/invalid mode) | `exit(2)` (`EX_USAGE_CLI`) or `65` (`EX_DATAERR`) |
| `pipelines/shared/import/get_sequence_ids.pl` | 69 | `die "\n"` | 0 sequences loaded from source | `exit(65)` (`EX_DATAERR`) |
| `pipelines/shared/import/get_sequences.pl` | 26 | `exit(not $status)` | Option validation failure vs `--help` | `exit($status ? 0 : 2)` |
| `pipelines/shared/import/get_sequences.pl` | 63 | `exit(1)` | Unable to find BLAST programs (`$numIds == -1`) | Log to `STDERR`; `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/shared/import/get_sequences.pl` | 92 | `open ... or die` | Cannot read `--domain-id-map` file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/import/get_sunburst_data.pl` | 20 | `exit(not $status)` | Option validation failure vs `--help` | `exit($status ? 0 : 2)` (also add missing `if (not $dbh)` check -> `exit(69)`) |
| `pipelines/shared/import/get_sunburst_data.pl` | 72 | `open ... or die` | Cannot write sunburst stats file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/shared/perl/annotate_mapping_table.pl` | 24 | `die "Error connecting to database..."` | Database connection failed | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/shared/perl/annotate_mapping_table.pl` | 93, 100 | `open ... or die` | Cannot write mapping table or SwissProt table | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/shared/perl/annotate_mapping_table.pl` | 181 | `open ... or die` | Cannot read color mapping file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/perl/annotate_mapping_table.pl` | 211 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/shared/perl/assign_cluster_colors.pl` | 84 | `open ... or die` | Cannot write cluster color map file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/shared/perl/assign_cluster_colors.pl` | 106 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/shared/perl/color_xgmml.pl` | 82 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/shared/perl/color_xgmml.pl` | 95 | `exit(1)` | Invalid input paths (`--ssn`, `--cluster-map`, etc.) | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/perl/compute_conv_ratio.pl` | 70 | `open ... or die` | Cannot write convergence ratio output file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/shared/perl/compute_conv_ratio.pl` | 168, 202 | `open ... or die` | Cannot read index-seqid-map or edgelist file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/perl/compute_conv_ratio.pl` | 232 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/shared/perl/compute_stats.pl` | 108 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/shared/perl/get_id_lists.pl` | 28 | `die "Error connecting to database..."` | Database connection failed | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) |
| `pipelines/shared/perl/get_id_lists.pl` | 109, 374, 385 | `open ... or die` | Cannot write cluster size, all IDs, or ID list file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/shared/perl/get_id_lists.pl` | 488 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/shared/perl/ssn_to_id_list.pl` | 79, 105, 138, 168, 201, 234 | `open ... or die` | Cannot write SSN sequence, metanode, mapping, domain, or seq-type file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/shared/perl/ssn_to_id_list.pl` | 255 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |
| `pipelines/shared/perl/unzip_xgmml_file.pl` | 22 | `die "Invalid file type: not a zip\n"` | Input file magic bytes are not PK zip | `STDERR` + `exit(65)` (`EX_DATAERR`) |
| `pipelines/shared/perl/unzip_xgmml_file.pl` | 29, 55, 60, 62 | `mkdir/unlink/copy/rmtree ... or die` | Filesystem operations during unzip/copy/cleanup failed | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `pipelines/shared/perl/unzip_xgmml_file.pl` | 36 | `die "There was an error executing $cmd..."` | `unzip` command failed (`$err` non-empty) | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) or `65` (`EX_DATAERR` if corrupt zip) |
| `pipelines/shared/perl/unzip_xgmml_file.pl` | 51 | `die "Unable to find a file with the specified extension..."` | Expected extension missing inside zip archive | `STDERR` + `exit(65)` (`EX_DATAERR`) |
| `pipelines/shared/perl/unzip_xgmml_file.pl` | 86 | `open ... or die` | Cannot open input file for zip magic check | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `pipelines/shared/perl/unzip_xgmml_file.pl` | 106 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) | `exit($optParser->wantHelp() ? 0 : 2)` |

---

### 2.4 Perl Libraries (`lib/**/*.pm`)

> **Note:** In `.pm` modules, `die` should become structured `croak` / typed exceptions (carrying the recommended exit code) rather than direct `exit()` calls. Hits inside POD `=head` example blocks are explicitly marked `[POD example]`.

| File | Line(s) | Current Call | Failure Condition | Recommended Exit Code / Action |
| :--- | :--- | :--- | :--- | :--- |
| `lib/BlastUtil.pm` | 3 | `die "Please load efishared..."` | Missing `$ENV{EFISHARED}` | Exception -> `78` (`EX_CONFIG`) |
| `lib/BlastUtil.pm` | 19 | `open ... or die` | Cannot write query file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Data/LengthHistogram.pm` | 49 | `die "Require file argument."` | Missing `$file` arg in method | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Data/LengthHistogram.pm` | 66 | `open ... or die` | Cannot write length file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Database.pm` | 39 | `die "Require config argument"` | Missing `config` arg in `new()` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Database.pm` | 70 | `die "Unable to parse config file..."` | `Config::IniFiles` failed to parse `efi.config` | Exception -> `78` (`EX_CONFIG`) |
| `lib/EFI/Database.pm` | 307, 315 | `die $db->getError()` `[POD example]` | Example DB connection failure | Update POD example to `STDERR` + `exit(EX_UNAVAILABLE)` (`69`) |
| `lib/EFI/Database/Util.pm` | 20 | `die "Require dbh..."` | Missing `dbh` arg in `new()` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/EST/AlignmentScore.pm` | 14 | `die "Invalid number of parts..."` | Malformed alignment score input (< 7 parts) | Exception -> `65` (`EX_DATAERR`) |
| `lib/EFI/GNT/GND.pm` | 394, 452 | `die "Error preparing SQL query..."` | SQLite `prepare()` failed | Exception -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GND/Reader.pm` | 45 | `die "Unable to connect to database..."` | Failed to open SQLite GND file | Exception -> `66` (`EX_NOINPUT`) / `69` (`EX_UNAVAILABLE`) |
| `lib/EFI/GNT/GND/Schema.pm` | 32 | `die "Require database handle dbh"` | Missing `dbh` arg | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN.pm` | 25–27 | `die "Require ..."` | Missing `dbh`, `seq_cluster_id_map`, or `gnt_anno` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN/Hubs.pm` | 24, 25 | `die "Require ..."` | Missing `gnn` or `seq_cluster_id_map` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN/Hubs.pm` | 49 | `die "cooc_threshold is outside of range..."` | `cooc_threshold` not in `[0, 1]` | Exception -> `2` (`EX_USAGE_CLI`) |
| `lib/EFI/GNT/GNN/TableWriter.pm` | 24, 25 | `die "Require ..."` | Missing `hubs` or `gnn` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN/TableWriter.pm` | 69, 76, 93, 142, 162 | `make_path/open ... or die` | Cannot create output dir or write GNN tables/stats | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/GNT/GNN/TableWriter/PfamHubs.pm` | 23–25 | `die "Require ..."` | Missing `colors`, `hubs`, `output_dir` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN/TableWriter/PfamHubs.pm` | 202, 240 | `open/make_path ... or die` | Cannot create dir or write Pfam table | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/GNT/GNN/XgmmlWriter/ClusterHub.pm` | 25 | `die "Require EFI::GNT::Annotations..."` | Missing `gnt_anno` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN/XgmmlWriter/PfamHub.pm` | 25 | `die "Require EFI::GNT::Annotations..."` | Missing `gnt_anno` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN/XgmmlWriter/Util.pm` | 13 | `die "Require EFI::GNT::Annotations..."` | Missing `gnt_anno` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/Neighborhood.pm` | 22 | `die "Require dbh..."` | Missing `dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/IdMapping.pm` | 21 | `die "Require efi_dbh..."` | Missing `efi_dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/Config.pm` | 121, 180 | `exit(not $status)` `[POD example]` | Example validation failure vs `--help` | Update POD example to `exit($status ? 0 : 2)` |
| `lib/EFI/Import/Config/Filter.pm` | 28 | `die "Predefined taxonomy filter file ... does not exist"` | Missing `predef_filter_file` | Exception -> `66` (`EX_NOINPUT`) / `78` (`EX_CONFIG`) |
| `lib/EFI/Import/Domains.pm` | 29 | `die "Require dbh..."` | Missing `dbh` when `domain_family` set | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/Domains.pm` | 38 | `die "Invalid region"` | Empty/invalid `domain_region` | Exception -> `2` (`EX_USAGE_CLI`) |
| `lib/EFI/Import/Filter.pm` | 18 | `die "Unable to create filter: missing dbh param"` | Missing `dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/Filter/ExplicitIds.pm` | 29 | `open ... or die` | Cannot read explicit ID list file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/Filter/Taxonomy.pm` | 21 | `die "Require either a predefined filter..."` | Neither `predef_filter` nor `filter_file` set | `croak` -> `2` / `70` |
| `lib/EFI/Import/Filter/Taxonomy.pm` | 38 | `die "Unable to apply taxonomy filter..."` | Empty `filter_clause` | Exception -> `65` (`EX_DATAERR`) |
| `lib/EFI/Import/Filter/Taxonomy.pm` | 69, 84 | `die "Invalid JSON..."` | Invalid taxonomy JSON filter | Exception -> `65` (`EX_DATAERR`) |
| `lib/EFI/Import/Filter/Taxonomy.pm` | 98 | `open ... or die` | Cannot read predefined taxonomy filter file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/SequenceDB.pm` | 25 | `die "Fatal error: ... missing fasta db arg"` | Missing `fasta_db` arg | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/SequenceDB.pm` | 70, 122 | `open ... or die` | Cannot read ID file or input FASTA | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/SequenceDB.pm` | 71, 102, 138 | `open ... or die` | Cannot write temp ID or output FASTA | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Import/Source.pm` | 38 | `die "Require efi dbh argument"` | Missing `efi_dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/Source/Accession.pm` | 90 | `open ... or die` | Cannot write unmatched ID list file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Import/Source/Accession.pm` | 113 | `open ... or die` | Cannot read user accession file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/Source/BLAST.pm` | 137, 197 | `open ... or die` | Cannot read BLAST output or query file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/Source/FASTA.pm` | 103 | `open ... or die` | Cannot write FASTA map file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Import/Source/FASTA.pm` | 156 | `open ... or die` | Cannot read input FASTA file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/Sources.pm` | 31, 32 | `die "Fatal error: ... missing config/efi_dbh"` | Missing `config` or `efi_dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/Sources.pm` | 50 | `die "Fatal error: Unknown sequence ID source..."` | Invalid `$sourceName` | Exception -> `2` (`EX_USAGE_CLI`) |
| `lib/EFI/Import/Statistics.pm` | 42 | `open ... or die` | Cannot write stats file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Import/Statistics.pm` | 58 | `open ... or die` | Cannot read stats file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/Sunburst.pm` | 33 | `open ... or die` | Cannot write sunburst output file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Import/Util.pm` | 14 | `die "Require dbh..."` | Missing `dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/Writer.pm` | 20 | `die "Fatal error: ... missing config arg"` | Missing `config` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/Writer.pm` | 37, 38 | `open ... or die` | Cannot write seq meta or ID file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Options.pm` | 278–279, 390–391, 451 | `die "$text\n"; exit(1);` / `exit(0)` `[POD examples]` | Unreachable `exit(1)` after `die` in POD SYNOPSIS/Example | Fix POD examples to print to `STDERR` and `exit(2)` (`EX_USAGE_CLI`) |
| `lib/EFI/SSN.pm` | 315, 328 | `die "Invalid GNN type $type\n"` | Invalid GNN type argument | Exception -> `2` (`EX_USAGE_CLI`) / `65` (`EX_DATAERR`) |
| `lib/EFI/SSN/AttributeWriter.pm` | 43 | `XML::LibXML::Reader->new(...) or die` | Cannot read input XGMML file | Exception -> `66` (`EX_NOINPUT`) / `65` (`EX_DATAERR`) |
| `lib/EFI/SSN/AttributeWriter/Handler/GNT.pm` | 21 | `die "Require gnt_data..."` | Missing `gnt_data` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/SSN/Util.pm` | 28 | `die "Require SSN file"` | Missing SSN file arg | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/SSN/Util.pm` | 43 | `XML::LibXML::Reader->new(...) or die` | Cannot read XGMML file | Exception -> `66` (`EX_NOINPUT`) / `65` (`EX_DATAERR`) |
| `lib/EFI/SSN/Util/Creator.pm` | 44 | `exit(not $optParser->wantHelp())` | `--help` (`0`) vs CLI parse error (`1`) inside library module! | Return validation status to caller or `exit($optParser->wantHelp() ? 0 : 2)` |
| `lib/EFI/SSN/Util/Creator.pm` | 77, 149 | `open ... or die` | Cannot open input BLAST file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/SSN/Util/ID.pm` | 72 | `open ... or die` | Cannot write cluster map file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/SSN/Util/ID.pm` | 108, 174, 209, 295 | `open ... or die` | Cannot read cluster/singletons/metanode map file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/SSN/XgmmlReader.pm` | 57 | `XML::LibXML::Reader->new(...) or die` | Cannot read XGMML file | Exception -> `66` (`EX_NOINPUT`) / `65` (`EX_DATAERR`) |
| `lib/EFI/SSN/XgmmlReader.pm` | 64 | `open ... or die` | Cannot write edgelist file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/SchedulerApi.pm` | 185 | `open ... or die` | Cannot write batch job script | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Sequence.pm` | 19, 46 | `die "Require id/attribute..."` | Missing required method args | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Sequence/Collection.pm` | 348, 410 | `open ... or die` | Cannot read ID list or accession IDs file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Sequence/Collection.pm` | 452, 485 | `open ... or die` | Cannot write metadata or accession IDs file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Sequence/Collection.pm` | 631 | `die "Unable to load $mdFile, $idFile"` | Failed to load sequence metadata/ID files | Exception -> `66` (`EX_NOINPUT`) / `65` (`EX_DATAERR`) |
| `lib/EFI/Sunburst/Data.pm` | 18 | `die "Require dbh..."` | Missing `dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Util/CdHit/Parser.pm` | 32 | `open ... or die` | Cannot open CD-HIT `.clstr` file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Util/Colors.pm` | 50 | `open ... or die` | Cannot open color file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Util/FASTA.pm` | 60 | `open ... or die` | Cannot read FASTA file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Util/FASTA/Headers.pm` | 27 | `die "Require efi_dbh..."` | Missing `efi_dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Util/FileStats.pm` | 20 | `open ... or die` | Cannot read existing stats JSON | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EFI/Util/FileStats.pm` | 37 | `open ... or die` | Cannot write stats JSON | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EFI/Util/ShortBRED.pm` | 16, 24, 27 | `die/open ... or die` | Missing or unreadable metagenome DB listing file | Exception -> `66` (`EX_NOINPUT`) / `78` (`EX_CONFIG`) |
| `lib/EFI/Xgmml/Writer.pm` | 17 | `die "Require output file"` | Missing `output_file` arg | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EFI/Xgmml/Writer.pm` | 34 | `IO::File->new(...) or die` | Cannot write output SSN XGMML file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EST/Accession.pm` | 5 | `die "Please load efishared..."` | Missing `$ENV{EFI_SHARED}` | Exception -> `78` (`EX_CONFIG`) |
| `lib/EST/Accession.pm` | 27, 28 | `die "No dbh / config..."` | Missing constructor args | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EST/Accession.pm` | 43, 99 | `die/open ... or die` | Missing or unreadable accession ID file | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EST/Accession.pm` | 146 | `die "Stopping retrieval due to debug flag"` | Intentional debug stop (`debug_sql`) | Keep or `exit(0)` if debug dry-run |
| `lib/EST/BLAST.pm` | 5 | `die "Please load efishared..."` | Missing `$ENV{EFI_SHARED}` | Exception -> `78` (`EX_CONFIG`) |
| `lib/EST/BLAST.pm` | 26 | `die "No dbh provided"` | Missing `dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EST/BLAST.pm` | 41, 42, 84, 218 | `die/open ... or die` | Missing/unreadable BLAST results or query FASTA | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EST/FASTA.pm` | 5 | `die "Please load efishared..."` | Missing `$ENV{EFI_SHARED}` | Exception -> `78` (`EX_CONFIG`) |
| `lib/EST/FASTA.pm` | 27 | `die "No config parameter provided"` | Missing `config_file_path` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EST/FASTA.pm` | 41 | `die "No FASTA file provided"` | Missing/non-existent `fasta_file` | Exception -> `66` (`EX_NOINPUT`) |
| `lib/EST/Family.pm` | 5 | `die "Please load efishared..."` | Missing `$ENV{EFI_SHARED}` | Exception -> `78` (`EX_CONFIG`) |
| `lib/EST/Family.pm` | 28 | `die "No dbh provided"` | Missing `dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EST/IdList.pm` | 23 | `open ... or die` | Cannot write sequence ID file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EST/Sequence.pm` | 49 | `open ... or die` | Cannot write sequence FASTA file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EST/Setup.pm` | 5, 7, 9 | `die` (missing env vars) | Missing `EFI_SHARED`, `EFI_EST`, or `EFI_DB` | Exception -> `78` (`EX_CONFIG`) |
| `lib/EST/Setup.pm` | 87 | `die "Invalid configuration file provided"` | Missing/empty `$configFile` | Exception -> `78` (`EX_CONFIG`) |
| `lib/EST/Statistics.pm` | 70 | `open ... or die` | Cannot write stats file | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EST/Sunburst.pm` | 24 | `die "Need dbh"` | Missing `dbh` | `croak` -> `70` (`EX_SOFTWARE`) |
| `lib/EST/Sunburst.pm` | 232 | `open ... or die` | Cannot write sunburst output | Exception -> `73` (`EX_CANTCREAT`) |
| `lib/EST/Sunburst.pm` | 249 | `open ... or die` | Cannot read sunburst input | Exception -> `66` (`EX_NOINPUT`) |

---

### 2.5 Root, Doc-Build, & Utility Perl Scripts (`mgdb.pl`, `scripts/`, `util/`)

| File | Line | Current Call | Failure Condition | Recommended Exit Code / Action |
| :--- | :--- | :--- | :--- | :--- |
| `mgdb.pl` | 21, 56 | `open ... or die` | Cannot read metagenome DB listing or member file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `scripts/color_palette_to_table.pl` | 21 | `exit(1)` | `convert` (ImageMagick) command failed/missing | `STDERR` + `exit(69)` (`EX_UNAVAILABLE`) |
| `scripts/color_palette_to_table.pl` | 28 | `exit(0) if -f $listFile` | Palette HTML already exists (skip) | Keep `exit(0)` (`EX_OK`) |
| `scripts/color_palette_to_table.pl` | 30, 88, 100 | `make_path/open ... or die` | Cannot create palette dir or write HTML/RST files | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `scripts/color_palette_to_table.pl` | 62 | `exit(1)` | `convert` failed for a specific color swatch | `STDERR` + `exit(69)` / `70` |
| `scripts/podcheck` | 41 | `exit(0)` | `--help` requested | Keep `exit(0)` (`EX_OK`) |
| `scripts/podcheck` | 103 | `open ... or die` | Cannot read `--wordlist` file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `util/clean_old_temps.pl` | 9 | `die "An input directory must be specified."` | Missing positional `<dir>` argument | `STDERR` + `exit(2)` (`EX_USAGE_CLI`) |
| `util/get_annotation_fields_for_web.pl` | 4 | `die "Please load efishared..."` | Missing `$ENV{EFISHARED}` | `STDERR` + `exit(78)` (`EX_CONFIG`) |
| `util/get_annotation_fields_for_web.pl` | 46 | `open ... or die` | Cannot write annotation output file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `util/get_family_members.pl` | 29, 30 | `die "Invalid arguments given..."` | Missing `--config` or `--family`/`--all-clans` | `STDERR` + `exit(2)` (`EX_USAGE_CLI`) |
| `util/get_family_members.pl` | 70 | `$dbh->disconnect() and exit if $allClans` | Normal exit after printing clans | Keep `exit(0)` (`EX_OK`) |
| `util/get_fasta.pl` | 23 | `die "No EFI_DB_DIR..."` | Missing `EFI_DB_DIR` env var | `STDERR` + `exit(78)` (`EX_CONFIG`) |
| `util/get_fasta.pl` | 24 | `die "Input file does not exist."` | Missing input ID file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `util/get_fasta.pl` | 60 | `open ... or die` | Cannot write output FASTA file | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `util/get_id_mapping_schema.pl` | 16 | `die "--config=file_path option must be provided"` | Missing/invalid `--config` | `STDERR` + `exit(78)` (`EX_CONFIG`) / `2` |
| `util/quick_clan_count.pl` | 21, 39 | `open ... or die` | Cannot open clan or family file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `util/quick_file_seq_count.pl` | 19 | `open ... or die` | Cannot open input file | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `util/sequence_count.pl` | 19, 20 | `die "Invalid arguments given."` | Missing `--config` or `--type` | `STDERR` + `exit(2)` (`EX_USAGE_CLI`) |
| `util/sequence_count.pl` | 32 | `die "Invalid family given\n"` | Invalid family type | `STDERR` + `exit(2)` (`EX_USAGE_CLI`) |

---

### 2.6 Database Tools (`database_tools/`)

| File | Line(s) | Current Call | Failure Condition | Recommended Exit Code / Action |
| :--- | :--- | :--- | :--- | :--- |
| `database_tools/builddb.pl` | 4 | `die "Please load efishared..."` | Missing `$ENV{EFISHARED}` | `STDERR` + `exit(78)` (`EX_CONFIG`) |
| `database_tools/builddb.pl` | 13, 17 | `exit(1)` | Missing `$ENV{BLASTDB}` or `$ENV{EFIDBHOME}` | `STDERR` + `exit(78)` (`EX_CONFIG`) |
| `database_tools/builddb.pl` | 115, 123, 128 | `exit(1)` | Missing `-dir`, `-db-name`, or `-queue` | `STDERR` + `exit(2)` (`EX_USAGE_CLI`) |
| `database_tools/builddb.pl` | 173, 174 | `open ... or die` | Cannot open log file or redirect `STDERR` | `STDERR` + `exit(73)` / `71` |
| `database_tools/builddb.pl` | 195 | `exit(0)` | `--sql` dry-run printed commands | Keep `exit(0)` (`EX_OK`) |
| `database_tools/builddb.pl` | 235 | `die "Unable to create job..."` | Invalid `-ena-dir` directory | `STDERR` + `exit(66)` (`EX_NOINPUT`) |
| `database_tools/builddb.pl` | 764 | `$B->addAction("    exit 1")` | Generated scheduler script guard on error | Update generated script to `exit 65` / `1` |
| `database_tools/builddb.pl` | 1059, 1079, 1168 | `open ... or die` | Cannot write SQL, batch, or counts batch files | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `database_tools/builddb.pl` | 1103–1145 (8 sites) | `exit` *(in generated bash heredoc)* | Missing required `.tab` / flag file before MySQL import | Generated bash exits `0` silently! Change heredoc to `exit 66` (`EX_NOINPUT`) |
| `database_tools/chop_uniref_xml.pl` | 15 | `die "Invalid arguments"` | Missing/invalid XML input or output dir | `STDERR` + `exit(2)` / `66` |
| `database_tools/chop_uniref_xml.pl` | 18, 45, 57 | `open ... or die` | Cannot read XML or write fragment XML | `STDERR` + `exit(66)` / `73` |
| `database_tools/chopxml.pl` | 10 | `die "Invalid arguments"` | Missing/invalid XML input or output dir | `STDERR` + `exit(2)` / `66` |
| `database_tools/chopxml.pl` | 27, 44, 59 | `open ... or die` | Cannot read XML or write fragment XML | `STDERR` + `exit(66)` / `73` |
| `database_tools/complete_id_mapping_import.pl` | 4 | `die "Please load efishared..."` | Missing `$ENV{EFISHARED}` | `STDERR` + `exit(78)` (`EX_CONFIG`) |
| `database_tools/complete_id_mapping_import.pl` | 78, 88, 98 | `exit(1)` | `IdMappingFile` download/unzip/parse returned `-1` | `STDERR` + `exit(75)` / `65` |
| `database_tools/count_families.pl` | 57, 62 | `exit(1)` | Missing `-input` file or `-type` parameter | `STDERR` + `exit(66)` / `2` |
| `database_tools/count_families.pl` | 87, 149, 202, 223 | `open ... or die` | Cannot open input/clan/UniRef or write output file | `STDERR` + `exit(66)` / `73` |
| `database_tools/create_family_info.pl` | 44, 56, 57, 78 | `open ... or die` | Cannot open combined/short/long files or write output | `STDERR` + `exit(66)` / `73` |
| `database_tools/fracsequence.pl` | 18, 23 | `open ... or die` | Cannot write fracfile or read `sequences.fa` | `STDERR` + `exit(73)` / `66` |
| `database_tools/import_id_mapping.pl` | 4 | `die "Please load efishared..."` | Missing `$ENV{EFISHARED}` | `STDERR` + `exit(78)` (`EX_CONFIG`) |
| `database_tools/import_id_mapping.pl` | 28, 32, 33 | `die` | Missing `--config`, `--input`, or `--output` | `STDERR` + `exit(78)` / `66` / `2` |
| `database_tools/lib/IdMappingFile.pm` | 30 | `open ... or die` | Cannot read idmapping table | Exception -> `66` (`EX_NOINPUT`) |
| `database_tools/make_annotations_table.pl` | 4 | `die "Please load efishared..."` | Missing `$ENV{EFISHARED}` | `STDERR` + `exit(78)` (`EX_CONFIG`) |
| `database_tools/make_annotations_table.pl` | 49, 50 | `die` | Missing `-dat` input or `-struct` output | `STDERR` + `exit(66)` / `2` |
| `database_tools/make_annotations_table.pl` | 108–111, 337–408 | `open ... or die` | Cannot read auxiliary inputs or write struct/frag files | `STDERR` + `exit(66)` / `73` |
| `database_tools/make_annotations_table.pl` | 378 | `die "key is an empty value\n"` | Empty key in GDA/HMP mapping file | `STDERR` + `exit(65)` (`EX_DATAERR`) |
| `database_tools/make_ena_table.pl` | 4 | `die "Please load efishared..."` | Missing `$ENV{EFISHARED}` | `STDERR` + `exit(78)` (`EX_CONFIG`) |
| `database_tools/make_ena_table.pl` | 56–62, 158–192, 295, 350 | `open/opendir ... or die` | Cannot open EMBL/table/master inputs or write output | `STDERR` + `exit(66)` / `73` |
| `database_tools/make_ena_table.pl` | 78 | `die "unknown chromosome type $2"` | Unexpected chromosome type token in EMBL record | `STDERR` + `exit(65)` (`EX_DATAERR`) |
| `database_tools/make_ena_table.pl` | 243 | `die "Invalid arguments specified"` | Missing debug parse file and `-embl` arg | `STDERR` + `exit(2)` (`EX_USAGE_CLI`) |
| `database_tools/make_ena_table.pl` | 263 | `exit` | Debug parse mode completion | Keep `exit(0)` (`EX_OK`) |
| `database_tools/make_family_tables.pl` | 25, 26 | `die "No output/input directory provided"` | Missing/non-existent input or output dir | `STDERR` + `exit(66)` / `2` |
| `database_tools/make_family_tables.pl` | 58, 68 | `open ... or die` | Cannot write family table or InterPro info | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `database_tools/make_family_tables.pl` | 80 | `exit(0)` | No databases found to process | Keep `exit(0)` (`EX_OK`) |
| `database_tools/make_family_tables.pl` | 118, 125, 128, 153 | `die` | Malformed InterPro XML match structure | `STDERR` + `exit(65)` (`EX_DATAERR`) |
| `database_tools/make_taxonomy_table.pl` | 25, 26 | `die` | Missing/invalid XML input or output path | `STDERR` + `exit(66)` / `2` |
| `database_tools/make_uniref_table.pl` | 24–26 | `die` | Missing input dir, list file, or map file | `STDERR` + `exit(2)` (`EX_USAGE_CLI`) |
| `database_tools/merge_uniref_tables.pl` | 33 | `open ... or die "Nope: $!"` | Cannot write merged output table | `STDERR` + `exit(73)` (`EX_CANTCREAT`) |
| `database_tools/pdbblasttotab.pl` | 8, 9 | `open ... or die` | Cannot open input or write output | `STDERR` + `exit(66)` / `73` |
| `database_tools/rsync_restart.pl` | 7 | ``die `rsync` if scalar @ARGV < 3`` | Fewer than 3 CLI args (invokes `rsync`!) | `STDERR` usage message + `exit(2)` (`EX_USAGE_CLI`) |
| `database_tools/splitfasta.pl` | 21, 26 | `open ... or die` | Cannot create fracfile or open `sequences.fa` | `STDERR` + `exit(73)` / `66` |
| `database_tools/mirror/*.pl` *(vendored)* | *various* | `die` / `exit` / `$exit_xfers = 16` | Third-party Perl `mirror` package (`ftp.pl`, `install.pl`, `lchat.pl`, `mirror.pl`, `mm.pl`, `do_unlinks.pl`, `pkgs_to_mmin.pl`, `support/lstest.pl`) | **Out of scope / Do not refactor** unless replacing with `rsync`/`curl` |

---

## 3. Documentation & POD Audit

### 3.1 Getting Started & Guide Mismatches (`docs/`)

Verified directly against `docs/getting_started.rst`, `docs/source/guides/testing.rst`, `docs/source/guides/databases.rst`, `docs/source/developer/documentation.rst`, `docs/source/reference/common_args.rst`, `Dockerfile`, `Makefile`, `tests/test_env.sh`, `tests/modules/`, `bin/`, and `scripts/`:

1. **`docs/getting_started.rst` — Incomplete Manual Installation Tooling vs `Dockerfile`:**
   - `getting_started.rst` (lines 71–99) only documents installing DuckDB, BLAST 2.2.26, CD-HIT, and NCBI-BLAST+.
   - `Dockerfile` (lines 53–99) additionally installs **SeqKit v2.13.0**, **MUSCLE** (`muscle5` v5.3 and `muscle3` v3.8.31), **USEARCH v9.2.64**, **Clustal Omega v1.2.4**, **HMMER v3.4**, **DIAMOND v2.2.4**, and **ShortBRED** (`EnzymeFunctionInitiative/shortbred-src`), plus apt packages `ghostscript`, `libdbd-mysql-perl`, `libfreetype6-dev`, `libjpeg-dev`, `libpng-dev`. Manual HPC users following `getting_started.rst` will fail at runtime on `validate_fasta_file` (`seqkit`), `clusteranalysis` (`muscle5`/`muscle3`/`hmmbuild`/`clustalo`), and `cgfp*` (`diamond`/`usearch`/`shortbred`).
2. **`docs/getting_started.rst` — Nextflow Install Command Mismatch & Typos:**
   - Line 58 says *"Rename the file to `nextflow` and change it's access mode to executable"*, but lines 64–66 run `mv nextflow-24.04.4-all $EFIDEPS/bin` without renaming to `nextflow`.
   - Line 160–162 (*Troubleshooting Perl Installation*): *"Unless the development headers package is not installed on a system-wide level... then the installation of XML::LibXML must be forced"* — inverted double-negative (`not installed` should be `installed`), plus typos (`intial`, `it's`).
3. **`docs/source/guides/testing.rst` — Invalid Flag & Non-Existent Test Script Path:**
   - Lines 100–108 document the flag as `--config-file` in the heading and text (which matches `tests/test_env.sh:61`), **but** the command example on line 108 uses `--efi-config /path/to/efi.config`, which `tests/test_env.sh` does not accept.
   - Line 131 refers to `conf/<platform>` subdirectories, whereas config files live directly in `conf/*.config` (`conf/docker.config`, `conf/singularity.config`, `conf/slurm.config`, `conf/pbspro.config`, `conf/pbstorque.config`, `conf/kbase.config`).
   - Line 148 gives `bash tests/modules/01_est_sequence_blast.sh $EFI_TEST_RESULTS_DIR conf/singularity.config`, which does not exist in `tests/modules/` (actual BLAST test is `tests/modules/02a_est_blast.sh`).
4. **`docs/source/guides/databases.rst` — Script Filename Typos & Executor Contradiction:**
   - Line 103 references `EST/scripts/download_efi_db.sh` (missing `s`) and line 106 prints `Usage: bash scripts/download_efi_dbs.sh.sh` (double `.sh`), whereas the actual script is `scripts/download_efi_dbs.sh`.
   - Lines 160–164 pass `--nextflow-config conf/docker.config` to `bin/create_est_nextflow_params.py`, then state *"then execute Nextflow with Singularity: `bash $results_dir/run_nextflow.sh`"*.
5. **`docs/source/developer/documentation.rst` — Stale Directory Reference:**
   - Line 233 states `make docs-perlpod` finds all `.pl` files under `src/` (which does not exist); `Makefile:26` actually runs `find pipelines -name "*.pl" | xargs -d\n -n1 scripts/pod2rst.sh`.
6. **`bin/create_nextflow_job.py` & `bin/shared_args.py` vs `docs/source/reference/common_args.rst`:**
   - `bin/create_nextflow_job.py` only registers 5 subcommands (`colorssn`, `est`, `generatessn`, `gnd`, `gnt`), omitting 6 existing `bin/create_*_nextflow_params.py` entry points (`cgfpidentify`, `cgfpquantify`, `clusteranalysis`, `conv_ratio`, `nb_conn`, `taxonomy`).
   - `bin/shared_args.py:19` `--nextflow-config` help string references stale path `conf/est/docker.config` instead of `conf/docker.config`.
   - `docs/source/reference/common_args.rst` omits `--workflow-def`, `--templates-dir`, and `--template` defined in `bin/shared_args.py:21–28`.

---

### 3.2 Prioritized POD & Doc Update Checklist for Phase 2

POD standard target: `NAME`, `SYNOPSIS`, `DESCRIPTION`, `OPTIONS` (for `.pl` scripts) / `METHODS` or `SUBROUTINES` (for `.pm` modules), and `DIAGNOSTICS` (documenting the standardized exit codes / exceptions).

#### Priority P0 — Active Pipeline Entry Points & User Guides (Must Fix First)
- [ ] **Pipeline `.pl` scripts with NO POD at all (18 files):**
  - `pipelines/cgfpidentify/create/create_identify_ssn.pl` *(has `--help`, no POD)*
  - `pipelines/cgfpidentify/prep/get_id_list.pl` *(has `--help`, no POD)*
  - `pipelines/cgfpidentify/prep/make_cdhit_table.pl` *(has `--help`, no POD)*
  - `pipelines/cgfpidentify/prep/make_identify_stats.pl` *(has `--help`, no POD)*
  - `pipelines/cgfpquantify/create/create_quantify_ssn.pl` *(has `--help`, no POD)*
  - `pipelines/cgfpquantify/prep/get_cluster_mapping.pl` *(has `--help`, no POD)*
  - `pipelines/cgfpquantify/prep/make_quantify_stats.pl` *(has `--help`, no POD)*
  - `pipelines/clusteranalysis/conv_ratio/collect_aa_ids.pl` *(no `--help`, no POD)*
  - `pipelines/clusteranalysis/conv_ratio/count_msa_aa.pl` *(no `--help`, no POD)*
  - `pipelines/clusteranalysis/conv_ratio/make_summary_tables.pl` *(no `--help`, no POD)*
  - `pipelines/est/split_fasta/split_fasta.pl` *(has `--help`, no POD)*
  - `pipelines/est/visualization/retrieve_sequence_lengths.pl` *(has `--help`, no POD)*
  - `pipelines/generatessn/annotations/get_annotations.pl` *(no `--help`, no POD)*
  - `pipelines/generatessn/create/create_ssn.pl` *(has `--help`, no POD)*
  - `pipelines/generatessn/filter/filter_fasta.pl` *(no `--help`, no POD)*
  - `pipelines/generatessn/stats/stats.pl` *(no `--help`, no POD)*
  - `pipelines/gnd/convert_metadata_to_id_list.pl` *(has `--help`, no POD)*
  - `pipelines/gnd/create_gnd.pl` *(has `--help`, no POD)*
- [ ] **Pipeline `.pl` scripts with partial POD — missing `OPTIONS` and `DIAGNOSTICS` (17 files):**
  - `pipelines/est/import/append_blast_query.pl`
  - `pipelines/est/import/import_fasta.pl`
  - `pipelines/gnt/color_gnt_xgmml.pl`
  - `pipelines/gnt/create_gnns.pl`
  - `pipelines/neighborhoodconnectivity/color/color_ssn.pl`
  - `pipelines/shared/import/filter_ids.pl`
  - `pipelines/shared/import/get_sequence_ids.pl`
  - `pipelines/shared/import/get_sequences.pl`
  - `pipelines/shared/import/get_sunburst_data.pl`
  - `pipelines/shared/perl/annotate_mapping_table.pl`
  - `pipelines/shared/perl/assign_cluster_colors.pl`
  - `pipelines/shared/perl/color_xgmml.pl`
  - `pipelines/shared/perl/compute_conv_ratio.pl`
  - `pipelines/shared/perl/compute_stats.pl`
  - `pipelines/shared/perl/get_id_lists.pl`
  - `pipelines/shared/perl/ssn_to_id_list.pl`
  - `pipelines/shared/perl/unzip_xgmml_file.pl`
- [ ] **Guide & CLI help fixes:** `docs/getting_started.rst`, `docs/source/guides/testing.rst`, `docs/source/guides/databases.rst`, `docs/source/developer/documentation.rst`, `docs/source/reference/common_args.rst`, `bin/shared_args.py`, `bin/create_nextflow_job.py`, `pipelines/verify/verify_cluster_expand.nf`.

#### Priority P1 — Core `lib/EFI/**` Modules
- [ ] **Core `lib/EFI/**` modules with NO POD at all (39 files):**
  - `lib/EFI/Annotations/Fields.pm`
  - `lib/EFI/Data/LengthHistogram.pm`
  - `lib/EFI/EST/AlignmentScore.pm`
  - `lib/EFI/GNT/GND/Uniref.pm`
  - `lib/EFI/GNT/GND/Util.pm`
  - `lib/EFI/GNT/GNN/TableWriter/PfamHubs.pm`
  - `lib/EFI/Import/Config/Defaults.pm`
  - `lib/EFI/Import/Config/FastaImport.pm`
  - `lib/EFI/Import/Config/Filter.pm`
  - `lib/EFI/Import/Config/Sequences.pm`
  - `lib/EFI/Import/Config/Source.pm`
  - `lib/EFI/Import/Config/Sunburst.pm`
  - `lib/EFI/Import/Filter.pm`
  - `lib/EFI/Import/Filter/ExplicitIds.pm`
  - `lib/EFI/Import/Filter/Family.pm`
  - `lib/EFI/Import/Filter/Fraction.pm`
  - `lib/EFI/Import/Filter/Fragment.pm`
  - `lib/EFI/Import/Filter/Length.pm`
  - `lib/EFI/Import/Logger.pm`
  - `lib/EFI/Import/Source.pm`
  - `lib/EFI/Import/Source/Accession.pm`
  - `lib/EFI/Import/Source/BLAST.pm`
  - `lib/EFI/Import/Source/FASTA.pm`
  - `lib/EFI/Import/Source/Family.pm`
  - `lib/EFI/Import/Sources.pm`
  - `lib/EFI/Import/Statistics.pm`
  - `lib/EFI/Import/Sunburst.pm`
  - `lib/EFI/Import/Writer.pm`
  - `lib/EFI/SSN.pm`
  - `lib/EFI/SSN/AttributeWriter/Handler/ShortBredAttributes.pm`
  - `lib/EFI/SSN/AttributeWriter/Handler/ShortBredMarker.pm`
  - `lib/EFI/SSN/AttributeWriter/Handler/ShortBredQuantify.pm`
  - `lib/EFI/SSN/Util/Creator.pm`
  - `lib/EFI/SSN/XgmmlWriter.pm`
  - `lib/EFI/SchedulerApi.pm`
  - `lib/EFI/Util.pm`
  - `lib/EFI/Util/CdHit/Parser.pm`
  - `lib/EFI/Util/FileHandle.pm`
  - `lib/EFI/Util/System.pm`
  *(Count: 39 files under `lib/EFI/`)*
- [ ] **Core `lib/EFI/**` & `lib/Math/Gradient.pm` modules with partial POD — add `DIAGNOSTICS` (and `METHODS` where missing) (44 files):**
  - Missing `DIAGNOSTICS` + `METHODS`: `lib/EFI/GNT/GND/Schema.pm`, `lib/EFI/Import/Filter/Taxonomy.pm`, `lib/EFI/Import/Util.pm`, `lib/EFI/SSN/AttributeWriter/Handler.pm`
  - Missing `DIAGNOSTICS` only: `lib/EFI/Annotations.pm`, `lib/EFI/Database.pm` *(update POD `die` example)*, `lib/EFI/Database/Schema.pm`, `lib/EFI/Database/Util.pm`, `lib/EFI/GNT/Annotations.pm`, `lib/EFI/GNT/GND.pm`, `lib/EFI/GNT/GND/Reader.pm`, `lib/EFI/GNT/GNN.pm`, `lib/EFI/GNT/GNN/Hubs.pm`, `lib/EFI/GNT/GNN/TableWriter.pm`, `lib/EFI/GNT/GNN/XgmmlWriter.pm`, `lib/EFI/GNT/GNN/XgmmlWriter/ClusterHub.pm`, `lib/EFI/GNT/GNN/XgmmlWriter/PfamHub.pm`, `lib/EFI/GNT/GNN/XgmmlWriter/Util.pm`, `lib/EFI/GNT/Neighborhood.pm`, `lib/EFI/IdMapping.pm`, `lib/EFI/IdMapping/Util.pm`, `lib/EFI/Import/Config.pm` *(update POD `exit` example)*, `lib/EFI/Import/Domains.pm`, `lib/EFI/Import/SequenceDB.pm`, `lib/EFI/Options.pm` *(fix unreachable `exit(1)` after `die` in POD)*, `lib/EFI/SSN/AttributeWriter.pm`, `lib/EFI/SSN/AttributeWriter/Handler/Color.pm`, `lib/EFI/SSN/AttributeWriter/Handler/ColorNode.pm`, `lib/EFI/SSN/AttributeWriter/Handler/GNT.pm`, `lib/EFI/SSN/Util.pm`, `lib/EFI/SSN/Util/ID.pm`, `lib/EFI/SSN/XgmmlReader.pm`, `lib/EFI/SSN/XgmmlReader/IdList.pm`, `lib/EFI/Sequence.pm`, `lib/EFI/Sequence/Collection.pm`, `lib/EFI/Sequence/Type.pm`, `lib/EFI/Sunburst/Data.pm`, `lib/EFI/Util/Colors.pm`, `lib/EFI/Util/FASTA.pm`, `lib/EFI/Util/FASTA/Headers.pm`, `lib/EFI/Util/FileStats.pm`, `lib/EFI/Util/ShortBRED.pm`, `lib/EFI/Xgmml/Writer.pm`, `lib/Math/Gradient.pm` *(actually 44 modules with partial POD; 4 of these also lack `METHODS`)*.

*(Verification note: 39 + 44 = 83 `lib/EFI/**` + `lib/Math/Gradient.pm` files; add `lib/BlastUtil.pm`, `lib/Constants.pm`, `lib/HandleCache.pm`, and 11 `lib/EST/*.pm` = 97 total `.pm` files under `lib/`.)*

#### Priority P2 — Standalone Utilities, Root Scripts, & Database Tools
- [ ] **Root & `scripts/` & `util/` (10 files, all missing POD):**
  - `mgdb.pl`, `scripts/color_palette_to_table.pl`
  - `util/clean_old_temps.pl`, `util/get_annotation_fields_for_web.pl`, `util/get_family_members.pl`, `util/get_fasta.pl`, `util/get_id_mapping_schema.pl`, `util/quick_clan_count.pl`, `util/quick_file_seq_count.pl`, `util/sequence_count.pl`
- [ ] **`database_tools/` excluding vendored `mirror/` (18 files, all missing POD and `--help`):**
  - `database_tools/builddb.pl`, `database_tools/chop_uniref_xml.pl`, `database_tools/chopxml.pl`, `database_tools/complete_id_mapping_import.pl`, `database_tools/count_families.pl`, `database_tools/create_family_info.pl`, `database_tools/fracsequence.pl`, `database_tools/import_id_mapping.pl`, `database_tools/lib/IdMappingFile.pm`, `database_tools/make_annotations_table.pl`, `database_tools/make_ena_table.pl`, `database_tools/make_family_tables.pl`, `database_tools/make_taxonomy_table.pl`, `database_tools/make_uniref_table.pl`, `database_tools/merge_uniref_tables.pl`, `database_tools/pdbblasttotab.pl`, `database_tools/rsync_restart.pl`, `database_tools/splitfasta.pl`

#### Priority P3 — Legacy Modules (Confirm Deprecation vs Maintenance Before Investing Effort)
- [ ] `lib/BlastUtil.pm`, `lib/Constants.pm` *(candidate to expand or replace with `EFI::ExitCodes`)*, `lib/HandleCache.pm`, and the 11 `lib/EST/*.pm` modules (`Accession.pm`, `BLAST.pm`, `Base.pm`, `FASTA.pm`, `Family.pm`, `Filter.pm`, `IdList.pm`, `Sequence.pm`, `Setup.pm`, `Statistics.pm`, `Sunburst.pm`).
