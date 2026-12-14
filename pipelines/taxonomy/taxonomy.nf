
include { filter_ids; GET_SOURCE_IDS; get_user_filter_file; get_sequences; get_sunburst_data } from "../shared/nextflow/sequence.nf"
include { create_blast_db } from "../shared/nextflow/blast.nf"
include { visualize_length_histograms } from "../shared/nextflow/reporting.nf"
include { writeRunCompletion; writeRunInfo } from "../shared/nextflow/util.nf"

// Minimum surviving sequences required by the Taxonomy pipeline
MIN_SEQUENCES = 1

process process_sunburst_stats {
    publishDir params.final_output_dir, mode: 'copy'
    input:
        path sunburst_stats_file
        path import_stats_file
    output:
        path 'stats.json'
    script:
    """
    python $projectDir/statistics/update_import_stats.py \
        --stats-file ${sunburst_stats_file} \
        ${import_stats_file} \
        --output stats.json
    """
}

process get_length_histogram_fasta {
    input:
        path fasta_file
        path accession_table
        val seq_version
    output:
        tuple val(seq_version), path("${seq_version}.histogram.txt")

    script:
    """
    python $projectDir/../shared/visualization/compute_length_histogram.py \
        --fasta-file ${fasta_file} \
        --accession-table ${accession_table} \
        --seq-type ${seq_version} \
        --output-file ${seq_version}.histogram.txt
    """
}

process get_uniprot_ids {
    input:
        path accession_table
    output:
        path "uniprot_ids.txt"

    script:
    """
    awk 'NR > 1 {print \$1}' ${accession_table} > uniprot_ids.txt
    """
}

workflow {
    writeRunInfo()

    // We get sequence IDs and basic metadata from the input source, including those in FASTA files
    source_data = GET_SOURCE_IDS(MIN_SEQUENCES)

    user_filter_file = get_user_filter_file()

    // Filter on all sequence IDs including UniRef, and including IDs in FASTA files.
    // The last parameter is empty (used only for generatessn)
    sequence_id_files = filter_ids(source_data.source_ids, source_data.source_meta, source_data.source_stats, Channel.value([]), user_filter_file, params.sequence_version, MIN_SEQUENCES)

    // Get sunburst data for all sequence IDs, after filtering
    sunburst_data = get_sunburst_data(sequence_id_files.accession_table, sequence_id_files.sequence_metadata)

    // Process the sunburst_stats.json and import_stats.json files
    process_sunburst_stats(sunburst_data.stats_file, sequence_id_files.import_stats)

    // Get the list of UniProt IDs from the accession table
    uniprot_id_file = get_uniprot_ids(sequence_id_files.accession_table)

    // Get fasta file of UniProtKB-level sequences
    fasta_file = get_sequences(uniprot_id_file, params.fasta_db)

    // Plot the sequence lengths for UniProtKB, Uniref90, Uniref50
    seq_versions = ["uniprot", "uniref90", "uniref50"]
    seq_version_ch = Channel.fromList(seq_versions)

    length_histograms = get_length_histogram_fasta(
        fasta_file.first(),                         // convert to value channel
        sequence_id_files.accession_table.first(),  // convert to value channel
        seq_version_ch)
    visualize_length_histograms(length_histograms)

    // Make Blast sequence database
    fasta_file_tuple = fasta_file.map { fasta_file -> tuple("ALL_DATA", fasta_file) }

    create_blast_db(fasta_file_tuple)

}

workflow.onComplete {
    writeRunCompletion()
}

