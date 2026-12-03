
process create_network_viewer {
    label 'TASK_create_network_viewer'
    publishDir params.final_output_dir, mode: "copy", pattern: "*.{html,json}"
    errorStrategy 'ignore'

    input:
        path ssn_input
    output:
        path "*.html", optional: true, emit: viewer
        path "*.json", optional: true, emit: viewer_json

    script:
    def file_name_stem = ssn_input.name.replaceAll(/\.xgmml$/, '')
    def build_script = "${projectDir}/../shared/network_viewer/build.py"

    """
    if [ -f "${build_script}" ]; then
        python ${build_script} \
            ${ssn_input} \
            --about-template $projectDir/../shared/network_viewer/assets/about_template.json \
            -o ${file_name_stem}.html \
            --this-network-only \
            --summary ${file_name_stem}.viewer.json
    fi
    """
}

