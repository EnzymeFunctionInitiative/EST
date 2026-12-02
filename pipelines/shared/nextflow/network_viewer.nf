
process create_network_viewer {
    label 'TASK_create_network_viewer'
    publishDir params.final_output_dir, mode: "copy", pattern: "*.{html,json}"

    input:
        path ssn_input
    output:
        path "*.html", optional: true, emit: viewer
        path "*.json", optional: true, emit: viewer_json

    script:
    def file_name_stem = ssn_input.name.replaceAll(/\.xgmml$/, '')

    """
    python $projectDir/../shared/network_viewer/build.py \
        ${ssn_input} \
        -o ${file_name_stem}.html \
        --this-network-only \
        --summary ${file_name_stem}.viewer.json
    """
}

