include { ALL_BY_ALL } from "../est/subworkflows/all_by_all.nf"

workflow {
    if (!params.test_fasta) {
        error "params.test_fasta must be provided"
    }
    def blast_input = Channel.of(tuple("ALL_DATA", file(params.test_fasta)))
    ALL_BY_ALL(blast_input)
}
