
include { create_network_viewer as create_network_viewer_full } from "../shared/nextflow/network_viewer.nf"
include { create_network_viewer as create_network_viewer_repnode } from "../shared/nextflow/network_viewer.nf"
include { filter_ids; get_sunburst_data; get_user_filter_file } from "../shared/nextflow/sequence.nf"
include { memoryBudget; prepareJobName; prepareSsnFilename; merge_stats } from "../shared/nextflow/util.nf"

process import_data {
    input:
        path existing_blast_output
        path existing_fasta_file
        path existing_accession_table
        path existing_seq_meta_file
    output:
        path '_1.out.parquet', emit: blast_output
        path '_sequences.fa', emit: fasta
        path '_accession_table.tab', emit: source_ids
        path '_sequence_metadata.tab', emit: seq_meta_file
        path 'empty_stats.json', emit: stats                // This serves as an empty placeholder; required as a starting point for filter_ids

    script:
    """
    cp $existing_blast_output _1.out.parquet
    cp $existing_fasta_file _sequences.fa
    cp $existing_accession_table _accession_table.tab
    cp $existing_seq_meta_file _sequence_metadata.tab
    echo "{}" > empty_stats.json
    """
}

process threshold_blast {
    label 'APP_duckdb'

    input:
        path blast_parquet
        path filtered_ids
    output:
        path "2.out"

    script:
    """
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/threshold/render_threshold_blast_sql_template.py \
        --blast-output $blast_parquet \
        --threshold-metric ${params.threshold_metric} \
        --threshold-min-val ${params.threshold_min_val} \
        --min-length ${params.min_length} \
        --max-length ${params.max_length} \
        --sql-template $projectDir/templates/thresholdblast-template.sql \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --output-file 2.out \
        --sql-output-file thresholded_blast.sql \
        --filtered-ids-file ${filtered_ids}
    duckdb < thresholded_blast.sql
    """
}

process filter_fasta {
    input:
        path input_fasta
        path filtered_ids
    output:
        path "filtered_sequences.fasta"

    script:
    """
    awk '
      # Read the master ID list first and populate array
      NR == FNR { ids[\$1] = 1; next }

      # Process FASTA file.  Check check header lines (ignoring domain) info
      /^>/ {
        # Check if extracted accession exists in master ID list
        keep = (substr(\$1, 2) in ids)
      }

      # Print line if the current sequence record matched
      keep
    ' ${filtered_ids} ${input_fasta} > filtered_sequences.fasta
    """
}

process compute_fasta_lengths {
    input:
        path fasta_file
    output:
        path "explicit_id_list.tab"

    script:
    def min_len_arg = params.min_length != 0 ? "--min-len ${params.min_length}" : ""
    def max_len_arg = params.max_length != 65000 ? "--max-len ${params.max_length}" : ""
    """
    seqkit seq ${min_len_arg} ${max_len_arg} --name --only-id --remove-gaps ${fasta_file} > ids.tab
    # Remove domain information from the IDs
    sed 's/:[^\t]*//' ids.tab > explicit_id_list.tab
    """
}

process get_annotations {
    input:
        path filtered_seq_meta_file
    output:
        path "ssn_metadata.tab"

    script:
    """
    perl $projectDir/annotations/get_annotations.pl \
        --ssn-anno-out ssn_metadata.tab \
        --seq-meta-in $filtered_seq_meta_file \
        --config ${params.efi_config} \
        --db-name ${params.efi_db}
    """
}

process create_full_ssn {
    label 'TASK_create_ssn'

    publishDir params.final_output_dir, mode: 'copy', pattern: "*.{zip}"

    input:
        path blast
        path all_fasta
        path ssn_meta_file
        path nc_table // Optional (can be empty)
    output:
        path "full_ssn.xgmml.zip", emit: "ssn_zip"
        path "full_ssn.xgmml", emit: "ssn"
        path "full_stats.json", emit: "stats"

    script:
    // If there was no job name specified, then assign a default
    def default_name = "Full SSN"
    def final_job_name = prepareJobName(default_name)
    def file_name = prepareSsnFilename(default_name)
    def temp_name = "full_ssn.xgmml"

    """
    NC_ARG=""
    if [ -n "${nc_table}" ] && [ -f "${nc_table}" ]; then
        NC_ARG="--nc-map ${nc_table}"
    fi

    perl $projectDir/create/create_ssn.pl \
        --blast ${blast} \
        --fasta ${all_fasta} \
        --metadata ${ssn_meta_file} \
        --output ${temp_name} \
        --title "${final_job_name}" \
        --max-edges ${params.max_ssn_edges} \
        --db-version ${params.db_version} \
        \$NC_ARG \
        --stats full_stats.json
    cp ${temp_name} "${file_name}"
    zip full_ssn.xgmml.zip "${file_name}"
    rm "${file_name}"
    """
}

process create_repnode_ssns {
    label 'TASK_create_ssn'

    publishDir params.final_output_dir, mode: 'copy', pattern: "*.{zip}"

    input:
        path blast
        path all_fasta
        path ssn_meta_file
        tuple val(repnode_pct), path(repnode_cdhit), path(nc_table)
    output:
        path "repnode_${repnode_pct}_ssn.xgmml.zip", emit: "ssn_zip"
        path "repnode_${repnode_pct}_ssn.xgmml", emit: "ssn"
        path "repnode_${repnode_pct}_stats.json", emit: "stats"

    script:
    // If there was no job name specified, then assign a default
    def default_name = "repnode-${repnode_pct}"
    def final_job_name = prepareJobName(default_name)
    def file_name = prepareSsnFilename(default_name)
    def temp_name = "repnode_${repnode_pct}_ssn.xgmml"

    """
    NC_ARG=""
    if [ -n "${nc_table}" ] && [ -f "${nc_table}" ]; then
        NC_ARG="--nc-map ${nc_table}"
    fi

    perl $projectDir/create/create_ssn.pl \
        --blast ${blast} \
        --fasta ${all_fasta} \
        --metadata ${ssn_meta_file} \
        --repnode-cdhit ${repnode_cdhit} \
        --output "${temp_name}" \
        --title "${final_job_name}" \
        --max-edges ${params.max_ssn_edges} \
        --db-version ${params.db_version} \
        \$NC_ARG \
        --stats repnode_${repnode_pct}_stats.json
    cp "${temp_name}" "${file_name}"
    zip "${temp_name}.zip" "${file_name}"
    rm "${file_name}"
    """
}

process compute_repnode_cdhit {
    label 'APP_cd_hit'

    input:
        path all_fasta
        val repnode_pct
    output:
        tuple val(repnode_pct), path("cdhit_${repnode_pct}.clstr")

    script:
    def cdhit_pct = (repnode_pct.toBigDecimal() / 100).setScale(2, BigDecimal.ROUND_HALF_UP)

    // This is left over from the legacy code, and is being kept here for future work (e.g. CGFP)
    def word_opt = 2
    def algo_opt = "" // "-g 1"
    def bandwidth_opt = "" // optional user input, in future
    def length_overlap_opt = "-s 1" // optional user input, in future

    // For future modes
    //if (cdhit_pct < 0.51)      { word_opt = 2 }
    //else if (cdhit_pct < 0.61) { word_opt = 3 }
    //else if (cdhit_pct < 0.71) { word_opt = 4 }
    //else { word_opt = 5 }

    """
    cd-hit -d 0 -c ${cdhit_pct} \
           ${length_overlap_opt} \
           -n ${word_opt} \
           -i ${all_fasta} \
           -o cdhit_${repnode_pct} \
           ${algo_opt} ${bandwidth_opt} \
           -M ${memoryBudget(task.memory, 0.9).toMega()} \
           -T ${task.cpus}
    """
}

process compute_full_connectivity_from_blast {
    publishDir params.final_output_dir, mode: "copy", pattern: "{full_nc.tab}"

    input:
        path blast_tsv
    output:
        path "full_nc.tab", emit: "nc_table"

    script:
    """
    python $projectDir/../shared/connectivity/get_connectivity.py \
        --input-blast ${blast_tsv} \
        --output-map full_nc.tab
    """
}

process compute_repnode_connectivity_from_blast {
    publishDir params.final_output_dir, mode: "copy", pattern: "{*.tab}"

    input:
        path blast_tsv
        tuple val(repnode_pct), path(cdhit_clstr)
    output:
        tuple val(repnode_pct), path("repnode_${repnode_pct}_nc.tab")

    script:
    """
    python $projectDir/../shared/connectivity/get_connectivity.py \
        --input-blast ${blast_tsv} \
        --cdhit ${cdhit_clstr} \
        --output-map "repnode_${repnode_pct}_nc.tab"
    """
}

process make_full_nc_legend {
    publishDir params.final_output_dir, mode: "copy", pattern: "{full_nc_legend.png}"

    input:
        path nc_table
    output:
        path "full_nc_legend.png", emit: "legend"

    script:
    """
    python $projectDir/../shared/connectivity/make_color_ramp.py \
        --input-file ${nc_table} \
        --output-file full_nc_legend.png
    """
}

process make_repnode_nc_legend {
    publishDir params.final_output_dir, mode: "copy", pattern: "{*.png}"

    input:
        tuple val(repnode_pct), path(nc_table)
    output:
        path "repnode_${repnode_pct}_nc_legend.png", emit: "legend"

    script:
    """
    python $projectDir/../shared/connectivity/make_color_ramp.py \
        --input-file ${nc_table} \
        --output-file "repnode_${repnode_pct}_nc_legend.png"
    """
}

workflow {
    // Import data from EST run
    input_data = import_data(params.blast_parquet, params.fasta_file, params.source_ids_file, params.seq_meta_file)

    // Explicitly specify the IDs that will be passed through, by computing the lengths of the
    // sequences and returning a file containing IDs for all of the sequences that fit the length
    // criteria.  This is necessary due to unknown IDs that come from FASTA jobs.
    explicit_ids_file = (params.min_length != 0 || params.max_length != 65000)
        ? compute_fasta_lengths(input_data.fasta)
        : Channel.value([])

    user_filter_file = get_user_filter_file()

    // Filter sequences out by length or other criteria (e.g. fragment, taxonomy).
    // 'auto' is used as the sequence version so that the code automatically detects what
    // the type is based on the attributes present in the sequence metadata file.
    final_ids = filter_ids(input_data.source_ids, input_data.seq_meta_file, input_data.stats, explicit_ids_file, user_filter_file, 'auto')

    // Get sunburst data for sequence IDs, after filtering; we don't use the est.nf output
    // because of applying filtering
    get_sunburst_data(final_ids.accession_table, final_ids.sequence_metadata)

    filtered_fasta = filter_fasta(input_data.fasta, final_ids.master_ids)

    // Apply threshold to BLAST file
    thresholded_blast = threshold_blast(input_data.blast_output, final_ids.master_ids)

    // Get annotations
    ssn_meta_file = get_annotations(final_ids.sequence_metadata)

    if (params.compute_ssn_nc_factor) {
        full_nc_table = compute_full_connectivity_from_blast(thresholded_blast)
        make_full_nc_legend(full_nc_table)
    } else {
        full_nc_table = Channel.value([])
    }

    // Create full network
    full_ssn = create_full_ssn(thresholded_blast, filtered_fasta, ssn_meta_file, full_nc_table)

    create_network_viewer_full(full_ssn.ssn)

    // Create repnode networks
    if (params.make_repnodes) {
        // Get a channel so we can parallelize the computations
        repnode_pct_ch = Channel.from(params.repnode_pct)

        // Compute the CD-HIT cluster files necessary for grouping nodes into repnodes
        cdhit_result = compute_repnode_cdhit(filtered_fasta, repnode_pct_ch)

        // Compute the neighborhood connectivity values
        if (params.compute_ssn_nc_factor) {
            nc_table = compute_repnode_connectivity_from_blast(thresholded_blast, cdhit_result)
            make_repnode_nc_legend(nc_table)
        } else {
            nc_table = repnode_pct_ch.map { pct -> [pct, []] }
        }

        // Create a tuple: [pct, cdhit_file, nc_table_file]
        create_repnode_inputs = cdhit_result.join(nc_table)

        repnode_ssns = create_repnode_ssns(thresholded_blast, filtered_fasta, ssn_meta_file, create_repnode_inputs)
        repnode_stats = repnode_ssns.stats

        create_network_viewer_repnode(repnode_ssns.ssn)
    } else {
        repnode_stats = Channel.of([])
    }

    // Merge full and repnode SSN stats into one file
    final_stats = merge_stats(full_ssn.stats.mix(final_ids.import_stats, repnode_stats).collect())
}
