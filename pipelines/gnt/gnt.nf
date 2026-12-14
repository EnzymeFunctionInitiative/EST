
include { COLOR_AND_RETRIEVE_FROM_INFO; get_ssn_id_info; sanitize_xgmml } from "../shared/nextflow/color_workflow.nf"
include { prepareSsnFilename; merge_stats; unzip_ssn; writeRunCompletion; writeRunInfo } from "../shared/nextflow/util.nf"

cluster_data_dir = "cluster-data"


process check_ena_context {
    input:
        path edgelist
        path index_seqid_map
        path seqid_source_map
    output:
        path "${edgelist}", emit: edgelist
        path "${index_seqid_map}", emit: index_seqid_map
        path "${seqid_source_map}", emit: seqid_source_map

    script:
    """
    perl $projectDir/check_ena_context.pl \
        --edgelist ${edgelist} \
        --index-seqid-map ${index_seqid_map} \
        --seqid-source-map ${seqid_source_map} \
        --config ${params.efi_config} \
        --db-name ${params.efi_db} \
        --require-clusters
    """
}


process create_gnns {
    label 'TASK_create_ssn'

    publishDir params.final_output_dir, mode: "copy", pattern: "{hub_count.txt,cooc_table.txt,nomatches_noneighbors.txt,gnd.sqlite,*.zip}"

    input:
        path cluster_id_map
        path singletons
        path metanode_map
        path ssn_file
    output:
        path "ssn_cluster_gnn.xgmml.zip", emit: "cluster_gnn"
        path "pfam_family_gnn.xgmml.zip", emit: "pfam_gnn"
        path "hub_count.txt", emit: "hub_count"
        path "cooc_table.txt", emit: "cooc_table"
        path "nomatches_noneighbors.txt", emit: "nomatches_noneighbors"
        path "gnd.sqlite", emit: "gnd"
        path "nb_pfam/neighbor_pfam", emit: "nb_pfam"
        path "nb_pfam/neighbor_pfam_all", emit: "nb_all_pfam"
        path "nb_pfam/neighbor_pfam_split", emit: "nb_pfam_split"
        path "nb_pfam/neighbor_pfam_all_split", emit: "nb_all_pfam_split"
        path "nb_pfam/neighbor_pfam_no_fam", emit: "nb_no_pfam"
        path "gnn_stats.json", emit: "stats"

    script:
    def ssn_cluster_gnn_base_name = "SSN Cluster GNN"
    def ssn_cluster_gnn = prepareSsnFilename(ssn_cluster_gnn_base_name)
    def pfam_family_gnn_base_name = "Pfam Family GNN"
    def pfam_family_gnn = prepareSsnFilename(pfam_family_gnn_base_name)
    """
    id_map_file="merged_ids.txt"
    cat ${cluster_id_map} > \$id_map_file
    awk '{if(NR>1)print}' ${singletons} >> \$id_map_file
    perl $projectDir/create_gnns.pl \
        --cluster-map \$id_map_file \
        --metanode-map $metanode_map \
        --cluster-gnn ${ssn_cluster_gnn} \
        --pfam-gnn ${pfam_family_gnn} \
        --gnd gnd.sqlite \
        --cooc-table cooc_table.txt \
        --hub-count hub_count.txt \
        --nb-pfam-list-dir nb_pfam \
        --no-context nomatches_noneighbors.txt \
        --nb-size ${params.nb_size} \
        --cooc-threshold ${params.cooc_threshold} \
        --config ${params.efi_config} \
        --db-name ${params.efi_db} \
        --stats gnn_stats.json \
        --ssn $ssn_file
    zip ssn_cluster_gnn.xgmml.zip "${ssn_cluster_gnn}"
    zip pfam_family_gnn.xgmml.zip "${pfam_family_gnn}"
    """
}


process color_gnt_ssn {
    publishDir params.final_output_dir, mode: "copy", pattern: "{color_ssn.xgmml.zip}"

    input:
        path ssn_file
        path cluster_id_map
        path cluster_num_map
        path cluster_colors
        path metanode_map
        path gnd
    output:
        path "color_ssn.xgmml.zip", emit: "ssn"
        path "color_ssn_stats.json", emit: "stats"

    script:
    def default_name = "Colored SSN"
    def color_ssn_file = prepareSsnFilename(default_name)
    """
    perl $projectDir/color_gnt_xgmml.pl --ssn $ssn_file --color-gnt-ssn ${color_ssn_file} \
        --metanode-map ${metanode_map} --gnd ${gnd} --cluster-map $cluster_id_map \
        --cluster-num-map $cluster_num_map --cluster-color-map ${cluster_colors} \
        --stats color_ssn_stats.json
    zip color_ssn.xgmml.zip "${color_ssn_file}"
    """
}


process zip_directories {
    publishDir params.final_output_dir, mode: "copy"

    input:
        path dir_to_zip
    output:
        path "*.zip"

    script:
    """
    zip -r "${dir_to_zip}.zip" "${dir_to_zip}"
    """
}


workflow {
    writeRunInfo()

    if (params.ssn_input =~ /\.zip$/) {
        raw_ssn_file = unzip_ssn(Channel.value(file(params.ssn_input)))
    } else {
        raw_ssn_file = Channel.value(file(params.ssn_input))
    }

    ssn_file = sanitize_xgmml(raw_ssn_file)

    // Fast pre-flight validation of SSN clusters and ENA genomic context before running
    // expensive cluster FASTA retrieval, annotations, and zipping (Mode 4: exits 83 / 87)
    ssn_data = get_ssn_id_info(ssn_file)
    ena_checked = check_ena_context(ssn_data.edgelist, ssn_data.index_seqid_map, ssn_data.seqid_source_map)

    // Files are published to params.final_output_dir by the processes inside the
    // color_and_retrieve workflow
    color_work = COLOR_AND_RETRIEVE_FROM_INFO(
        ssn_file,
        ena_checked.edgelist,
        ena_checked.index_seqid_map,
        ena_checked.seqid_source_map,
        ssn_data.domain_id_map,
        ssn_data.sequence_type,
        ssn_data.ssn_sequences
    )

    // Compute the GNN and GND data and create the GNN XGMML files
    gnn_data = create_gnns(color_work.cluster_id_map, color_work.singletons, color_work.metanode_map, color_work.ssn_file)

    // Color the SSN based on the computed clusters and add ENA data
    colored_ssn = color_gnt_ssn(color_work.ssn_file, color_work.cluster_id_map, color_work.cluster_num_map, color_work.cluster_colors, color_work.metanode_map, gnn_data.gnd)

    // Zip up nb_pfam directories
    dirs_to_zip = gnn_data.nb_pfam.mix(gnn_data.nb_all_pfam,
                                       gnn_data.nb_pfam_split,
                                       gnn_data.nb_all_pfam_split,
                                       gnn_data.nb_no_pfam)
    zipped_dirs = zip_directories(dirs_to_zip)

    // Merge statistics from all of the various job types into one file
    files_to_merge_stream = gnn_data.stats.mix(colored_ssn.stats, color_work.cluster_stats)
    files_to_merge_stream.collect().set { files_to_merge }
    stats = merge_stats(files_to_merge)
}

workflow.onComplete {
    writeRunCompletion()
}

