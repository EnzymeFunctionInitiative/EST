
include {
    all_by_all_blast;
    all_by_all_blastplus;
    all_by_all_diamond;
    all_by_all_mmseqs2;
    blastreduce;
    blastreduce_transcode_fasta;
    condense_redundant;
    create_blast_db;
    create_blastplus_db;
    create_diamond_db;
    create_mmseqs2_db;
    normalizeAllByAllEngine;
    prereduce_blast_results;
    resolveAllByAllMaxHits;
    resolveDiamondSensitivityFlag;
    restore_condensed;
    remove_self_alignments;
    sort_and_split_fasta
} from "../../shared/nextflow/blast.nf"

workflow ALL_BY_ALL {
    take:
        original_fasta

    main:
        // Validate AxA engine and search parameters early before launching tasks
        def axa_engine = normalizeAllByAllEngine(params.all_by_all_engine)
        resolveAllByAllMaxHits()
        if (axa_engine == "diamond") {
            resolveDiamondSensitivityFlag(params.all_by_all_sensitivity)
        }

        // For stats computation later; using the original fasta file
        fasta_lengths_parquet = blastreduce_transcode_fasta(original_fasta)

        // Cluster redundant sequences for AxA computation (formerly known as multiplex).
        // Only performed when input sequences are from Uniprot, since sequence sets from
        // UniRef90 and UniRef50 are already sequence-unique.
        if (params.multiplex && params.sequence_version == "uniprot") {
            condensed_files = condense_redundant(original_fasta)
            blast_input_fasta = condensed_files.fasta_file
            condensed = condensed_files.condensed
        } else {
            blast_input_fasta = original_fasta
            condensed = Channel.empty()
        }

        // Always create binary BLAST database required downstream (e.g. sunburst sequence retrieval)
        blastdb = create_blast_db(blast_input_fasta)

        // Split FASTA into shards for parallel all-by-all search
        fasta_shards = sort_and_split_fasta(blast_input_fasta)

        // Run engine-specific database creation (when needed) and all-by-all search
        if (axa_engine == "blast") {
            axa_input = blastdb.combine(fasta_shards.transpose(), by: 0)
            blast_tabs = all_by_all_blast(axa_input)
        } else if (axa_engine == "blast+") {
            blastplus_db = create_blastplus_db(blast_input_fasta)
            axa_input = blastplus_db.combine(fasta_shards.transpose(), by: 0)
            blast_tabs = all_by_all_blastplus(axa_input)
        } else if (axa_engine == "diamond") {
            diamond_db = create_diamond_db(blast_input_fasta)
            axa_input = diamond_db.combine(fasta_shards.transpose(), by: 0)
            blast_tabs = all_by_all_diamond(axa_input)
        } else if (axa_engine == "mmseqs2") {
            mmseqs2_db = create_mmseqs2_db(blast_input_fasta)
            axa_input = mmseqs2_db.combine(fasta_shards.transpose(), by: 0)
            blast_tabs = all_by_all_mmseqs2(axa_input)
        }

        // Shared post-alignment transcode + lexicographical sort per shard
        blast_fractions = prereduce_blast_results(blast_tabs).groupTuple()

        // Eliminate duplicates
        top_triangle_parquet = blastreduce(blast_fractions.join(fasta_lengths_parquet))

        // Expand redundant sequences after BLAST computation (formerly known as demultiplex)
        if (params.multiplex && params.sequence_version == "uniprot") {
            reduced_blast_parquet = restore_condensed(top_triangle_parquet.join(condensed))
        }
        else {
            reduced_blast_parquet = remove_self_alignments(top_triangle_parquet)
        }

    emit:
        fasta_lengths_parquet = fasta_lengths_parquet
        blast_parquet = reduced_blast_parquet
        blastdb = blastdb
}

