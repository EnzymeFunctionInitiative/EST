include { memoryBudget } from "./util.nf"


def normalizeAllByAllEngine(raw_engine) {
    def value = (raw_engine == null ? "blast" : raw_engine.toString()).trim().toLowerCase()
    switch (value) {
        case "blast":
            return "blast"
        case "blast+":
        case "blastplus":
            return "blast+"
        case "diamond":
            return "diamond"
        case "mmseqs2":
            return "mmseqs2"
        default:
            error "Invalid params.all_by_all_engine '${raw_engine}'. Supported values are: 'blast', 'blast+' (or 'blastplus'), 'diamond', 'mmseqs2'."
    }
}


def resolveDiamondSensitivityFlag(raw_sensitivity) {
    def value = (raw_sensitivity == null ? "default" : raw_sensitivity.toString()).trim().toLowerCase()
    if (value == "" || value == "default") {
        return ""
    }
    def allowed = [
        "faster",
        "fast",
        "mid-sensitive",
        "sensitive",
        "more-sensitive",
        "very-sensitive",
        "ultra-sensitive",
    ]
    if (!(value in allowed)) {
        error "Invalid params.all_by_all_sensitivity '${raw_sensitivity}'. Supported values are: 'default', ${allowed.collect { "'${it}'" }.join(', ')}."
    }
    return "--${value}"
}


def resolveAllByAllMaxHits() {
    def default_max_hits = 1000000
    def max_hits_param = params.all_by_all_max_hits
    def legacy_param = params.blast_num_matches
    def resolved
    if (max_hits_param != null && max_hits_param.toString().toLong() != default_max_hits) {
        resolved = max_hits_param
    } else if (legacy_param != null && legacy_param.toString().toLong() != default_max_hits) {
        resolved = legacy_param
    } else {
        resolved = max_hits_param != null ? max_hits_param : (legacy_param != null ? legacy_param : default_max_hits)
    }
    def parsed
    try {
        parsed = resolved.toString().toLong()
    } catch (NumberFormatException e) {
        error "Invalid max hits value '${resolved}': must be a positive integer."
    }
    if (parsed < 1) {
        error "Invalid max hits value '${resolved}': must be >= 1."
    }
    return parsed
}


process all_by_all_blast {
    label 'TASK_axa'

    cpus params.blastp_threads
    memory params.blastp_memory_limit

    input:
        tuple val(fid), path(blast_db_files, arity: 5), val(blast_db_name), path(frac)

    output:
        tuple val(fid), path("${frac}.tab.sorted.parquet")

    script:
    def max_hits = resolveAllByAllMaxHits()
    def extra_args = params.all_by_all_extra_args ?: ""
    """
    # run blast to get similarity metrics
    blastall \
        -p blastp \
        -i $frac \
        -d $blast_db_name \
        -m 8 \
        -e ${params.blast_evalue} \
        -b ${max_hits} \
        -v ${max_hits} \
        -a ${task.cpus} \
        ${extra_args} \
        -o ${frac}.tab

    # transcode to parquet for speed, creates frac.tab.parquet
    python $projectDir/../shared/axa_blast/transcode_blast.py --blast-output ${frac}.tab

    # in each row, ensure that qseqid < sseqid lexicographically
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/axa_blast/render_prereduce_sql_template.py \
        --blast-output ${frac}.tab.parquet \
        --sql-template $projectDir/../shared/templates/prereduce-template.sql \
        --output-file ${frac}.tab.sorted.parquet \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --sql-output-file prereduce.sql
    duckdb < prereduce.sql
    rm -Rf \${DUCKDB_TEMP}
    """
}

process all_by_all_blastplus {
    label 'TASK_axa'

    cpus params.blastp_threads
    memory params.blastp_memory_limit

    input:
        tuple val(fid), path(blast_db_files), val(blast_db_name), path(frac)

    output:
        tuple val(fid), path("${frac}.tab.sorted.parquet")

    script:
    def max_hits = resolveAllByAllMaxHits()
    def extra_args = params.all_by_all_extra_args ?: ""
    """
    # run BLAST+ to get similarity metrics in 12-column BLAST tabular format
    blastp \
        -query ${frac} \
        -db ${blast_db_name} \
        -outfmt "6 qseqid sseqid pident length mismatch gapopen qstart qend sstart send evalue bitscore" \
        -evalue ${params.blast_evalue} \
        -max_target_seqs ${max_hits} \
        -num_threads ${task.cpus} \
        ${extra_args} \
        -out ${frac}.tab

    # transcode to parquet for speed, creates frac.tab.parquet
    python $projectDir/../shared/axa_blast/transcode_blast.py --blast-output ${frac}.tab

    # in each row, ensure that qseqid < sseqid lexicographically
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/axa_blast/render_prereduce_sql_template.py \
        --blast-output ${frac}.tab.parquet \
        --sql-template $projectDir/../shared/templates/prereduce-template.sql \
        --output-file ${frac}.tab.sorted.parquet \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --sql-output-file prereduce.sql
    duckdb < prereduce.sql
    rm -Rf \${DUCKDB_TEMP}
    """
}

process all_by_all_diamond {
    label 'TASK_axa'

    cpus params.blastp_threads
    memory params.blastp_memory_limit

    input:
        tuple val(fid), path(diamond_db), val(diamond_db_name), path(frac)

    output:
        tuple val(fid), path("${frac}.tab.sorted.parquet")

    script:
    def max_hits = resolveAllByAllMaxHits()
    def sensitivity_flag = resolveDiamondSensitivityFlag(params.all_by_all_sensitivity)
    def extra_args = params.all_by_all_extra_args ?: ""
    """
    # run DIAMOND to get similarity metrics in 12-column BLAST tabular format
    diamond blastp \
        --query ${frac} \
        --db ${diamond_db_name} \
        --out ${frac}.tab \
        --outfmt 6 qseqid sseqid pident length mismatch gapopen qstart qend sstart send evalue bitscore \
        --evalue ${params.blast_evalue} \
        --max-target-seqs ${max_hits} \
        --threads ${task.cpus} \
        ${sensitivity_flag} \
        ${extra_args}

    # transcode to parquet for speed, creates frac.tab.parquet
    python $projectDir/../shared/axa_blast/transcode_blast.py --blast-output ${frac}.tab

    # in each row, ensure that qseqid < sseqid lexicographically
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/axa_blast/render_prereduce_sql_template.py \
        --blast-output ${frac}.tab.parquet \
        --sql-template $projectDir/../shared/templates/prereduce-template.sql \
        --output-file ${frac}.tab.sorted.parquet \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --sql-output-file prereduce.sql
    duckdb < prereduce.sql
    rm -Rf \${DUCKDB_TEMP}
    """
}

process all_by_all_mmseqs2 {
    label 'TASK_axa'

    cpus params.blastp_threads
    memory params.blastp_memory_limit

    input:
        tuple val(fid), path(mmseqs_db_files), val(mmseqs_db_name), path(frac)

    output:
        tuple val(fid), path("${frac}.tab.sorted.parquet")

    script:
    def max_hits = resolveAllByAllMaxHits()
    def extra_args = params.all_by_all_extra_args ?: ""
    def mmseqs_mem_mb = memoryBudget(task.memory).toMega()
    def split_mem_flag = mmseqs_mem_mb >= 2048 ? "--split-memory-limit ${mmseqs_mem_mb}M" : ""
    """
    # run MMseqs2 to get similarity metrics in 12-column BLAST tabular format
    MMSEQS_TMP="mmseqs_tmp_${task.index}"
    mkdir -p "\${MMSEQS_TMP}"
    mmseqs createdb ${frac} query_db
    mmseqs search \
        query_db \
        ${mmseqs_db_name} \
        result_db \
        "\${MMSEQS_TMP}" \
        -e ${params.blast_evalue} \
        --max-seqs ${max_hits} \
        --threads ${task.cpus} \
        -a \
        ${split_mem_flag} \
        ${extra_args}
    mmseqs convertalis \
        query_db \
        ${mmseqs_db_name} \
        result_db \
        ${frac}.tab \
        --format-output "query,target,pident,alnlen,mismatch,gapopen,qstart,qend,tstart,tend,evalue,bits" \
        --threads ${task.cpus}
    rm -Rf "\${MMSEQS_TMP}" query_db* result_db*

    # transcode to parquet for speed, creates frac.tab.parquet
    python $projectDir/../shared/axa_blast/transcode_blast.py --blast-output ${frac}.tab

    # in each row, ensure that qseqid < sseqid lexicographically
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/axa_blast/render_prereduce_sql_template.py \
        --blast-output ${frac}.tab.parquet \
        --sql-template $projectDir/../shared/templates/prereduce-template.sql \
        --output-file ${frac}.tab.sorted.parquet \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --sql-output-file prereduce.sql
    duckdb < prereduce.sql
    rm -Rf \${DUCKDB_TEMP}
    """
}

process blastreduce_old {
    label 'APP_duckdb'

    publishDir params.final_output_dir, mode: 'copy', enabled: (!params.multiplex || params.sequence_version != "uniprot")

    input:
        tuple val(fid), path(blast_files), path(fasta_length_parquet)

    output:
        tuple val(fid), path("1.out.parquet")

    script:
    """
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/blastreduce/render_reduce_sql_template.py \
        --blast-output $blast_files \
        --sql-template $projectDir/../shared/templates/reduce-template.sql \
        --fasta-length-parquet $fasta_length_parquet \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --sql-output-file allreduce.sql
    duckdb < allreduce.sql
    rm -Rf \${DUCKDB_TEMP}
    """
}

process blastreduce {
    label 'APP_duckdb'

    input:
        tuple val(fid), path(blast_files), path(fasta_length_parquet)

    output:
        tuple val(fid), path("1.out.parquet")

    script:
    """
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/blastreduce/map_blast_reduce.py \
        --blast-output ${blast_files} \
        --fasta-length-parquet ${fasta_length_parquet} \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --output-file 1.out.parquet
    rm -Rf \${DUCKDB_TEMP}
    """
}

process blastreduce_transcode_fasta {
    input:
        tuple val(fid), path(fasta_file)

    output:
        tuple val(fid), path("${fasta_file.getName()}.parquet")

    script:
    """
    python $projectDir/../shared/blastreduce/transcode_fasta_lengths.py \
        --fasta $fasta_file \
        --output ${fasta_file.getName()}.parquet
    """
}

// Formerly known as multiplex
process condense_redundant {
    label 'APP_cd_hit'

    input:
        tuple val(fid), path(fasta_file)

    output:
        tuple val(fid), path("sequences.fasta"), emit: "fasta_file"
        tuple val(fid), path("sequences.fasta.clstr"), emit: "condensed"

    script:
    """
    cd-hit -d 0 -c 1 -s 1 \
           -i ${fasta_file} \
           -o sequences.fasta \
           -M ${memoryBudget(task.memory, 0.9).toMega()} \
           -T ${task.cpus}
    """
}

process create_blast_db {
    publishDir params.final_output_dir, mode: 'copy', pattern: "{database.*}"
    input:
        tuple val(fid), path(fasta_file)

    output:
        tuple val(fid), path("database.*"), val("database")

    script:
    """
    formatdb \
        -i $fasta_file \
        -n database \
        -p T -o T
    """
}

process create_blastplus_db {
    input:
        tuple val(fid), path(fasta_file)

    output:
        tuple val(fid), path("database_blastplus.*"), val("database_blastplus")

    script:
    """
    makeblastdb \
        -in ${fasta_file} \
        -dbtype prot \
        -out database_blastplus
    """
}

process create_diamond_db {
    input:
        tuple val(fid), path(fasta_file)

    output:
        tuple val(fid), path("database.dmnd"), val("database.dmnd")

    script:
    """
    diamond makedb \
        --in ${fasta_file} \
        --db database.dmnd \
        --threads ${task.cpus}
    """
}

process create_mmseqs2_db {
    input:
        tuple val(fid), path(fasta_file)

    output:
        tuple val(fid), path("mmseqs_db*"), val("mmseqs_db")

    script:
    """
    mmseqs createdb ${fasta_file} mmseqs_db
    """
}

// Formerly known as demultiplex
process restore_condensed_old {
    label 'APP_duckdb'

    publishDir params.final_output_dir, mode: 'copy', overwrite: true

    input:
        tuple val(fid), path(blast_parquet, stageAs: "reduced.parquet"), path(condensed)

    output:
        tuple val(fid), path("1.out.parquet")

    script:
    """
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/condense/render_restore_sql_template.py \
        --blast-parquet $blast_parquet \
        --sql-template $projectDir/../shared/templates/restore-template.sql \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --sql-output-file restore.sql
    duckdb < restore.sql
    rm -Rf \${DUCKDB_TEMP}
    python $projectDir/../shared/condense/restore_condensed_sequences_old.py \
        --condensed-blast condensed.out \
        --restored-blast 1.out \
        --cd-hit-cluster ${condensed}
    python $projectDir/../shared/condense/transcode_restored_blast.py \
        --blast-output 1.out
    """
}

process restore_condensed {
    label 'APP_duckdb'

    publishDir params.final_output_dir, mode: 'copy', overwrite: true

    input:
        tuple val(fid), path(blast_parquet, stageAs: "reduced.parquet"), path(condensed)

    output:
        tuple val(fid), path("1.out.parquet")

    script:
    """
    # python script
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/condense/restore_condensed_sequences.py \
        --cd-hit-cluster ${condensed} \
        --condensed-blast reduced.parquet \
        --output-file 1.out.parquet \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP}
    rm -Rf \${DUCKDB_TEMP}
    """
}

process remove_self_alignments {
    label 'APP_duckdb'

    publishDir params.final_output_dir, mode: 'copy', overwrite: true

    input:
        tuple val(fid), path(blast_parquet, stageAs: "reduced.parquet")

    output:
        tuple val(fid), path("1.out.parquet")

    script:
    """
    # python script
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-"\$(date +%s)
    python $projectDir/../shared/condense/remove_self_alignments.py \
        --condensed-blast reduced.parquet \
        --output-file 1.out.parquet \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP}
    rm -Rf \${DUCKDB_TEMP}
    """
}

process sort_and_split_fasta {
    input:
        tuple val(fid), path(fasta_file)

    output:
        tuple val(fid), path("parts/*.fasta")

    script:
    def sort_str = params.sort_seq_by_length ? "--by-length" : "--by-name"
    """
    mkdir parts
    seqkit sort ${sort_str} \
        --reverse \
        --two-pass \
        --threads ${task.cpus} \
        ${fasta_file} \
        | seqkit split2 \
        --threads ${task.cpus} \
        -p ${params.num_fasta_shards} \
        --out-dir parts \
        --out-prefix "all_sequences.fasta_"
    """
}

process prereduce_blast_results {
    label 'APP_duckdb'

    cpus params.blastp_threads
    memory params.blastp_memory_limit

    input:
        tuple val(fid), path(blast_tab)

    output:
        tuple val(fid), path("${blast_tab.baseName}.sorted.parquet")

    script:
    def out_prefix = blast_tab.baseName // e.g. "all_sequences.fasta_001.tab" -> "all_sequences.fasta_001"
    """
    # transcode to parquet for speed, creates <out_prefix>.parquet
    python $projectDir/../shared/axa_blast/transcode_blast.py --blast-output ${blast_tab}

    # in each row, ensure that qseqid < sseqid lexicographically
    DUCKDB_TEMP="${params.duckdb_temp_dir}/duckdb-${task.index}-\$(date +%s)-\$\$"
    trap 'rm -rf "\${DUCKDB_TEMP}"' EXIT

    python $projectDir/../shared/axa_blast/render_prereduce_sql_template.py \
        --blast-output ${out_prefix}.parquet \
        --sql-template $projectDir/../shared/templates/prereduce-template.sql \
        --output-file ${out_prefix}.sorted.parquet \
        --duckdb-memory-limit "${memoryBudget(task.memory).toMega()}MiB" \
        --duckdb-n-threads ${task.cpus} \
        --duckdb-temp-dir \${DUCKDB_TEMP} \
        --sql-output-file prereduce.sql
    duckdb < prereduce.sql
    """
}
