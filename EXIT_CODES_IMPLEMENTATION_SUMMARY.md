# Exit Codes Standardization Summary (Stages 1–3)

Implemented **Stages 1, 2, and 3** from `EXIT_CODES_AUDIT.md` across the repository in **16 local atomic commits** on branch `neon-exit-codes-refactor` (Stages 4 and 5 skipped; nothing pushed; legacy `lib/EST/*.pm` and `*_old.py` files untouched).

---

## Commits Made

### Stage 1: Core Infrastructure, Helpers & Nextflow Error Config
1. `b5b132c` — **Add unified Perl and Python exit code and exception helpers**
   - Created `lib/EFI/ExitCodes.pm`, `lib/EFI/Exception.pm`, and `lib/pyEFI/pyEFI/exit_codes.py` defining codes `0, 1, 2, 64–78, 80–89` (`< 124`), `[EFI_ERROR code=XX name=CONST]` stderr formatting, `run_cli()` / `$^S`-guarded die handling, and dynamic DuckDB/PyArrow/Pandas exception classification.
   - Updated `lib/pyEFI/pyEFI/__init__.py` to lazy-load plotting/optional submodules via PEP 562 `__getattr__`.
2. `357186c` — **Add Nextflow error handling config and fix profile and workflow bugs**
   - Created `conf/error_handling.config` (`pipefail`, `maxRetries = 3`, fail-fast vs. retryable exit-code routing, dynamic memory/time escalation) and included it across all 7 `conf/*.config` profiles.
   - Fixed `conf/kbase.config`, `conf/pbstorque.config`, `conf/docker.config`, `conf/singularity.config`, `pipelines/shared/nextflow/util.nf` (`memoryBudget` null-safety and `error_summary.json` reporting), `pipelines/clusteranalysis/subworkflows/msa.nf`, `pipelines/clusteranalysis/subworkflows/prepare.nf`, `pipelines/convergenceratio/convergenceratio.nf`, `pipelines/clusteranalysis/subworkflows/length_histograms.nf`, `pipelines/est/subworkflows/reporting.nf`, `pipelines/cgfpidentify/cgfpidentify.nf`, `pipelines/cgfpquantify/cgfpquantify.nf`, and `pipelines/cgfpquantify/helper/merge_results.nf`.

### Stage 2: Pre-Flight Validation (Failure Modes 1–4) & Adjacent Bugs
3. `b089ce7` — **Implement Mode 1 pre-flight FASTA sequence count validation** (`80` `EX_EFI_FASTA_SINGLE_SEQ`)
   - Added `lib/pyEFI/pyEFI/fasta_validation.py`, `pipelines/shared/import/validate_fasta.pl`, and updated `lib/EFI/Util/FASTA.pm`, `lib/EFI/Import/Source/FASTA.pm` (fixed `$seqCount` after empty-seq removal), `pipelines/shared/import/get_sequence_ids.pl`, `pipelines/shared/nextflow/sequence.nf`, `pipelines/est/subworkflows/import.nf`, and `pipelines/taxonomy/taxonomy.nf`.
4. `9b09914` — **Implement Mode 2 nucleotide sequence and BLAST query validation** (`81` `EX_EFI_NUCLEOTIDE_SEQ`, `88` `EX_EFI_INVALID_QUERY_FORMAT`, `84` `EX_EFI_BLAST_NO_HITS`)
   - Added protein/nucleotide and single-BLAST-query checks in both Perl & Python validators and wired them into `bin/create_est_nextflow_params.py`, `bin/create_gnd_nextflow_params.py`, `bin/create_taxonomy_nextflow_params.py`, `pipelines/shared/nextflow/sequence.nf`, `pipelines/gnd/gnd.nf`, `lib/EFI/Import/Source/BLAST.pm`, and `pipelines/est/import/append_blast_query.pl`.
5. `3f6a43c` — **Implement Mode 3 taxonomy filter validation and post-filter guards** (`82` `EX_EFI_TAXONOMY_EMPTY`, `89` `EX_EFI_INVALID_FILTER_SPEC`)
   - Fixed JSON boolean `"exact": false` handling and switched to parameterized SQL in `lib/EFI/Import/Filter/Taxonomy.pm` / `lib/EFI/Database/Util.pm`; added `--min-sequences` to `pipelines/shared/import/filter_ids.pl` and Nextflow callers; added `lib/pyEFI/pyEFI/filter_validation.py`.
6. `a86a0e2` — **Implement Mode 4 ENA genomic context pre-flight and GNT/GND hub validation** (`83` `EX_EFI_NO_GENOMIC_CONTEXT`, `87` `EX_EFI_INVALID_SSN`)
   - Added `pipelines/gnt/check_ena_context.pl` in `pipelines/gnt/gnt.nf` before full color/FASTA retrieval; validated cluster hubs in `pipelines/gnt/create_gnns.pl` & `pipelines/gnd/create_gnd.pl`; separated SQLite I/O failures (`73`/`74`/`76`) from 0-match results in `lib/EFI/GNT/GND.pm` and `lib/EFI/GNT/Neighborhood.pm`.
7. `22f570e` — **Fix adjacent input validation and core Perl library error handling bugs**
   - Fixed `lib/EFI/Database.pm` (`RaiseError => 1`), `lib/EFI/Options.pm`, `lib/EFI/Import/SequenceDB.pm`, `lib/EFI/Import/Logger.pm`, `pipelines/shared/perl/unzip_xgmml_file.pl` (`m/^PK\x03\x04/` & `$?`), `pipelines/generatessn/create/create_ssn.pl` (`85` `EX_EFI_MAX_EDGES_EXCEEDED`), `pipelines/est/visualization/retrieve_sequence_lengths.pl`, and `--nb-size 0` / `--cooc-threshold 0` / `--input-file` checks.

### Stage 3: Perl & Python Library + CLI Standardization
8. `771db74` — **Refactor active Perl library modules to throw EFI::Exception** (35 `.pm` files in `lib/EFI/**`, removing `exit()` from `lib/EFI/SSN/Util/Creator.pm`).
9. `26e05e0` — **Standardize exit codes in EST, import, and GenerateSSN Perl scripts** (7 `.pl` scripts).
10. `5bbbbf8` — **Standardize exit codes in shared SSN, GNT, GND, and NC Perl scripts** (10 `.pl` scripts, including `exit(-1)` fix in `pipelines/gnd/convert_metadata_to_id_list.pl`).
11. `b111425` — **Standardize exit codes in CGFP and Cluster Analysis Perl scripts** (10 `.pl` scripts).
12. `452efc0` — **Standardize exit codes in standalone utility and doc-helper Perl scripts** (9 `.pl` scripts in `util/` and `scripts/`).
13. `5b83dbf` — **Refactor Python library modules to raise structured EFIError exceptions** (10 library modules including `lib/pyEFI/pyEFI/transcode.py` `ArrowInvalid` fix, `lib/pyEFI/pyEFI/processing.py` slice fix, `lib/pyEFI/pyEFI/cli.py`, `lib/pyEFI/pyEFI/BioHMMLogo.py`, `pipelines/cgfpquantify/cdhit.py` missing `import re`, `pipelines/shared/python/network.py`, and `bin/shared_args.py` `splitext()` tuple & config path fixes).
14. `843b722` — **Standardize exit codes and error reporting in bin Python CLI scripts** (all 13 `bin/*.py` scripts including `bin/download_file.py`).
15. `c7b4515` — **Standardize exit codes in shared BLAST, condense, clustering, and connectivity Python scripts** (12 scripts including fixes in `pipelines/shared/python/compute_clusters.py`, `pipelines/shared/python/merge_stats.py`, `pipelines/shared/condense/restore_condensed_sequences.py`, `pipelines/shared/connectivity/get_connectivity.py`, and `pipelines/shared/connectivity/make_color_ramp.py`).
16. `a98f4e7` — **Standardize exit codes in visualization, SQL template, CGFP, cluster, conv-ratio, and taxonomy Python scripts** (11 scripts including fixes in `pipelines/shared/visualization/export_length_histogram_json.py`, `pipelines/shared/visualization/plot_length_data.py`, `pipelines/convergenceratio/statistics/merge_conv_ratios.py`, and `pipelines/cgfpquantify/shortbred/merge_shortbred.py`).

---

## Final Verification Results
- **Perl syntax check (`source ./perl_env.sh && perl -Ilib -c`)**: **101 / 101** created/modified `.pm` and `.pl` files passed.
- **Python syntax check (`python3 -m py_compile`)**: **50 / 50** created/modified `.py` files passed.
- **Nextflow config checks (`source ./dep_env.sh && nextflow config`)**: All 5 main pipeline entry points (`pipelines/est/est.nf`, `pipelines/gnt/gnt.nf`, `pipelines/gnd/gnd.nf`, `pipelines/taxonomy/taxonomy.nf`, `pipelines/generatessn/generatessn.nf`) and all 7 `conf/*.config` profiles (`default_params`, `docker`, `singularity`, `kbase`, `slurm`, `pbspro`, `pbstorque`) resolved cleanly with exit `0`, confirming `process.shell`, `maxRetries`, `errorStrategy`, dynamic `memory`, `kbase.config` `cpus = 1`, and top-level `params.shortbred_src_dir`.

## Edge Cases & Notes for Human Review
- **Empty visualization datasets (`pipelines/shared/visualization/export_length_histogram_json.py`, `pipelines/shared/visualization/plot_length_data.py`)**: Instead of exiting `0` without writing declared Nextflow outputs, they now write a valid empty Plotly JSON / `"No Data Available"` placeholder plot (with a stderr warning) while upstream `filter_ids.pl` catches Mode 3 empty sets with exit `82`.
- **Legacy `util/*.pl` external dependencies**: `util/get_family_members.pl`, `util/get_id_mapping_schema.pl`, `util/sequence_count.pl`, and `util/clean_old_temps.pl` load uninstalled optional external modules (`Biocluster::*`, `Number::Format`) lazily inside `run_cli()` and exit `69` (`EX_UNAVAILABLE`) if missing.
- **CLI flag change in `pipelines/shared/condense/restore_condensed_sequences.py`**: `--use-old-method` switched from broken `type=bool, default=True` to `action=argparse.BooleanOptionalAction, default=True` (preserves default `True` and supports `--use-old-method` / `--no-use-old-method`; `pipelines/shared/nextflow/blast.nf` relies on the default).
- **Pre-existing root-owned `__pycache__`**: `pipelines/shared/python/__pycache__` is root-owned in this workspace (likely from a prior Docker run); `py_compile` was verified using `PYTHONPYCACHEPREFIX=/tmp/efi_pycache`.
- **Deferred items (per scope)**: Stages 4 & 5 (POD/documentation rewrites), `database_tools/*.pl`, and legacy `lib/EST/*.pm` / `*_old.py` files were intentionally left untouched for a separate pass.
