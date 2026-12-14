
use strict;
use warnings;

use FindBin;
use Time::HiRes qw(time);

use lib "$FindBin::Bin/../../../lib";

use EFI::Database;
use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(
    EX_OK
    EX_USAGE
    EX_TEMPFAIL
    EX_CONFIG
    EX_EFI_FASTA_SINGLE_SEQ
    EX_EFI_BLAST_NO_HITS
    EX_EFI_EMPTY_SOURCE
);
use EFI::Import::Config::Source;
use EFI::Import::Logger;
use EFI::Import::Source::Family qw(FAMILY_SOURCE_NAME);
use EFI::Import::Sources;
use EFI::Import::Statistics;
use EFI::Sequence::Collection;


run_cli(sub {
    my $logger = new EFI::Import::Logger();

    my $optionParser = new EFI::Import::Config::Source();
    my ($status, $help) = $optionParser->validateOptions();

    if ($help) {
        if ($status) {
            print "$help\n";
            exit(EX_OK);
        }
        print STDERR "$help\n";
        exit(EX_USAGE);
    }

    my $opts = $optionParser->getOptions();


    my $efiDbName = $opts->{efi_db};
    my $efiDb = new EFI::Database(config => $opts->{efi_config_file}, db_name => $efiDbName);
    my $dbh = $efiDb->getHandle();
    if (not $dbh) {
        my $dbErr = $efiDb->getError() // "Unknown database error";
        EFI::Exception->throw(
            code    => EX_TEMPFAIL,
            message => "Error connecting to database '$efiDbName': $dbErr",
        );
    }


    my $sources = new EFI::Import::Sources(config => $opts, efi_dbh => $dbh);


    # Access the primary source type (e.g. FASTA, Accession, BLAST, Family)
    my $source = $sources->createSource($opts->{mode});
    if (not $source) {
        my $errMsg = join("; ", $sources->getErrors()) || "Invalid import source '$opts->{mode}'";
        EFI::Exception->throw(
            code    => EX_CONFIG,
            message => $errMsg,
        );
    }
    $logger->message("Using " . $source->getType() . " as primary source");


    # Retrieve only the IDs from the input sequence family or file
    $logger->message("Retrieving accession IDs from source $efiDbName");

    # Create an empty collection that will be populated
    my $seqData = new EFI::Sequence::Collection();

    my $_start = time();

    # Populate the sequence collection from the source
    my $numLoaded = $source->loadFromSource($seqData);
    if (not $numLoaded) {
        my @errors = $source->getErrors();
        if (not @errors) {
            push @errors, "No sequences found with input parameter set";
        }
        my $code = EX_EFI_EMPTY_SOURCE;
        if ($opts->{mode} eq "fasta" && ($opts->{min_sequences} // 0) >= 2 && !$opts->{family}) {
            $code = EX_EFI_FASTA_SINGLE_SEQ;
        } elsif ($opts->{mode} eq "blast") {
            $code = EX_EFI_BLAST_NO_HITS;
        }
        EFI::Exception->throw(
            code    => $code,
            message => join("; ", @errors),
        );
    }


    my $stats = new EFI::Import::Statistics();

    $source->addStats($stats);


    if ($source->hasUnmatchedIds()) {
        $source->saveUnmatchedIds($opts->{unmatched_ids});
    }


    # If the family argument is present and the primary source is not family, then we add the families
    # to the data set
    if ($opts->{family} and $opts->{mode} ne FAMILY_SOURCE_NAME) {
        my $familySource = $sources->createSource(FAMILY_SOURCE_NAME);
        if (not $familySource) {
            EFI::Exception->throw(
                code    => EX_CONFIG,
                message => join("; ", $sources->getErrors()) || "Unable to initialize family source",
            );
        }
        my $numFamLoaded = $familySource->loadFromSource($seqData);
        $familySource->addStats($stats);
    }

    my @allIds = $seqData->getSequenceIds();
    my $numIds = scalar @allIds;
    $stats->addValue("num_ids", $numIds);  # The total collection of IDs from all sources

    my $minSeqs = $opts->{min_sequences} // 0;
    if ($minSeqs > 0 && $numIds < $minSeqs) {
        if ($opts->{mode} eq "fasta" && $minSeqs >= 2) {
            my $msg = $numIds == 1
                ? "Your FASTA file contains only 1 distinct sequence. Option C (FASTA) requires at least 2 protein sequences to build a Sequence Similarity Network. To generate an SSN from a single sequence, please use Option A (Sequence BLAST)."
                : "Your FASTA file contains $numIds distinct sequences; at least $minSeqs are required.";
            EFI::Exception->throw(
                code         => EX_EFI_FASTA_SINGLE_SEQ,
                message      => $msg,
                user_message => $msg,
            );
        }
        EFI::Exception->throw(
            code    => EX_EFI_EMPTY_SOURCE,
            message => "Only $numIds distinct sequence(s) were retrieved from input source '$opts->{mode}'; at least $minSeqs are required.",
        );
    }


    my $_elapsed = int((time() - $_start) * 1000);
    $logger->message("Found $numIds UniProt sequence IDs in $_elapsed ms");


    $seqData->save($opts->{source_meta_file}, $opts->{source_ids_file});

    $stats->save($opts->{output_stats_file});
});


















__END__

=head1 get_sequence_ids.pl

=head2 NAME

get_sequence_ids.pl - retrieve sequence IDs from a database or file and save them for
use by a script later in the EST import pipeline

=head2 SYNOPSIS

    # BLAST import option; init_blast.out is obtained from a BLAST; see below
    get_sequence_ids.pl --mode blast --blast-output init_blast.out --blast-query <QUERY_FILE> --efi-config <EFI_CONFIG_FILE> --efi-db <EFI_DB_FILE>

    # Family import option
    get_sequence_ids.pl --mode family --efi-config <EFI_CONFIG_FILE> --efi-db <EFI_DB_FILE>

    # Accession import option
    get_sequence_ids.pl --mode accession --accessions <USER_ACC_FILE> --efi-config <EFI_CONFIG_FILE> --efi-db <EFI_DB_FILE>

    # Accession import option
    get_sequence_ids.pl --mode fasta --fasta <USER_FASTA_FILE> --efi-config <EFI_CONFIG_FILE> --efi-db <EFI_DB_FILE>

=head2 DESCRIPTION

This script retrieves sequence IDs from a database or file and saves them for use by a script
later in the EST import pipeline. There are four EST import modes available: BLAST, Family,
Accessions, and FASTA.  See C<import_fasta.pl> for extra functionality required to complete the
FASTA import option.  In addition to outputting a file containing sequence identifiers, a metadata
file is output that contains basic information about the sequences (e.g. how they were obtained).

=head2 MODES

=head3 B<BLAST>

The BLAST import option takes output from a BLAST and retrieves the IDs.  For example,
the BLAST step might look like this:

    # First, sequences are obtained via a BLAST
    #blastall -p blastp -i <QUERY_FILE> -d <BLAST_IMPORT_DB> -m 8 -e <BLAST_EVALUE> -b <BLAST_NUM_MATCHES> -o init_blast.out
    #awk '! /^#/ {print \$2"\t"\$11}' init_blast.out | sort -k2nr > blast_hits.tab

C<QUERY_FILE> is the path to the file that contains the user-specified query.
C<BLAST_IMPORT_DB> is the path to a BLAST-formatted database.
C<BLAST_EVALUE> and <BLAST_NUM_MATCHES> are the e-value to use and the maximum number of matches
to return from the BLAST, respectively.  The process generates a C<blast_hits.tab> file.  Assuming
the process completed successfully, the next step is to run this script.  An additional output from
the script is the C<blast_hits.tab> file, which is used during SSN generation for the BLAST import
option only.

=head4 Example Usage

    get_sequence_ids.pl --mode blast --blast-output init_blast.out --blast-query <QUERY_FILE> --efi-config <EFI_CONFIG_FILE> --efi-db <EFI_DB_FILE>

=head4 Parameters

=over

=item C<--blast-output>

The file from the BLAST to parse.

=item C<--blast-query>

The file that contains the user FASTA query sequence.

=back

=head3 B<Family>

The Family import option uses one or more protein families to retrieve a list of IDs.  The families
that are supported are Pfam, InterPro, Pfam clans, SSF, and GENE3D.

=head4 Example Usage

    get_sequence_ids.pl --mode family --family PF05544,IPR007197
    get_sequence_ids.pl --mode family --family PF05544 --family IPR007197

=head4 Parameters

=over

=item C<--family>

Specify one or more families by using multiple C<--family> arguments, or a single C<--family> argument
with one or more families separated by commas.  Families are specified using the following formats:
B<Pfam>: C<PF#####>, B<InterPro>: C<IPR######>, B<Pfam clans>: C<CL####>, B<SSF>: C<SSF#####>, and
B<GENE3D>: C<G3DSA...>.

=back

=head3 B<Accession>

The Accession import option loads sequence IDs from a user-specified file.  The file is parsed to
identify UniProt sequence IDs, and if non-UniProt IDs are detected, attempts to map those back to
UniProt IDs.  The result is a file with only UniProt IDs.

=head4 Example Usage

    get_sequence_ids.pl --mode accession --accessions <USER_ACC_FILE>

=head4 Parameters

=over

=item C<--accessions>

A path to a file containing sequence IDs.  Each identifier should be on a separate line.

=back

=head3 B<FASTA>

The FASTA import option parses sequence IDs from FASTA headers in a user-specified FASTA file.
The headers are parsed to identify UniProt sequence IDs, and if non-UniProt IDs are detected,
attempts to map those back to UniProt IDs.  The result is an accession ID list file with only
UniProt IDs.  Additionally, if sequences could not be identified as UniProt or mapped to UniProt,
anonymous sequence IDs are assigned that begin with the letters C<ZZ>.

=head4 Parameters

=over

=item C<--fasta>

A path to a file containing FASTA sequences.  Identifiers are pulled from the sequence headers in the file.

=item C<--sequence-mapping-file> (optional, defaults)

This file is necessary to map UniProt or anonymous identifiers to the proper header line in the
input FASTA file.  The file is provided to the B<C<import_fasta.pl>> script which reformats the
user FASTA file into an acceptable format with proper header IDs.  If this is not specified, the
file is named according to the C<sequence_mapping> value in the B<EFI::Import::Config::Defaults>
module and put in the output directory.

=back

=head4 Example Usage

    get_sequence_ids.pl --mode fasta --fasta <USER_FASTA_FILE>


=head3 Shared Arguments

The import options share a number of arguments.

=over

=item C<--sequence-ids-file> (optional, defaults)

The output file that the IDs from the sequence ID retrieval are stored in.
If this is not specified, the file is named according to the C<accession_ids> value
in the B<EFI::Import::Config::Defaults> module and put in the output directory.

=item C<--mode> (required)

Specifies the mode; supported values are C<blast>, C<family>, and C<accession>.

=item C<--efi-config> (required)

The path to the config file used for the database.

=item C<--efi-db> (required)

The path to the SQLite database file or the name of a MySQL/MariaDB database.  The database connection
parameters are specified in the C<--efi-config> file.

=item C<--sequence-version> (optional, defaults)

UniProt, UniRef90, and UniRef50 sequences can be retrieved.  Acceptable values are C<uniprot> (default),
C<uniref90>, and C<uniref50>.  When this version is C<unirefXX>, the sequences retrieved from the
BLAST and Family import options are UniRefXX sequences only.  When the import option is Accession,
all sequences in the import file are used, including ones that are not UniRefXX.

=item C<--output-dir> (optional, defaults)

This is the directory to store files in if they are not specified as arguments.  If it is not
specified, the current working directory is used.

=item C<--output-metadata-file> (optional, defaults)

The script also outputs a metadata file (see B<EFI::Sequence::Collection> for the format of this file).
If this is not specified, the file is named according to the C<sequence_metadata> value
in the B<EFI::Import::Config::Defaults> module and put in the output directory.

=item C<--output-sunburst-ids-file-> (optional, defaults)

The EST graphical tools support the display of taxonomy in the form of sunburst diagrams.
If this is not specified, the file is named according to the C<sunburst_ids> value
in the B<EFI::Import::Config::Defaults> module and put in the output directory.

=item C<--output-stats-file> (optional, defaults)

Statistics are computed for the sequences that are retrieved (e.g. size of family,
number of sequences).
If this is not specified, the file is named according to the C<import_stats> value
in the B<EFI::Import::Config::Defaults> module and put in the output directory.

=back


